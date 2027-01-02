import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../../data/html_text.dart';
import '../../data/image_disk_cache.dart';
import 'glyphs.dart';

/// 展开全文 / 收起 / 正在加载全文入口的统一文字样式。
///
/// 以卡片底部行数折叠按钮为基准：footnote 强调字重 + 主色。
TextStyle expandAffordanceTextStyle(BuildContext context) =>
    AppTextStyle.footnote
        .of(context, emphasized: true)
        .copyWith(color: context.colorScheme.primary);

/// 微博正文的富文本：链接可点，`<img>` 表情按行高内联成图片。
///
/// 识别器要手动释放，否则每次重建都会漏一批 GestureRecognizer。
class WeiboText extends StatefulWidget {
  const WeiboText({
    super.key,
    required this.html,
    this.segments,
    this.style,
    this.maxLines = 200,
    this.highlightExpandAffordance = false,
    this.onLink,
    this.onLinkSegment,
    this.onExpandTap,
    this.linkColor,
    this.textAlign = TextAlign.start,
  });

  final String html;

  /// 可选的预处理片段（如剥离首尾超话后的正文）；为空时按 [html] 解析。
  final List<WeiboSegment>? segments;
  final TextStyle? style;
  final int maxLines;

  /// 手动展开界面下，把接口截断长微博末尾的「展开 / 全文」字样和链接在显示层
  /// 统一成主色「展开全文」，与折叠容器自带的蓝色「展开全文」按钮一致。
  final bool highlightExpandAffordance;
  final ValueChanged<String>? onLink;

  /// 需要链接文字时用这个（「查看图片」要直接进看图页）；给了它就不再走 [onLink]。
  final void Function(String url, String text)? onLinkSegment;

  /// 正文内「展开全文 / 展开 / 全文」入口：链接入口传原 url 与文案，
  /// 末尾纯文本入口 url 为空。为空时这些入口按普通链接 / 纯文本处理。
  final void Function(String url, String text)? onExpandTap;
  final Color? linkColor;
  final TextAlign textAlign;

  @override
  State<WeiboText> createState() => _WeiboTextState();
}

class _WeiboTextState extends State<WeiboText> {
  final List<TapGestureRecognizer> _recognizers = [];
  String? _builtHtml;
  List<WeiboSegment>? _builtSegments;
  TextStyle? _builtStyle;
  int? _builtMaxLines;
  Color? _builtLinkColor;
  TextStyle? _builtExpandStyle;
  bool? _builtTappable;
  bool? _builtHasExpandTap;
  bool? _builtHighlightExpandAffordance;
  TextSpan? _span;

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  /// 识别器是缓存的，回调里现读 [widget]，避免拿到上一次 build 的闭包。
  void _handleLinkTap(String url, String text) {
    final segment = widget.onLinkSegment;
    if (segment != null) {
      segment(url, text);
      return;
    }
    widget.onLink?.call(url);
  }

  void _handleExpandTap(String url, String text) {
    widget.onExpandTap?.call(url, text);
  }

  TextSpan _buildSpan(
    TextStyle style,
    Color linkColor,
    TextStyle expandStyle,
    bool highlightExpandAffordance,
  ) {
    final base = MediaQuery.textScalerOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final fontSize = style.fontSize ?? 15;
    // 展开入口用统一 footnote 字号，按正文基准行高反算行高倍率，
    // 保证与正文同高的行盒和基线，不撑高/压缩所在行。
    final inlineExpandStyle = expandStyle.copyWith(
      height:
          style.height != null &&
              style.fontSize != null &&
              expandStyle.fontSize != null
          ? style.height! * style.fontSize! / expandStyle.fontSize!
          : expandStyle.height,
      leadingDistribution: TextLeadingDistribution.proportional,
    );
    // 段间距空行占正文行高的约 45%，视觉上约半行，比整空行紧凑。
    final paragraphBreakHeight = (style.height ?? 1.2) * 0.45;
    final emojiSize = base.scale(fontSize) * 1.02;
    final emojiCacheWidth = (emojiSize * dpr).round().clamp(32, 128);
    final spans = <InlineSpan>[];
    final segments = widget.segments ?? parseWeiboHtml(widget.html);
    if (segments.isEmpty) return TextSpan(text: '', style: style);
    var trailingIndex = segments.length - 1;
    while (trailingIndex >= 0) {
      final segment = segments[trailingIndex];
      if (segment is WeiboTextSegment && segment.text.trim().isEmpty) {
        trailingIndex--;
        continue;
      }
      break;
    }
    for (var i = 0; i < segments.length; i++) {
      final segment = segments[i];
      switch (segment) {
        case WeiboParagraphBreakSegment():
          spans.add(
            TextSpan(
              text: weiboParagraphBreakText,
              style: TextStyle(height: paragraphBreakHeight),
            ),
          );
        case WeiboTextSegment(:final text):
          if (i == trailingIndex) {
            final split = splitTrailingExpandAffordance(text);
            if (split.suffix.isNotEmpty) {
              if (split.body.isNotEmpty) {
                spans.add(TextSpan(text: split.body));
              }
              TapGestureRecognizer? suffixRecognizer;
              if (widget.onExpandTap != null) {
                suffixRecognizer = TapGestureRecognizer()
                  ..onTap = () => _handleExpandTap('', split.suffix);
                _recognizers.add(suffixRecognizer);
              }
              spans.add(
                TextSpan(
                  text: highlightExpandAffordance
                      ? weiboExpandAffordanceDisplayText(split.suffix)
                      : split.suffix,
                  recognizer: suffixRecognizer,
                  style: highlightExpandAffordance ? inlineExpandStyle : null,
                ),
              );
              break;
            }
          }
          spans.add(TextSpan(text: text));
        case WeiboLinkSegment(:final text, :final url, :final isSuperTopic):
          final isExpandEntry = isWeiboExpandLinkSegment(segment);
          final interceptExpand = isExpandEntry && widget.onExpandTap != null;
          final tappable =
              widget.onLink != null ||
              widget.onLinkSegment != null ||
              interceptExpand;
          final isExpandLink = highlightExpandAffordance && isExpandEntry;
          final color = isExpandLink
              ? (expandStyle.color ?? linkColor)
              : linkColor;
          final displayText = isExpandLink
              ? weiboExpandAffordanceDisplayText(text)
              : text;
          if (isSuperTopic) {
            final iconSize = fontSize * 0.9;
            final icon = GlyphIcon(
              HoboGlyphs.superTopic,
              size: iconSize,
              color: color,
            );
            spans.add(
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: Padding(
                  padding: const EdgeInsets.only(right: 2),
                  child: tappable
                      ? GestureDetector(
                          onTap: () => _handleLinkTap(url, text),
                          behavior: HitTestBehavior.opaque,
                          child: icon,
                        )
                      : icon,
                ),
              ),
            );
          }
          TapGestureRecognizer? recognizer;
          if (tappable) {
            recognizer = TapGestureRecognizer()
              ..onTap = () => interceptExpand
                  ? _handleExpandTap(url, text)
                  : _handleLinkTap(url, text);
            _recognizers.add(recognizer);
          }
          spans.add(
            TextSpan(
              text: displayText,
              recognizer: recognizer,
              style: isExpandLink ? inlineExpandStyle : TextStyle(color: color),
            ),
          );
        case WeiboEmojiSegment(:final alt, :final url):
          spans.add(
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 1),
                child: Image(
                  image: ResizeImage.resizeIfNeeded(
                    emojiCacheWidth,
                    null,
                    HoboNetworkImage(url),
                  ),
                  width: emojiSize,
                  height: emojiSize,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) =>
                      Text(alt, style: TextStyle(fontSize: fontSize)),
                ),
              ),
            ),
          );
      }
    }
    return TextSpan(children: spans, style: style);
  }

  @override
  Widget build(BuildContext context) {
    final baseStyle =
        widget.style ??
        AppTextStyle.body
            .of(context)
            .copyWith(
              fontSize: 16,
              height: 1.45,
              color: context.colorScheme.onSurface,
            );
    final linkColor = widget.linkColor ?? context.colorScheme.primary;
    final expandStyle = expandAffordanceTextStyle(context);
    final tappable = widget.onLink != null || widget.onLinkSegment != null;
    final hasExpandTap = widget.onExpandTap != null;
    if (_span == null ||
        _builtHtml != widget.html ||
        _builtSegments != widget.segments ||
        _builtStyle != baseStyle ||
        _builtMaxLines != widget.maxLines ||
        _builtLinkColor != linkColor ||
        _builtExpandStyle != expandStyle ||
        _builtTappable != tappable ||
        _builtHasExpandTap != hasExpandTap ||
        _builtHighlightExpandAffordance != widget.highlightExpandAffordance) {
      _disposeRecognizers();
      _span = _buildSpan(
        baseStyle,
        linkColor,
        expandStyle,
        widget.highlightExpandAffordance,
      );
      _builtHtml = widget.html;
      _builtSegments = widget.segments;
      _builtStyle = baseStyle;
      _builtMaxLines = widget.maxLines;
      _builtLinkColor = linkColor;
      _builtExpandStyle = expandStyle;
      _builtTappable = tappable;
      _builtHasExpandTap = hasExpandTap;
      _builtHighlightExpandAffordance = widget.highlightExpandAffordance;
    }
    return Text.rich(
      _span!,
      maxLines: widget.maxLines,
      overflow: TextOverflow.ellipsis,
      textAlign: widget.textAlign,
      style: baseStyle,
    );
  }
}
