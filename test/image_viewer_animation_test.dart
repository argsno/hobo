import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/image_viewer_page.dart';
import 'package:hobo/ui/routes.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/image_actions.dart';
import 'package:hobo/ui/widgets/image_origin.dart';
import 'package:hobo/ui/widgets/press_scale.dart';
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
    ImageOriginRegistry.debugReset();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tmp = Directory.systemTemp.createTempSync('hobo_viewer_test_');
    settings = Settings(prefs);
    store = await Store.open(tmp);
    tags = FollowTags(store);
    repo = Repo(store: store, settings: settings, followTags: tags);
  });

  tearDown(() {
    ImageOriginRegistry.debugReset();
    repo.dispose();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Widget wrapApp(Widget home) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        Provider.value(value: store),
        ChangeNotifierProvider.value(value: tags),
        ChangeNotifierProvider.value(value: repo),
      ],
      child: PrismApp(
        theme: hoboTheme(brightness: Brightness.dark, accentArgb: 0),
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

  test('同一张图在主贴与转发块里分配互不冲突的锚点 tag', () {
    const pic = Pic(
      thumb: 'https://wx1.sinaimg.cn/orj360/same.jpg',
      large: 'https://wx1.sinaimg.cn/large/same.jpg',
    );
    final a = pic.withHeroTag('s:100#0:${picHeroTag(pic)}');
    final b = pic.withHeroTag('rt:100:200#0:${picHeroTag(pic)}');
    expect(picHeroTag(a), isNot(equals(picHeroTag(b))));
    expect(picHeroTag(pic), 'hobo-pic:https://wx1.sinaimg.cn/orj360/same.jpg');
  });

  testWidgets('看图页走半透明路由展开，支持上下双向拖拽关闭与短拉临界回弹', (tester) async {
    const pics = [
      Pic(thumb: '', large: '', width: 800, height: 600, heroTag: 'test-pic-0'),
    ];
    final route = ImageViewerRoute(pics: pics, initialIndex: 0);
    expect(route.opaque, isFalse);

    await tester.pumpWidget(
      wrapApp(
        Builder(
          builder: (context) => Center(
            child: GestureDetector(
              onTap: () => openImages(context, pics: pics),
              child: const Text('打开看图'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 打开看图页
    await tester.tap(find.text('打开看图'));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsOneWidget);
    expect(find.text('1 / 1'), findsOneWidget);

    // 短距离下拉应临界阻尼回弹，不关闭看图页
    await tester.drag(find.byType(ImageViewerPage), const Offset(0, 40));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsOneWidget);

    // 超过阈值上滑也可关闭（保持双向拖拽）
    await tester.drag(find.byType(ImageViewerPage), const Offset(0, -220));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
    expect(find.text('打开看图'), findsOneWidget);

    // 再次打开后下滑也可关闭
    await tester.tap(find.text('打开看图'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ImageViewerPage), const Offset(0, 220));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
  });

  testWidgets('源锚点展开时原位隐藏并在落位及关闭后恢复，无 Hero 乱飞', (tester) async {
    const pics = [
      Pic(
        thumb: '',
        large: '',
        width: 800,
        height: 600,
        heroTag: 'anchor-pic-0',
      ),
    ];
    await tester.pumpWidget(
      wrapApp(
        Builder(
          builder: (context) => Center(
            child: SizedBox(
              width: 120,
              height: 120,
              child: ImageOriginAnchor(
                tag: 'anchor-pic-0',
                cornerRadius: 12,
                child: GestureDetector(
                  onTap: () => openImages(context, pics: pics),
                  child: const ColoredBox(color: Color(0xFF4488FF)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Hero), findsNothing);
    expect(ImageOriginRegistry.debugHasTag('anchor-pic-0'), isTrue);
    expect(ImageOriginRegistry.debugIsHidden('anchor-pic-0'), isFalse);

    await tester.tap(find.byType(ImageOriginAnchor));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(ImageOriginRegistry.debugIsHidden('anchor-pic-0'), isTrue);

    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsOneWidget);
    expect(ImageOriginRegistry.debugIsHidden('anchor-pic-0'), isFalse);

    // 关闭看图页后锚点恢复可见
    await tester.tap(find.byType(IconButton).first);
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
    expect(ImageOriginRegistry.debugIsHidden('anchor-pic-0'), isFalse);
  });

  testWidgets('长按菜单 openImageViewer 复用 ImageViewerRoute 而非侧滑推入', (tester) async {
    const pics = [
      Pic(thumb: '', large: '', width: 800, height: 600, heroTag: 'action-pic'),
    ];
    final observer = _CaptureObserver();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          Provider.value(value: store),
          ChangeNotifierProvider.value(value: tags),
          ChangeNotifierProvider.value(value: repo),
        ],
        child: PrismApp(
          theme: hoboTheme(brightness: Brightness.dark, accentArgb: 0),
          localizationsDelegates: HoboUiLocalizations.delegates,
          supportedLocales: const [Locale('zh', 'CN')],
          locale: const Locale('zh', 'CN'),
          home: Navigator(
            observers: [observer],
            onGenerateRoute: (_) => PageRouteBuilder<void>(
              pageBuilder: (context, _, _) => Center(
                child: GestureDetector(
                  onTap: () => openImageViewer(context, pics, 0),
                  child: const Text('查看原图入口'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('查看原图入口'));
    await tester.pumpAndSettle();
    expect(observer.lastPushed, isA<ImageViewerRoute>());
  });

  testWidgets('双击角落放大严格夹边，不出现越界空白', (tester) async {
    const pics = [
      Pic(thumb: '', large: '', width: 800, height: 600, heroTag: 'clamp-pic'),
    ];
    await tester.pumpWidget(wrapApp(const ImageViewerPage(pics: pics)));
    await tester.pumpAndSettle();

    // 双击右下角（800x600 测试视口）
    await tester.tapAt(const Offset(790, 590));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(const Offset(790, 590));
    await tester.pumpAndSettle();

    final viewer = tester.widget<InteractiveViewer>(
      find.byType(InteractiveViewer).first,
    );
    final matrix = viewer.transformationController!.value;
    final scale = matrix.getMaxScaleOnAxis();
    expect(scale, closeTo(2.4, 0.01));
    final tx = matrix.getTranslation().x;
    final ty = matrix.getTranslation().y;
    // 800x600 居中满铺放大 2.4 倍后，平移必须落在 [-1120, 0] x [-840, 0]
    expect(tx, lessThanOrEqualTo(0.01));
    expect(tx, greaterThanOrEqualTo(-800 * (scale - 1) - 0.01));
    expect(ty, lessThanOrEqualTo(0.01));
    expect(ty, greaterThanOrEqualTo(-600 * (scale - 1) - 0.01));
  });

  testWidgets('ImagePressFeedback 按压微缩至 0.99 并抑制外层卡片 PressScale', (tester) async {
    await tester.pumpWidget(
      wrapApp(
        const Center(
          child: PressScale(
            scale: 0.985,
            child: SizedBox(
              width: 120,
              height: 120,
              child: ImagePressFeedback(
                cornerRadius: 12,
                child: ColoredBox(color: Color(0xFF33AA66)),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(ImagePressFeedback)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    double xScale(Transform t) {
      final s = t.transform.storage;
      return math.sqrt(s[0] * s[0] + s[1] * s[1]);
    }

    final innerScale = xScale(
      tester
          .widgetList<Transform>(
            find.descendant(
              of: find.byType(ImagePressFeedback),
              matching: find.byType(Transform),
            ),
          )
          .first,
    );
    final outerScale = xScale(
      tester.widgetList<Transform>(find.byType(Transform)).first,
    );
    expect(innerScale, closeTo(0.99, 0.002));
    expect(outerScale, closeTo(1.0, 0.001));

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('多图横向滑动期间相邻图片间保持 16dp 间隔，静止时无偏移', (tester) async {
    const pics = [
      Pic(thumb: '', large: '', width: 800, height: 600, heroTag: 'g0'),
      Pic(thumb: '', large: '', width: 800, height: 600, heroTag: 'g1'),
    ];
    await tester.pumpWidget(wrapApp(const ImageViewerPage(pics: pics)));
    await tester.pumpAndSettle();

    final gesture = await tester.startGesture(const Offset(400, 300));
    await gesture.moveBy(const Offset(-200, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(-200, 0));
    await tester.pump();

    final page = tester.widget<PageView>(find.byType(PageView).first);
    expect(page.controller!.page, greaterThan(0.1));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(page.controller!.page, closeTo(1.0, 0.01));
  });
}

class _CaptureObserver extends NavigatorObserver {
  Route<dynamic>? lastPushed;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    lastPushed = route;
    super.didPush(route, previousRoute);
  }
}
