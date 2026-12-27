import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/png_stream_encoder.dart';
import 'package:hobo/ui/pages/long_image_page.dart';

/// 3×2 的测试图：第一行红/绿/蓝，第二行白/半透黑/灰。
final Uint8List _pixels = Uint8List.fromList(const [
  255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255,
  255, 255, 255, 255, 0, 0, 0, 128, 128, 128, 128, 255,
]);

/// 与 LongImagePage 里同款的「只栅格化 RepaintBoundary 的一部分」入口。
class _BandCapture extends SingleChildRenderObjectWidget {
  const _BandCapture({super.key, super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _BandCaptureRender();
}

class _BandCaptureRender extends RenderRepaintBoundary {
  Future<ui.Image> capture(Rect bounds, double pixelRatio) =>
      (layer! as OffsetLayer).toImage(bounds, pixelRatio: pixelRatio);
}

/// 按 PNG 块格式拆出指定类型的块数据。
List<List<int>> _chunksOf(Uint8List png, String type) {
  final result = <List<int>>[];
  var offset = 8;
  while (offset + 12 <= png.length) {
    final length = ByteData.sublistView(png, offset, offset + 4).getUint32(0);
    final name = ascii.decode(png.sublist(offset + 4, offset + 8));
    final data = png.sublist(offset + 8, offset + 8 + length);
    if (name == type) result.add(data);
    offset += 12 + length;
  }
  return result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PngStreamEncoder', () {
    test('分两次写入仍能还原出原始 RGBA 像素', () {
      final encoder = PngStreamEncoder(width: 3, height: 2);
      // 第一行单独喂一次，第二行再喂一次，验证跨调用保留上一行。
      encoder.addRgbaRows(Uint8List.sublistView(_pixels, 0, 12));
      encoder.addRgbaRows(Uint8List.sublistView(_pixels, 12));
      final png = encoder.finish();

      expect(png.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      final header = _chunksOf(png, 'IHDR').single;
      final view = ByteData.sublistView(Uint8List.fromList(header));
      expect(view.getUint32(0), 3);
      expect(view.getUint32(4), 2);
      expect(header[8], 8);
      expect(header[9], 6);
      expect(_chunksOf(png, 'IEND'), hasLength(1));

      final compressed = <int>[];
      for (final chunk in _chunksOf(png, 'IDAT')) {
        compressed.addAll(chunk);
      }
      final raw = ZLibDecoder().convert(compressed);
      expect(raw.length, 2 * (1 + 3 * 4));
      // 首行 None，第二行 Up（与上一行做差）。
      expect(raw[0], 0);
      expect(raw[13], 2);
      final restored = <int>[];
      for (var row = 0; row < 2; row++) {
        final start = row * 13;
        final filter = raw[start];
        for (var i = 0; i < 12; i++) {
          final value = raw[start + 1 + i];
          final prev = row == 0 ? 0 : restored[(row - 1) * 12 + i];
          restored.add(filter == 0 ? value : (value + prev) & 0xFF);
        }
      }
      expect(restored, _pixels);
    });

    test('少写行 / 多写行 / 重复结束都会明确报错', () {
      final encoder = PngStreamEncoder(width: 3, height: 2);
      encoder.addRgbaRows(Uint8List.sublistView(_pixels, 0, 12));
      expect(encoder.finish, throwsStateError);

      final extra = PngStreamEncoder(width: 3, height: 1);
      expect(
        () => extra.addRgbaRows(_pixels, rowCount: 2),
        throwsArgumentError,
      );
      expect(
        () => extra.addRgbaRows(Uint8List(8), rowCount: 1),
        throwsArgumentError,
      );

      final done = PngStreamEncoder(width: 3, height: 2)
        ..addRgbaRows(_pixels);
      done.finish();
      expect(() => done.addRgbaRows(_pixels), throwsStateError);
      expect(done.finish, throwsStateError);
    });

    testWidgets('编码出的 PNG 能被 Flutter 解码器完整读回', (tester) async {
      final encoder = PngStreamEncoder(width: 3, height: 2)
        ..addRgbaRows(_pixels);
      final png = encoder.finish();
      await tester.runAsync(() async {
        final codec = await ui.instantiateImageCodec(png);
        final frame = await codec.getNextFrame();
        final image = frame.image;
        expect(image.width, 3);
        expect(image.height, 2);
        final data = await image.toByteData(
          format: ui.ImageByteFormat.rawStraightRgba,
        );
        expect(
          data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          _pixels,
        );
        image.dispose();
        codec.dispose();
      });
    });
  });

  group('LongImagePage 导出几何', () {
    test('超长海报固定按 1080px 宽导出，不再因高度降采样', () {
      const phone = Size(328, 6000);
      final phoneRatio = LongImagePage.exportPixelRatioFor(phone);
      expect(phoneRatio, closeTo(1080 / 328, 0.0001));
      expect((phone.width * phoneRatio).ceil(), 1080);

      const normal = Size(400, 900);
      const tall = Size(400, 15000);
      expect(LongImagePage.exportPixelRatioFor(normal), closeTo(2.7, 0.0001));
      expect(LongImagePage.exportPixelRatioFor(tall), closeTo(2.7, 0.0001));
    });

    test('分条带完整覆盖整张海报，最后一条贴到底边', () {
      const size = Size(400, 15000);
      final ratio = LongImagePage.exportPixelRatioFor(size);
      final bands = LongImagePage.exportBandsFor(size, ratio);
      final totalRows = (size.height * ratio).ceil();
      expect(
        bands.length,
        (totalRows / LongImagePage.exportBandPixelHeight).ceil(),
      );
      expect(
        bands.fold<int>(0, (sum, band) => sum + band.pixelRows),
        totalRows,
      );
      expect(bands.first.top, 0);
      expect(bands.last.bottom, size.height);
      for (var i = 0; i < bands.length; i++) {
        expect(
          bands[i].pixelRows,
          lessThanOrEqualTo(LongImagePage.exportBandPixelHeight),
        );
        if (i > 0) expect(bands[i].top, closeTo(bands[i - 1].bottom, 1e-9));
      }
    });
  });

  testWidgets('滚动视口外的条带也能从 RepaintBoundary 图层单独取出', (tester) async {
    final key = GlobalKey();
    const colors = [
      Color(0xFFFF0000),
      Color(0xFF00FF00),
      Color(0xFF0000FF),
      Color(0xFFFFFF00),
    ];
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 100,
            height: 100,
            child: ClipRect(
              child: SingleChildScrollView(
                child: _BandCapture(
                  key: key,
                  child: SizedBox(
                    width: 100,
                    height: 400,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final color in colors)
                          Expanded(child: ColoredBox(color: color)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final render = key.currentContext!.findRenderObject()! as _BandCaptureRender;
    expect(render.size, const Size(100, 400));

    await tester.runAsync(() async {
      // 取视口（前 100 逻辑像素）之外的第二段：200~300。
      final image = await render.capture(
        const Rect.fromLTWH(0, 200, 100, 100),
        2.0,
      );
      expect(image.width, 200);
      expect(image.height, 200);
      final data = await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      final bytes = data!.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final center = (100 * 200 + 100) * 4;
      expect(bytes.sublist(center, center + 4), [0, 0, 255, 255]);
      image.dispose();
    });
  });
}
