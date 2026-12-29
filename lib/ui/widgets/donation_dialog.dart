import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

/// 捐赠与支持弹层：展示赞赏码，供设置页与搜索索引复用。
Future<void> showDonationDialog(BuildContext context) {
  return showFloatingDialog<void>(
    context: context,
    child: const _DonationDialog(),
  );
}

class _DonationDialog extends StatelessWidget {
  const _DonationDialog();

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: '赞赏码',
      showRim: false,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            image: true,
            label: '赞赏码',
            child: ClipRSuperellipse(
              borderRadius: BorderRadius.circular(20),
              child: Image.asset(
                'assets/donate/donate_qr.png',
                width: 260,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.medium,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '微信 / 支付宝扫一扫，感谢支持',
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: context.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
