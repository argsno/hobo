import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/models.dart';
import '../../data/repo.dart';
import '../routes.dart';
import '../widgets/common.dart';
import '../widgets/user_list.dart';

/// 微博线上黑名单管理页（查看已拉黑用户 + 一键解除拉黑）。
class BlacklistPage extends StatefulWidget {
  const BlacklistPage({super.key});

  @override
  State<BlacklistPage> createState() => _BlacklistPageState();
}

class _BlacklistPageState extends State<BlacklistPage> {
  late final UserListController _controller = UserListController(
    (page, {required force}) =>
        context.read<Repo>().onlineBlockList(page: page, force: force),
  );
  final Set<String> _removing = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _controller.ensureLoaded(),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _unblock(User user) async {
    if (_removing.contains(user.id)) return;
    final ok = await showHoboConfirm(
      context,
      title: '将 @${user.name} 移出黑名单？',
      confirmText: '解除拉黑',
    );
    if (ok != true || !mounted) return;
    setState(() => _removing.add(user.id));
    try {
      await context.read<Repo>().setUserBlock(user.id, block: false);
      if (!mounted) return;
      _controller.items.removeWhere((u) => u.id == user.id);
      setState(() => _removing.remove(user.id));
      showHoboToast(context, '已将 @${user.name} 移出黑名单');
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _removing.remove(user.id));
      showHoboToast(context, '解除拉黑失败：$e', level: BannerLevel.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.read<Repo>();
    return HoboPage(
      title: '微博黑名单',
      leading: const HoboBackButton(),
      actions: [
        if (repo.hasSession())
          HoboBarAction(label: '刷新', onPressed: _controller.refresh),
      ],
      body: !repo.hasSession()
          ? const HoboEmpty(
              title: '登录后可管理微博黑名单',
              message: '纯本地模式无法拉取账号线上黑名单',
            )
          : UserListView(
              controller: _controller,
              onOpen: (user) => openUser(context, user),
              emptyTitle: '黑名单为空',
              emptyMessage: '在他人主页「更多 → 在微博拉黑」后将显示在这里',
              trailingOf: (user) => TextButton(
                onPressed: _removing.contains(user.id)
                    ? null
                    : () => unawaited(_unblock(user)),
                child: Text(_removing.contains(user.id) ? '处理中…' : '解除'),
              ),
            ),
    );
  }
}
