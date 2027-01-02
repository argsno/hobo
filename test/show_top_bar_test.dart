import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/backup.dart';
import 'package:hobo/data/block_rules.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/models.dart'
    show FeedPage, HistoryItem, HotBoard, HotItem, Status, User;
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/chrome.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/feed_page.dart' as feed_page;
import 'package:hobo/ui/pages/library_pages.dart';
import 'package:hobo/ui/pages/messages_page.dart';
import 'package:hobo/ui/pages/search_page.dart';
import 'package:hobo/ui/pages/settings_browse_page.dart';
import 'package:hobo/ui/settings_index.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/common.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

bool settingsIndexHasTitle(String title) =>
    settingsSearchIndex.any((entry) => entry.title == title);

class _FakeRepo extends Repo {
  _FakeRepo({
    required super.store,
    required super.settings,
    required super.followTags,
  });

  @override
  Future<FeedPage> container(
    String cid, {
    String? sinceId,
    Map<String, String> extra = const {},
    bool force = false,
    String? cookie,
    String? allowPromotedUid,
  }) async => const FeedPage([], null, hasMore: false);

  @override
  Future<List<HotItem>> hot({
    HotBoard board = HotBoard.realtime,
    bool force = false,
  }) async => const [
    HotItem(title: '测试热搜一号', rank: 1),
    HotItem(title: '测试热搜二号', rank: 2),
  ];

  @override
  Future<FeedPage> discoverFeed(
    DiscoverChannel channel, {
    String? sinceId,
    bool force = false,
  }) async => const FeedPage([], null, hasMore: false);

  @override
  Future<List<String>> suggest(String keyword) async => const [];

  @override
  Future<List<User>> warmFollowedUsers({bool force = false}) async => const [];

  @override
  Future<FeedPage> search(
    String query, {
    int page = 1,
    bool force = true,
    SearchSort sort = SearchSort.comprehensive,
    SearchFilter filter = SearchFilter.empty,
  }) async => const FeedPage([], null, hasMore: false);
}

void main() {
  late Directory tmp;
  late Settings settings;
  late Store store;
  late FollowTags tags;
  late _FakeRepo repo;
  late ChromeController chrome;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    settings = Settings(prefs);
    tmp = Directory.systemTemp.createTempSync('hobo_show_top_bar_test_');
    store = await Store.open(tmp);
    tags = FollowTags(store);
    repo = _FakeRepo(store: store, settings: settings, followTags: tags);
    chrome = ChromeController();
  });

  tearDown(() {
    chrome.dispose();
    repo.dispose();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Widget host(Widget home) => MultiProvider(
    providers: [
      Provider<Store>.value(value: store),
      ChangeNotifierProvider<Settings>.value(value: settings),
      ChangeNotifierProvider<FollowTags>.value(value: tags),
      ChangeNotifierProvider<Repo>.value(value: repo),
      ChangeNotifierProvider<ChromeController>.value(value: chrome),
    ],
    child: MediaQuery(
      data: const MediaQueryData(
        size: Size(412, 915),
        padding: EdgeInsets.only(top: 44, bottom: 24),
        viewPadding: EdgeInsets.only(top: 44, bottom: 24),
      ),
      child: PrismApp(
        theme: hoboTheme(brightness: Brightness.light, accentArgb: 0),
        localizationsDelegates: HoboUiLocalizations.delegates,
        supportedLocales: const [Locale('zh', 'CN')],
        locale: const Locale('zh', 'CN'),
        builder: (context, inner) => ViewScope(
          size: const Size(412, 915),
          isMobile: true,
          child: inner ?? const SizedBox.shrink(),
        ),
        home: home,
      ),
    ),
  );

  test('显示顶部栏默认开启，可持久化、可搜索并参与备份往返', () async {
    expect(settings.showTopBar, isTrue);
    expect(settingsIndexHasTitle('显示顶部栏'), isTrue);
    expect(searchSettingsIndex('xsdb').map((e) => e.title), contains('显示顶部栏'));

    settings.applyShowTopBar(false);
    expect(settings.showTopBar, isFalse);
    expect(Settings(await SharedPreferences.getInstance()).showTopBar, isFalse);

    final block = BlockList(store, settings);
    final raw = exportBackupJson(
      settings: settings,
      blockList: block,
      store: store,
      followTags: tags,
    );

    SharedPreferences.setMockInitialValues({});
    final prefsB = await SharedPreferences.getInstance();
    final settingsB = Settings(prefsB);
    expect(settingsB.showTopBar, isTrue);
    final blockB = BlockList(store, settingsB);
    applyBackupJson(
      raw,
      settings: settingsB,
      blockList: blockB,
      store: store,
      followTags: tags,
    );
    expect(settingsB.showTopBar, isFalse);
    expect(Settings(prefsB).showTopBar, isFalse);
    block.dispose();
    blockB.dispose();
  });

  testWidgets('设置-浏览与显示可切换显示顶部栏，且开关即时生效', (tester) async {
    await tester.pumpWidget(host(const SettingsBrowsePage()));
    await tester.pumpAndSettle();

    final row = find.ancestor(
      of: find.text('显示顶部栏'),
      matching: find.byType(HoboRow),
    );
    expect(row, findsOneWidget);
    final toggle = find.descendant(of: row, matching: find.byType(Switch));
    expect(tester.widget<Switch>(toggle).value, isTrue);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(settings.showTopBar, isFalse);
    expect(find.byType(HoboAppBar), findsNothing);
    final hiddenList = tester.widget<ListView>(find.byType(ListView).first);
    expect((hiddenList.padding as EdgeInsets).top, 44 + 8);

    settings.applyShowTopBar(true);
    await tester.pumpAndSettle();
    expect(find.byType(HoboAppBar), findsOneWidget);
    final shownList = tester.widget<ListView>(find.byType(ListView).first);
    expect((shownList.padding as EdgeInsets).top, greaterThan(44 + 8));
  });

  testWidgets('关闭顶部栏后浏览历史隐藏顶栏且内容从状态栏下方开始', (tester) async {
    store.addHistory(
      const HistoryItem(id: 'h1', mid: 'h1', text: '历史正文', user: '作者', time: 1),
    );
    settings.applyShowTopBar(false);
    await tester.pumpWidget(host(const HistoryPage()));
    await tester.pumpAndSettle();

    expect(find.byType(HoboAppBar), findsNothing);
    expect(find.byType(HoboBlurBar), findsNothing);
    final list = tester.widget<ListView>(find.byType(ListView).first);
    expect((list.padding as EdgeInsets).top, 44 + 8);
    expect(
      tester.getRect(find.byType(HoboCard).first).top,
      greaterThanOrEqualTo(44),
    );

    settings.applyShowTopBar(true);
    await tester.pumpAndSettle();
    expect(find.byType(HoboAppBar), findsOneWidget);
    expect(find.byType(HoboBlurBar), findsOneWidget);
  });

  testWidgets('关闭顶部栏后发现页无顶栏但仍有搜索入口，内容不被状态栏遮挡', (tester) async {
    settings.applyShowTopBar(false);
    await tester.pumpWidget(host(const SearchPage(showBack: false)));
    await tester.pumpAndSettle();

    expect(find.byType(HoboAppBar), findsNothing);
    expect(find.byType(HoboBlurBar), findsNothing);
    expect(
      find.byKey(const ValueKey('discover-search-button')),
      findsOneWidget,
    );
    final hotList = tester.widget<ListView>(
      find.byKey(const ValueKey('discover-hot-list')),
    );
    expect((hotList.padding as EdgeInsets).top, greaterThanOrEqualTo(44));

    await tester.tap(find.byKey(const ValueKey('discover-search-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('discover-search-field')), findsOneWidget);
    expect(find.byType(HoboAppBar), findsNothing);
  });

  testWidgets('关闭顶部栏后信息流不渲染顶栏且列表只避开状态栏', (tester) async {
    settings.applyShowTopBar(false);
    await tester.pumpWidget(host(const feed_page.FeedPage()));
    await tester.pumpAndSettle();

    expect(find.byType(HoboBlurBar), findsNothing);
    expect(find.byTooltip('搜索'), findsNothing);
  });

  testWidgets('关闭顶部栏后消息页主顶栏不渲染', (tester) async {
    settings.applyShowTopBar(false);
    await tester.pumpWidget(host(const MessagesPage()));
    await tester.pumpAndSettle();

    expect(find.byType(HoboAppBar), findsNothing);
  });
}
