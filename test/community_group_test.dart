import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/community_group_page.dart';
import 'package:hobo/ui/settings_index.dart';
import 'package:hobo/ui/theme.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _host(Settings settings, Widget child) {
  return MultiProvider(
    providers: [ChangeNotifierProvider<Settings>.value(value: settings)],
    child: MediaQuery(
      data: const MediaQueryData(
        size: Size(412, 915),
        padding: EdgeInsets.only(top: 44, bottom: 24),
        viewPadding: EdgeInsets.only(top: 44, bottom: 24),
      ),
      child: PrismApp(
        theme: hoboTheme(brightness: Brightness.light, accentArgb: 0),
        localizationsDelegates: HoboUiLocalizations.delegates,
        supportedLocales: const [Locale('zh', 'CN')],
        locale: const Locale('zh', 'CN'),
        builder: (context, inner) => ViewScope(
          size: const Size(412, 915),
          isMobile: true,
          child: inner ?? const SizedBox.shrink(),
        ),
        home: child,
      ),
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('交流群提示标记持久化，设置搜索能直达', () async {
    final prefs = await SharedPreferences.getInstance();
    final settings = Settings(prefs);
    expect(settings.communityGroupPromptSeen, isFalse);

    settings.applyCommunityGroupPromptSeen(true);
    final reloaded = Settings(await SharedPreferences.getInstance());
    expect(reloaded.communityGroupPromptSeen, isTrue);

    expect(
      searchSettingsIndex('交流群').map((entry) => entry.title),
      contains('软件交流群'),
    );
    expect(
      searchSettingsIndex('1015923440').map((entry) => entry.title),
      contains('软件交流群'),
    );
  });

  testWidgets('软件交流群页面显示群名群号，复制按钮写入剪贴板', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = Settings(await SharedPreferences.getInstance());
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        calls.add(call);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      _host(settings, const CommunityGroupPage()),
    );
    await tester.pumpAndSettle();

    expect(find.text(communityGroupName), findsOneWidget);
    expect(find.text(communityGroupNumber), findsOneWidget);
    final avatar = tester.widget<Image>(
      find.byKey(const ValueKey('community-group-avatar-96')),
    );
    expect(
      (avatar.image as AssetImage).assetName,
      communityGroupAvatarAsset,
    );
    await tester.tap(find.byKey(const ValueKey('community-group-copy')));
    await tester.pumpAndSettle();

    final writes = calls
        .where((call) => call.method == 'Clipboard.setData')
        .toList();
    expect(writes, hasLength(1));
    expect((writes.single.arguments as Map)['text'], communityGroupNumber);
  });
}
