import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/api.dart';
import 'package:hobo/data/cookie_vault.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/session_renewal.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/widgets/feed_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

Status _s(String id) => Status(
  id: id,
  mid: id,
  textHtml: id,
  createdAt: '2026-12-27 10:00:00',
  source: '',
);

void main() {
  group('关注流续页游标', () {
    test('刷新没有新微博时保留底部游标，不回到第一页之后', () async {
      final pages = <String, FeedPage>{
        '': FeedPage([for (var i = 30; i >= 21; i--) _s('s$i')], 'c1'),
        'c1': FeedPage([for (var i = 20; i >= 11; i--) _s('s$i')], 'c2'),
        'c2': FeedPage([for (var i = 10; i >= 1; i--) _s('s$i')], 'c3'),
        'c3': const FeedPage([], null),
      };
      final controller = FeedController(
        (cursor, {required force}) async =>
            pages[cursor ?? ''] ?? const FeedPage([], null),
        keepPreviousOnRefresh: true,
      );
      await controller.refresh();
      await controller.loadMore();
      await controller.loadMore();
      expect(controller.items.length, 30);
      expect(controller.cursor, 'c3');

      await controller.refresh();
      expect(controller.cursor, 'c3');
      expect(controller.items.length, 30);
      controller.dispose();
    });

    test('空页但游标继续前进时不判到底，继续翻到有内容的页', () async {
      final pages = <String, FeedPage>{
        '': FeedPage([for (var i = 30; i >= 21; i--) _s('s$i')], 'c1'),
        'c1': const FeedPage([], 'c2'),
        'c2': FeedPage([for (var i = 20; i >= 11; i--) _s('s$i')], 'c3'),
        'c3': const FeedPage([], null),
      };
      final controller = FeedController(
        (cursor, {required force}) async =>
            pages[cursor ?? ''] ?? const FeedPage([], null),
      );
      await controller.refresh();
      await controller.loadMore();
      expect(controller.atEnd, isFalse);
      expect(controller.items.length, 20);
      expect(controller.cursor, 'c3');
      await controller.loadMore();
      expect(controller.atEnd, isTrue);
      controller.dispose();
    });

    test('快照的页起始游标可存可读，恢复后续页从切片末尾所在页开始', () async {
      final dir = await Directory.systemTemp.createTemp('hobo_snapshot_pages_');
      try {
        final store = await Store.open(dir);
        store.saveFeedSnapshot(
          '1001',
          'follow',
          FeedSnapshot(
            items: [_s('s2'), _s('s1')],
            anchorId: 's2',
            index: 0,
            offset: 0,
            cursor: 'c2',
            pageStarts: const [(start: 1, cursor: 'c1')],
          ),
        );
        final snapshot = store.feedSnapshot('1001', 'follow')!;
        expect(snapshot.pageStarts.length, 1);
        expect(snapshot.pageStarts.first.start, 1);
        expect(snapshot.pageStarts.first.cursor, 'c1');

        final controller = FeedController(
          (cursor, {required force}) async => const FeedPage([], null),
        );
        controller.restore(
          snapshot.items,
          cursor: snapshot.cursor,
          pageStarts: snapshot.pageStarts,
        );
        expect(controller.pageStartOf(1), 1);
        expect(controller.pageStartCursorOf(1), 'c1');
        expect(controller.pageStartCursorOf(0), isNull);
        controller.dispose();
      } finally {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      }
    });
  });

  group('SessionRenewal', () {
    test('ALC visitor_restore 换发多域 Cookie 并校验 uid', () async {
      final calls = <String>[];
      Future<ApiRawResponse> fake(
        String method,
        String url, {
        Map<String, String>? form,
        String? cookie,
        String? referer,
        String? origin,
        bool ajax = false,
      }) async {
        final uri = Uri.parse(url);
        calls.add('$method ${uri.host}${uri.path}');
        if (uri.host == 'passport.weibo.com' &&
            uri.path == '/visitor/visitor') {
          expect(cookie, contains('ALC=alc-old'));
          expect(cookie, isNot(contains('SUB=old')));
          return ApiRawResponse(
            statusCode: 200,
            body: '<script>var request_id = "req1"; postData("cb=visitor_gray_callback&ver=20250916&request_id="+request_id)</script>',
            headers: const {},
          );
        }
        if (uri.path == '/visitor/genvisitor2') {
          expect(form?['request_id'], 'req1');
          expect(form?['ver'], '20250916');
          expect(cookie, contains('ALC=alc-old'));
          return ApiRawResponse(
            statusCode: 200,
            body: 'visitor_gray_callback({"retcode":20000000,"data":{"alt":"alt-1"}});',
            headers: const {},
          );
        }
        if (uri.path == '/sso/v2/login') {
          expect(uri.queryParameters['alt'], 'alt-1');
          expect(uri.queryParameters['source'], 'visitor_restore');
          return ApiRawResponse(
            statusCode: 302,
            body: '',
            headers: const {
              'location': ['https://m.weibo.cn/'],
            },
          );
        }
        if (uri.host == 'm.weibo.cn' && uri.path == '/') {
          return ApiRawResponse(
            statusCode: 200,
            body: 'home',
            headers: const {
              'set-cookie': [
                'SUB=new-sub; Domain=.weibo.cn; Path=/',
                'ALF=1900000000; Domain=.weibo.com; Path=/',
              ],
            },
          );
        }
        if (uri.path == '/api/config') {
          expect(cookie, contains('SUB=new-sub'));
          return ApiRawResponse(
            statusCode: 200,
            body: '{"ok":1,"data":{"login":true,"uid":"1001"}}',
            headers: const {},
          );
        }
        return ApiRawResponse(statusCode: 404, body: '', headers: const {});
      }

      final jar = await SessionRenewal.renew(
        cookies: const {
          '.weibo.cn': 'SUB=old-sub\nSUBP=old-subp',
          '.weibo.com': 'SUB=old-com',
          'passport.weibo.com': 'ALC=alc-old',
        },
        expectedUid: '1001',
        request: fake,
      );
      expect(jar, isNotNull);
      expect(CookieVault.header(jar!, 'm.weibo.cn'), contains('SUB=new-sub'));
      expect(jar['.weibo.cn'], isNot(contains('SUB=old-sub')));
      expect(jar['passport.weibo.com'], contains('ALC=alc-old'));
      expect(calls, contains('GET passport.weibo.com/visitor/visitor'));
      expect(calls, contains('GET m.weibo.cn/api/config'));
    });

    test('uid 不一致时拒绝新 Cookie', () async {
      Future<ApiRawResponse> fake(
        String method,
        String url, {
        Map<String, String>? form,
        String? cookie,
        String? referer,
        String? origin,
        bool ajax = false,
      }) async {
        final uri = Uri.parse(url);
        if (uri.path == '/visitor/visitor') {
          return ApiRawResponse(
            statusCode: 200,
            body: 'request_id = "req1"; cb=visitor_gray_callback&ver=20250916',
            headers: const {},
          );
        }
        if (uri.path == '/visitor/genvisitor2') {
          return ApiRawResponse(
            statusCode: 200,
            body: 'visitor_gray_callback({"retcode":20000000,"data":{"alt":"alt-1"}});',
            headers: const {},
          );
        }
        if (uri.path == '/sso/v2/login') {
          return ApiRawResponse(
            statusCode: 302,
            body: '',
            headers: const {
              'location': ['https://m.weibo.cn/'],
            },
          );
        }
        if (uri.path == '/api/config') {
          return ApiRawResponse(
            statusCode: 200,
            body: '{"ok":1,"data":{"login":true,"uid":"9999"}}',
            headers: const {},
          );
        }
        return ApiRawResponse(
          statusCode: 200,
          body: 'home',
          headers: const {
            'set-cookie': ['SUB=new-sub; Domain=.weibo.cn; Path=/'],
          },
        );
      }

      final jar = await SessionRenewal.renew(
        cookies: const {
          '.weibo.cn': 'SUB=old-sub',
          'passport.weibo.com': 'ALC=alc-old',
        },
        expectedUid: '1001',
        request: fake,
      );
      expect(jar, isNull);
    });
  });

  group('单域 SUB 删除', () {
    late Directory dir;
    late Store store;
    late Settings settings;
    late Repo repo;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      dir = await Directory.systemTemp.createTemp('hobo_sub_delete_');
      store = await Store.open(dir);
      settings = Settings(await SharedPreferences.getInstance());
      store.saveSession(
        'SUB=cn-sub; SUBP=cn-subp',
        uid: '1001',
        cookies: const {
          '.weibo.cn': 'SUB=cn-sub\nSUBP=cn-subp',
          '.weibo.com': 'SUB=com-sub',
        },
      );
      await store.flushWrites();
      repo = Repo(
        store: store,
        settings: settings,
        followTags: FollowTags(store),
      );
    });

    tearDown(() async {
      repo.dispose();
      await store.flushWrites();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    test('只删 .weibo.cn 的 SUB 不会整号登出，两个域都没了才失效', () async {
      expect(repo.hasSession(), isTrue);
      Api.cookieSink!(Uri.parse('https://m.weibo.cn/api/config'), [
        'SUB=deleted; Max-Age=0; Path=/; Domain=.weibo.cn',
      ]);
      expect(repo.hasSession(), isTrue);
      expect(repo.session!.cookie, contains('SUB=com-sub'));

      Api.cookieSink!(Uri.parse('https://m.weibo.cn/api/config'), [
        'SUB=deleted; Max-Age=0; Path=/; Domain=.weibo.com',
      ]);
      expect(repo.hasSession(), isFalse);
    });
  });
}
