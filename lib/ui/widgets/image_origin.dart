import 'dart:async';
import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

/// 从源缩略图采集到的瞬时屏幕快照，用于看图页单阶段展开与收合。
///
/// 矩形与圆角在起飞/落地瞬间实时测量，避免列表滚动、卡片按压或圆角设置变化导致跳变。
@immutable
class ImageOriginSnapshot {
  const ImageOriginSnapshot({
    required this.tag,
    required this.rect,
    required this.cornerRadius,
    this.fit = BoxFit.cover,
    this.imageSize,
    this.sourceRoute,
  });

  final String tag;
  final Rect rect;
  final double cornerRadius;
  final BoxFit fit;

  /// 若源缩略图已完成解码，记录其原始像素宽高，首帧即可算出准确的 `contain` 目标框。
  final Size? imageSize;

  /// 锚点所属路由，便于多路由共存时精准匹配底层页面。
  final Route<dynamic>? sourceRoute;

  double? get aspectRatio {
    final size = imageSize;
    if (size == null || size.width <= 0 || size.height <= 0) return null;
    final ratio = size.width / size.height;
    return ratio.isFinite && ratio > 0 ? ratio : null;
  }
}

/// 可释放的 `ui.Image` 克隆句柄：专用于看图页过渡穿梭层，确保首帧零黑闪且不泄漏显存。
class CapturedImageHandle {
  CapturedImageHandle(this._image);

  ui.Image? _image;

  ui.Image? get image => _image;

  bool get isDisposed => _image == null;

  void dispose() {
    final img = _image;
    _image = null;
    img?.dispose();
  }
}

/// 记录正在被 [ImagePressFeedback] 按下的指针 id，使外层卡片的 `PressScale`
/// 自动让出反馈，杜绝「卡片缩 1.5% + 缩略图缩 1%」的双重缩放抖动。
abstract final class ImagePressClaim {
  static final Set<int> _pointers = <int>{};

  static void claim(int pointer) => _pointers.add(pointer);

  static void release(int pointer) => _pointers.remove(pointer);

  static bool isClaimed(int pointer) => _pointers.contains(pointer);
}

/// 图片源锚点注册表：取代 Flutter 黑盒 `Hero`，由看图路由统一掌控单阶段变形、
/// 屏幕可见性降级、速度衔接与原位隐藏占位。
abstract final class ImageOriginRegistry {
  static final Map<String, List<_ImageOriginAnchorState>> _anchors = {};
  static _ImageOriginAnchorState? _hiddenState;

  static void _register(String tag, _ImageOriginAnchorState state) {
    if (tag.isEmpty) return;
    final list = _anchors.putIfAbsent(tag, () => <_ImageOriginAnchorState>[]);
    list.remove(state);
    list.add(state);
  }

  static void _unregister(String tag, _ImageOriginAnchorState state) {
    if (tag.isEmpty) return;
    final list = _anchors[tag];
    if (list == null) return;
    list.remove(state);
    if (list.isEmpty) _anchors.remove(tag);
    if (identical(_hiddenState, state)) {
      _hiddenState = null;
    }
  }

  /// 查找并测量 [tag] 对应的可见源锚点。
  ///
  /// 优先匹配 [preferredRoute] 上的锚点，并自动跳过 [excludeRoute]（看图页自身）
  /// 以及已经滚出视口或不可见的缩略图。
  static ImageOriginSnapshot? measure(
    String tag, {
    Route<dynamic>? preferredRoute,
    Route<dynamic>? excludeRoute,
    bool requireVisible = true,
  }) {
    final target = _resolveState(
      tag,
      preferredRoute: preferredRoute,
      excludeRoute: excludeRoute,
      requireVisible: requireVisible,
    );
    return target?._snapshot(tag);
  }

  /// 克隆 [tag] 对应缩略图当前已解码的位图（调用方负责在过渡结束后 `dispose`）。
  static CapturedImageHandle? captureImage(
    String tag, {
    Route<dynamic>? preferredRoute,
    Route<dynamic>? excludeRoute,
  }) {
    final target = _resolveState(
      tag,
      preferredRoute: preferredRoute,
      excludeRoute: excludeRoute,
      requireVisible: false,
    );
    return target?._cloneDecodedImage();
  }

  /// 在过渡期间原位隐藏 [tag] 对应的源缩略图（仅更新单个节点的 `ValueNotifier`），
  /// 传 `null` 或空串立即恢复显示。返回实际隐藏的令牌，便于收尾时精准释放。
  static Object? setHidden(
    String? tag, {
    Route<dynamic>? preferredRoute,
    Route<dynamic>? excludeRoute,
  }) {
    final next = (tag == null || tag.isEmpty)
        ? null
        : _resolveState(
            tag,
            preferredRoute: preferredRoute,
            excludeRoute: excludeRoute,
            requireVisible: false,
          );
    if (identical(_hiddenState, next)) return next;
    _hiddenState?._setHidden(false);
    _hiddenState = next;
    _hiddenState?._setHidden(true);
    return next;
  }

  /// 仅当当前隐藏对象仍为 [token] 时才解除隐藏，避免多个看图路由交替关闭时误清。
  static void clearHiddenIfMatches(Object? token) {
    if (token == null) return;
    if (identical(_hiddenState, token)) {
      _hiddenState?._setHidden(false);
      _hiddenState = null;
    }
  }

  /// 在指定子树中查找第一个已解码的 `RenderImage` 并克隆其 `ui.Image`。
  static CapturedImageHandle? cloneImageFromContext(BuildContext? context) {
    if (context == null || !context.mounted) return null;
    final img = _findFirstDecodedImage(context.findRenderObject());
    if (img == null) return null;
    try {
      return CapturedImageHandle(img.clone());
    } on Object {
      return null;
    }
  }

  /// 获取当前锚点数量（仅供测试断言）。
  @visibleForTesting
  static int get debugAnchorCount =>
      _anchors.values.fold<int>(0, (sum, list) => sum + list.length);

  /// 获取指定 [tag] 是否处于注册态（仅供测试断言）。
  @visibleForTesting
  static bool debugHasTag(String tag) => (_anchors[tag]?.isNotEmpty ?? false);

  /// 获取指定 [tag] 当前是否处于隐藏占位态（仅供测试断言）。
  @visibleForTesting
  static bool debugIsHidden(String tag) =>
      _hiddenState != null && _hiddenState!.widget.tag == tag;

  /// 重置注册表（仅供测试隔离）。
  @visibleForTesting
  static void debugReset() {
    _hiddenState?._setHidden(false);
    _hiddenState = null;
    _anchors.clear();
  }

  static _ImageOriginAnchorState? _resolveState(
    String tag, {
    Route<dynamic>? preferredRoute,
    Route<dynamic>? excludeRoute,
    required bool requireVisible,
  }) {
    final list = _anchors[tag];
    if (list == null || list.isEmpty) return null;

    _ImageOriginAnchorState? fallback;
    for (var i = list.length - 1; i >= 0; i--) {
      final candidate = list[i];
      if (!candidate.mounted) continue;
      final route = candidate._route;
      if (excludeRoute != null && identical(route, excludeRoute)) continue;
      if (route != null && !route.isActive) continue;
      if (route is ModalRoute &&
          preferredRoute != null &&
          !identical(route, preferredRoute) &&
          route.offstage) {
        continue;
      }
      final snap = candidate._snapshot(tag);
      if (snap == null) continue;
      if (requireVisible && !candidate._isVisibleOnScreen(snap.rect)) continue;
      if (preferredRoute != null && identical(route, preferredRoute)) {
        return candidate;
      }
      fallback ??= candidate;
    }
    return fallback;
  }
}

ui.Image? _findFirstDecodedImage(RenderObject? root) {
  if (root == null) return null;
  if (root is RenderImage && root.image != null) {
    final img = root.image!;
    if (img.width > 0 && img.height > 0) return img;
  }
  ui.Image? found;
  root.visitChildren((child) {
    if (found != null) return;
    found = _findFirstDecodedImage(child);
  });
  return found;
}

/// 图片源矩形锚点：包裹列表/详情/评论/相册/文章/私信里的缩略图。
///
/// 建议放在 [ImagePressFeedback] **外层**：按压时的 0.99 微缩只作用于子节点绘制，
/// 本组件自身的布局框始终是未缩放的静止矩形，起飞与落位因此精确无抖动。
class ImageOriginAnchor extends StatefulWidget {
  const ImageOriginAnchor({
    super.key,
    required this.tag,
    required this.child,
    this.cornerRadius = 0,
    this.fit = BoxFit.cover,
    this.enabled = true,
  });

  final String tag;
  final double cornerRadius;
  final BoxFit fit;
  final bool enabled;
  final Widget child;

  @override
  State<ImageOriginAnchor> createState() => _ImageOriginAnchorState();
}

class _ImageOriginAnchorState extends State<ImageOriginAnchor> {
  final ValueNotifier<bool> _hidden = ValueNotifier<bool>(false);
  Route<dynamic>? _route;
  String _registeredTag = '';

  @override
  void initState() {
    super.initState();
    _syncRegistration();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    _syncRegistration();
  }

  @override
  void didUpdateWidget(covariant ImageOriginAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tag != widget.tag || oldWidget.enabled != widget.enabled) {
      _syncRegistration();
    }
  }

  @override
  void dispose() {
    if (_registeredTag.isNotEmpty) {
      ImageOriginRegistry._unregister(_registeredTag, this);
      _registeredTag = '';
    }
    _hidden.dispose();
    super.dispose();
  }

  void _syncRegistration() {
    final desired = widget.enabled ? widget.tag : '';
    if (desired == _registeredTag) return;
    if (_registeredTag.isNotEmpty) {
      ImageOriginRegistry._unregister(_registeredTag, this);
    }
    _registeredTag = desired;
    if (_registeredTag.isNotEmpty) {
      ImageOriginRegistry._register(_registeredTag, this);
    }
  }

  void _setHidden(bool value) {
    if (!mounted || _hidden.value == value) return;
    _hidden.value = value;
  }

  ImageOriginSnapshot? _snapshot(String tag) {
    if (!mounted) return null;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final size = box.size;
    if (size.width <= 1 || size.height <= 1) return null;
    final topLeft = box.localToGlobal(Offset.zero);
    if (!topLeft.dx.isFinite || !topLeft.dy.isFinite) return null;
    final rect = topLeft & size;
    final decoded = _findFirstDecodedImage(box);
    final imageSize = decoded == null
        ? null
        : Size(decoded.width.toDouble(), decoded.height.toDouble());
    return ImageOriginSnapshot(
      tag: tag,
      rect: rect,
      cornerRadius: widget.cornerRadius,
      fit: widget.fit,
      imageSize: imageSize,
      sourceRoute: _route,
    );
  }

  CapturedImageHandle? _cloneDecodedImage() {
    if (!mounted) return null;
    final img = _findFirstDecodedImage(context.findRenderObject());
    if (img == null) return null;
    try {
      return CapturedImageHandle(img.clone());
    } on Object {
      return null;
    }
  }

  bool _isVisibleOnScreen(Rect rect) {
    if (!mounted) return false;
    final media = MediaQuery.maybeOf(context);
    if (media == null || media.size.isEmpty) return true;
    final screen = Offset.zero & media.size;
    final hit = rect.intersect(screen);
    if (hit.isEmpty || hit.width < 8 || hit.height < 8) return false;
    final area = rect.width * rect.height;
    if (area <= 0) return false;
    if ((hit.width * hit.height) / area < 0.2) return false;
    // 若位于可滚动容器内，再确认没有被滚动视口裁剪到不可见区（如 cacheExtent 或顶栏背后）。
    final scrollable = Scrollable.maybeOf(context);
    if (scrollable != null && scrollable.mounted) {
      final scrollBox = scrollable.context.findRenderObject();
      if (scrollBox is RenderBox && scrollBox.attached && scrollBox.hasSize) {
        final vpTopLeft = scrollBox.localToGlobal(Offset.zero);
        final vpRect = vpTopLeft & scrollBox.size;
        final vpHit = rect.intersect(vpRect);
        if (vpHit.isEmpty || vpHit.width < 8 || vpHit.height < 8) return false;
        if ((vpHit.width * vpHit.height) / area < 0.2) return false;
      }
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: _hidden,
      child: widget.child,
      builder: (context, hidden, child) {
        return Visibility(
          visible: !hidden,
          maintainSize: true,
          maintainState: true,
          maintainAnimation: true,
          child: child!,
        );
      },
    );
  }
}

/// 缩略图专用沉稳按压反馈：极轻 `0.99` 微缩 + `7%` 柔和压暗蒙层。
///
/// - 按下 60ms 进 / 松手 120ms 出，`Curves.easeOut`，无过冲；
/// - 使用 `ColoredBox` 叠色替代 `Opacity`，避免昂贵的 `saveLayer`；
/// - 在滚动列表内短暂延迟 40ms 且位移超过 8px 或开始滚动立即取消，避免滑列表闪烁；
/// - 按住时通过 [ImagePressClaim] 抑制外层卡片的 `PressScale`，杜绝双重缩放。
class ImagePressFeedback extends StatefulWidget {
  const ImagePressFeedback({
    super.key,
    required this.child,
    this.cornerRadius = 0,
    this.scale = 0.99,
    this.shadeAlpha = 0.07,
    this.enabled = true,
  });

  final Widget child;
  final double cornerRadius;
  final double scale;
  final double shadeAlpha;
  final bool enabled;

  /// 滚动容器内的轻量延迟，过滤快速起滑时的误亮。
  static const inScrollHold = Duration(milliseconds: 40);

  @override
  State<ImagePressFeedback> createState() => _ImagePressFeedbackState();
}

class _ImagePressFeedbackState extends State<ImagePressFeedback>
    with SingleTickerProviderStateMixin {
  static const _down = Duration(milliseconds: 60);
  static const _up = Duration(milliseconds: 120);
  static const _cancelSlop = 8.0;

  AnimationController? _press;
  CurvedAnimation? _curve;

  int? _pointer;
  Offset? _origin;
  Timer? _hold;
  ScrollPosition? _scroll;
  double _pixels = 0;
  double _downPixels = 0;

  AnimationController _ensureController() {
    final existing = _press;
    if (existing != null) return existing;
    final controller = AnimationController(
      vsync: this,
      duration: _down,
      reverseDuration: _up,
    );
    _press = controller;
    _curve = CurvedAnimation(parent: controller, curve: Curves.easeOut);
    if (mounted) setState(() {});
    return controller;
  }

  void _attachScroll(ScrollPosition? scroll) {
    if (identical(_scroll, scroll)) return;
    _scroll?.removeListener(_onScroll);
    _scroll = scroll;
    _pixels = scroll?.pixels ?? 0;
    scroll?.addListener(_onScroll);
  }

  void _detachScroll() {
    _scroll?.removeListener(_onScroll);
    _scroll = null;
  }

  void _onScroll() {
    final pixels = _scroll?.pixels ?? 0;
    if ((pixels - _pixels).abs() <= 0.5) return;
    _pixels = pixels;
    _release();
  }

  bool get _scrolledSinceDown {
    final scroll = _scroll;
    return scroll != null && (scroll.pixels - _downPixels).abs() > 0.5;
  }

  bool get _active => widget.enabled && !context.disableAnimations;

  void _onDown(PointerDownEvent event) {
    if (!_active || _pointer != null) return;
    _pointer = event.pointer;
    _origin = event.position;
    ImagePressClaim.claim(event.pointer);
    final scroll = Scrollable.maybeOf(context)?.position;
    _downPixels = scroll?.pixels ?? 0;
    _attachScroll(scroll);
    if (scroll == null) {
      _ensureController().forward();
      return;
    }
    _hold = Timer(ImagePressFeedback.inScrollHold, () {
      _hold = null;
      if (!mounted || _pointer == null || _scrolledSinceDown) return;
      _ensureController().forward();
    });
  }

  void _onMove(PointerMoveEvent event) {
    if (event.pointer != _pointer) return;
    final origin = _origin;
    if (origin == null) return;
    if ((event.position - origin).distance > _cancelSlop) _release();
  }

  void _release() {
    _hold?.cancel();
    _hold = null;
    _detachScroll();
    final pointer = _pointer;
    _pointer = null;
    _origin = null;
    if (pointer != null) {
      ImagePressClaim.release(pointer);
      _press?.reverse();
    }
  }

  @override
  void dispose() {
    _hold?.cancel();
    _detachScroll();
    if (_pointer != null) {
      ImagePressClaim.release(_pointer!);
      _pointer = null;
    }
    _curve?.dispose();
    _press?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curve = _curve;
    return Listener(
      onPointerDown: _onDown,
      onPointerMove: _onMove,
      onPointerUp: (_) => _release(),
      onPointerCancel: (_) => _release(),
      child: AnimatedBuilder(
        animation: curve ?? kAlwaysDismissedAnimation,
        child: widget.child,
        builder: (context, child) {
          final t = curve?.value ?? 0.0;
          final currentScale = 1.0 - (1.0 - widget.scale) * t;
          final shade = t <= 0.001
              ? child!
              : Stack(
                  fit: StackFit.passthrough,
                  children: [
                    child!,
                    Positioned.fill(
                      child: IgnorePointer(
                        child: widget.cornerRadius > 0
                            ? ClipRRect(
                                borderRadius: BorderRadius.circular(
                                  widget.cornerRadius,
                                ),
                                child: ColoredBox(
                                  color: Color.fromRGBO(
                                    0,
                                    0,
                                    0,
                                    widget.shadeAlpha * t,
                                  ),
                                ),
                              )
                            : ColoredBox(
                                color: Color.fromRGBO(
                                  0,
                                  0,
                                  0,
                                  widget.shadeAlpha * t,
                                ),
                              ),
                      ),
                    ),
                  ],
                );
          if ((currentScale - 1.0).abs() < 0.0001) return shade;
          return Transform.scale(scale: currentScale, child: shade);
        },
      ),
    );
  }
}

/// 全局图片缓存尺寸记录器，供尚未在接口返回 `width/height` 的缩略图快速预取宽高比。
abstract final class ImageDimensionHint {
  static const int _maxEntries = 256;
  static final LinkedHashMap<String, Size> _sizes =
      LinkedHashMap<String, Size>();

  static void record(String url, int width, int height) {
    if (url.isEmpty || width <= 0 || height <= 0) return;
    _sizes.remove(url);
    _sizes[url] = Size(width.toDouble(), height.toDouble());
    while (_sizes.length > _maxEntries) {
      _sizes.remove(_sizes.keys.first);
    }
  }

  static Size? lookup(String url) => url.isEmpty ? null : _sizes[url];
}
