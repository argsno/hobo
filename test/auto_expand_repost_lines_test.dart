import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/backup.dart';
import 'package:hobo/data/block_rules.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/html_text.dart';
import 'package:hobo/data/links.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/settings_index.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/status_card.dart';
import 'package:hobo/ui/widgets/weibo_text.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeLongTextRepo extends Repo {
  _FakeLongTextRepo({
    required super.store,
    required super.settings,
    required super.followTags,
    this.content,
    this.contents = const {},
  });

  final String? content;
  final Map<String, String?> contents;
  int calls = 0;
  final List<String> requestedIds = [];

  @override
  Future<String?> longTextContent(String id) async {
    calls++;
    requestedIds.add(id);
    if (contents.containsKey(id)) return contents[id];
    return content;
  }
}

class _DeferredLongTextRepo extends Repo {
  _DeferredLongTextRepo({
    required super.store,
    required super.settings,
    required super.followTags,
    required this.completer,
  });

  final Completer<String?> completer;
  int calls = 0;
  final List<String> requestedIds = [];

  @override
  Future<String?> longTextContent(String id) {
    calls++;
    requestedIds.add(id);
    return completer.future;
  }
}

class _PerIdDeferredRepo extends Repo {
  _PerIdDeferredRepo({
    required super.store,
    required super.settings,
    required super.followTags,
    required this.completers,
  });

  final Map<String, Completer<String?>> completers;
  final List<String> requestedIds = [];

  @override
  Future<String?> longTextContent(String id) {
    requestedIds.add(id);
    return (completers[id] ??= Completer<String?>()).future;
  }
}

String _segmentsText(List<WeiboSegment>? segments) {
  if (segments == null) return '';
  return segments
      .map(
        (seg) => switch (seg) {
          WeiboTextSegment(:final text) => text,
          WeiboLinkSegment(:final text) => text,
          WeiboEmojiSegment(:final alt) => alt,
        },
      )
      .join();
}

Color? _spanColorFor(InlineSpan root, String text) {
  Color? found;
  void visit(InlineSpan span, Color? inherited) {
    if (span is! TextSpan) return;
    final color = span.style?.color ?? inherited;
    if (span.text == text) {
      found = color;
      return;
    }
    for (final child in span.children ?? const <InlineSpan>[]) {
      visit(child, color);
      if (found != null) return;
    }
  }

  visit(root, null);
  return found;
}

TextStyle? _spanStyleFor(InlineSpan root, String text) {
  TextStyle? found;
  void visit(InlineSpan span, TextStyle? inherited) {
    if (span is! TextSpan) return;
    final effective = inherited?.merge(span.style) ?? span.style;
    if (span.text == text) {
      found = effective;
      return;
    }
    for (final child in span.children ?? const <InlineSpan>[]) {
      visit(child, effective);
      if (found != null) return;
    }
  }

  visit(root, null);
  return found;
}

Status _longStatus({bool longText = false}) {
  final body = List.generate(
    30,
    (i) => '这是一段非常长的微博正文内容第$i行，用来测试折叠与展开行为。',
  ).join();
  return Status(
    id: longText ? 'longtext1' : 'long1',
    mid: longText ? 'longtext1' : 'long1',
    textHtml: body,
    createdAt: '',
    source: '',
    user: const User(id: 'u1', name: '博主', avatar: ''),
    isLongText: longText,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late Settings settings;
  late Store store;
  late FollowTags tags;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tmp = Directory.systemTemp.createTempSync('hobo_auto_expand_test_');
    settings = Settings(prefs);
    store = await Store.open(tmp);
    tags = FollowTags(store);
  });

  tearDown(() {
    try {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // 异步落盘可能短暂占用临时目录，交给系统清理。
    }
  });

  Widget host(Widget home, {Repo? repo}) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        Provider.value(value: store),
        ChangeNotifierProvider.value(value: tags),
        if (repo != null) ChangeNotifierProvider<Repo>.value(value: repo),
      ],
      child: PrismApp(
        theme: hoboTheme(brightness: Brightness.light, accentArgb: 0),
        uiStyle: UiStyle.prism,
        localizationsDelegates: HoboUiLocalizations.delegates,
        supportedLocales: const [Locale('zh', 'CN')],
        locale: const Locale('zh', 'CN'),
        builder: (context, inner) => ViewScope(
          size: MediaQuery.sizeOf(context),
          isMobile: true,
          child: inner ?? const SizedBox.shrink(),
        ),
        home: home,
      ),
    );
  }

  Widget scrollCard(Widget card) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: SizedBox(width: 380, child: card),
    );
  }

  group('自动展开正文行数', () {
    testWidgets('长正文主卡默认全展开，关开关后出现展开全文按钮', (tester) async {
      final status = _longStatus();
      await tester.pumpWidget(host(scrollCard(StatusCard(status: status))));
      await tester.pumpAndSettle();

      expect(find.text('展开全文'), findsNothing);
      final bodyText = tester.widget<WeiboText>(find.byType(WeiboText).first);
      expect(bodyText.maxLines, greaterThan(10));

      settings.applyAutoExpandText(false);
      await tester.pumpWidget(host(scrollCard(StatusCard(status: status))));
      await tester.pumpAndSettle();
      expect(find.text('展开全文'), findsOneWidget);
    });

    testWidgets('转发块长正文默认全展开，不出现折叠按钮', (tester) async {
      final quoted = _longStatus();
      await tester.pumpWidget(
        host(
          scrollCard(
            RetweetBlock(
              status: quoted,
              onLink: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('展开全文'), findsNothing);
      final bodyText = tester.widget<WeiboText>(find.byType(WeiboText).first);
      expect(bodyText.maxLines, greaterThan(6));
    });
  });

  group('长微博 isLongText 解析与懒拉全文', () {
    test('isLongText 标记、内嵌全文与 toJson 往返', () {
      final truncated = Status.from({
        'id': '1001',
        'mid': '1001',
        'text': '截断版正文…全文',
        'isLongText': true,
      })!;
      expect(truncated.isLongText, isTrue);
      expect(truncated.textHtml, '截断版正文…全文');

      final embedded = Status.from({
        'id': '1002',
        'mid': '1002',
        'text': '截断版…全文',
        'isLongText': true,
        'longTextContent': '<p>直接下发的完整正文</p>',
      })!;
      expect(embedded.isLongText, isFalse);
      expect(embedded.textHtml, '<p>直接下发的完整正文</p>');

      final nested = Status.from({
        'id': '1003',
        'mid': '1003',
        'text': '截断版…全文',
        'isLongText': true,
        'longText': {'longTextContent': '<p>嵌套字段里的完整正文</p>'},
      })!;
      expect(nested.isLongText, isFalse);
      expect(nested.textHtml, '<p>嵌套字段里的完整正文</p>');

      final roundTrip = Status.from(truncated.toJson())!;
      expect(roundTrip.isLongText, isTrue);
      expect(roundTrip.textHtml, '截断版正文…全文');
      expect(truncated.copyWith(liked: true).isLongText, isTrue);
    });

    testWidgets('卡片懒拉全文后替换截断版正文，且重建不重复拉取', (tester) async {
      final truncated = Status.from({
        'id': '2001',
        'mid': '2001',
        'text': '截断版正文…全文',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      final repo = _FakeLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        content: '<p>拉回来的完整正文内容</p>',
      );
      await tester.pumpWidget(
        host(scrollCard(StatusCard(status: truncated)), repo: repo),
      );
      await tester.pumpAndSettle();
      expect(repo.calls, 1);
      expect(
        find.textContaining('拉回来的完整正文内容', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('截断版正文', findRichText: true),
        findsNothing,
      );
      await tester.pumpWidget(
        host(scrollCard(StatusCard(status: truncated)), repo: repo),
      );
      await tester.pumpAndSettle();
      expect(repo.calls, 1);
      repo.dispose();
    });

    testWidgets('拉取失败保留截断版正文', (tester) async {
      final truncated = Status.from({
        'id': '2003',
        'mid': '2003',
        'text': '截断版正文…全文',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      final repo = _FakeLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        content: null,
      );
      await tester.pumpWidget(
        host(scrollCard(StatusCard(status: truncated)), repo: repo),
      );
      await tester.pumpAndSettle();
      expect(repo.calls, 1);
      expect(
        find.textContaining('截断版正文', findRichText: true),
        findsOneWidget,
      );
      repo.dispose();
    });

    testWidgets('关自动展开全文时不拉全文，保持截断版正文', (tester) async {
      settings.applyAutoExpandText(false);
      final truncated = Status.from({
        'id': '2004',
        'mid': '2004',
        'text': '截断版正文…全文',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      final repo = _FakeLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        content: '<p>不应出现的完整正文</p>',
      );
      await tester.pumpWidget(
        host(scrollCard(StatusCard(status: truncated)), repo: repo),
      );
      await tester.pumpAndSettle();
      expect(repo.calls, 0);
      expect(
        find.textContaining('不应出现的完整正文', findRichText: true),
        findsNothing,
      );
      expect(
        find.textContaining('截断版正文', findRichText: true),
        findsOneWidget,
      );
      repo.dispose();
    });

    testWidgets('无 Repo 注入时显示截断版且不崩溃', (tester) async {
      final truncated = Status.from({
        'id': '2002',
        'mid': '2002',
        'text': '截断版正文…全文',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      await tester.pumpWidget(
        host(scrollCard(StatusCard(status: truncated))),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('截断版正文', findRichText: true),
        findsOneWidget,
      );
    });
  });

  group('手动展开卡片一次拉齐所有截断层全文', () {
    String longLines(String prefix) =>
        List.generate(24, (i) => '$prefix第$i行').join('\n');

    testWidgets('点一次展开同时拉主微博与被转发原微博全文，收起再展开不重复拉取', (
      tester,
    ) async {
      settings.applyAutoExpandText(false);
      final mainFull = longLines('主微博完整');
      final quotedFull = longLines('原微博完整');
      final status = Status.from({
        'id': 'main900',
        'mid': 'main900',
        'text': '${longLines('主微博截断')}…全文',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '转发者'},
        'retweeted_status': {
          'id': 'orig900',
          'mid': 'orig900',
          'text': '${longLines('原微博截断')}…全文',
          'isLongText': true,
          'user': {'id': 'u2', 'screen_name': '原作者'},
        },
      })!;
      final repo = _FakeLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        contents: {
          'main900': '<p>${mainFull.replaceAll('\n', '</p><p>')}</p>',
          'orig900': '<p>${quotedFull.replaceAll('\n', '</p><p>')}</p>',
        },
      );
      await tester.pumpWidget(
        host(scrollCard(StatusCard(status: status)), repo: repo),
      );
      await tester.pumpAndSettle();
      expect(repo.calls, 0);

      await tester.tap(find.text('展开全文').first);
      await tester.pumpAndSettle();
      expect(repo.requestedIds.toSet(), {'main900', 'orig900'});
      expect(repo.calls, 2);
      expect(
        find.textContaining('主微博完整第0行', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('原微博完整第0行', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('主微博截断第0行', findRichText: true),
        findsNothing,
      );
      expect(
        find.textContaining('原微博截断第0行', findRichText: true),
        findsNothing,
      );
      // 主微博与原微博都自动展开，不再留下需要二次点击的「展开全文」。
      expect(find.text('展开全文'), findsNothing);
      expect(find.text('收起'), findsNWidgets(2));

      await tester.ensureVisible(find.text('收起').first);
      await tester.tap(find.text('收起').first);
      await tester.pumpAndSettle();
      expect(find.text('展开全文'), findsOneWidget);
      await tester.ensureVisible(find.text('展开全文').first);
      await tester.tap(find.text('展开全文').first);
      await tester.pumpAndSettle();
      expect(find.text('展开全文'), findsNothing);
      expect(repo.calls, 2);
      expect(repo.requestedIds.length, 2);
      repo.dispose();
    });

    testWidgets('转发链里带 status id 的截断层被全文替换，纯文本层保持原样', (
      tester,
    ) async {
      settings.applyAutoExpandText(false);
      final filler = longLines('转发链正文');
      final status = Status.from({
        'id': 'chainRoot',
        'mid': 'chainRoot',
        'text':
            '@甲：$filler//<a href="/n/乙">@乙</a>：中间层纯文本截断…展开全文'
            '//<a href="/n/tombkeeper">@tombkeeper</a>：末层截断…'
            '<a href="https://m.weibo.cn/statuses/extend?id=chain900">展开</a>',
        'user': {'id': 'u1', 'screen_name': '转发者'},
      })!;
      final repo = _FakeLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        contents: {'chain900': '<p>链末层完整正文内容</p>'},
      );
      await tester.pumpWidget(
        host(
          scrollCard(StatusCard(status: status, showActions: false)),
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();
      expect(repo.calls, 0);

      await tester.tap(find.text('展开全文').first);
      await tester.pumpAndSettle();
      expect(repo.requestedIds, ['chain900']);
      expect(
        find.textContaining('链末层完整正文内容', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('末层截断', findRichText: true),
        findsNothing,
      );
      // 无 id 的纯文本中间层无法定位原文，维持截断现状。
      expect(
        find.textContaining('中间层纯文本截断…展开全文', findRichText: true),
        findsOneWidget,
      );
      final rich = tester.widget<RichText>(
        find
            .descendant(
              of: find.byType(WeiboText).first,
              matching: find.byType(RichText),
            )
            .first,
      );
      expect(rich.text.toPlainText(), contains('@tombkeeper：链末层完整正文内容'));
      repo.dispose();
    });

    testWidgets('纯文本「展开全文」没有 status id 时不发请求，保持原样', (
      tester,
    ) async {
      settings.applyAutoExpandText(false);
      final status = Status.from({
        'id': 'plain900',
        'mid': 'plain900',
        'text': '${longLines('纯文本截断')}…展开全文',
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      final repo = _FakeLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        content: '<p>不应出现的全文</p>',
      );
      await tester.pumpWidget(
        host(scrollCard(StatusCard(status: status)), repo: repo),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('展开全文').first);
      await tester.pumpAndSettle();
      expect(repo.calls, 0);
      expect(
        find.textContaining('纯文本截断第0行', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('不应出现的全文', findRichText: true),
        findsNothing,
      );
      repo.dispose();
    });

    testWidgets('拉取失败静默保留截断版与该层展开入口，入口仍可点进详情', (
      tester,
    ) async {
      settings.applyAutoExpandText(false);
      const url = 'https://m.weibo.cn/statuses/extend?id=fail900';
      String? linked;
      final failLines = List.generate(12, (i) => '失败截断第$i行').join('\n');
      final status = Status.from({
        'id': 'fail900',
        'mid': 'fail900',
        'text': '$failLines…<a href="$url">展开</a>',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      final repo = _FakeLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        contents: {'fail900': null},
      );
      await tester.pumpWidget(
        host(
          scrollCard(
            StatusCard(
              status: status,
              showActions: false,
              onLink: (value) => linked = value,
            ),
          ),
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('展开全文').first);
      await tester.pumpAndSettle();
      expect(repo.calls, 1);
      expect(
        find.textContaining('失败截断第0行', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('展开全文'), findsNothing); // 行数折叠已切到「收起」
      final rich = tester.widget<RichText>(
        find
            .descendant(
              of: find.byType(WeiboText).first,
              matching: find.byType(RichText),
            )
            .first,
      );
      expect(rich.text.toPlainText(), endsWith('失败截断第11行…展开全文'));
      await tester.tapOnText(find.textRange.ofSubstring('展开全文'));
      await tester.pumpAndSettle();
      expect(linked, 'https://m.weibo.cn/detail/fail900');
      expect(repo.calls, 1);
      repo.dispose();
    });

    test('extend/longtext 链接解析 status id，纯文本入口解析不到', () {
      expect(
        weiboExpandLinkStatusId('https://m.weibo.cn/statuses/extend?id=123456'),
        '123456',
      );
      expect(
        weiboExpandLinkStatusId(
          'https://weibo.com/ajax/statuses/longtext?status_id=778899',
        ),
        '778899',
      );
      expect(
        weiboExpandLinkStatusId(
          'https://weibo.cn/sinaurl?u=https%3A%2F%2Fm.weibo.cn%2Fstatuses%2Fextend%3Fid%3D42',
        ),
        '42',
      );
      expect(weiboExpandLinkStatusId('https://example.com/a'), isNull);
      expect(
        weiboExpandLinkStatusId('https://m.weibo.cn/statuses/extend'),
        isNull,
      );
      final ids = fetchableExpandLayerIds(
        parseWeiboHtml(
          '截断…<a href="https://m.weibo.cn/statuses/extend?id=42">展开全文</a>',
        ),
      );
      expect(ids, ['42']);
    });

    test('替换摘断层保留 @作者 前缀，未命中 id 不改动', () {
      final segments = parseWeiboHtml(
        '<a href="/n/甲">@甲</a>：前层//<a href="/n/乙">@乙</a>：截断…'
        '<a href="https://m.weibo.cn/statuses/extend?id=99">展开全文</a>',
      );
      final replaced = replaceExpandLayersWithLongText(segments, {
        '99': '完整正文',
      });
      expect(_segmentsText(replaced), '@甲：前层//@乙：完整正文');
      final untouched = replaceExpandLayersWithLongText(segments, {
        'other': '完整正文',
      });
      expect(identical(untouched, segments), isTrue);
    });
  });

  group('自动展开全文与自动加载图片相互独立', () {
    const href =
        'https://weibo.cn/sinaurl?u=https%3A%2F%2Fwx3.sinaimg.cn%2Flarge%2F'
        '005F1trVly1ij8dip16lcj30u618pkdz.jpg';

    testWidgets('只关全文展开：不拉全文但查看图片仍内联', (tester) async {
      settings.applyAutoExpandText(false);
      expect(settings.autoLoadImages, isTrue);
      final truncated = Status.from({
        'id': '2101',
        'mid': '2101',
        'text': '截断版正文…全文',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      final repo = _FakeLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        content: '<p>不应出现的完整正文</p>',
      );
      final picture = Status.from({
        'id': '2102',
        'mid': '2102',
        'text': '看这张 <a href="$href">查看图片</a>',
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      await tester.pumpWidget(
        host(
          ListView(
            padding: const EdgeInsets.all(16),
            children: [
              SizedBox(width: 380, child: StatusCard(status: truncated)),
              SizedBox(
                width: 380,
                child: StatusCard(status: picture, onImage: (_, _) {}),
              ),
            ],
          ),
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();
      expect(repo.calls, 0);
      expect(
        find.textContaining('不应出现的完整正文', findRichText: true),
        findsNothing,
      );
      expect(
        find.textContaining('截断版正文', findRichText: true),
        findsOneWidget,
      );
      expect(find.byType(PicGrid), findsOneWidget);
      expect(find.textContaining('查看图片', findRichText: true), findsNothing);
      repo.dispose();
    });

    testWidgets('只关图片加载：仍拉全文但查看图片链接保持原样', (tester) async {
      settings.applyAutoLoadImages(false);
      expect(settings.autoExpandText, isTrue);
      final truncated = Status.from({
        'id': '2201',
        'mid': '2201',
        'text': '截断版正文…全文',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      final repo = _FakeLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        content: '<p>拉回来的完整正文内容</p>',
      );
      final picture = Status.from({
        'id': '2202',
        'mid': '2202',
        'text': '看这张 <a href="$href">查看图片</a>',
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      await tester.pumpWidget(
        host(
          ListView(
            padding: const EdgeInsets.all(16),
            children: [
              SizedBox(width: 380, child: StatusCard(status: truncated)),
              SizedBox(
                width: 380,
                child: StatusCard(status: picture, onImage: (_, _) {}),
              ),
            ],
          ),
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();
      expect(repo.calls, 1);
      expect(
        find.textContaining('拉回来的完整正文内容', findRichText: true),
        findsOneWidget,
      );
      expect(find.byType(PicGrid), findsNothing);
      expect(
        find.textContaining('查看图片', findRichText: true),
        findsOneWidget,
      );
      repo.dispose();
    });
  });

  group('正文内展开入口优先原地展开', () {
    String longLines(String prefix, {int count = 24}) =>
        List.generate(count, (i) => '$prefix第$i行').join('\n');

    test('展开入口链接能解析 extend/longtext 与详情链接 id', () {
      expect(
        weiboExpandEntryStatusId('https://m.weibo.cn/detail/880011'),
        '880011',
      );
      expect(
        weiboExpandEntryStatusId(
          'https://m.weibo.cn/statuses/extend?id=880012',
        ),
        '880012',
      );
      expect(weiboExpandEntryStatusId('https://example.com/a'), isNull);
      expect(
        isWeiboExpandLinkSegment(
          const WeiboLinkSegment(
            text: '展开全文',
            url: 'https://m.weibo.cn/detail/880011',
          ),
        ),
        isTrue,
      );
      expect(
        isWeiboExpandLinkSegment(
          const WeiboLinkSegment(text: '展开全文', url: 'https://example.com/a'),
        ),
        isFalse,
      );
      final segments = parseWeiboHtml(
        '截断…<a href="https://m.weibo.cn/detail/880011">展开全文</a>',
      );
      expect(fetchableExpandLayerIds(segments), ['880011']);
      final replaced = replaceExpandLayersWithLongText(segments, {
        '880011': '详情层完整正文',
      });
      expect(_segmentsText(replaced), '详情层完整正文');
    });

    testWidgets('正文内带 id 的展开全文链接原地拉取替换，不跳详情', (tester) async {
      settings.applyAutoExpandText(false);
      String? linked;
      var opened = false;
      final status = Status.from({
        'id': 'inlineLinkMain',
        'mid': 'inlineLinkMain',
        'text':
            '主层截断…//<a href="/n/乙">@乙</a>：层内截断…'
            '<a href="https://m.weibo.cn/statuses/extend?id=inlineLayer1">展开</a>',
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      final repo = _FakeLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        contents: {'inlineLayer1': '<p>层内完整正文</p>'},
      );
      await tester.pumpWidget(
        host(
          scrollCard(
            StatusCard(
              status: status,
              showActions: false,
              onOpen: () => opened = true,
              onLink: (value) => linked = value,
            ),
          ),
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tapOnText(
        find.textRange.ofSubstring(
          '展开全文',
          descendentOf: find.byType(WeiboText).first,
        ),
      );
      await tester.pumpAndSettle();

      expect(repo.requestedIds, ['inlineLayer1']);
      expect(find.textContaining('层内完整正文', findRichText: true), findsOneWidget);
      expect(find.textContaining('层内截断', findRichText: true), findsNothing);
      expect(linked, isNull);
      expect(opened, isFalse);
      repo.dispose();
    });

    testWidgets('详情链接形式的展开全文也优先原地拉取', (tester) async {
      settings.applyAutoExpandText(false);
      String? linked;
      final status = Status.from({
        'id': 'detailEntryMain',
        'mid': 'detailEntryMain',
        'text': '主层截断…//<a href="https://m.weibo.cn/detail/880021">展开全文</a>',
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      final repo = _FakeLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        contents: {'880021': '<p>详情入口拉回的完整正文</p>'},
      );
      await tester.pumpWidget(
        host(
          scrollCard(
            StatusCard(
              status: status,
              showActions: false,
              onLink: (value) => linked = value,
            ),
          ),
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tapOnText(
        find.textRange.ofSubstring(
          '展开全文',
          descendentOf: find.byType(WeiboText).first,
        ),
      );
      await tester.pumpAndSettle();

      expect(repo.requestedIds, ['880021']);
      expect(
        find.textContaining('详情入口拉回的完整正文', findRichText: true),
        findsOneWidget,
      );
      expect(linked, isNull);
      repo.dispose();
    });

    testWidgets('所属微博 isLongText 的纯文本展开入口原地拉取，拉取中有轻反馈', (tester) async {
      settings.applyAutoExpandText(false);
      String? linked;
      final status = Status.from({
        'id': 'plainOwner1',
        'mid': 'plainOwner1',
        'text': '截断版正文…全文',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      final completer = Completer<String?>();
      final repo = _DeferredLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        completer: completer,
      );
      await tester.pumpWidget(
        host(
          scrollCard(
            StatusCard(
              status: status,
              showActions: false,
              onLink: (value) => linked = value,
            ),
          ),
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tapOnText(
        find.textRange.ofSubstring(
          '展开全文',
          descendentOf: find.byType(WeiboText).first,
        ),
      );
      await tester.pump();
      expect(repo.requestedIds, ['plainOwner1']);
      expect(find.text('正在加载全文…'), findsOneWidget);

      completer.complete('<p>拉回来的完整正文</p>');
      await tester.pumpAndSettle();
      expect(
        find.textContaining('拉回来的完整正文', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('正在加载全文…'), findsNothing);
      expect(linked, isNull);
      repo.dispose();
    });

    testWidgets('被转发原博 isLongText 的展开入口只拉原博并原地展开', (tester) async {
      settings.applyAutoExpandText(false);
      final status = Status.from({
        'id': 'mainShort',
        'mid': 'mainShort',
        'text': '转发原微博',
        'user': {'id': 'u1', 'screen_name': '转发者'},
        'retweeted_status': {
          'id': 'quotedLong1',
          'mid': 'quotedLong1',
          'text': '原博截断正文…全文',
          'isLongText': true,
          'user': {'id': 'u2', 'screen_name': '原作者'},
        },
      })!;
      final repo = _FakeLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        contents: {'quotedLong1': '<p>原博拉回来的完整正文</p>'},
      );
      Status? openedQuoted;
      await tester.pumpWidget(
        host(
          scrollCard(
            StatusCard(
              status: status,
              showActions: false,
              onOpenQuoted: (value) => openedQuoted = value,
            ),
          ),
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tapOnText(
        find.textRange.ofSubstring(
          '展开全文',
          descendentOf: find.byType(WeiboText).last,
        ),
      );
      await tester.pumpAndSettle();

      expect(repo.requestedIds, ['quotedLong1']);
      expect(
        find.textContaining('原博拉回来的完整正文', findRichText: true),
        findsOneWidget,
      );
      expect(openedQuoted, isNull);
      repo.dispose();
    });

    testWidgets('点链接原地展开后收起再展开不重复请求整层全文', (tester) async {
      settings.applyAutoExpandText(false);
      final full = longLines('链接展开完整');
      final status = Status.from({
        'id': 'inlineState1',
        'mid': 'inlineState1',
        'text': '截断版正文…全文',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      final repo = _FakeLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        contents: {
          'inlineState1': '<p>${full.replaceAll('\n', '</p><p>')}</p>',
        },
      );
      await tester.pumpWidget(
        host(
          scrollCard(StatusCard(status: status, showActions: false)),
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tapOnText(
        find.textRange.ofSubstring(
          '展开全文',
          descendentOf: find.byType(WeiboText).first,
        ),
      );
      await tester.pumpAndSettle();
      expect(repo.requestedIds, ['inlineState1']);
      expect(repo.calls, 1);
      expect(find.text('收起'), findsOneWidget);

      await tester.ensureVisible(find.text('收起'));
      await tester.tap(find.text('收起'));
      await tester.pumpAndSettle();
      expect(find.text('展开全文'), findsOneWidget);

      await tester.tap(find.text('展开全文'));
      await tester.pumpAndSettle();
      expect(repo.calls, 1);
      expect(repo.requestedIds, ['inlineState1']);
      expect(find.text('收起'), findsOneWidget);
      repo.dispose();
    });

    testWidgets('正文内展开链接拉取失败后回退到对应微博详情', (tester) async {
      settings.applyAutoExpandText(false);
      String? linked;
      var opened = false;
      final status = Status.from({
        'id': 'inlineFailMain',
        'mid': 'inlineFailMain',
        'text': '截断正文…<a href="https://m.weibo.cn/statuses/extend?id=inlineFail2">展开</a>',
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      final repo = _FakeLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        contents: {'inlineFail2': null},
      );
      await tester.pumpWidget(
        host(
          scrollCard(
            StatusCard(
              status: status,
              showActions: false,
              onOpen: () => opened = true,
              onLink: (value) => linked = value,
            ),
          ),
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tapOnText(
        find.textRange.ofSubstring(
          '展开全文',
          descendentOf: find.byType(WeiboText).first,
        ),
      );
      await tester.pumpAndSettle();

      expect(repo.requestedIds, ['inlineFail2']);
      expect(linked, 'https://m.weibo.cn/detail/inlineFail2');
      expect(opened, isFalse);
      expect(find.textContaining('截断正文', findRichText: true), findsOneWidget);
      repo.dispose();
    });

    testWidgets('普通网页链接即使文案是「展开」也按原链接处理', (tester) async {
      settings.applyAutoExpandText(false);
      String? linked;
      var opened = false;
      final status = Status.from({
        'id': 'ordinaryLink1',
        'mid': 'ordinaryLink1',
        'text': '看 <a href="https://example.com/a">展开</a> 网页',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      final repo = _FakeLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        content: '<p>不应出现的全文</p>',
      );
      await tester.pumpWidget(
        host(
          scrollCard(
            StatusCard(
              status: status,
              showActions: false,
              onOpen: () => opened = true,
              onLink: (value) => linked = value,
            ),
          ),
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tapOnText(
        find.textRange.ofSubstring(
          '展开',
          descendentOf: find.byType(WeiboText).first,
        ),
      );
      await tester.pumpAndSettle();

      expect(linked, 'https://example.com/a');
      expect(opened, isFalse);
      expect(repo.calls, 0);
      repo.dispose();
    });

    testWidgets('无 id 纯文本展开入口保持进对应微博详情且不误拦', (tester) async {
      settings.applyAutoExpandText(false);
      var mainOpened = false;
      final main = Status.from({
        'id': 'plainNoIdMain',
        'mid': 'plainNoIdMain',
        'text': '主微博截断…展开全文',
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      final repo = _FakeLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        content: '<p>不应出现的全文</p>',
      );
      await tester.pumpWidget(
        host(
          scrollCard(
            StatusCard(
              status: main,
              showActions: false,
              onOpen: () => mainOpened = true,
            ),
          ),
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tapOnText(
        find.textRange.ofSubstring(
          '展开全文',
          descendentOf: find.byType(WeiboText).first,
        ),
      );
      await tester.pumpAndSettle();
      expect(mainOpened, isTrue);
      expect(repo.calls, 0);

      mainOpened = false;
      Status? openedQuoted;
      final withQuote = Status.from({
        'id': 'quoteNoIdMain',
        'mid': 'quoteNoIdMain',
        'text': '转发原微博',
        'user': {'id': 'u1', 'screen_name': '转发者'},
        'retweeted_status': {
          'id': 'quoteNoId',
          'mid': 'quoteNoId',
          'text': '原博截断…展开全文',
          'user': {'id': 'u2', 'screen_name': '原作者'},
        },
      })!;
      await tester.pumpWidget(
        host(
          scrollCard(
            StatusCard(
              status: withQuote,
              showActions: false,
              onOpen: () => mainOpened = true,
              onOpenQuoted: (value) => openedQuoted = value,
            ),
          ),
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tapOnText(
        find.textRange.ofSubstring(
          '展开全文',
          descendentOf: find.byType(WeiboText).last,
        ),
      );
      await tester.pumpAndSettle();
      expect(openedQuoted?.id, 'quoteNoId');
      expect(mainOpened, isFalse);
      expect(repo.calls, 0);

      String? linked;
      final linkOnly = Status.from({
        'id': 'plainNoIdLinkOnly',
        'mid': 'plainNoIdLinkOnly',
        'text': '截断正文…展开全文',
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      await tester.pumpWidget(
        host(
          scrollCard(
            StatusCard(
              status: linkOnly,
              showActions: false,
              onLink: (value) => linked = value,
            ),
          ),
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tapOnText(
        find.textRange.ofSubstring(
          '展开全文',
          descendentOf: find.byType(WeiboText).first,
        ),
      );
      await tester.pumpAndSettle();
      expect(linked, 'https://m.weibo.cn/detail/plainNoIdLinkOnly');
      expect(repo.calls, 0);
      repo.dispose();
    });
  });

  group('手动展开界面的展开入口统一蓝色与文案', () {
    test('只识别末尾且带边界的展开字样与 extend 链接', () {
      final split = splitTrailingExpandAffordance('截断版正文…全文');
      expect(split.body, '截断版正文…');
      expect(split.suffix, '全文');
      expect(splitTrailingExpandAffordance('欢迎展开').suffix, isEmpty);
      expect(splitTrailingExpandAffordance('请展开全文看看').suffix, isEmpty);
      expect(splitTrailingExpandAffordance('正文 展开').suffix, '展开');

      expect(weiboExpandAffordanceDisplayText('展开'), '展开全文');
      expect(weiboExpandAffordanceDisplayText('全文'), '展开全文');
      expect(weiboExpandAffordanceDisplayText('展开全文'), '展开全文');
      expect(weiboExpandAffordanceDisplayText('展开全文 '), '展开全文 ');
      expect(weiboExpandAffordanceDisplayText('普通链接'), '普通链接');

      expect(
        isWeiboExpandLinkSegment(
          const WeiboLinkSegment(
            text: '展开',
            url: 'https://m.weibo.cn/statuses/extend?id=1',
          ),
        ),
        isTrue,
      );
      expect(
        isWeiboExpandLinkSegment(
          const WeiboLinkSegment(text: '展开', url: 'https://example.com/a'),
        ),
        isFalse,
      );
    });

    testWidgets('关闭自动展开时正文末尾「全文」显示为蓝色「展开全文」，原数据不变', (
      tester,
    ) async {
      settings.applyAutoExpandText(false);
      final status = Status.from({
        'id': '2301',
        'mid': '2301',
        'text': '截断版正文…全文',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      await tester.pumpWidget(
        host(scrollCard(StatusCard(status: status))),
      );
      await tester.pumpAndSettle();

      final hostContext = tester.element(find.byType(WeiboText).first);
      final scheme = hostContext.colorScheme;
      final rich = tester.widget<RichText>(
        find
            .descendant(
              of: find.byType(WeiboText).first,
              matching: find.byType(RichText),
            )
            .first,
      );
      expect(rich.text.toPlainText(), '截断版正文…展开全文');
      expect(_spanColorFor(rich.text, '展开全文'), scheme.primary);
      expect(_spanColorFor(rich.text, '截断版正文…'), scheme.onSurface);
      // 只在显示层替换，原始正文数据保持接口返回内容。
      expect(status.plainText, '截断版正文…全文');
    });

    testWidgets('末尾「展开」统一为「展开全文」，已是「展开全文」时不重复', (tester) async {
      settings.applyAutoExpandText(false);
      for (final entry in const {
        '正文 展开': '正文 展开全文',
        '正文 展开全文': '正文 展开全文',
        '正文…全文': '正文…展开全文',
      }.entries) {
        final status = Status.from({
          'id': '2303',
          'mid': '2303',
          'text': entry.key,
          'isLongText': true,
          'user': {'id': 'u1', 'screen_name': '博主'},
        })!;
        await tester.pumpWidget(
          host(scrollCard(StatusCard(status: status))),
        );
        await tester.pumpAndSettle();

        final rich = tester.widget<RichText>(
          find
              .descendant(
                of: find.byType(WeiboText).first,
                matching: find.byType(RichText),
              )
              .first,
        );
        expect(
          rich.text.toPlainText(),
          entry.value,
          reason: '输入「${entry.key}」应显示为「${entry.value}」',
        );
      }
    });

    testWidgets('接口 extend 展开链接显示为「展开全文」，无 Repo 时回退到对应详情', (tester) async {
      settings.applyAutoExpandText(false);
      String? linked;
      const url = 'https://m.weibo.cn/statuses/extend?id=1';
      final status = Status.from({
        'id': '2304',
        'mid': '2304',
        'text': '截断版正文…<a href="$url">展开</a>',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      await tester.pumpWidget(
        host(
          scrollCard(
            StatusCard(
              status: status,
              showActions: false,
              onLink: (value) => linked = value,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final hostContext = tester.element(find.byType(WeiboText).first);
      final scheme = hostContext.colorScheme;
      final rich = tester.widget<RichText>(
        find
            .descendant(
              of: find.byType(WeiboText).first,
              matching: find.byType(RichText),
            )
            .first,
      );
      expect(rich.text.toPlainText(), '截断版正文…展开全文');
      expect(_spanColorFor(rich.text, '展开全文'), scheme.primary);

      await tester.tapOnText(find.textRange.ofSubstring('展开全文'));
      await tester.pumpAndSettle();
      expect(linked, 'https://m.weibo.cn/detail/1');
    });

    testWidgets('正文里的「展开」二字与普通链接不被误改误染', (tester) async {
      settings.applyAutoExpandText(false);
      final status = Status.from({
        'id': '2302',
        'mid': '2302',
        'text': '欢迎展开 <a href="https://example.com/a">展开</a>…全文',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      await tester.pumpWidget(
        host(scrollCard(StatusCard(status: status))),
      );
      await tester.pumpAndSettle();

      final hostContext = tester.element(find.byType(WeiboText).first);
      final scheme = hostContext.colorScheme;
      final rich = tester.widget<RichText>(
        find
            .descendant(
              of: find.byType(WeiboText).first,
              matching: find.byType(RichText),
            )
            .first,
      );
      expect(_spanColorFor(rich.text, '欢迎展开 '), scheme.onSurface);
      // 普通链接仍走 linkColor，既不改文案，也不会被当成展开链接特判。
      expect(_spanColorFor(rich.text, '展开'), scheme.primary);
      expect(_spanColorFor(rich.text, '…'), scheme.onSurface);
      expect(_spanColorFor(rich.text, '展开全文'), scheme.primary);
      expect(rich.text.toPlainText(), '欢迎展开 展开…展开全文');
    });
  });

  group('查看图片链接内联', () {
    const target =
        'https://wx3.sinaimg.cn/large/005F1trVly1ij8dip16lcj30u618pkdz.jpg';
    const href =
        'https://weibo.cn/sinaurl?u=https%3A%2F%2Fwx3.sinaimg.cn%2Flarge%2F'
        '005F1trVly1ij8dip16lcj30u618pkdz.jpg';

    test('多个查看图片链接收成一组并收拾相邻空白', () {
      const second = 'https://wx1.sinaimg.cn/large/two.jpg';
      final segments = parseWeiboHtml(
        '图一 <a href="$href">查看图片</a> 和 图二 '
        '<a href="$href">查看大图</a>',
      );
      final extracted = extractViewImageLinks(segments);
      // 两个链接指向同一 URL 时只保留一张图。
      expect(extracted.imageUrls, [target]);
      expect(_segmentsText(extracted.segments), '图一 和 图二');

      final two = parseWeiboHtml(
        '图一 <a href="$href">查看图片</a> 图二 '
        '<a href="https://weibo.cn/sinaurl?u=https%3A%2F%2Fwx1.sinaimg.cn%2Flarge%2Ftwo.jpg">查看原图</a>',
      );
      final twoOut = extractViewImageLinks(two);
      expect(twoOut.imageUrls.length, 2);
      expect(twoOut.imageUrls.last, second);
      expect(_segmentsText(twoOut.segments), '图一 图二');

      final glued = parseWeiboHtml(
        'foo<a href="$href">查看图片</a>bar',
      );
      expect(
        _segmentsText(extractViewImageLinks(glued).segments),
        'foo bar',
      );

      final unresolved = parseWeiboHtml(
        '看 <a href="https://example.com/not-image">查看图片</a> 这里',
      );
      final unresolvedOut = extractViewImageLinks(unresolved);
      expect(unresolvedOut.imageUrls, isEmpty);
      expect(_segmentsText(unresolvedOut.segments), '看 查看图片 这里');
    });

    testWidgets('pic_ids 为空时内联展示图片，正文去掉链接文字', (tester) async {
      final status = Status.from({
        'id': '3001',
        'mid': '3001',
        'text': '看这张 <a href="$href">查看图片</a>',
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      expect(status.pics, isEmpty);
      await tester.pumpWidget(
        host(scrollCard(StatusCard(status: status, onImage: (_, _) {}))),
      );
      await tester.pumpAndSettle();

      expect(find.byType(PicGrid), findsOneWidget);
      final grid = tester.widget<PicGrid>(find.byType(PicGrid));
      expect(grid.pics.single.large, target);
      expect(find.textContaining('查看图片', findRichText: true), findsNothing);
      final bodyText = tester.widget<WeiboText>(find.byType(WeiboText).first);
      final joined = _segmentsText(bodyText.segments);
      expect(joined, contains('看这张'));
      expect(joined.endsWith(' '), isFalse);
    });

    testWidgets('与已有配图同 URL 时按 URL 去重，不重复摆图', (tester) async {
      final status = Status.from({
        'id': '3002',
        'mid': '3002',
        'text': '看这张 <a href="$href">查看图片</a>',
        'user': {'id': 'u1', 'screen_name': '博主'},
        'pics': [
          {
            'url': 'https://wx3.sinaimg.cn/orj360/005F1trVly1ij8dip16lcj30u618pkdz.jpg',
            'large': {'url': target},
          },
        ],
      })!;
      expect(status.pics.length, 1);
      await tester.pumpWidget(
        host(scrollCard(StatusCard(status: status, onImage: (_, _) {}))),
      );
      await tester.pumpAndSettle();

      final grids = tester.widgetList<PicGrid>(find.byType(PicGrid)).toList();
      expect(grids.length, 1);
      expect(grids.single.pics.length, 1);
      expect(find.textContaining('查看图片', findRichText: true), findsNothing);
    });

    testWidgets('关自动加载图片后查看图片链接保持原样可点', (tester) async {
      settings.applyAutoLoadImages(false);
      final status = Status.from({
        'id': '3003',
        'mid': '3003',
        'text': '看这张 <a href="$href">查看图片</a>',
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      await tester.pumpWidget(
        host(scrollCard(StatusCard(status: status, onImage: (_, _) {}))),
      );
      await tester.pumpAndSettle();

      expect(find.byType(PicGrid), findsNothing);
      expect(
        find.textContaining('查看图片', findRichText: true),
        findsOneWidget,
      );
    });
  });

  group('//@ 转发引用分行', () {
    test('链接型 @、纯文本 @ 与多层链都另起一行并去掉 //，链接保持可点', () {
      final linked = parseWeiboHtml(
        "我的评价//<a href='/n/甲'>@甲</a>:同意",
      );
      final linkedOut = applyRepostChainLineBreaks(linked);
      expect(_segmentsText(linkedOut), '我的评价\n\n@甲:同意');
      final linkedAt = linkedOut.whereType<WeiboLinkSegment>().toList();
      expect(linkedAt.single.text, '@甲');
      expect(linkedAt.single.url, '/n/甲');

      final plain = parseWeiboHtml('我的评价//@乙:确实');
      expect(
        _segmentsText(applyRepostChainLineBreaks(plain)),
        '我的评价\n\n@乙:确实',
      );

      final multi = parseWeiboHtml(
        "我的评价//<a href='/n/甲'>@甲</a>:同意//@乙:确实",
      );
      final multiOut = applyRepostChainLineBreaks(multi);
      expect(
        _segmentsText(multiOut),
        '我的评价\n\n@甲:同意\n\n@乙:确实',
      );
      expect(
        multiOut.whereType<WeiboLinkSegment>().map((s) => s.text).toList(),
        ['@甲', '@乙'],
      );

      final plainMulti = parseWeiboHtml('我的评价//@甲:同意//@乙:确实');
      expect(
        _segmentsText(applyRepostChainLineBreaks(plainMulti)),
        '我的评价\n\n@甲:同意\n\n@乙:确实',
      );
    });

    test('半角/全角冒号与冒号后空格变体都不漏 //@ 分行', () {
      const cases = <(String, String)>[
        ('@出版人周筠://@洛兵:杭州耶。', '@出版人周筠:\n\n@洛兵:杭州耶。'),
        ('@甲: //@乙:内容', '@甲:\n\n@乙:内容'),
        ('@甲：//@乙:内容', '@甲：\n\n@乙:内容'),
        ('@甲： //@乙:内容', '@甲：\n\n@乙:内容'),
      ];
      for (final (input, expected) in cases) {
        final out = applyRepostChainLineBreaks(parseWeiboHtml(input));
        expect(_segmentsText(out), expected, reason: input);
        expect(
          out.whereType<WeiboParagraphBreakSegment>().length,
          1,
          reason: input,
        );
      }

      final linked = parseWeiboHtml(
        "<a href='/n/出版人周筠'>@出版人周筠</a>://"
        "<a href='/n/洛兵'>@洛兵</a>:杭州耶。",
      );
      final linkedOut = applyRepostChainLineBreaks(linked);
      expect(_segmentsText(linkedOut), '@出版人周筠:\n\n@洛兵:杭州耶。');
      expect(linkedOut.whereType<WeiboParagraphBreakSegment>().length, 1);
    });

    test('段间距用独立 segment 表示，纯文本仍只含换行不含占位字符', () {
      final out = applyRepostChainLineBreaks(
        parseWeiboHtml('我的评价//@甲:同意//@乙:确实'),
      );
      expect(out.whereType<WeiboParagraphBreakSegment>().length, 2);
      expect(_segmentsText(out), '我的评价\n\n@甲:同意\n\n@乙:确实');
      expect(weiboParagraphBreakText, '\n\n');
      for (final segment in out.whereType<WeiboTextSegment>()) {
        expect(segment.text.contains('\uFFFC'), isFalse);
        expect(segment.text.contains('\u200B'), isFalse);
      }
    });

    testWidgets('段间距空行行高约半行，正文与第一层引用之间同样缩小', (tester) async {
      settings.applyRepostChainLineBreaks(true);
      const status = Status(
        id: '4002',
        mid: '4002',
        textHtml: '@甲://@乙:内容',
        createdAt: '',
        source: '',
        user: User(id: 'u1', name: '博主'),
      );
      await tester.pumpWidget(
        host(scrollCard(StatusCard(status: status, onLink: (_) {}))),
      );
      await tester.pumpAndSettle();

      final textWidget = tester.widget<Text>(
        find
            .descendant(
              of: find.byType(WeiboText).first,
              matching: find.byType(Text),
            )
            .first,
      );
      double? breakHeight;
      double? bodyHeight;
      void visit(InlineSpan span, TextStyle? inherited) {
        if (span is! TextSpan) return;
        final style = inherited?.merge(span.style) ?? span.style;
        if (span.text == weiboParagraphBreakText) {
          breakHeight = style?.height;
        }
        if (span.text == '@乙') bodyHeight = style?.height;
        for (final child in span.children ?? const <InlineSpan>[]) {
          visit(child, style);
        }
      }

      final root = textWidget.textSpan;
      expect(root, isNotNull);
      visit(root!, textWidget.style);
      expect(breakHeight, isNotNull);
      expect(bodyHeight, isNotNull);
      expect(breakHeight!, greaterThan(0));
      expect(breakHeight!, lessThan(bodyHeight! * 0.6));
    });

    test('URL 里的 // 与普通 // 不误伤，开头不留空行且不叠加空行', () {
      final url = parseWeiboHtml('看 https://example.com//@甲 这');
      expect(
        _segmentsText(applyRepostChainLineBreaks(url)),
        '看 https://example.com//@甲 这',
      );

      final schemeBeforeMention = parseWeiboHtml('看 https://@甲');
      expect(
        _segmentsText(applyRepostChainLineBreaks(schemeBeforeMention)),
        '看 https://@甲',
      );

      final ordinary = parseWeiboHtml('路径 a//b 没有 @');
      expect(
        _segmentsText(applyRepostChainLineBreaks(ordinary)),
        '路径 a//b 没有 @',
      );

      final start = parseWeiboHtml("//<a href='/n/甲'>@甲</a>:内容");
      expect(_segmentsText(applyRepostChainLineBreaks(start)), '@甲:内容');

      final already = parseWeiboHtml(
        "第一行\n//<a href='/n/甲'>@甲</a>:内容",
      );
      expect(
        _segmentsText(applyRepostChainLineBreaks(already)),
        '第一行\n\n@甲:内容',
      );

      final plainAlready = parseWeiboHtml('第一行\n//@乙:内容');
      expect(
        _segmentsText(applyRepostChainLineBreaks(plainAlready)),
        '第一行\n\n@乙:内容',
      );

      final blankAlready = parseWeiboHtml(
        "第一行\n\n//<a href='/n/甲'>@甲</a>:内容",
      );
      expect(
        _segmentsText(applyRepostChainLineBreaks(blankAlready)),
        '第一行\n\n@甲:内容',
      );

      final extraBlank = parseWeiboHtml(
        "第一行\n\n\n//<a href='/n/甲'>@甲</a>:内容",
      );
      expect(
        _segmentsText(applyRepostChainLineBreaks(extraBlank)),
        '第一行\n\n@甲:内容',
      );
    });

    testWidgets('关开关后保留 // 且不再分行，开启后分行去 //', (tester) async {
      settings.applyRepostChainLineBreaks(false);
      const status = Status(
        id: '4001',
        mid: '4001',
        textHtml: "我的评价//<a href='/n/甲'>@甲</a>:同意",
        createdAt: '',
        source: '',
        user: User(id: 'u1', name: '博主'),
      );
      await tester.pumpWidget(
        host(scrollCard(StatusCard(status: status, onLink: (_) {}))),
      );
      await tester.pumpAndSettle();
      final bodyText = tester.widget<WeiboText>(find.byType(WeiboText).first);
      expect(_segmentsText(bodyText.segments), '我的评价//@甲:同意');

      settings.applyRepostChainLineBreaks(true);
      await tester.pumpWidget(
        host(scrollCard(StatusCard(status: status, onLink: (_) {}))),
      );
      await tester.pumpAndSettle();
      final separated = tester.widget<WeiboText>(
        find.byType(WeiboText).first,
      );
      expect(_segmentsText(separated.segments), '我的评价\n\n@甲:同意');
    });
  });

  group('设置默认值、持久化、迁移与备份往返', () {
    test('三个开关默认开启并分别持久化', () async {
      expect(settings.autoExpandText, isTrue);
      expect(settings.autoLoadImages, isTrue);
      expect(settings.repostChainLineBreaks, isTrue);

      settings
        ..applyAutoExpandText(false)
        ..applyAutoLoadImages(false)
        ..applyRepostChainLineBreaks(false);
      expect(settings.autoExpandText, isFalse);
      expect(settings.autoLoadImages, isFalse);
      expect(settings.repostChainLineBreaks, isFalse);
      expect(settingsIndexHasTitle('自动展开全文'), isTrue);
      expect(settingsIndexHasTitle('自动加载图片'), isTrue);
      expect(settingsIndexHasTitle('转发引用分行'), isTrue);

      final reloaded = Settings(await SharedPreferences.getInstance());
      expect(reloaded.autoExpandText, isFalse);
      expect(reloaded.autoLoadImages, isFalse);
      expect(reloaded.repostChainLineBreaks, isFalse);
    });

    test('旧 auto_expand_content 关闭时迁移为两个新开关都关闭', () async {
      SharedPreferences.setMockInitialValues({'auto_expand_content': false});
      final prefs = await SharedPreferences.getInstance();
      final migrated = Settings(prefs);
      expect(migrated.autoExpandText, isFalse);
      expect(migrated.autoLoadImages, isFalse);
      expect(prefs.getBool('auto_expand_text'), isFalse);
      expect(prefs.getBool('auto_load_images'), isFalse);

      // 旧值为开启时两个新开关都开启。
      SharedPreferences.setMockInitialValues({'auto_expand_content': true});
      final migratedOn = Settings(await SharedPreferences.getInstance());
      expect(migratedOn.autoExpandText, isTrue);
      expect(migratedOn.autoLoadImages, isTrue);

      // 已写入的新键优先于旧键，两个开关后续可以分别变化。
      SharedPreferences.setMockInitialValues({
        'auto_expand_content': false,
        'auto_expand_text': true,
      });
      final partial = Settings(await SharedPreferences.getInstance());
      expect(partial.autoExpandText, isTrue);
      expect(partial.autoLoadImages, isFalse);
    });

    test('backup 导出导入保留两个开关', () async {
      settings
        ..applyAutoExpandText(false)
        ..applyAutoLoadImages(false)
        ..applyRepostChainLineBreaks(false);
      final block = BlockList(store, settings);
      final raw = exportBackupJson(
        settings: settings,
        blockList: block,
        store: store,
        followTags: tags,
      );

      SharedPreferences.setMockInitialValues({});
      final settingsB = Settings(await SharedPreferences.getInstance());
      expect(settingsB.autoExpandText, isTrue);
      expect(settingsB.autoLoadImages, isTrue);
      expect(settingsB.repostChainLineBreaks, isTrue);
      final blockB = BlockList(store, settingsB);
      applyBackupJson(
        raw,
        settings: settingsB,
        blockList: blockB,
        store: store,
        followTags: tags,
      );
      expect(settingsB.autoExpandText, isFalse);
      expect(settingsB.autoLoadImages, isFalse);
      expect(settingsB.repostChainLineBreaks, isFalse);
      block.dispose();
      blockB.dispose();
    });

    test('旧备份 auto_expand_content 导入时同时落到两个开关', () async {
      final block = BlockList(store, settings);
      final raw = exportBackupJson(
        settings: settings,
        blockList: block,
        store: store,
        followTags: tags,
      );
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final settingsMap = decoded['settings'] as Map<String, dynamic>;
      settingsMap.remove('auto_expand_text');
      settingsMap.remove('auto_load_images');
      settingsMap['auto_expand_content'] = false;
      decoded['settings'] = settingsMap;

      SharedPreferences.setMockInitialValues({});
      final settingsB = Settings(await SharedPreferences.getInstance());
      final blockB = BlockList(store, settingsB);
      applyBackupJson(
        jsonEncode(decoded),
        settings: settingsB,
        blockList: blockB,
        store: store,
        followTags: tags,
      );
      expect(settingsB.autoExpandText, isFalse);
      expect(settingsB.autoLoadImages, isFalse);
      block.dispose();
      blockB.dispose();
    });

    test('新备份分别保留两个开关的不同取值', () async {
      settings
        ..applyAutoExpandText(false)
        ..applyAutoLoadImages(true);
      final block = BlockList(store, settings);
      final raw = exportBackupJson(
        settings: settings,
        blockList: block,
        store: store,
        followTags: tags,
      );
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final settingsMap = decoded['settings'] as Map<String, dynamic>;
      expect(settingsMap['auto_expand_text'], isFalse);
      expect(settingsMap['auto_load_images'], isTrue);
      block.dispose();
    });
  });

  group('展开入口字号统一与展开过程连贯', () {
    String longLines(String prefix, {int count = 24}) =>
        List.generate(count, (i) => '$prefix第$i行').join('\n');

    TextStyle expectedExpandStyle(BuildContext context) =>
        AppTextStyle.footnote
            .of(context, emphasized: true)
            .copyWith(color: context.colorScheme.primary);

    void expectExpandStyle(
      TextStyle? style,
      TextStyle expected, {
      required String label,
    }) {
      expect(style?.fontSize, expected.fontSize, reason: '$label 字号');
      expect(style?.fontWeight, expected.fontWeight, reason: '$label 字重');
      expect(style?.color, expected.color, reason: '$label 颜色');
    }

    testWidgets('折叠按钮、正文内入口与正在加载全文使用同一字号字重颜色', (
      tester,
    ) async {
      settings.applyAutoExpandText(false);
      final full = longLines('完整');
      final status = Status.from({
        'id': 'styleEntry1',
        'mid': 'styleEntry1',
        'text': '${longLines('截断')}…全文',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      final completer = Completer<String?>();
      final repo = _DeferredLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        completer: completer,
      );
      await tester.pumpWidget(
        host(
          scrollCard(StatusCard(status: status, showActions: false)),
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();

      final context = tester.element(find.byType(WeiboText).first);
      final expected = expectedExpandStyle(context);
      final button = tester.widget<Text>(find.text('展开全文'));
      expectExpandStyle(button.style, expected, label: '折叠按钮');
      final rich = tester.widget<RichText>(
        find
            .descendant(
              of: find.byType(WeiboText).first,
              matching: find.byType(RichText),
            )
            .first,
      );
      expectExpandStyle(
        _spanStyleFor(rich.text, '展开全文'),
        expected,
        label: '正文内展开入口',
      );

      await tester.tap(find.text('展开全文'));
      await tester.pump();
      final loading = tester.widget<Text>(find.text('正在加载全文…'));
      expectExpandStyle(loading.style, expected, label: '正在加载全文');
      // 等待全文期间保持折叠态。
      expect(
        tester.widget<WeiboText>(find.byType(WeiboText).first).maxLines,
        10,
      );
      expect(find.text('收起'), findsNothing);

      completer.complete('<p>${full.replaceAll('\n', '</p><p>')}</p>');
      await tester.pumpAndSettle();
      expect(find.text('正在加载全文…'), findsNothing);
      expect(find.text('收起'), findsOneWidget);
      expect(
        find.textContaining('完整第0行', findRichText: true),
        findsOneWidget,
      );
      repo.dispose();
    });

    testWidgets('正文内入口缩小字号后行高与基线不跳', (tester) async {
      settings.applyAutoExpandText(false);
      const style = TextStyle(
        fontSize: 16,
        height: 1.42,
        color: Color(0xFF111111),
      );
      const html = '第一行正文\n展开全文';
      await tester.pumpWidget(
        host(
          SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: SizedBox(
              width: 380,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: const [
                  WeiboText(
                    key: ValueKey('plain-entry'),
                    html: html,
                    style: style,
                    maxLines: 10,
                  ),
                  WeiboText(
                    key: ValueKey('styled-entry'),
                    html: html,
                    style: style,
                    maxLines: 10,
                    highlightExpandAffordance: true,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final plainSize = tester.getSize(
        find.byKey(const ValueKey('plain-entry')),
      );
      final styledSize = tester.getSize(
        find.byKey(const ValueKey('styled-entry')),
      );
      expect(styledSize.height, closeTo(plainSize.height, 0.01));
      final plainRich = tester.widget<RichText>(
        find.descendant(
          of: find.byKey(const ValueKey('plain-entry')),
          matching: find.byType(RichText),
        ),
      );
      final styledRich = tester.widget<RichText>(
        find.descendant(
          of: find.byKey(const ValueKey('styled-entry')),
          matching: find.byType(RichText),
        ),
      );
      // 行高倍率按正文基准反算：13 号入口在 16 号正文里仍是同样的行高盒。
      final affordance = _spanStyleFor(styledRich.text, '展开全文');
      expect(affordance?.fontSize, 13);
      expect(affordance?.height, closeTo(1.42 * 16 / 13, 0.0001));
      TextPainter painterFor(RichText rich) => TextPainter(
        text: rich.text,
        textDirection: rich.textDirection ?? TextDirection.ltr,
        textScaler: rich.textScaler,
        textAlign: rich.textAlign,
      )..layout(maxWidth: 380);
      final plainPainter = painterFor(plainRich);
      final styledPainter = painterFor(styledRich);
      addTearDown(plainPainter.dispose);
      addTearDown(styledPainter.dispose);
      final plainLines = plainPainter.computeLineMetrics();
      final styledLines = styledPainter.computeLineMetrics();
      expect(styledLines.length, plainLines.length);
      for (var i = 0; i < plainLines.length; i++) {
        expect(
          styledLines[i].baseline,
          closeTo(plainLines[i].baseline, 0.01),
          reason: '第 ${i + 1} 行基线',
        );
        expect(
          styledLines[i].height,
          closeTo(plainLines[i].height, 0.01),
          reason: '第 ${i + 1} 行高',
        );
      }
    });

    testWidgets('转发块与详情页入口同样使用统一展开字号', (tester) async {
      settings.applyAutoExpandText(false);
      final status = Status.from({
        'id': 'styleQuote1',
        'mid': 'styleQuote1',
        'text': '${longLines('转发块')}…全文',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      await tester.pumpWidget(
        host(
          SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: SizedBox(
              width: 380,
              child: RetweetBlock(status: status, onLink: (_) {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final quoteContext = tester.element(find.byType(WeiboText).first);
      final expected = expectedExpandStyle(quoteContext);
      expectExpandStyle(
        tester.widget<Text>(find.text('展开全文')).style,
        expected,
        label: '转发块折叠按钮',
      );
      final quoteRich = tester.widget<RichText>(
        find
            .descendant(
              of: find.byType(WeiboText).first,
              matching: find.byType(RichText),
            )
            .first,
      );
      expectExpandStyle(
        _spanStyleFor(quoteRich.text, '展开全文'),
        expected,
        label: '转发块正文入口',
      );

      await tester.pumpWidget(
        host(
          scrollCard(
            StatusCard(status: status, detail: true, showActions: false),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final detailContext = tester.element(find.byType(WeiboText).first);
      final detailExpected = expectedExpandStyle(detailContext);
      expect(find.text('展开全文'), findsNothing);
      final detailRich = tester.widget<RichText>(
        find
            .descendant(
              of: find.byType(WeiboText).first,
              matching: find.byType(RichText),
            )
            .first,
      );
      expectExpandStyle(
        _spanStyleFor(detailRich.text, '展开全文'),
        detailExpected,
        label: '详情页正文入口',
      );
    });

    testWidgets('手动展开先等所有层全文到齐，再一次性展开到最终高度', (
      tester,
    ) async {
      settings.applyAutoExpandText(false);
      final mainFull = longLines('主微博完整');
      final quotedFull = longLines('原微博完整');
      final status = Status.from({
        'id': 'coherentMain',
        'mid': 'coherentMain',
        'text': '${longLines('主微博截断')}…全文',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '转发者'},
        'retweeted_status': {
          'id': 'coherentQuote',
          'mid': 'coherentQuote',
          'text': '${longLines('原微博截断')}…全文',
          'isLongText': true,
          'user': {'id': 'u2', 'screen_name': '原作者'},
        },
      })!;
      final completers = <String, Completer<String?>>{
        'coherentMain': Completer<String?>(),
        'coherentQuote': Completer<String?>(),
      };
      final repo = _PerIdDeferredRepo(
        store: store,
        settings: settings,
        followTags: tags,
        completers: completers,
      );
      await tester.pumpWidget(
        host(
          scrollCard(StatusCard(status: status, showActions: false)),
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('展开全文').first);
      await tester.pump();
      expect(repo.requestedIds.toSet(), {'coherentMain', 'coherentQuote'});
      expect(find.text('正在加载全文…'), findsOneWidget);
      expect(find.text('收起'), findsNothing);
      expect(
        tester.widget<WeiboText>(find.byType(WeiboText).first).maxLines,
        10,
      );

      // 只完成其中一层时仍保持折叠，不先摊开截断文本。
      completers['coherentMain']!.complete(
        '<p>${mainFull.replaceAll('\n', '</p><p>')}</p>',
      );
      await tester.pump();
      expect(find.text('收起'), findsNothing);
      expect(find.text('正在加载全文…'), findsOneWidget);
      expect(
        tester
            .widgetList<WeiboText>(find.byType(WeiboText))
            .every((text) => text.maxLines < 100),
        isTrue,
      );

      completers['coherentQuote']!.complete(
        '<p>${quotedFull.replaceAll('\n', '</p><p>')}</p>',
      );
      await tester.pumpAndSettle();
      expect(find.text('正在加载全文…'), findsNothing);
      expect(find.text('收起'), findsNWidgets(2));
      expect(
        find.textContaining('主微博完整第0行', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('原微博完整第0行', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('主微博截断第0行', findRichText: true),
        findsNothing,
      );
      repo.dispose();
    });

    testWidgets('手动展开拉取失败后展开到截断文本并保留正文入口', (tester) async {
      settings.applyAutoExpandText(false);
      final completer = Completer<String?>();
      final repo = _DeferredLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        completer: completer,
      );
      final status = Status.from({
        'id': 'coherentFail',
        'mid': 'coherentFail',
        'text': '${longLines('失败截断')}…全文',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      await tester.pumpWidget(
        host(
          scrollCard(StatusCard(status: status, showActions: false)),
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('展开全文'));
      await tester.pump();
      expect(find.text('正在加载全文…'), findsOneWidget);
      expect(find.text('收起'), findsNothing);

      completer.complete(null);
      await tester.pumpAndSettle();
      expect(find.text('正在加载全文…'), findsNothing);
      expect(find.text('收起'), findsOneWidget);
      expect(
        tester.widget<WeiboText>(find.byType(WeiboText).first).maxLines,
        10000,
      );
      final context = tester.element(find.byType(WeiboText).first);
      final rich = tester.widget<RichText>(
        find
            .descendant(
              of: find.byType(WeiboText).first,
              matching: find.byType(RichText),
            )
            .first,
      );
      expectExpandStyle(
        _spanStyleFor(rich.text, '展开全文'),
        expectedExpandStyle(context),
        label: '失败后的正文入口',
      );
      repo.dispose();
    });

    testWidgets('自动展开等待全文时不显示截断正文，全文到达后再展示', (
      tester,
    ) async {
      final completer = Completer<String?>();
      final repo = _DeferredLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        completer: completer,
      );
      final status = Status.from({
        'id': 'autoCoherent1',
        'mid': 'autoCoherent1',
        'text': '截断版正文…全文',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      await tester.pumpWidget(
        host(scrollCard(StatusCard(status: status)), repo: repo),
      );
      await tester.pump();
      expect(repo.requestedIds, ['autoCoherent1']);
      expect(
        find.textContaining('截断版正文', findRichText: true),
        findsNothing,
      );
      final loading = tester.widget<Text>(find.text('正在加载全文…'));
      final context = tester.element(find.byType(StatusCard));
      expectExpandStyle(
        loading.style,
        expectedExpandStyle(context),
        label: '自动展开加载文案',
      );

      completer.complete('<p>自动展开完整正文</p>');
      await tester.pumpAndSettle();
      expect(find.text('正在加载全文…'), findsNothing);
      expect(
        find.textContaining('自动展开完整正文', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('截断版正文', findRichText: true),
        findsNothing,
      );
    });

    testWidgets('自动展开拉取失败时回退到统一字样的截断正文', (tester) async {
      final completer = Completer<String?>();
      final repo = _DeferredLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        completer: completer,
      );
      final status = Status.from({
        'id': 'autoCoherentFail',
        'mid': 'autoCoherentFail',
        'text': '截断版自动失败…全文',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      await tester.pumpWidget(
        host(scrollCard(StatusCard(status: status)), repo: repo),
      );
      await tester.pump();
      expect(find.text('正在加载全文…'), findsOneWidget);
      completer.complete(null);
      await tester.pumpAndSettle();
      expect(find.text('正在加载全文…'), findsNothing);
      expect(
        find.textContaining('截断版自动失败', findRichText: true),
        findsOneWidget,
      );
      final context = tester.element(find.byType(WeiboText).first);
      final rich = tester.widget<RichText>(
        find
            .descendant(
              of: find.byType(WeiboText).first,
              matching: find.byType(RichText),
            )
            .first,
      );
      expectExpandStyle(
        _spanStyleFor(rich.text, '展开全文'),
        expectedExpandStyle(context),
        label: '自动失败回退入口',
      );
    });
  });
}


bool settingsIndexHasTitle(String title) =>
    settingsSearchIndex.any((entry) => entry.title == title);
