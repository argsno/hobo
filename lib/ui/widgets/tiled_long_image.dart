/// 超长图分块解码引擎（Tiling）：
///
/// 原图高度超过安全阈值（`height > 4096px` 或高宽比 `> 3.5`）时，不再整张纹理送入 GPU，
/// 而是通过原生 `BitmapRegionDecoder`（Android）/ `CGImageSource`（iOS）按视口可见区间
/// 局部切片解码，仅缓存可见块及上下各 1 块缓冲并及时释放离屏 `ui.Image`。
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// 单块切片的原始像素矩形（归一化为整数像素坐标）。
@immutable
class ImageTileSlice {
  const ImageTileSlice({
    required this.index,
    required this.top,
    required this.height,
    required this.width,
  });

  final int index;
  final int top;
  final int height;
  final int width;

  int get bottom => top + height;
}

/// 是否应启用超长图分块解码路径。
bool shouldUseTiledLongImage(int width, int height) {
  if (width <= 0 || height <= 0) return false;
  return height > 4096 || (height / width) > 3.5;
}

/// 将一张 `[width] × [height]` 超长图切分为等高垂直分片。
List<ImageTileSlice> computeImageTiles({
  required int width,
  required int height,
  int tileHeight = 1024,
}) {
  if (width <= 0 || height <= 0 || tileHeight <= 0) return const [];
  final out = <ImageTileSlice>[];
  var top = 0;
  var index = 0;
  while (top < height) {
    final h = (top + tileHeight <= height) ? tileHeight : (height - top);
    out.add(ImageTileSlice(index: index++, top: top, height: h, width: width));
    top += h;
  }
  return out;
}

/// 计算当前滚动视口 `[visibleTop, visibleBottom]` 需要保留的切片下标集合（含上下各 1 块缓冲）。
Set<int> visibleTileIndices({
  required List<ImageTileSlice> tiles,
  required double visibleTop,
  required double visibleBottom,
  int buffer = 1,
}) {
  if (tiles.isEmpty) return const {};
  var first = -1;
  var last = -1;
  for (var i = 0; i < tiles.length; i++) {
    final t = tiles[i];
    if (t.bottom >= visibleTop && t.top <= visibleBottom) {
      if (first < 0) first = i;
      last = i;
    }
  }
  if (first < 0) return {0};
  final lo = (first - buffer).clamp(0, tiles.length - 1);
  final hi = (last + buffer).clamp(0, tiles.length - 1);
  return {for (var i = lo; i <= hi; i++) i};
}

/// 与原生 `hobo/image_tiler` 通道交互的切片解码器。
abstract final class NativeImageTiler {
  static const MethodChannel _channel = MethodChannel('hobo/image_tiler');

  static Future<({int width, int height})?> probeSize(String filePath) async {
    if (filePath.isEmpty || !File(filePath).existsSync()) return null;
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>('probeSize', {
        'path': filePath,
      });
      final w = (raw?['width'] as num?)?.toInt() ?? 0;
      final h = (raw?['height'] as num?)?.toInt() ?? 0;
      if (w <= 0 || h <= 0) return null;
      return (width: w, height: h);
    } on Object {
      return null;
    }
  }

  static Future<Uint8List?> decodeRegion({
    required String filePath,
    required int left,
    required int top,
    required int width,
    required int height,
    int targetWidth = 1080,
  }) async {
    try {
      return await _channel.invokeMethod<Uint8List>('decodeRegion', {
        'path': filePath,
        'left': left,
        'top': top,
        'width': width,
        'height': height,
        'targetWidth': targetWidth,
      });
    } on Object {
      return null;
    }
  }
}

/// 超长图分块渲染视图：原生不可用时返回 [fallback]。
class TiledLongImageView extends StatefulWidget {
  const TiledLongImageView({
    super.key,
    required this.filePath,
    required this.width,
    required this.height,
    required this.fallback,
  });

  final String filePath;
  final int width;
  final int height;
  final Widget fallback;

  @override
  State<TiledLongImageView> createState() => _TiledLongImageViewState();
}

class _TiledLongImageViewState extends State<TiledLongImageView> {
  late final List<ImageTileSlice> _tiles = computeImageTiles(
    width: widget.width,
    height: widget.height,
  );
  final Map<int, ui.Image> _decoded = {};
  final Set<int> _loading = {};
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadTile(0));
  }

  @override
  void dispose() {
    for (final img in _decoded.values) {
      img.dispose();
    }
    _decoded.clear();
    super.dispose();
  }

  Future<void> _loadTile(int index) async {
    if (_failed ||
        index < 0 ||
        index >= _tiles.length ||
        _decoded.containsKey(index) ||
        !_loading.add(index)) {
      return;
    }
    final slice = _tiles[index];
    final bytes = await NativeImageTiler.decodeRegion(
      filePath: widget.filePath,
      left: 0,
      top: slice.top,
      width: slice.width,
      height: slice.height,
    );
    _loading.remove(index);
    if (!mounted) return;
    if (bytes == null || bytes.isEmpty) {
      setState(() => _failed = true);
      return;
    }
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      setState(() {
        _decoded[index]?.dispose();
        _decoded[index] = frame.image;
      });
    } on Object {
      if (mounted) setState(() => _failed = true);
    }
  }

  void _evictOutside(Set<int> keep) {
    final drop = [for (final k in _decoded.keys) if (!keep.contains(k)) k];
    for (final k in drop) {
      _decoded.remove(k)?.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed || _tiles.isEmpty) return widget.fallback;
    return LayoutBuilder(
      builder: (context, constraints) {
        final renderW = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : widget.width.toDouble();
        final scale = renderW / widget.width;
        return NotificationListener<ScrollNotification>(
          onNotification: (n) {
            final topPx = (n.metrics.pixels / scale).clamp(0.0, widget.height.toDouble());
            final bottomPx = ((n.metrics.pixels + n.metrics.viewportDimension) / scale)
                .clamp(0.0, widget.height.toDouble());
            final keep = visibleTileIndices(
              tiles: _tiles,
              visibleTop: topPx,
              visibleBottom: bottomPx,
            );
            _evictOutside(keep);
            for (final i in keep) {
              unawaited(_loadTile(i));
            }
            return false;
          },
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final slice in _tiles)
                  SizedBox(
                    width: renderW,
                    height: slice.height * scale,
                    child: _decoded.containsKey(slice.index)
                        ? RawImage(
                            image: _decoded[slice.index],
                            fit: BoxFit.fill,
                          )
                        : const ColoredBox(color: Color(0xFF141414)),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
