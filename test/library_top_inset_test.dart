import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/block_rules.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/library_pages.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/common.dart';
import 'package:hobo/ui/widgets/status_card.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory tmp;
  late Settings settings;
  late Store store;
  late FollowTags tags;
  late Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tmp = Directory.systemTemp.createTempSync('hobo_library_inset_test_');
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

  Future<void> pumpPage(
    WidgetTester tester,
    Widget home, {
    required UiStyle uiStyle,
  }) async {
    settings.applyUiStyle(uiStyle);
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<Settings>.value(value: settings),
          Provider<Store>.value(value: store),
          ChangeNotifierProvider<FollowTags>.value(value: tags),
          ChangeNotifierProvider<Repo>.value(value: repo),
          ChangeNotifierProvider<BlockList>(
            create: (_) => BlockList(store, settings),
          ),
        ],
        child: PrismApp(
          uiStyle: uiStyle,
          theme: hoboTheme(
            brightness: Brightness.light,
            accentArgb: 0,
            uiStyle: uiStyle,
            style: uiStyle == UiStyle.material3
                ? ColorStyle.expressive
                : ColorStyle.soft,
          ),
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
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final style in [UiStyle.prism, UiStyle.material3]) {
    testWidgets('浏览历史页首项不被顶栏和筛选行遮挡（${style.name}）', (tester) async {
      store.addHistory(
        const HistoryItem(
          id: 'h1',
          mid: 'h1',
          text: '历史正文',
          user: '作者',
          time: 1,
        ),
      );
      await pumpPage(tester, const HistoryPage(), uiStyle: style);

      final barBottom = tester.getRect(find.byType(HoboBlurBar).first).bottom;
      final list = tester.widget<ListView>(find.byType(ListView).first);
      final padding = list.padding as EdgeInsets;
      expect(padding.top, greaterThanOrEqualTo(barBottom));
      final firstCardTop = tester.getRect(find.byType(HoboCard).first).top;
      expect(firstCardTop, greaterThanOrEqualTo(barBottom));
    });

    testWidgets('收藏页首项不被顶栏和筛选行遮挡（${style.name}）', (tester) async {
      store.addFavorite(
        const Status(
          id: 'f1',
          mid: 'f1',
          textHtml: '收藏正文',
          createdAt: '',
          source: '',
        ),
      );
      await pumpPage(tester, const FavoritesPage(), uiStyle: style);

      final barBottom = tester.getRect(find.byType(HoboBlurBar).first).bottom;
      final list = tester.widget<ListView>(find.byType(ListView).first);
      final padding = list.padding as EdgeInsets;
      expect(padding.top, greaterThanOrEqualTo(barBottom));
      final firstCardTop = tester.getRect(find.byType(StatusCard).first).top;
      expect(firstCardTop, greaterThanOrEqualTo(barBottom));
    });
  }
}
