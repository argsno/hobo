import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/notifications.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('hobo/notifications');
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    SystemNotifications.debugAndroidOverride = null;
    SystemNotifications.onTap = null;
    SystemNotifications.enabled.value = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return switch (call.method) {
            'isEnabled' => true,
            'requestPermission' => true,
            'showNotification' => true,
            'consumeNotificationTap' => null,
            'consumeBackgroundNotified' => ['c:1001', 'l:2002'],
            _ => null,
          };
        });
  });

  tearDown(() {
    SystemNotifications.detach();
    SystemNotifications.debugAndroidOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('非 Android 平台全部安全降级，不发原生通道请求', () async {
    expect(await SystemNotifications.requestPermission(), isFalse);
    expect(await SystemNotifications.show(title: 't', body: 'b'), isFalse);
    expect(await SystemNotifications.consumeBackgroundNotified(), isEmpty);
    expect(calls, isEmpty);
  });

  test('Android 下权限与通知发送走原生通道', () async {
    SystemNotifications.debugAndroidOverride = true;

    expect(await SystemNotifications.refresh(), isTrue);
    expect(SystemNotifications.enabled.value, isTrue);

    expect(await SystemNotifications.requestPermission(), isTrue);
    expect(
      await SystemNotifications.show(
        title: 'Hobo 新通知',
        body: '有人评论了你',
        payload: 'notice_center',
        id: 42,
      ),
      isTrue,
    );
    final show = calls.lastWhere((c) => c.method == 'showNotification');
    expect(show.arguments['title'], 'Hobo 新通知');
    expect(show.arguments['body'], '有人评论了你');
    expect(show.arguments['payload'], 'notice_center');
    expect(show.arguments['id'], 42);
  });

  test('后台补拉任务已通知的条目会取回，用于去重', () async {
    SystemNotifications.debugAndroidOverride = true;
    expect(
      await SystemNotifications.consumeBackgroundNotified(),
      ['c:1001', 'l:2002'],
    );
  });

  test('原生主动事件能回调到 Flutter 侧', () async {
    SystemNotifications.debugAndroidOverride = true;
    String? tapped;
    SystemNotifications.onTap = (payload) => tapped = payload;
    SystemNotifications.attach();
    await Future<void>.delayed(Duration.zero);

    // 直接以二进制消息模拟原生 invokeMethod('onNotificationTap', ...)
    const codec = StandardMethodCodec();
    final data = codec.encodeMethodCall(
      const MethodCall('onNotificationTap', {'payload': 'notice_center'}),
    );
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage('hobo/notifications', data, (_) {});
    expect(tapped, 'notice_center');
  });
}
