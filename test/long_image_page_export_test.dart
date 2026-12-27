import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/long_image_page.dart';
import 'package:hobo/ui/theme.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 真实走一遍「保存长图」：超长海报应当分条带导出成 1080px 宽、超过旧 12000px
/// 高度上限的 PNG，而不是为了防 OOM 把整张图压糊。
void main() {
  late Directory tmp;
  late Settings settings;
  late Store store;
  late FollowTags tags;
  late Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tmp = Directory.systemTemp.createTempSync('hobo_long_export_page_test_');
    settings = Settings(prefs);
    store = await Store.open(tmp);
    tags = FollowTags(store);
    repo = Repo(store: store, settings: settings, followTags: tags);
  });

  tearDown(() {
    repo.dispose();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  testWidgets('保存长图：超长海报按 1080px 宽分条带导出', (tester) async {
    final paragraphs = List.generate(
      140,
      (i) => '<p>第 $i 段：这是一段用来把长图撑到超过旧高度上限的测试正文，'
          '文字要足够长才会换行。</p>',
    ).join();
    final status = Status.from({
      'id': 'long-export',
      'mid': 'long-export',
      'text': paragraphs,
      'user': {'id': 'u1', 'screen_name': '测试博主'},
    })!;

    Uint8List? savedBytes;
    const channel = MethodChannel('hobo/media');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'saveImage') {
        final args = call.arguments as Map<Object?, Object?>;
        savedBytes = args['bytes'] as Uint8List?;
        return '/tmp/hobo_long_export.png';
      }
      return null;
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          Provider.value(value: store),
          ChangeNotifierProvider.value(value: tags),
          ChangeNotifierProvider<Repo>.value(value: repo),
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
          home: LongImagePage(status: status),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('保存长图'));
    await tester.pump();
    for (var i = 0; i < 600 && savedBytes == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(savedBytes, isNotNull, reason: '保存按钮应完成长图生成并调用相册通道');

    final bytes = savedBytes!;
    expect(bytes.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
    final view = ByteData.sublistView(bytes);
    final width = view.getUint32(16);
    final height = view.getUint32(20);
    expect(width, LongImagePage.exportTargetWidth);
    expect(height, greaterThan(12000), reason: '超长海报不再被 12000px 上限压扁');
  });
}
