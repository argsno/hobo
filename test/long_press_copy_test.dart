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
import 'package:hobo/ui/widgets/comment_tile.dart';
import 'package:hobo/ui/widgets/common.dart';
import 'package:hobo/ui/widgets/feed_list.dart';
import 'package:hobo/ui/widgets/press_scale.dart';
import 'package:hobo/ui/widgets/status_card.dart';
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

    expect(find.byType(SelectionArea), findsNothing);

    settings.applyLongPressCopy(false);
    await tester.pumpAndSettle();
    expect(find.byType(SelectionArea), findsOneWidget);
    await tester.longPress(find.byType(WeiboText).first);
    await tester.pumpAndSettle();
    expect(find.textContaining('长按正文选中一段'), findsNothing);
    expect(find.byType(TextSelectionMenu), findsOneWidget);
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
    expect(find.byType(SelectionArea), findsNothing);
    await tester.longPress(find.byType(WeiboText).first);
    await tester.pumpAndSettle();
    expect(longPresses, 1);

    settings.applyLongPressCopy(false);
    await tester.pumpAndSettle();
    expect(find.byType(SelectionArea), findsOneWidget);
    await tester.longPress(find.byType(WeiboText).first);
    await tester.pumpAndSettle();
    expect(longPresses, 1);
    expect(find.textContaining('长按正文选中一段'), findsNothing);
    expect(find.byType(TextSelectionMenu), findsOneWidget);
    controller.dispose();
  });

  testWidgets('关闭长按复制后微博卡片和评论正文可进入文本选择', (tester) async {
    settings.applyLongPressCopy(false);
    const comment = Comment(
      id: 'c1',
      user: User(id: 'u1', name: '评论者'),
      textHtml: '评论正文也可以长按选择',
    );
    await tester.pumpWidget(
      host(
        Center(
          child: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const StatusCard(
                  status: _status,
                  showActions: false,
                  selectable: true,
                ),
                CommentTile(comment: comment, selectable: true),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SelectionArea), findsNWidgets(2));
    await tester.longPress(find.byType(WeiboText).first);
    await tester.pumpAndSettle();
    expect(find.byType(TextSelectionMenu), findsOneWidget);
    expect(find.textContaining('长按正文选中一段'), findsNothing);
  });

  testWidgets('关闭长按复制后正文选择模式不影响链接点击', (tester) async {
    settings.applyLongPressCopy(false);
    String? linked;
    var opened = 0;
    const linkedStatus = Status(
      id: 's2',
      mid: 's2',
      textHtml: "看 <a href='/n/小明'>@小明</a> 的微博",
      createdAt: '',
      source: '',
      user: User(id: 'u1', name: '作者'),
    );
    final controller = FeedController(
      (cursor, {required force}) async =>
          const FeedPage([linkedStatus], null, hasMore: false),
    );
    await controller.ensureLoaded();

    await tester.pumpWidget(
      host(
        StatusList(
          controller: controller,
          applyBlockFilter: false,
          dockInset: false,
          padding: const EdgeInsets.all(16),
          onOpenStatus: (_) => opened++,
          onLink: (url) => linked = url,
          onLongPressStatus: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SelectionArea), findsOneWidget);
    await tester.tapOnText(find.textRange.ofSubstring('@小明'));
    await tester.pumpAndSettle();
    expect(linked, '/n/小明');
    expect(opened, 0);
    controller.dispose();
  });

  testWidgets('长按复制开启时卡片/评论/编辑历史都不播放按压缩放与高亮', (tester) async {
    var cardLongPress = 0;
    var commentLongPress = 0;
    const comment = Comment(
      id: 'c-motion',
      user: User(id: 'u1', name: '评论者'),
      textHtml: '评论正文长按无动画',
    );
    await tester.pumpWidget(
      host(
        Center(
          child: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                StatusCard(
                  status: _status,
                  showActions: false,
                  onLongPress: () => cardLongPress++,
                ),
                CommentTile(
                  comment: comment,
                  onLongPress: () => commentLongPress++,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byType(StatusCard),
        matching: find.byType(PressScale),
      ),
      findsNothing,
    );
    // 评论卡本体不再挂 PressScale；剩下的 2 个是「赞 / 回复」独立按钮
    // 自身的点按反馈，长按正文时不会触发。
    expect(
      find.descendant(
        of: find.byType(CommentTile),
        matching: find.byType(PressScale),
      ),
      findsNWidgets(2),
    );
    for (final type in [StatusCard, CommentTile]) {
      final surface = tester
          .widgetList<PressSurface>(
            find.descendant(
              of: find.byType(type),
              matching: find.byType(PressSurface),
            ),
          )
          .first;
      expect(surface.look, PressLook.none, reason: '$type 长按卡片不画水波纹/高亮');
      expect(surface.pressScale, 1);
    }

    await tester.longPress(find.byType(WeiboText).first);
    await tester.pump();
    expect(cardLongPress, 1);
    await tester.longPress(find.byType(WeiboText).last);
    await tester.pump();
    expect(commentLongPress, 1);

    await tester.pumpWidget(
      host(EditHistoryPage(mid: 'm1', loader: _editLoader)),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(EditHistoryPage),
        matching: find.byType(PressScale),
      ),
      findsNothing,
    );
    final editSurface = tester
        .widgetList<PressSurface>(
          find.descendant(
            of: find.byType(HoboCard).first,
            matching: find.byType(PressSurface),
          ),
        )
        .first;
    expect(editSurface.look, PressLook.none);
  });

  testWidgets('文本选择模式同样无按压缩放，且不弹放大镜、菜单不做过渡动画', (tester) async {
    settings.applyLongPressCopy(false);
    const comment = Comment(
      id: 'c-select-motion',
      user: User(id: 'u1', name: '评论者'),
      textHtml: '评论正文选择无动画',
    );
    await tester.pumpWidget(
      host(
        Center(
          child: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const StatusCard(
                  status: _status,
                  showActions: false,
                  selectable: true,
                ),
                CommentTile(comment: comment, selectable: true),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byType(StatusCard),
        matching: find.byType(PressScale),
      ),
      findsNothing,
    );
    // 评论卡本体不再挂 PressScale；剩下的 2 个是「赞 / 回复」独立按钮
    // 自身的点按反馈，长按正文时不会触发。
    expect(
      find.descendant(
        of: find.byType(CommentTile),
        matching: find.byType(PressScale),
      ),
      findsNWidgets(2),
    );
    final areas = tester.widgetList<SelectionArea>(
      find.byType(SelectionArea),
    );
    expect(areas, hasLength(2));
    for (final area in areas) {
      expect(
        identical(
          area.magnifierConfiguration,
          hoboSelectionMagnifierConfiguration,
        ),
        isTrue,
        reason: '长按选字不弹带缩放动画的放大镜',
      );
      expect(area.contextMenuBuilder, isNotNull);
    }

    await tester.longPress(find.byType(WeiboText).first);
    await tester.pumpAndSettle();
    expect(find.byType(TextSelectionMenu), findsOneWidget);
    expect(find.byType(TextLoupe), findsNothing);
  });
}
