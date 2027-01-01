import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/backup.dart';
import 'package:hobo/data/block_rules.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/edit_history_page.dart';
import 'package:hobo/ui/settings_index.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/feed_list.dart';
import 'package:hobo/ui/widgets/weibo_text.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

bool settingsIndexHasTitle(String title) =>
    settingsSearchIndex.any((entry) => entry.title == title);

const _status = Status(
  id: 's1',
  mid: 's1',
  textHtml: '信息流长按测试正文',
  createdAt: '',
  source: '',
  user: User(id: 'u1', name: '作者'),
);

Future<EditHistoryPageData> _editLoader(int page, int loadedBefore) async =>
    const EditHistoryPageData(
      total: 1,
      hasMore: false,
      versions: [
        EditVersion(
          createdAt: '2026-11-28 12:00',
          textHtml: '编辑历史长按测试正文',
        ),
      ],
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
    tmp = Directory.systemTemp.createTempSync('hobo_long_press_copy_test_');
    settings = Settings(prefs);
    store = await Store.open(tmp);
    tags = FollowTags(store);
    repo = Repo(store: store, settings: settings, followTags: tags);
  });

  tearDown(() {
    repo.dispose();
    try {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // 异步落盘可能短暂占用临时目录，交给系统清理。
    }
  });

  Widget host(Widget home) => MultiProvider(
    providers: [
      ChangeNotifierProvider<Settings>.value(value: settings),
      Provider<Store>.value(value: store),
      ChangeNotifierProvider<FollowTags>.value(value: tags),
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
      home: home,
    ),
  );

  test('长按复制默认开启，可持久化、可搜索并参与备份往返', () async {
    expect(settings.longPressCopy, isTrue);
    expect(settingsIndexHasTitle('长按复制'), isTrue);

    settings.applyLongPressCopy(false);
    expect(settings.longPressCopy, isFalse);
    final reloaded = Settings(await SharedPreferences.getInstance());
    expect(reloaded.longPressCopy, isFalse);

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
    expect(settingsB.longPressCopy, isTrue);
    final blockB = BlockList(store, settingsB);
    applyBackupJson(
      raw,
      settings: settingsB,
      blockList: blockB,
      store: store,
      followTags: tags,
    );
    expect(settingsB.longPressCopy, isFalse);
    expect(Settings(prefsB).longPressCopy, isFalse);
    block.dispose();
    blockB.dispose();
  });

  testWidgets('关闭长按复制后编辑历史长按不再弹出复制面板', (tester) async {
    await tester.pumpWidget(
      host(EditHistoryPage(mid: 'm1', loader: _editLoader)),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.byType(WeiboText).first);
    await tester.pumpAndSettle();
    expect(find.textContaining('长按正文选中一段'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();

    settings.applyLongPressCopy(false);
    await tester.pumpAndSettle();
    await tester.longPress(find.byType(WeiboText).first);
    await tester.pumpAndSettle();
    expect(find.textContaining('长按正文选中一段'), findsNothing);
  });

  testWidgets('关闭长按复制后信息流长按不触发操作菜单，默认开启会触发', (tester) async {
    var longPresses = 0;
    final controller = FeedController(
      (cursor, {required force}) async =>
          const FeedPage([_status], null, hasMore: false),
    );
    await controller.ensureLoaded();

    await tester.pumpWidget(
      host(
        StatusList(
          controller: controller,
          applyBlockFilter: false,
          dockInset: false,
          padding: const EdgeInsets.all(16),
          onLongPressStatus: (_) => longPresses++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.longPress(find.byType(WeiboText).first);
    await tester.pumpAndSettle();
    expect(longPresses, 1);

    settings.applyLongPressCopy(false);
    await tester.pumpAndSettle();
    await tester.longPress(find.byType(WeiboText).first);
    await tester.pumpAndSettle();
    expect(longPresses, 1);
    controller.dispose();
  });
}
