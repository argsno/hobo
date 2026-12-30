import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/common.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

Widget _host(
  Widget child, {
  UiStyle style = UiStyle.prism,
  LiquidGlassQuality? glass = LiquidGlassQuality.standard,
}) {
  return MediaQuery(
    data: const MediaQueryData(size: Size(400, 300)),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: PrismApp(
        theme: hoboTheme(
          brightness: Brightness.light,
          accentArgb: 0,
          uiStyle: style,
        ),
        uiStyle: style,
        liquidGlass: glass,
        localizationsDelegates: HoboUiLocalizations.delegates,
        supportedLocales: const [Locale('zh', 'CN')],
        locale: const Locale('zh', 'CN'),
        home: Center(child: child),
      ),
    ),
  );
}

Finder _glassOf(Finder fab) =>
    find.descendant(of: fab, matching: find.byType(LiquidGlass));

Finder _fallbackOf(Finder fab) =>
    find.descendant(of: fab, matching: find.byType(FloatingActionButton));

void main() {
  group('HoboGlassFab 液态玻璃', () {
    testWidgets('56dp 玻璃面板：primary@0.46 为底、onPrimary 内容、28dp 圆角、按下高亮', (
      tester,
    ) async {
      var taps = 0;
      var longPresses = 0;
      await tester.pumpWidget(
        _host(
          HoboGlassFab(
            tooltip: '发微博（长按打开草稿箱）',
            onPressed: () => taps++,
            onLongPress: () => longPresses++,
            icon: const GlyphIcon(Glyphs.add),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final fab = find.byType(HoboGlassFab);
      final glass = _glassOf(fab);
      expect(glass, findsOneWidget);
      expect(_fallbackOf(fab), findsNothing);
      final scheme = tester.element(fab).colorScheme;
      final pane = tester.widget<LiquidGlass>(glass);
      expect(pane.style.tint, scheme.primary.withValues(alpha: 0.46));
      expect(pane.borderRadius, BorderRadius.circular(28));
      expect(pane.pressed, isFalse);
      final rect = tester.getRect(glass);
      expect(rect.width, closeTo(56, 0.5));
      expect(rect.height, closeTo(56, 0.5));

      final iconTheme = tester.widget<IconTheme>(
        find.descendant(of: glass, matching: find.byType(IconTheme)).first,
      );
      expect(iconTheme.data.color, scheme.onPrimary);

      final gesture = await tester.startGesture(tester.getCenter(glass));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.widget<LiquidGlass>(glass).pressed, isTrue);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.widget<LiquidGlass>(glass).pressed, isFalse);
      expect(taps, 1);

      await tester.longPress(glass);
      await tester.pumpAndSettle();
      expect(longPresses, 1);
      expect(taps, 1);
    });

    testWidgets('带文案的玻璃 FAB 保留展开/收起能力', (tester) async {
      Widget build({required bool extended}) => _host(
        HoboGlassFab(
          tooltip: '评论',
          label: const Text('评论'),
          extended: extended,
          onPressed: () {},
          icon: const GlyphIcon(Glyphs.edit),
        ),
      );

      await tester.pumpWidget(build(extended: true));
      await tester.pumpAndSettle();
      final fab = find.byType(HoboGlassFab);
      final glass = _glassOf(fab);
      expect(find.text('评论'), findsOneWidget);
      expect(tester.getRect(glass).width, greaterThan(56));
      expect(tester.getRect(glass).height, closeTo(56, 0.5));

      await tester.pumpWidget(build(extended: false));
      await tester.pumpAndSettle();
      expect(find.text('评论'), findsNothing);
      expect(tester.getRect(glass).width, closeTo(56, 0.5));
      expect(tester.getRect(glass).height, closeTo(56, 0.5));
    });
  });

  group('HoboGlassFab 退回 FloatingActionButton', () {
    testWidgets('关闭液态玻璃：退回 FloatingActionButton，点击与长按回调保留', (tester) async {
      var taps = 0;
      var longPresses = 0;
      await tester.pumpWidget(
        _host(
          HoboGlassFab(
            tooltip: '发微博（长按打开草稿箱）',
            onPressed: () => taps++,
            onLongPress: () => longPresses++,
            icon: const GlyphIcon(Glyphs.add),
          ),
          glass: null,
        ),
      );
      await tester.pumpAndSettle();

      final fab = find.byType(HoboGlassFab);
      expect(_glassOf(fab), findsNothing);
      final fallback = _fallbackOf(fab);
      expect(fallback, findsOneWidget);
      expect(
        tester.widget<FloatingActionButton>(fallback).tooltip,
        '发微博（长按打开草稿箱）',
      );

      await tester.tap(fallback);
      await tester.pumpAndSettle();
      expect(taps, 1);
      await tester.longPress(fallback);
      await tester.pumpAndSettle();
      expect(longPresses, 1);
      expect(taps, 1);
    });

    testWidgets('M3 / MD Glass：即使液态玻璃设置开启也退回 FloatingActionButton', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          HoboGlassFab(
            tooltip: '评论',
            label: const Text('评论'),
            onPressed: () {},
            icon: const GlyphIcon(Glyphs.edit),
          ),
          style: UiStyle.material3,
        ),
      );
      await tester.pumpAndSettle();

      final fab = find.byType(HoboGlassFab);
      expect(_glassOf(fab), findsNothing);
      expect(_fallbackOf(fab), findsOneWidget);
      expect(find.text('评论'), findsOneWidget);
    });
  });
}
