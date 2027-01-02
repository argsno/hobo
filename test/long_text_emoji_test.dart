import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/html_text.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/status_card.dart';
import 'package:hobo/ui/widgets/weibo_text.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeLongTextRepo extends Repo {
  _FakeLongTextRepo({
    required super.store,
    required super.settings,
    required super.followTags,
    required this.contents,
  });

  final Map<String, String?> contents;

  @override
  Future<String?> longTextContent(String id) async => contents[id];
}

List<WeiboEmojiSegment> _emojisIn(WidgetTester tester) {
  final text = tester.widget<WeiboText>(find.byType(WeiboText).first);
  final segments = text.segments ?? parseWeiboHtml(text.html);
  return segments.whereType<WeiboEmojiSegment>().toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late Settings settings;
  late Store store;
  late FollowTags tags;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    settings = Settings(prefs);
    tmp = Directory.systemTemp.createTempSync('hobo_long_text_emoji_test_');
    store = await Store.open(tmp);
    tags = FollowTags(store);
  });

  tearDown(() {
    try {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // 忽略临时目录清理竞争。
    }
  });

  Widget host(Widget child, {Repo? repo}) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        Provider.value(value: store),
        ChangeNotifierProvider.value(value: tags),
        if (repo != null) ChangeNotifierProvider<Repo>.value(value: repo),
      ],
      child: PrismApp(
        theme: hoboTheme(brightness: Brightness.light, accentArgb: 0),
        uiStyle: UiStyle.prism,
        localizationsDelegates: HoboUiLocalizations.delegates,
        supportedLocales: const [Locale('zh', 'CN')],
        locale: const Locale('zh', 'CN'),
        builder: (context, inner) => ViewScope(
          size: MediaQuery.sizeOf(context),
          isMobile: true,
          child: inner ?? const SizedBox.shrink(),
        ),
        home: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: SizedBox(width: 380, child: child),
        ),
      ),
    );
  }

  group('全文 HTML 表情解析', () {
    test('alt / title / 纯 src / 缺 src 的 img 都还原成表情图', () {
      final altSrc = parseWeiboHtml(
        '<img alt="[doge]" src="https://face.t.sinajs.cn/'
        't4/appstyle/expression/ext/normal/e6/2018_doge_mobile.png">',
      ).whereType<WeiboEmojiSegment>().single;
      expect(altSrc.alt, '[doge]');
      expect(altSrc.url, contains('2018_doge_mobile.png'));

      final titleOnly = parseWeiboHtml(
        '<img title="[允悲]" src="https://face.t.sinajs.cn/'
        't4/appstyle/expression/ext/normal/65/201810_ybnew_mobile.png">',
      ).whereType<WeiboEmojiSegment>().single;
      expect(titleOnly.alt, '[允悲]');
      expect(titleOnly.url, contains('201810_ybnew_mobile.png'));

      final srcOnly = parseWeiboHtml(
        '<img src="https://face.t.sinajs.cn/'
        't4/appstyle/expression/ext/normal/e6/2018_doge_mobile.png">',
      ).whereType<WeiboEmojiSegment>().single;
      expect(srcOnly.alt, '[doge]');
      expect(srcOnly.url, contains('2018_doge_mobile.png'));

      final altOnly = parseWeiboHtml('<img alt="[doge]">')
          .whereType<WeiboEmojiSegment>()
          .single;
      expect(altOnly.alt, '[doge]');
      expect(altOnly.url, contains('2018_doge_mobile.png'));

      final titleOnlyNoSrc = parseWeiboHtml('<img title="[允悲]">')
          .whereType<WeiboEmojiSegment>()
          .single;
      expect(titleOnlyNoSrc.alt, '[允悲]');
      expect(titleOnlyNoSrc.url, contains('201810_ybnew_mobile.png'));
    });

    test('纯文本 [xx] 只还原已知表情，普通方括号文本不动', () {
      final segments = parseWeiboHtml('正文[doge]和[允悲]，还有[不是表情]与[1]');
      final emojis = segments.whereType<WeiboEmojiSegment>().toList();
      expect(emojis.map((e) => e.alt).toList(), ['[doge]', '[允悲]']);
      final text = segments
          .whereType<WeiboTextSegment>()
          .map((e) => e.text)
          .join();
      expect(text, contains('[不是表情]'));
      expect(text, contains('[1]'));
      expect(stripHtml('前[doge]中<img alt="[允悲]">后'), '前[doge]中[允悲]后');
    });

    test('解析到接口真实表情图后，后续未知短语的纯文本也能按同一地址渲染', () {
      const custom = '[新表情]';
      const url =
          'https://face.t.sinajs.cn/t4/appstyle/expression/ext/normal/'
          'aa/custom_new_emoji_mobile.png';
      final first = parseWeiboHtml('<img alt="$custom" src="$url">');
      expect(first.whereType<WeiboEmojiSegment>().single.url, url);
      final second = parseWeiboHtml('正文$custom');
      final emoji = second.whereType<WeiboEmojiSegment>().single;
      expect(emoji.alt, custom);
      expect(emoji.url, url);
    });
  });

  group('长微博全文替换路径保留表情渲染', () {
    testWidgets('自动展开懒拉 longTextContent 后表情仍为 WeiboEmojiSegment', (
      tester,
    ) async {
      final truncated = Status.from({
        'id': 'long-emoji-auto',
        'mid': 'long-emoji-auto',
        'text': '截断版…全文',
        'isLongText': true,
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      final repo = _FakeLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        contents: {
          'long-emoji-auto':
              '<p>完整正文[doge]</p><p>'
              '<img title="[允悲]" src="https://face.t.sinajs.cn/'
              't4/appstyle/expression/ext/normal/65/201810_ybnew_mobile.png">'
              '</p>',
        },
      );
      await tester.pumpWidget(host(StatusCard(status: truncated), repo: repo));
      await tester.pumpAndSettle();
      final emojis = _emojisIn(tester);
      expect(emojis.map((e) => e.alt).toList(), ['[doge]', '[允悲]']);
    });

    testWidgets('手动展开替换转发链截断层后表情仍为 WeiboEmojiSegment', (tester) async {
      settings.applyAutoExpandText(false);
      final filler = List.generate(20, (i) => '转发链截断正文第$i行').join('\n');
      final status = Status.from({
        'id': 'long-emoji-chain',
        'mid': 'long-emoji-chain',
        'text':
            '$filler…全文//<a href="/n/甲">@甲</a>：末层截断…'
            '<a href="https://m.weibo.cn/statuses/extend?id=chain-emoji">'
            '展开</a>',
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      final repo = _FakeLongTextRepo(
        store: store,
        settings: settings,
        followTags: tags,
        contents: {'chain-emoji': '<p>末层全文[doge]<img alt="[允悲]"></p>'},
      );
      await tester.pumpWidget(
        host(StatusCard(status: status, showActions: false), repo: repo),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('展开全文').first);
      await tester.pumpAndSettle();
      final emojis = _emojisIn(tester);
      expect(emojis.map((e) => e.alt).toList(), ['[doge]', '[允悲]']);
    });

    testWidgets('接口内嵌 longTextContent 路径也保留表情渲染', (tester) async {
      final embedded = Status.from({
        'id': 'long-emoji-embedded',
        'mid': 'long-emoji-embedded',
        'text': '截断版…全文',
        'isLongText': true,
        'longTextContent': '<p>直接下发的完整正文[doge]<img alt="[允悲]"></p>',
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
      await tester.pumpWidget(host(StatusCard(status: embedded)));
      await tester.pumpAndSettle();
      final emojis = _emojisIn(tester);
      expect(emojis.map((e) => e.alt).toList(), ['[doge]', '[允悲]']);
    });
  });
}
