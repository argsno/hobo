// 话题链接卡不再展示：带话题微博附带的 `#话题#` → m.weibo.cn 网页卡在列表与详情中都隐藏，
// 普通外链网页摘要卡仍正常显示。
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/status_card.dart';
import 'package:prism_ui/prism_ui.dart';

Widget _host(Widget child) {
  return PrismApp(
    theme: hoboTheme(brightness: Brightness.light, accentArgb: 0),
    localizationsDelegates: HoboUiLocalizations.delegates,
    supportedLocales: const [Locale('zh', 'CN')],
    locale: const Locale('zh', 'CN'),
    builder: (context, inner) => ViewScope(
      size: MediaQuery.sizeOf(context),
      isMobile: true,
      child: inner ?? const SizedBox.shrink(),
    ),
    home: SingleChildScrollView(child: child),
  );
}

Status _statusWithCard(WebCardInfo card) => Status(
  id: 't1',
  mid: 't1',
  textHtml:
      'HBO剧集《哈利波特与魔法石（2026）》豆瓣开分8.9分。'
      '<a href="https://s.weibo.com/weibo?q=%23哈利波特%23">#哈利波特#</a>',
  createdAt: '2026-12-27 20:00:00',
  source: '微博网页版',
  user: const User(id: '1', name: '游戏动力', verified: true),
  webCard: card,
);

void main() {
  const topicCard = WebCardInfo(
    title: '#哈利波特#',
    url: 'https://m.weibo.cn/k/%23哈利波特%23?from=feed',
    site: 'm.weibo.cn',
  );
  const webpageCard = WebCardInfo(
    title: 'GitHub 开源仓库',
    url: 'https://github.com/ashshay/hobo',
    site: 'github.com',
  );

  testWidgets('话题链接卡在列表与详情中都不再显示', (tester) async {
    final status = _statusWithCard(topicCard);
    for (final detail in [false, true]) {
      await tester.pumpWidget(
        _host(StatusCard(status: status, detail: detail, showActions: false)),
      );
      await tester.pumpAndSettle();

      // 正文里的 #哈利波特# 仍在，但底部卡片（site 行）已隐藏。
      expect(find.text('m.weibo.cn'), findsNothing, reason: 'detail=$detail');
      expect(find.textContaining('豆瓣开分8.9分', findRichText: true), findsOneWidget);
    }
  });

  testWidgets('普通外链网页摘要卡仍然正常显示', (tester) async {
    final status = _statusWithCard(webpageCard);
    for (final detail in [false, true]) {
      await tester.pumpWidget(
        _host(StatusCard(status: status, detail: detail, showActions: false)),
      );
      await tester.pumpAndSettle();

      expect(find.text('GitHub 开源仓库'), findsOneWidget, reason: 'detail=$detail');
      expect(find.text('github.com'), findsOneWidget, reason: 'detail=$detail');
    }
  });
}
