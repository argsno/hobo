import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/ui/widgets/tiled_long_image.dart';

/// 最小合法 1×1 蓝色 PNG 字节，避免在 testWidgets FakeAsync 中调用 Picture.toImage 阻塞。
final Uint8List _oneByOnePng = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x60, 0xB8, 0xE7, 0xFF,
  0x1F, 0x00, 0x04, 0x7F, 0x01, 0xD2, 0x8F, 0x16,
  0x2E, 0xE1, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45,
  0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('hobo/image_tiler');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('visibleTilesForTransform 在未缩放整图可见时覆盖全部切片', () {
    final tiles = computeImageTiles(width: 800, height: 6000, tileHeight: 1024);
    final all = visibleTilesForTransform(
      tiles: tiles,
      imageWidth: 800,
      imageHeight: 6000,
      viewportSize: const Size(400, 900),
      transform: Matrix4.identity(),
    );
    expect(all.length, tiles.length);
  });

  test('visibleTilesForTransform 在长图铺宽并停在顶部时仅选顶部切片与缓冲', () {
    final tiles = computeImageTiles(width: 1000, height: 8000, tileHeight: 1024);
    // 视口 400×800：contain 宽度 100×800，铺宽 scale=4.0、顶部对齐 dy=0。
    final topSet = visibleTilesForTransform(
      tiles: tiles,
      imageWidth: 1000,
      imageHeight: 8000,
      viewportSize: const Size(400, 800),
      transform: Matrix4.identity()..scaleByDouble(4.0, 4.0, 1.0, 1.0),
    );
    expect(topSet, containsAll([0, 1, 2]));
    expect(topSet, isNot(contains(7)));
  });

  testWidgets('TiledLongImageView 立即加载全部可见切片且不渲染深灰遮挡块', (tester) async {
    final calls = <int>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'decodeRegion') {
        final args = call.arguments as Map<dynamic, dynamic>;
        calls.add((args['top'] as num).toInt());
        return _oneByOnePng;
      }
      return null;
    });

    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 200,
          height: 800,
          child: TiledLongImageView(
            filePath: 'fake.jpg',
            width: 1000,
            height: 4500,
            viewportSize: Size(400, 800),
            maxConcurrentLoads: 5,
            fallback: ColoredBox(
              key: ValueKey('fallback'),
              color: Color(0xFF123456),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();

    // 4500px 按 1024 切为 5 块（top: 0, 1024, 2048, 3072, 4096），全部应当都被请求。
    expect(calls.toSet(), {0, 1024, 2048, 3072, 4096});
    // 底层 fallback 永远保留在树中，绝不会换成 #141414 深灰占位或内层 SingleChildScrollView。
    expect(find.byKey(const ValueKey('fallback')), findsOneWidget);
    expect(find.byType(SingleChildScrollView), findsNothing);
  });
}
