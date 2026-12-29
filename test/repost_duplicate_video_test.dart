import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/status_card.dart';
import 'package:prism_ui/prism_ui.dart';

Map<String, dynamic> _json(String text) {
  final decoded = jsonDecode(text);
  return {for (final e in (decoded as Map).entries) e.key.toString(): e.value};
}

Widget _wrapCard(Widget child) {
  return PrismApp(
    theme: hoboTheme(brightness: Brightness.dark, accentArgb: 0),
    localizationsDelegates: HoboUiLocalizations.delegates,
    supportedLocales: const [Locale('zh', 'CN')],
    locale: const Locale('zh', 'CN'),
    builder: (context, inner) => ViewScope(
      size: MediaQuery.sizeOf(context),
      isMobile: true,
      child: inner ?? const SizedBox.shrink(),
    ),
    home: SingleChildScrollView(child: child),
  );
}

void main() {
  final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final fresh = nowSec + 3600;

  group('转发重复正文视频去重（模型解析）', () {
    test('外层 page_info 镜像原博视频（签名/域名不同）时剔除外层视频且不生成外链卡', () {
      final status = Status.from(
        _json('''
        {
          "id": "5123456789000001",
          "text": "@助燃的司马酱",
          "user": {"id": "1001", "screen_name": "剑立一真"},
          "page_info": {
            "type": "11",
            "object_type": "video",
            "object_id": "1034:5123456000000099",
            "page_title": "佳佳的奇妙冒险的微博视频",
            "page_pic": {"url": "https://wx1.sinaimg.cn/orj480/gridman_cover.jpg"},
            "media_info": {
              "duration": 90,
              "stream_url_hd": "https://f.video.weibocdn.com/o0/gridman.mp4?label=mp4_720p&Expires=$fresh&ssig=outer"
            }
          },
          "retweeted_status": {
            "id": "5123456000000001",
            "text": "《GRIDMAN》古立特完全新作原创动画企划正式发表",
            "user": {"id": "1002", "screen_name": "佳佳的奇妙冒险"},
            "page_info": {
              "type": "11",
              "object_type": "video",
              "object_id": "1034:5123456000000099",
              "page_title": "佳佳的奇妙冒险的微博视频",
              "page_pic": {"url": "https://wx3.sinaimg.cn/large/gridman_cover.jpg"},
              "media_info": {
                "duration": 90,
                "stream_url_hd": "https://f.video.weibocdn.com/o0/gridman.mp4?label=mp4_720p&Expires=$fresh&ssig=inner"
              }
            }
          }
        }
        '''),
      )!;

      expect(status.media, isEmpty);
      expect(status.videos, isEmpty);
      expect(status.video, isNull);
      expect(status.webCard, isNull);
      expect(status.retweeted!.videos.length, 1);
      expect(status.retweeted!.video!.title, '佳佳的奇妙冒险的微博视频');
      expect(status.retweeted!.video!.duration.inSeconds, 90);

      final roundTrip = Status.from(status.toJson())!;
      expect(roundTrip.videos, isEmpty);
      expect(roundTrip.retweeted!.videos.length, 1);
    });

    test('外层 hobo_media 缓存里残留了原博重复视频时恢复也剔除', () {
      final cached = Status.from(
        _json('''
        {
          "id": "5123456789000002",
          "text": "转发",
          "hobo_media": [
            {
              "type": "video",
              "title": "原博视频",
              "cover": "https://wx1.sinaimg.cn/orj480/same_cover.jpg",
              "url": "https://f.video.weibocdn.com/o0/same.mp4?label=mp4_720p",
              "duration": 45,
              "index": 0
            }
          ],
          "retweeted_status": {
            "id": "5123456000000002",
            "text": "原文",
            "hobo_media": [
              {
                "type": "video",
                "title": "原博视频",
                "cover": "https://wx2.sinaimg.cn/large/same_cover.jpg",
                "url": "https://f.video.weibocdn.com/o0/same.mp4?label=mp4_720p&ssig=2",
                "duration": 45,
                "index": 0
              }
            ]
          }
        }
        '''),
      )!;

      expect(cached.videos, isEmpty);
      expect(cached.retweeted!.videos.length, 1);
    });

    test('转发同时带自己配图与镜像视频时保留配图、剔除重复视频', () {
      final status = Status.from(
        _json('''
        {
          "id": "5123456789000003",
          "text": "附图转发",
          "pics": [
            {
              "url": "https://wx1.sinaimg.cn/orj360/reposter_pic.jpg",
              "large": {"url": "https://wx1.sinaimg.cn/large/reposter_pic.jpg"}
            }
          ],
          "page_info": {
            "type": "video",
            "page_title": "原博视频",
            "page_pic": {"url": "https://wx2.sinaimg.cn/orj480/quoted_cover.jpg"},
            "media_info": {
              "duration": 30,
              "stream_url_hd": "https://f.video.weibocdn.com/o0/quoted.mp4?label=mp4_720p"
            }
          },
          "retweeted_status": {
            "id": "5123456000000003",
            "text": "原文",
            "page_info": {
              "type": "video",
              "page_title": "原博视频",
              "page_pic": {"url": "https://wx2.sinaimg.cn/orj480/quoted_cover.jpg"},
              "media_info": {
                "duration": 30,
                "stream_url_hd": "https://f.video.weibocdn.com/o0/quoted.mp4?label=mp4_720p"
              }
            }
          }
        }
        '''),
      )!;

      expect(status.videos, isEmpty);
      expect(status.pics.length, 1);
      expect(status.pics.single.large, contains('reposter_pic.jpg'));
      expect(status.retweeted!.videos.length, 1);
    });

    test('仅 object_id 相同且封面缺失/流地址不同时也判定为原博重复视频', () {
      final status = Status.from(
        _json('''
        {
          "id": "5123456789000004",
          "text": "转发",
          "page_info": {
            "type": "video",
            "object_id": "1034:99887766",
            "page_title": "",
            "media_info": {
              "stream_url_hd": "https://cdn-a.video.weibocdn.com/o0/a.mp4?label=mp4_720p"
            }
          },
          "retweeted_status": {
            "id": "5123456000000004",
            "text": "原文",
            "page_info": {
              "type": "video",
              "object_id": "1034:99887766",
              "page_title": "原视频",
              "media_info": {
                "stream_url_hd": "https://cdn-b.video.weibocdn.com/o0/b.mp4?label=mp4_720p"
              }
            }
          }
        }
        '''),
      )!;

      expect(status.videos, isEmpty);
      expect(status.retweeted!.videos.length, 1);
    });

    test('外层确实是另一段不同视频时不误删，混排剔除重复项后重新连续编号', () {
      final status = Status.from(
        _json('''
        {
          "id": "5123456789000005",
          "text": "转发",
          "mix_media_info": {
            "items": [
              {
                "type": "video",
                "data": {
                  "page_title": "原博视频",
                  "page_pic": {"url": "https://wx1.sinaimg.cn/orj480/q_cover.jpg"},
                  "media_info": {"duration": 15, "stream_url_hd": "https://f.video.weibocdn.com/o0/q.mp4"}
                }
              },
              {
                "type": "video",
                "data": {
                  "page_title": "外层另一段视频",
                  "page_pic": {"url": "https://wx2.sinaimg.cn/orj480/other_cover.jpg"},
                  "media_info": {"duration": 22, "stream_url_hd": "https://f.video.weibocdn.com/o0/other.mp4"}
                }
              }
            ]
          },
          "retweeted_status": {
            "id": "5123456000000005",
            "text": "原文",
            "page_info": {
              "type": "video",
              "page_title": "原博视频",
              "page_pic": {"url": "https://wx1.sinaimg.cn/orj480/q_cover.jpg"},
              "media_info": {"duration": 15, "stream_url_hd": "https://f.video.weibocdn.com/o0/q.mp4"}
            }
          }
        }
        '''),
      )!;

      expect(status.videos.length, 1);
      expect(status.videos.single.title, '外层另一段视频');
      expect(status.videos.single.index, 0);
      expect(status.retweeted!.videos.length, 1);
    });

    test('标题和时长相同且一侧缺封面时仍识别为重复视频', () {
      final status = Status.from(
        _json('''
        {
          "id": "5123456789000006",
          "text": "转发",
          "page_info": {
            "type": "video",
            "page_title": "佳佳的奇妙冒险的微博视频",
            "media_info": {
              "duration": 90,
              "h5_url": "https://video.weibo.com/show?fid=1034:111"
            }
          },
          "retweeted_status": {
            "id": "5123456000000006",
            "text": "原文",
            "page_info": {
              "type": "video",
              "page_title": "佳佳的奇妙冒险的微博视频",
              "page_pic": {"url": "https://wx1.sinaimg.cn/orj480/g.jpg"},
              "media_info": {
                "duration": 90,
                "stream_url_hd": "https://f.video.weibocdn.com/o0/g.mp4"
              }
            }
          }
        }
        '''),
      )!;

      expect(status.videos, isEmpty);
      expect(status.retweeted!.videos.length, 1);
    });
  });

  group('StatusCard 渲染防重（含内存旧对象兜底）', () {
    Status buildDuplicatedInMemory() {
      const video = VideoInfo(
        title: '佳佳的奇妙冒险的微博视频',
        cover: '',
        url: 'https://f.video.weibocdn.com/o0/gridman.mp4?label=mp4_720p',
        statusId: '5123456000000001',
        duration: Duration(seconds: 90),
      );
      return const Status(
        id: '5123456789000001',
        mid: '5123456789000001',
        textHtml: '@助燃的司马酱',
        createdAt: '刚刚',
        source: '微博网页版',
        user: User(id: '1001', name: '剑立一真'),
        media: [StatusMedia.video(video)],
        retweeted: Status(
          id: '5123456000000001',
          mid: '5123456000000001',
          textHtml: '《GRIDMAN》古立特完全新作原创动画企划正式发表',
          createdAt: '刚刚',
          source: '微博网页版',
          user: User(id: '1002', name: '佳佳的奇妙冒险'),
          media: [StatusMedia.video(video)],
        ),
      );
    }

    testWidgets('只在引用块内渲染一次视频，正文区不再重复显示', (tester) async {
      final status = buildDuplicatedInMemory();

      await tester.pumpWidget(_wrapCard(StatusCard(status: status)));
      await tester.pump();

      expect(find.byType(StatusMediaView), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(RetweetBlock),
          matching: find.byType(StatusMediaView),
        ),
        findsOneWidget,
      );
      expect(find.text('佳佳的奇妙冒险的微博视频'), findsOneWidget);
      expect(find.text('01:30'), findsOneWidget);
    });

    testWidgets('原博被屏蔽时仍不把原博视频漏到转发正文区', (tester) async {
      final status = buildDuplicatedInMemory();

      await tester.pumpWidget(
        _wrapCard(StatusCard(status: status, quotedBlocked: true)),
      );
      await tester.pump();

      expect(find.byType(StatusMediaView), findsNothing);
      expect(find.text('原微博已被屏蔽规则隐藏'), findsOneWidget);
    });
  });
}
