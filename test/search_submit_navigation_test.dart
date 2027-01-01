/// 搜索提交必达结果页：
/// - 提交后键盘主动落下产生的 metrics 事件不能把结果页误当成「系统返回收起搜索」清掉；
/// - 搜索请求失败也必须进入结果页展示错误态，而不是停在热搜 / 候选词页无反馈。
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/block_rules.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/chrome.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/search_page.dart';
import 'package:hobo/ui/theme.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeSearchRepo extends Repo {
  _FakeSearchRepo({
    required super.store,
    required super.settings,
    required super.followTags,
  });

  bool failSearch = false;

  @override
  Future<List<HotItem>> hot({
    HotBoard board = HotBoard.realtime,
    bool force = false,
  }) async => const [
    HotItem(title: '测试热搜一号', rank: 1),
  ];

  @override
  Future<List<String>> suggest(String keyword) async => const [];

  @override
  Future<List<User>> warmFollowedUsers({bool force = false}) async => const [];

  @override
  Future<FeedPage> discoverFeed(
    DiscoverChannel channel, {
    String? sinceId,
    bool force = false,
  }) async => FeedPage([
    Status.from({
      'id': 'disc-1',
      'mid': 'disc-1',
      'text': '推荐博文一号',
      'user': {'id': 'u1', 'screen_name': '推荐博主'},
    })!,
  ], null);

  @override
  Future<FeedPage> search(
    String query, {
    int page = 1,
    bool force = true,
    SearchSort sort = SearchSort.comprehensive,
    SearchFilter filter = SearchFilter.empty,
  }) async {
    if (failSearch) {
      throw Exception('network down');
    }
    return FeedPage([
      Status.from({
        'id': 'result-1',
        'mid': 'result-1',
        'text': '搜索结果：$query',
        'user': {'id': 'u1', 'screen_name': '结果博主'},
      })!,
    ], null);
  }
}

void main() {
  late Directory tmp;
  late Settings settings;
  late Store store;
  late FollowTags tags;
  late _FakeSearchRepo repo;
  late ChromeController chrome;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tmp = Directory.systemTemp.createTempSync('hobo_search_submit_nav_');
    settings = Settings(prefs);
    store = await Store.open(tmp);
    tags = FollowTags(store);
    repo = _FakeSearchRepo(store: store, settings: settings, followTags: tags);
    chrome = ChromeController();
  });

  tearDown(() {
    repo.dispose();
    chrome.dispose();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    bool showBack = true,
    bool expandSearch = true,
  }) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          Provider.value(value: store),
          ChangeNotifierProvider.value(value: tags),
          ChangeNotifierProvider<Repo>.value(value: repo),
          ChangeNotifierProvider(create: (_) => BlockList(store, settings)),
          ChangeNotifierProvider<ChromeController>.value(value: chrome),
        ],
        child: PrismApp(
          theme: hoboTheme(brightness: Brightness.light, accentArgb: 0),
          localizationsDelegates: HoboUiLocalizations.delegates,
          supportedLocales: const [Locale('zh', 'CN')],
          locale: const Locale('zh', 'CN'),
          builder: (context, inner) => ViewScope(
            size: MediaQuery.sizeOf(context),
            isMobile: true,
            child: inner ?? const SizedBox.shrink(),
          ),
          home: SearchPage(showBack: showBack, expandSearch: expandSearch),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  void showKeyboard(WidgetTester tester) {
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    tester.view.padding = const FakeViewPadding();
  }

  void hideKeyboard(WidgetTester tester) {
    tester.view.viewInsets = const FakeViewPadding();
    tester.view.padding = const FakeViewPadding(bottom: 24);
  }

  testWidgets('独立搜索页提交后键盘落下，不会把结果页清回 Discover', (tester) async {
    await pumpPage(tester, showBack: true, expandSearch: true);
    showKeyboard(tester);
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(EditableText), '天气');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('搜索结果：天气'), findsOneWidget);

    // 提交触发 unfocus 后系统键盘落下，这次 metrics 变化不是返回手势。
    hideKeyboard(tester);
    await tester.pumpAndSettle();

    expect(find.byType(SearchPage), findsOneWidget);
    expect(find.text('搜索结果：天气'), findsOneWidget);
    expect(find.text('热搜'), findsNothing);
    final field = tester.widget<EditableText>(find.byType(EditableText));
    expect(field.controller.text, '天气');
  });

  testWidgets('未提交时系统收起键盘仍按原逻辑收缩搜索框', (tester) async {
    await pumpPage(tester, showBack: false, expandSearch: true);
    showKeyboard(tester);
    await tester.pumpAndSettle();

    hideKeyboard(tester);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('discover-search-field')), findsNothing);
    expect(find.textContaining('测试热搜一号'), findsOneWidget);
  });

  testWidgets('搜索请求失败仍进入结果页并显示错误态', (tester) async {
    repo.failSearch = true;
    await pumpPage(tester, showBack: true, expandSearch: true);
    showKeyboard(tester);
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(EditableText), '失败词');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pumpAndSettle();

    // 已离开候选词视图，落在结果页的错误空态上。
    expect(find.textContaining('搜索「失败词」'), findsNothing);
    expect(find.textContaining('network down'), findsOneWidget);
    final field = tester.widget<EditableText>(find.byType(EditableText));
    expect(field.controller.text, '失败词');
  });

  testWidgets('发现页点热搜提交必达结果页，失败也不会停在原地', (tester) async {
    repo.failSearch = true;
    await pumpPage(tester, showBack: false, expandSearch: false);

    await tester.tap(find.textContaining('测试热搜一号'));
    await tester.pumpAndSettle();

    // 发现页上压入独立搜索页，结果页直接显示此次请求的错误态。
    expect(find.byType(SearchPage, skipOffstage: false), findsNWidgets(2));
    expect(find.textContaining('network down'), findsOneWidget);
    final field = tester.widget<EditableText>(find.byType(EditableText));
    expect(field.controller.text, '测试热搜一号');
  });
}
