import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:video_player/video_player.dart';

import '../../data/models.dart';
import '../routes.dart';
import 'glyphs.dart';

/// 全局应用内悬浮小窗视频会话控制器：托管退回小窗后的 [VideoPlayerController]，
/// 避免退出视频页时销毁播放器导致画面和声音中断。
class VideoSessionController extends ChangeNotifier {
  VideoSessionController._();

  static final VideoSessionController instance = VideoSessionController._();

  VideoPlayerController? _controller;
  List<VideoInfo> _videos = const [];
  int _index = 0;
  bool _minimized = false;

  VideoPlayerController? get controller => _controller;
  List<VideoInfo> get videos => _videos;
  int get index => _index;
  bool get isMinimized => _minimized && _controller != null;
  VideoInfo? get currentVideo =>
      _videos.isEmpty ? null : _videos[_index.clamp(0, _videos.length - 1)];

  /// 将当前正在播放的视频移交至应用内悬浮小窗。
  void minimize({
    required VideoPlayerController controller,
    required List<VideoInfo> videos,
    required int index,
  }) {
    if (_controller != null && !identical(_controller, controller)) {
      unawaited(_controller!.dispose());
    }
    _controller = controller;
    _videos = List<VideoInfo>.from(videos);
    _index = index.clamp(0, videos.isEmpty ? 0 : videos.length - 1);
    _minimized = true;
    notifyListeners();
  }

  /// 从悬浮小窗取回播放器（恢复全屏时调用）。
  VideoPlayerController? takeController() {
    final ctrl = _controller;
    _controller = null;
    _minimized = false;
    notifyListeners();
    return ctrl;
  }

  /// 关闭并释放小窗播放器。
  Future<void> close() async {
    final ctrl = _controller;
    _controller = null;
    _videos = const [];
    _index = 0;
    _minimized = false;
    notifyListeners();
    await ctrl?.dispose();
  }

  void togglePlay() {
    final ctrl = _controller;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    if (ctrl.value.isPlaying) {
      unawaited(ctrl.pause());
    } else {
      unawaited(ctrl.play());
    }
    notifyListeners();
  }
}

/// 可拖拽、松手贴边的应用内悬浮小窗组件（挂载在主壳 `Stack` 顶层）。
class MiniVideoOverlay extends StatefulWidget {
  const MiniVideoOverlay({super.key});

  @override
  State<MiniVideoOverlay> createState() => _MiniVideoOverlayState();
}

class _MiniVideoOverlayState extends State<MiniVideoOverlay> {
  static const double _width = 168;
  static const double _margin = 12;

  Offset? _pos;

  @override
  void initState() {
    super.initState();
    VideoSessionController.instance.addListener(_onChanged);
  }

  @override
  void dispose() {
    VideoSessionController.instance.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final session = VideoSessionController.instance;
    final ctrl = session.controller;
    if (!session.isMinimized || ctrl == null) return const SizedBox.shrink();

    final media = MediaQuery.of(context);
    final size = media.size;
    final aspect = ctrl.value.aspectRatio > 0
        ? ctrl.value.aspectRatio.clamp(0.75, 16 / 9)
        : 16 / 9;
    final height = _width / aspect;
    final minX = media.padding.left + _margin;
    final maxX = (size.width - media.padding.right - _margin - _width).clamp(
      minX,
      size.width,
    );
    final minY = media.padding.top + 60;
    final maxY = (size.height - media.padding.bottom - 96 - height).clamp(
      minY,
      size.height,
    );

    final pos = _pos ?? Offset(maxX, maxY);
    final left = pos.dx.clamp(minX, maxX).toDouble();
    final top = pos.dy.clamp(minY, maxY).toDouble();

    return Positioned(
      left: left,
      top: top,
      width: _width,
      height: height,
      child: GestureDetector(
        onPanUpdate: (d) {
          setState(() {
            _pos = Offset(
              (left + d.delta.dx).clamp(minX, maxX).toDouble(),
              (top + d.delta.dy).clamp(minY, maxY).toDouble(),
            );
          });
        },
        onPanEnd: (_) {
          // 松手贴近最近一侧边缘。
          final snapLeft = left + _width / 2 < size.width / 2 ? minX : maxX;
          setState(() => _pos = Offset(snapLeft, top));
        },
        onTap: () {
          final videos = session.videos;
          final idx = session.index;
          if (videos.isEmpty) return;
          openVideos(context, videos, index: idx);
        },
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: DecoratedBox(
            decoration: const BoxDecoration(
              color: Color(0xFF000000),
              boxShadow: [
                BoxShadow(
                  color: Color(0x55000000),
                  blurRadius: 14,
                  offset: Offset(0, 6),
                ),
              ],
            ),
            child: ValueListenableBuilder<VideoPlayerValue>(
              valueListenable: ctrl,
              builder: (context, value, _) => Stack(
                fit: StackFit.expand,
                children: [
                  VideoPlayer(ctrl),
                  Positioned(
                    right: 4,
                    top: 4,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _MiniIconButton(
                          glyph: value.isPlaying
                              ? HoboGlyphs.pause
                              : HoboGlyphs.play,
                          onTap: session.togglePlay,
                        ),
                        const SizedBox(width: 4),
                        _MiniIconButton(
                          glyph: Glyphs.close,
                          onTap: () => unawaited(session.close()),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MiniIconButton extends StatelessWidget {
  const _MiniIconButton({required this.glyph, required this.onTap});

  final Glyph glyph;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: 26,
        height: 26,
        alignment: Alignment.center,
        decoration: const ShapeDecoration(
          color: Color(0x99000000),
          shape: AppShape.full,
        ),
        child: GlyphIcon(glyph, size: 14, color: const Color(0xFFFFFFFF)),
      ),
    );
  }
}
