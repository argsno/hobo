import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/repo.dart';
import '../widgets/common.dart';
import '../widgets/remote_image.dart';

/// 网页端二维码扫码登录弹层：申请 qrid → 展示二维码 → 每 2 秒轮询 → 兑换 Cookie。
Future<bool?> showQrLoginDialog(BuildContext context) {
  return showFloatingDialog<bool>(
    context: context,
    child: const _QrLoginDialog(),
  );
}

class _QrLoginDialog extends StatefulWidget {
  const _QrLoginDialog();

  @override
  State<_QrLoginDialog> createState() => _QrLoginDialogState();
}

class _QrLoginDialogState extends State<_QrLoginDialog> {
  String _qrid = '';
  String _imageUrl = '';
  String _statusText = '正在获取二维码…';
  bool _loading = true;
  bool _expired = false;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_initQr()));
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _initQr() async {
    _pollTimer?.cancel();
    setState(() {
      _loading = true;
      _expired = false;
      _statusText = '正在获取二维码…';
      _imageUrl = '';
    });
    try {
      final res = await context.read<Repo>().qrLoginInit();
      if (!mounted) return;
      setState(() {
        _qrid = res.qrid;
        _imageUrl = res.imageUrl;
        _loading = false;
        _statusText = '请使用官方微博 App 扫码登录';
      });
      _pollTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => unawaited(_poll()),
      );
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _expired = true;
        _statusText = '获取二维码失败：$e';
      });
    }
  }

  Future<void> _poll() async {
    if (!mounted || _qrid.isEmpty) return;
    try {
      final repo = context.read<Repo>();
      final res = await repo.qrLoginCheck(_qrid);
      if (!mounted) return;
      switch (res.status) {
        case 'waiting':
          return;
        case 'scanned':
          setState(() => _statusText = res.message);
        case 'expired':
          _pollTimer?.cancel();
          setState(() {
            _expired = true;
            _statusText = res.message;
          });
        case 'confirmed':
          _pollTimer?.cancel();
          setState(() => _statusText = '已确认，正在同步登录态…');
          await repo.qrLoginComplete(res.alt);
          if (!mounted) return;
          Navigator.of(context).pop(true);
          showHoboToast(context, '扫码登录成功');
        default:
          setState(() => _statusText = res.message);
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _statusText = '登录失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return AlertDialog(
      title: '扫码登录',
      showRim: false,
      actions: [
        if (_expired)
          TextButton(
            onPressed: () => unawaited(_initQr()),
            child: const Text('刷新二维码'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('关闭'),
        ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 240, maxWidth: 280),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 180,
              height: 180,
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: const Color(0xFFFFFFFF),
                shape: AppShape.all(context.corner(AppCorner.md)),
              ),
              child: _loading
                  ? const ActivityIndicator(size: 24)
                  : _imageUrl.isEmpty
                  ? Text(
                      '暂无二维码',
                      style: AppTextStyle.caption1.of(context).copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    )
                  : RemoteImage(
                      url: _imageUrl,
                      width: 168,
                      height: 168,
                      allowDataSaver: false,
                    ),
            ),
            const SizedBox(height: 12),
            Text(
              _statusText,
              textAlign: TextAlign.center,
              style: AppTextStyle.footnote.of(context).copyWith(
                color: _expired ? scheme.error : scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
