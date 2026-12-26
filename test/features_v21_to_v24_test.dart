import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/archiver.dart';
import 'package:hobo/data/block_rules.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/followed_search.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/data/translator.dart';
import 'package:hobo/data/video_device_control.dart';
import 'package:hobo/data/video_uploader.dart';
import 'package:hobo/ui/widgets/tiled_long_image.dart';
import 'package:shared_preferences/shared_preferences.dart';

Status _status({
  required String id,
  String text = 'hello',
  String source = '微博',
  User? user,
  Status? retweeted,
  List<StatusMedia> media = const [],
  bool isFastRepost = false,
  bool isPaid = false,
}) => Status(
  id: id,
  mid: id,
  textHtml: text,
  createdAt: '${DateTime(2026, 12, 26, 12).millisecondsSinceEpoch}',
  source: source,
  user: user ?? const User(id: 'u1', name: '甲'),
  retweeted: retweeted,
  media: media,
  isFastRepost: isFastRepost,
  isPaid: isPaid,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('社交关系 / 评论徽标 / 转发链 / 关注快照 diff', () {
    test('User 解析 follow_me 并计算 mutual', () {
      final user = User.from({
        'id': '100',
        'screen_name': '互粉好友',
        'following': true,
        'follow_me': true,
      })!;
      expect(user.followMe, isTrue);
      expect(user.mutual, isTrue);
      final roundtrip = User.from(user.toJson())!;
      expect(roundtrip.mutual, isTrue);
    });

    test('Comment 解析博主赞过与置顶标识', () {
      final c = Comment.from({
        'id': 'c1',
        'text': '好内容',
        'liked_by_author': true,
        'top': true,
      })!;
      expect(c.isLikedByAuthor, isTrue);
      expect(c.isTop, isTrue);

      final cBadge = Comment.from({
        'id': 'c2',
        'text': '徽标测试',
        'comment_badge': [
          {'name': '博主赞过'},
          {'name': '置顶'},
        ],
      })!;
      expect(cBadge.isLikedByAuthor, isTrue);
      expect(cBadge.isTop, isTrue);
    });

    test('parseRepostChain 逐层拆分转发链', () {
      final status = _status(
        id: '10',
        text: '我来说一句//@乙:同意//@丙:确实',
        user: const User(id: 'u1', name: '甲'),
        retweeted: _status(
          id: '1',
          text: '原始微博正文',
          user: const User(id: 'u4', name: '丁'),
        ),
      );
      final chain = parseRepostChain(status);
      expect(chain.length, 4);
      expect(chain[0].author, '甲');
      expect(chain[0].isCurrent, isTrue);
      expect(chain[1].author, '乙');
      expect(chain[1].text, '同意');
      expect(chain[2].author, '丙');
      expect(chain[3].author, '丁');
      expect(chain[3].isOriginal, isTrue);
    });

    test('diffFollowSnapshots 准确识别新增与消失关注', () {
      final prev = [
        const User(id: '1', name: 'A'),
        const User(id: '2', name: 'B'),
      ];
      final cur = [
        const User(id: '2', name: 'B'),
        const User(id: '3', name: 'C'),
      ];
      final diff = diffFollowSnapshots(prev, cur);
      expect(diff.added.map((u) => u.id).toList(), ['3']);
      expect(diff.removed.map((u) => u.id).toList(), ['1']);
      expect(diff.hasChanges, isTrue);
    });
  });

  group('YAWF 进阶过滤 & 缺失卡片解析', () {
    test('来源小尾巴、单用户不看转发、空转发、快转、折叠与高亮', () {
      final matcher = BlockMatcher(
        enabled: true,
        blockVideoStatus: false,
        blockEmptyRetweet: true,
        blockFastRepost: true,
        rules: const [
          BlockRule(
            id: 1,
            type: BlockRuleType.source,
            value: '抽奖助手',
            action: BlockAction.hide,
          ),
          BlockRule(
            id: 2,
            type: BlockRuleType.noRetweetUser,
            value: 'u_noisy',
            label: '话痨博主',
            action: BlockAction.hide,
          ),
          BlockRule(
            id: 3,
            type: BlockRuleType.keyword,
            value: '剧透',
            action: BlockAction.collapse,
          ),
          BlockRule(
            id: 4,
            type: BlockRuleType.keyword,
            value: '重点新闻',
            action: BlockAction.highlight,
          ),
        ],
      );

      expect(
        matcher.evaluateStatus(_status(id: '1', source: '来自 抽奖助手')).shouldHide,
        isTrue,
      );
      expect(
        matcher.evaluateStatus(
          _status(
            id: '2',
            user: const User(id: 'u_noisy', name: '话痨博主'),
          ),
        ).shouldHide,
        isFalse,
      );
      expect(
        matcher.evaluateStatus(
          _status(
            id: '3',
            user: const User(id: 'u_noisy', name: '话痨博主'),
            retweeted: _status(id: 'rt1', text: '被转内容'),
          ),
        ).shouldHide,
        isTrue,
      );
      expect(
        matcher.evaluateStatus(
          _status(
            id: '4',
            retweeted: _status(id: 'rt2', text: '抱歉，此微博已被作者删除。'),
          ),
        ).shouldHide,
        isTrue,
      );
      expect(
        matcher.evaluateStatus(_status(id: '5', isFastRepost: true)).shouldHide,
        isTrue,
      );
      expect(
        matcher.evaluateStatus(_status(id: '6', text: '这里有剧透')).shouldCollapse,
        isTrue,
      );
      expect(
        matcher.evaluateStatus(_status(id: '7', text: '一条重点新闻')).shouldHighlight,
        isTrue,
      );
    });

    test('Status 解析直播间、音频播客、V+ 与快转', () {
      final liveStatus = Status.from({
        'id': 'l1',
        'text': '来看直播',
        'is_paid': 1,
        'repost_type': 2,
        'page_info': {
          'type': 'live',
          'page_title': '发布会直播',
          'page_url': 'https://weibo.com/l/wblive/p/show/1',
          'media_info': {'live_status': 1, 'online_users_number': 12345},
        },
      })!;
      expect(liveStatus.liveCard?.title, '发布会直播');
      expect(liveStatus.liveCard?.isLive, isTrue);
      expect(liveStatus.isPaid, isTrue);
      expect(liveStatus.isFastRepost, isTrue);

      final audioStatus = Status.from({
        'id': 'a1',
        'text': '播客更新',
        'page_info': {
          'type': 'audio',
          'page_title': '深夜电台',
          'content2': '主播甲',
          'page_url': 'https://music.weibo.com/1',
          'media_info': {'duration': 185},
        },
      })!;
      expect(audioStatus.audioCard?.title, '深夜电台');
      expect(audioStatus.audioCard?.artist, '主播甲');
      expect(audioStatus.audioCard?.duration.inSeconds, 185);
    });
  });

  group('高级搜索筛选 & 翻译 & 离线归档', () {
    test('SearchFilter 生成参数并执行客户端兜底过滤', () {
      final now = DateTime(2026, 12, 26, 12);
      const filter = SearchFilter(
        timeRange: SearchTimeRange.day,
        mediaType: SearchMediaType.original,
        userScope: SearchUserScope.verified,
      );
      final params = filter.toQueryParams(now: now);
      expect(params['hasori'], '1');
      expect(params['vip'], '1');
      expect(params['timescope'], startsWith('custom:'));

      final ok = _status(
        id: 'ok',
        user: const User(id: 'u', name: 'V', verified: true),
      );
      final notVerified = _status(
        id: 'nv',
        user: const User(id: 'u2', name: 'N', verified: false),
      );
      final retweet = _status(
        id: 'rt',
        user: const User(id: 'u', name: 'V', verified: true),
        retweeted: ok,
      );
      expect(filter.matches(ok, now: now), isTrue);
      expect(filter.matches(notVerified, now: now), isFalse);
      expect(filter.matches(retweet, now: now), isFalse);
    });

    test('Translator 生成 OpenAI 请求体与稳定缓存键', () {
      final payload = Translator.buildOpenAiPayload(
        text: 'Hello @alice #topic#',
        targetLang: 'zh-CN',
        model: 'gpt-4o-mini',
      );
      expect(payload['model'], 'gpt-4o-mini');
      expect((payload['messages'] as List).length, 2);
      expect(
        Translator.cacheKey('hello', 'zh-CN'),
        Translator.cacheKey('  hello  ', 'zh-CN'),
      );
    });

    test('离线归档 Markdown 与自包含 HTML 转义渲染', () {
      final s = _status(
        id: 'arch1',
        text: '测试 <script>alert(1)</script> 正文 a < b & c > d',
        retweeted: _status(id: 'rt1', text: '被转发内容'),
      );
      final c = Comment(
        id: 'cm1',
        textHtml: '精选评论',
        likes: 9,
        isTop: true,
        isLikedByAuthor: true,
        user: const User(id: 'u9', name: '乙'),
      );
      final md = renderStatusMarkdown(s, comments: [c]);
      expect(md, contains('# @甲 的微博'));
      expect(md, contains('精选评论'));
      expect(md, contains('置顶'));

      final html = renderArchiveHtml('归档测试', [s], commentsByStatusId: {'arch1': [c]});
      expect(html, isNot(contains('<script>')));
      expect(html, contains('a &lt; b &amp; c &gt; d'));
      expect(html, contains('博主赞过'));
    });
  });

  group('超长图分块 / 视频分片上传 / 实况特征 / 私信富媒体 / 画面比例', () {
    test('超长图阈值判定、垂直切片与可见缓冲计算', () {
      expect(shouldUseTiledLongImage(1080, 1920), isFalse);
      expect(shouldUseTiledLongImage(1080, 5000), isTrue);
      expect(shouldUseTiledLongImage(600, 2400), isTrue);

      final tiles = computeImageTiles(width: 1080, height: 3000, tileHeight: 1024);
      expect(tiles.length, 3);
      expect(tiles.last.height, 952);
      expect(
        visibleTileIndices(tiles: tiles, visibleTop: 1100, visibleBottom: 1900),
        {0, 1, 2},
      );
    });

    test('视频分片切分与 Motion Photo 特征识别', () {
      final chunks = computeVideoChunks(2500, chunkSize: 1000);
      expect(chunks.length, 3);
      expect(chunks[2].start, 2000);
      expect(chunks[2].end, 2500);

      final fakeMp = <int>[0xFF, 0xD8, 0xFF, 0xE1, ...'GCamera:MotionPhoto="1"'.codeUnits, ...List.filled(16, 0)];
      expect(isMotionPhotoJpeg(fakeMp), isTrue);
      expect(isMotionPhotoJpeg(const [0x89, 0x50, 0x4E, 0x47]), isFalse);
    });

    test('ChatMessage 解析卡片 / 语音 / 视频 / 撤回消息', () {
      final card = ChatMessage.from({
        'id': 'm1',
        'content_template': {
          'status_id': '5001',
          'title': '微博卡片',
          'summary': '卡片摘要',
        },
      })!;
      expect(card.isCard, isTrue);
      expect(card.cardStatusId, '5001');

      final voice = ChatMessage.from({
        'id': 'm2',
        'media_type': 2,
        'attachment': {
          'audio': {'url': 'https://example.com/a.mp3', 'duration': 7},
        },
      })!;
      expect(voice.isVoice, isTrue);
      expect(voice.voiceDuration, 7);

      final video = ChatMessage.from({
        'id': 'm3',
        'media_type': 4,
        'attachment': {
          'video': {'url': 'https://example.com/v.mp4', 'cover': 'https://example.com/c.jpg'},
        },
      })!;
      expect(video.isVideo, isTrue);

      final recalled = ChatMessage.from({
        'id': 'm4',
        'text': '对方撤回了一条消息',
      })!;
      expect(recalled.recalled, isTrue);
      expect(recalled.isNotice, isTrue);
    });

    test('VideoAspectMode 与 Settings 新字段持久化', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final tmp = Directory.systemTemp.createTempSync('hobo_v21_test_');
      final settings = Settings(prefs);
      settings.applyBlockEmptyRetweet(true);
      settings.applyBlockFastRepost(true);
      settings.applyBackgroundAudio(true);
      settings.applyVideoAspectMode(VideoAspectMode.fill.key);
      settings.applyTranslateConfig(
        endpoint: 'https://api.example.com/v1/chat/completions',
        targetLang: 'en',
      );

      final restored = Settings(prefs);
      expect(restored.blockEmptyRetweet, isTrue);
      expect(restored.blockFastRepost, isTrue);
      expect(restored.backgroundAudio, isTrue);
      expect(VideoAspectMode.fromKey(restored.videoAspectMode), VideoAspectMode.fill);
      expect(restored.translateTargetLang, 'en');

      final store = await Store.open(tmp);
      store.saveFollowSnapshot('u1', [const User(id: '9', name: '关注对象')]);
      await store.flushWrites();
      expect(store.followSnapshot('u1').single.id, '9');
      // 仅确保 FollowTags 可正常构造。
      expect(FollowTags(store), isNotNull);
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
  });
}
