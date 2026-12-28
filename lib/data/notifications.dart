/// Android 标准系统通知的统一入口。
///
/// 原生侧位于 `android/app/src/main/kotlin/com/hobo/app/`：
/// `HoboApplication.kt`（渠道 + 后台任务调度）、`NotificationPollWorker.kt`
/// （进程被回收后每 15 分钟补拉一次新互动）与 `NotificationsBridge.kt`
/// （`hobo/notifications` MethodChannel）。非 Android 平台全部安全降级。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../platform_support.dart';

abstract final class SystemNotifications {
  static const MethodChannel _channel = MethodChannel('hobo/notifications');

  /// 系统通知开关状态（Android 13+ 由 runtime 权限决定）。
  static final ValueNotifier<bool> enabled = ValueNotifier<bool>(false);

  /// 点击系统通知栏消息时的回调，payload 由发通知方传入。
  static void Function(String payload)? onTap;

  static bool _attached = false;

  /// 供 host 单测覆盖 Android 通道门禁，真机保持 null。
  static bool? debugAndroidOverride;

  static bool get _isAndroid => debugAndroidOverride ?? hoboRuntimeIsAndroid;

  /// 在应用启动时挂一次，接收原生侧主动推送的事件并拉取初始状态。
  static void attach() {
    if (_attached) return;
    _attached = true;
    _channel.setMethodCallHandler((call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      switch (call.method) {
        case 'onNotificationTap':
          final payload = args?['payload']?.toString() ?? '';
          onTap?.call(payload);
      }
      return null;
    });
    unawaited(refresh());
    unawaited(_consumeInitialTap());
  }

  static void detach() {
    if (!_attached) return;
    _attached = false;
    _channel.setMethodCallHandler(null);
  }

  static Future<void> _consumeInitialTap() async {
    if (!_isAndroid) return;
    try {
      final payload = await _channel.invokeMethod<String>('consumeNotificationTap');
      if (payload != null && payload.isNotEmpty) onTap?.call(payload);
    } on Object {
      // 冷启动且原生通道未就绪时忽略，不影响主流程。
    }
  }

  /// 刷新系统通知权限状态。
  static Future<bool> refresh() async {
    if (!_isAndroid) return false;
    try {
      final result = await _channel.invokeMethod<bool>('isEnabled') ?? false;
      if (enabled.value != result) enabled.value = result;
      return result;
    } on Object {
      return false;
    }
  }

  /// Android 13+ 运行时申请 POST_NOTIFICATIONS；低版本直接返回当前状态。
  static Future<bool> requestPermission() async {
    if (!_isAndroid) return false;
    try {
      final result = await _channel.invokeMethod<bool>('requestPermission') ?? false;
      enabled.value = result;
      return result;
    } on Object {
      return false;
    }
  }

  /// 打开系统「应用通知」设置页。
  static Future<void> openSettings() async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>('openSettings');
    } on Object {
      // 忽略不支持的系统。
    }
  }

  /// 发一条标准系统通知；[payload] 会在点击通知时回传给 [onTap]。
  static Future<bool> show({
    required String title,
    required String body,
    String payload = 'notice_center',
    int? id,
    String channelId = 'hobo_interactions',
  }) async {
    if (!_isAndroid || body.trim().isEmpty) return false;
    try {
      return await _channel.invokeMethod<bool>('showNotification', {
        'title': title,
        'body': body,
        'payload': payload,
        'id': ?id,
        'channelId': channelId,
      }) ?? false;
    } on Object {
      return false;
    }
  }

  /// 取走后台补拉任务已经发过通知的条目 id（`c:` / `l:` 前缀），
  /// 让通知中心把它们记成「已提醒」，避免用户点进应用后又弹一遍。
  static Future<List<String>> consumeBackgroundNotified() async {
    if (!_isAndroid) return const [];
    try {
      final raw = await _channel.invokeMethod<List<Object?>>(
        'consumeBackgroundNotified',
      );
      if (raw == null) return const [];
      return [
        for (final id in raw)
          if (id != null && id.toString().isNotEmpty) id.toString(),
      ];
    } on Object {
      return const [];
    }
  }
}
