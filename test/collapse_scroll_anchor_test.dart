import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/feed_list.dart';
import 'package:hobo/ui/widgets/status_card.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Status _status(String id, String text) => Status(
  id: id,
  mid: id,
  textHtml: text,
  createdAt: '',
  source: '',
  user: const User(id: 'u1', name: '博主', avatar: ''),
);

Status _longStatus(String id) =>
    _status(id, List.generate(60, (i) => '第$i行超长微博正文，展开后需要滚动很多屏。').join('\n'));

Finder _cardOf(String id) => find.byWidgetPredicate(
  (widget) => widget is StatusCard && widget.status.id == id,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late Settings settings;
  late Store store;
  late FollowTags tags;
  late Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    settings = Settings(prefs);
    settings.applyAutoExpandText(false);
    tmp = Directory.systemTemp.createTempSync('hobo_collapse_anchor_test_');
    store = await Store.open(tmp);
    tags = FollowTags(store);
    repo = Repo(store: store, settings: settings, followTags: tags);
  });

  tearDown(() {
    repo.dispose();
    try {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // 忽略临时目录清理竞争。
    }
  });

  Widget host(Widget child) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        Provider.value(value: store),
        ChangeNotifierProvider.value(value: tags),
        ChangeNotifierProvider<Repo>.value(value: repo),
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
        home: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: 400, height: 600, child: child),
        ),
      ),
    );
  }

  FeedController buildFeed() {
    final controller = FeedController(
      (cursor, {required force}) async => const FeedPage([], null),
    );
    controller.restore([
      _status('before', '前面一条短微博'),
      _longStatus('target'),
      for (var i = 0; i < 10; i++) _status('after$i', '后面第$i条短微博'),
    ]);
    return controller;
  }

  Future<void> collapseAndExpectAnchor(
    WidgetTester tester, {
    required FeedController feed,
    required ScrollController scroll,
    double expectedViewportTop = 0,
  }) async {
    await tester.pumpWidget(
      host(StatusList(controller: feed, scrollController: scroll)),
    );
    await tester.pumpAndSettle();

    final target = _cardOf('target');
    expect(target, findsOneWidget);
    final collapsedTop = scroll.offset + tester.getTopLeft(target).dy;

    await tester.tap(find.text('展开全文').first);
    await tester.pumpAndSettle();
    expect(find.text('收起'), findsOneWidget);
    // 展开只向下长高，不改变当前滚动位置。
    expect(scroll.offset, closeTo(0, 0.5));

    final expandedTop = scroll.offset + tester.getTopLeft(target).dy;
    expect(expandedTop, closeTo(collapsedTop, 0.5));
    final expandedBottom = scroll.offset + tester.getBottomLeft(target).dy;
    // 滚到展开卡片底部附近，确保卡片顶部很远、下面已经露出后续微博。
    scroll.jumpTo(
      (expandedBottom - 500).clamp(
        scroll.position.minScrollExtent,
        scroll.position.maxScrollExtent,
      ),
    );
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(collapsedTop + 500));
    expect(find.text('收起'), findsOneWidget);

    await tester.tap(find.text('收起'));
    await tester.pumpAndSettle();

    expect(find.text('展开全文'), findsOneWidget);
    expect(scroll.offset, closeTo(collapsedTop, 2));
    expect(tester.getTopLeft(target).dy, closeTo(expectedViewportTop, 2));
    feed.dispose();
  }

  testWidgets('ListView 信息流收起超长微博后锚定回卡片顶部', (tester) async {
    final feed = buildFeed();
    final scroll = ScrollController();
    await collapseAndExpectAnchor(tester, feed: feed, scroll: scroll);
    scroll.dispose();
  });

  testWidgets('CustomScrollView + SliverList 收起后按新高度修正 offset', (tester) async {
    final feed = buildFeed();
    final scroll = ScrollController();
    await tester.pumpWidget(
      host(
        StatusList(
          controller: feed,
          scrollController: scroll,
          headerSliver: const SliverToBoxAdapter(
            child: SizedBox(height: 60, child: Text('列表头')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final target = _cardOf('target');
    final collapsedTop = scroll.offset + tester.getTopLeft(target).dy;
    await tester.tap(find.text('展开全文').first);
    await tester.pumpAndSettle();
    final expandedBottom = scroll.offset + tester.getBottomLeft(target).dy;
    scroll.jumpTo(
      (expandedBottom - 500).clamp(
        scroll.position.minScrollExtent,
        scroll.position.maxScrollExtent,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('收起'));
    await tester.pumpAndSettle();

    expect(scroll.offset, closeTo(collapsedTop, 2));
    expect(tester.getTopLeft(target).dy, closeTo(0, 2));
    feed.dispose();
    scroll.dispose();
  });

  testWidgets('吸顶 sliver 头部下收起仍把卡片锚定在头部下方', (tester) async {
    final feed = buildFeed();
    final scroll = ScrollController();
    await tester.pumpWidget(
      host(
        StatusList(
          controller: feed,
          scrollController: scroll,
          headerSliver: const SliverPersistentHeader(
            pinned: true,
            delegate: _PinnedHeaderDelegate(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final target = _cardOf('target');
    final collapsedTop = scroll.offset + tester.getTopLeft(target).dy;
    await tester.tap(find.text('展开全文').first);
    await tester.pumpAndSettle();
    final expandedBottom = scroll.offset + tester.getBottomLeft(target).dy;
    scroll.jumpTo(
      (expandedBottom - 500).clamp(
        scroll.position.minScrollExtent,
        scroll.position.maxScrollExtent,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('收起'));
    await tester.pumpAndSettle();

    // getOffsetToReveal 已扣掉吸顶头高度 60，卡片顶部应露在它下面而不是被盖住。
    expect(scroll.offset, closeTo(collapsedTop - 60, 2));
    expect(tester.getTopLeft(target).dy, closeTo(60, 2));
    feed.dispose();
    scroll.dispose();
  });
}

class _PinnedHeaderDelegate extends SliverPersistentHeaderDelegate {
  const _PinnedHeaderDelegate();

  @override
  double get minExtent => 60;

  @override
  double get maxExtent => 60;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) => const ColoredBox(
    color: Color(0xFFFFFFFF),
    child: SizedBox(height: 60, child: Text('吸顶头')),
  );

  @override
  bool shouldRebuild(covariant _PinnedHeaderDelegate oldDelegate) => false;
}
