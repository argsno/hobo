/// 超长图分块解码引擎（Tiling）：
///
/// 原图高度超过安全阈值（`height > 4096px` 或高宽比 `> 3.5`）时，在保留底层
/// [fallback] 完整可视画面的同时，通过原生 `BitmapRegionDecoder`（Android）/
/// `CGImageSource`（iOS）按外层 `InteractiveViewer` 实际可见区间异步切片解码并叠加
/// 高清瓦片，确保：
/// - 任何时刻绝不出现未解码完的 `#141414` 深灰空洞；
/// - 不嵌套内层 `SingleChildScrollView`，与外层缩放、长图自动铺宽及 1.6x 平移完全一致；
/// - 仅保留可见区及上下缓冲切片，及时释放离屏 `ui.Image`。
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

/// 计算当前滚动视口 `[visibleTop, visibleBottom]` 需要保留的切片下标集合（含上下各 [buffer] 块缓冲）。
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

/// 根据外层 `InteractiveViewer` 的变换矩阵计算当前可见（含缓冲）的切片集合。
Set<int> visibleTilesForTransform({
  required List<ImageTileSlice> tiles,
  required int imageWidth,
  required int imageHeight,
  required Size viewportSize,
  required Matrix4 transform,
  int buffer = 1,
}) {
  if (tiles.isEmpty) return const {};
  if (imageWidth <= 0 || imageHeight <= 0 || viewportSize.isEmpty) {
    return {for (final t in tiles) t.index};
  }
  final aspect = imageWidth / imageHeight;
  final fitWidth = viewportSize.height * aspect;
  final contentW = fitWidth <= viewportSize.width ? fitWidth : viewportSize.width;
  final contentH =
      fitWidth <= viewportSize.width ? viewportSize.height : viewportSize.width / aspect;
  if (contentW <= 0 || contentH <= 0) {
    return {for (final t in tiles) t.index};
  }
  final originY = (viewportSize.height - contentH) / 2;
  final scale = transform.getMaxScaleOnAxis();
  if (!scale.isFinite || scale <= 0.01) {
    return {for (final t in tiles) t.index};
  }
  final ty = transform.getTranslation().y;
  final visTopContent = (-ty) / scale - originY;
  final visBottomContent = (viewportSize.height - ty) / scale - originY;
  final pxScale = imageHeight / contentH;
  final visibleTopPx = (visTopContent * pxScale).clamp(0.0, imageHeight.toDouble());
  final visibleBottomPx =
      (visBottomContent * pxScale).clamp(0.0, imageHeight.toDouble());
  return visibleTileIndices(
    tiles: tiles,
    visibleTop: visibleTopPx,
    visibleBottom: visibleBottomPx,
    buffer: buffer,
  );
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

/// 超长图分块叠加视图：
/// - 底层始终绘制 [fallback]（已解码原图/缩略图），未就绪切片完全透明，杜绝黑/灰块遮挡；
/// - 不创建内层滚动容器，由外层 `InteractiveViewer` + `LongImageFit` 统一接管缩放与平移；
/// - 原生切片通道不可用或出错时静默退回 [fallback]。
class TiledLongImageView extends StatefulWidget {
  const TiledLongImageView({
    super.key,
    required this.filePath,
    required this.width,
    required this.height,
    required this.fallback,
    this.transformController,
    this.viewportSize = Size.zero,
    this.maxConcurrentLoads = 3,
    this.maxCachedTiles = 12,
  });

  final String filePath;
  final int width;
  final int height;
  final Widget fallback;

  /// 外层 `InteractiveViewer` 的变换控制器：缩放/拖动时按可见区间动态加载与释放切片。
  final TransformationController? transformController;

  /// 外层看图页视口尺寸；为空时视为整图可见。
  final Size viewportSize;

  final int maxConcurrentLoads;
  final int maxCachedTiles;

  @override
  State<TiledLongImageView> createState() => _TiledLongImageViewState();
}

class _TiledLongImageViewState extends State<TiledLongImageView> {
  late List<ImageTileSlice> _tiles = _buildTiles();
  final Map<int, ui.Image> _decoded = {};
  final Set<int> _loading = {};
  final List<int> _queue = [];
  Timer? _syncDebounce;
  bool _failed = false;

  List<ImageTileSlice> _buildTiles() => computeImageTiles(
    width: widget.width,
    height: widget.height,
  );

  @override
  void initState() {
    super.initState();
    widget.transformController?.addListener(_onTransformChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncVisibleTiles());
  }

  @override
  void didUpdateWidget(covariant TiledLongImageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transformController != widget.transformController) {
      oldWidget.transformController?.removeListener(_onTransformChanged);
      widget.transformController?.addListener(_onTransformChanged);
    }
    if (oldWidget.filePath != widget.filePath ||
        oldWidget.width != widget.width ||
        oldWidget.height != widget.height) {
      _clearDecoded();
      _queue.clear();
      _failed = false;
      _tiles = _buildTiles();
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncVisibleTiles());
    } else if (oldWidget.viewportSize != widget.viewportSize) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncVisibleTiles());
    }
  }

  @override
  void dispose() {
    _syncDebounce?.cancel();
    widget.transformController?.removeListener(_onTransformChanged);
    _clearDecoded();
    super.dispose();
  }

  void _clearDecoded() {
    for (final img in _decoded.values) {
      img.dispose();
    }
    _decoded.clear();
  }

  void _onTransformChanged() {
    if (_failed || !mounted) return;
    _syncDebounce?.cancel();
    _syncDebounce = Timer(const Duration(milliseconds: 60), _syncVisibleTiles);
  }

  void _syncVisibleTiles() {
    if (_failed || !mounted || _tiles.isEmpty) return;
    final ctrl = widget.transformController;
    final keep = (ctrl != null && !widget.viewportSize.isEmpty)
        ? visibleTilesForTransform(
            tiles: _tiles,
            imageWidth: widget.width,
            imageHeight: widget.height,
            viewportSize: widget.viewportSize,
            transform: ctrl.value,
          )
        : {for (final t in _tiles) t.index};

    // 只在已解码切片数超过缓存上限时淘汰离屏切片，避免小幅回滚反复重解。
    if (_decoded.length > widget.maxCachedTiles) {
      final drop = [for (final k in _decoded.keys) if (!keep.contains(k)) k];
      for (final k in drop) {
        _decoded.remove(k)?.dispose();
      }
    }

    _queue.removeWhere((i) => !keep.contains(i));
    final ordered = keep.toList()..sort();
    for (final idx in ordered) {
      if (_decoded.containsKey(idx) ||
          _loading.contains(idx) ||
          _queue.contains(idx)) {
        continue;
      }
      _queue.add(idx);
    }
    _pumpQueue();
  }

  void _pumpQueue() {
    while (!_failed &&
        mounted &&
        _loading.length < widget.maxConcurrentLoads &&
        _queue.isNotEmpty) {
      final next = _queue.removeAt(0);
      unawaited(_loadTile(next));
    }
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
    final path = widget.filePath;
    final bytes = await NativeImageTiler.decodeRegion(
      filePath: path,
      left: 0,
      top: slice.top,
      width: slice.width,
      height: slice.height,
    );
    _loading.remove(index);
    if (!mounted || path != widget.filePath) return;
    if (bytes == null || bytes.isEmpty) {
      _failed = true;
      _queue.clear();
      setState(() {});
      return;
    }
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (!mounted || path != widget.filePath) {
        frame.image.dispose();
        return;
      }
      setState(() {
        _decoded[index]?.dispose();
        _decoded[index] = frame.image;
      });
    } on Object {
      if (mounted) {
        _failed = true;
        _queue.clear();
        setState(() {});
      }
    } finally {
      _pumpQueue();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed || _tiles.isEmpty) return widget.fallback;
    return Stack(
      fit: StackFit.expand,
      children: [
        // 底层始终保留完整的 fallback 画面，杜绝任何切片未完成时露出的灰/黑块。
        widget.fallback,
        IgnorePointer(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final slice in _tiles)
                Expanded(
                  flex: slice.height,
                  child: _decoded[slice.index] != null
                      ? RawImage(
                          image: _decoded[slice.index],
                          fit: BoxFit.fill,
                          width: double.infinity,
                          height: double.infinity,
                        )
                      : const SizedBox.expand(),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
