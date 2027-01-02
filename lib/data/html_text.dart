/// 微博正文是 HTML：`<a href>` 是链接，`<img alt="[可爱]">` 是表情，其余标签只影响排版。
/// 这里把它拆成「文本 / 链接 / 表情」三种片段，供纯文本摘要与富文本渲染共用。
library;

import 'dart:collection';

import 'links.dart';
import 'super_topic_id.dart';
import 'weibo_emoji_urls.dart';

sealed class WeiboSegment {
  const WeiboSegment();
}

class WeiboTextSegment extends WeiboSegment {
  const WeiboTextSegment(this.text);

  final String text;
}

class WeiboLinkSegment extends WeiboSegment {
  const WeiboLinkSegment({
    required this.text,
    required this.url,
    this.isSuperTopic = false,
  });

  final String text;
  final String url;

  /// 是否指向超话容器（`100808` + 32 位十六进制）。
  final bool isSuperTopic;
}

class WeiboEmojiSegment extends WeiboSegment {
  const WeiboEmojiSegment({required this.alt, required this.url});

  final String alt;
  final String url;
}

/// 转发链各层之间的段间距：纯文本等价两个换行，渲染时可单独缩小空行行高。
/// 只携带普通换行符，文本选择与复制不会带入占位或控制字符。
class WeiboParagraphBreakSegment extends WeiboTextSegment {
  const WeiboParagraphBreakSegment() : super(weiboParagraphBreakText);
}

/// [WeiboParagraphBreakSegment] 对应的纯文本内容。
const weiboParagraphBreakText = '\n\n';

final _token = RegExp(
  r'''<a\b([^>]*)>([\s\S]*?)</a>|<img\b([^>]*)>|</?([a-zA-Z][\w-]*)\b[^>]*>''',
  caseSensitive: false,
);
final _tag = RegExp(r'<[^>]*>');
// 微博真实接口里的 `<a href='/n/昵称'>`、`<img src='...'>` 大量使用单引号，
// 必须同时兼容双引号、单引号与无引号属性，否则转发链里的 @ 全部变成死文本。
final _attr = RegExp(
  r'''([\w-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))''',
);
final _numericEntity = RegExp(r'&#(\d+);');
final _hexEntity = RegExp(r'&#[xX]([0-9a-fA-F]+);');
final _doubleEncodedNumeric = RegExp(r'&amp;#(\d+);');
final _namedEntity = RegExp(r'&(\w+);');
final _trailingLineSpaces = RegExp(r'[ \t]+\n');
final _excessNewlines = RegExp(r'\n{3,}');
final _trailingParagraphWhitespace = RegExp(r'[ \t\n]+$');
final _urlSchemePrefix = RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*:$');

const _parseCacheCapacity = 512;
final LinkedHashMap<String, List<WeiboSegment>> _parseCache =
    LinkedHashMap<String, List<WeiboSegment>>();

/// 已知表情短语与图片地址。内置全量默认表，解析时遇到真实接口里的表情图也会补充。
final Map<String, String> _emojiUrlByPhrase = {
  for (final entry in weiboEmojiUrls.entries)
    entry.key: _canonicalEmojiUrl(entry.value),
};
final Map<String, String> _emojiPhraseByUrl = {
  for (final entry in weiboEmojiUrls.entries)
    _canonicalEmojiUrl(entry.value): entry.key,
};
final _emojiBracketToken = RegExp(r'\[[^\[\]\n]{1,16}\]');

/// 把接口返回的表情表/已见过的表情图注册进解析表，后续纯文本 `[短语]` 或
/// 缺少 src 的 `<img alt="[短语]">` 也能还原成表情图。
void registerWeiboEmojiUrls(Map<String, String> urls) {
  var changed = false;
  for (final entry in urls.entries) {
    if (_registerEmojiEntry(entry.key, entry.value)) changed = true;
  }
  if (changed) _parseCache.clear();
}

bool _registerEmojiEntry(String rawPhrase, String rawUrl) {
  final phrase = _cleanText(rawPhrase).trim();
  final url = _canonicalEmojiUrl(_cleanText(rawUrl).trim());
  if (phrase.isEmpty || url.isEmpty) return false;
  final oldUrl = _emojiUrlByPhrase[phrase];
  final oldPhrase = _emojiPhraseByUrl[url];
  if (oldUrl == url && oldPhrase == phrase) return false;
  if (oldUrl != null && oldUrl != url) {
    if (_emojiPhraseByUrl[oldUrl] == phrase) _emojiPhraseByUrl.remove(oldUrl);
  }
  _emojiUrlByPhrase[phrase] = url;
  _emojiPhraseByUrl.putIfAbsent(url, () => phrase);
  return true;
}

const _namedEntities = <String, String>{
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'nbsp': '\u00A0',
  'hellip': '…',
  'mdash': '—',
  'ndash': '–',
  'ldquo': '“',
  'rdquo': '”',
  'lsquo': '‘',
  'rsquo': '’',
  'middot': '·',
};

/// 微博偶尔把数字实体重复转义（`&amp;#10;`），先一层层剥掉，换行和文字才不会被当成字面量。
String normalizeWeiboHtml(String html) {
  if (!html.contains('&amp;#')) return html;
  var normalized = html;
  for (var i = 0; i < 4; i++) {
    final next = normalized.replaceAllMapped(
      _doubleEncodedNumeric,
      (m) => '&#${m[1]};',
    );
    if (next == normalized) break;
    normalized = next;
  }
  return normalized;
}

String decodeHtmlEntities(String input) {
  if (!input.contains('&')) return input;
  var out = input.replaceAllMapped(_numericEntity, (m) {
    final code = int.tryParse(m[1]!);
    if (code == null || code <= 0 || code > 0x10FFFF) return m[0]!;
    return String.fromCharCode(code);
  });
  out = out.replaceAllMapped(_hexEntity, (m) {
    final code = int.tryParse(m[1]!, radix: 16);
    if (code == null || code <= 0 || code > 0x10FFFF) return m[0]!;
    return String.fromCharCode(code);
  });
  return out.replaceAllMapped(
    _namedEntity,
    (m) => _namedEntities[m[1]!.toLowerCase()] ?? m[0]!,
  );
}

String _cleanText(String text) {
  return decodeHtmlEntities(text)
      .replaceAll('\uFFFC', '')
      .replaceAll('\u200B', '')
      .replaceAll('\uFEFF', '')
      .replaceAll('\u00A0', ' ');
}

Map<String, String> _attributesOf(String source) {
  final out = <String, String>{};
  for (final match in _attr.allMatches(source)) {
    out[match[1]!.toLowerCase()] = match[2] ?? match[3] ?? match[4] ?? '';
  }
  return out;
}

String _absoluteImageUrl(String url) {
  final trimmed = decodeHtmlEntities(url).trim();
  if (trimmed.startsWith('//')) return 'https:$trimmed';
  if (trimmed.startsWith('http')) return trimmed;
  if (trimmed.isEmpty) return '';
  return 'https://wx1.sinaimg.cn/thumb150/$trimmed';
}

String _canonicalEmojiUrl(String url) {
  final trimmed = url.trim();
  if (trimmed.startsWith('//')) return 'https:$trimmed';
  if (trimmed.startsWith('http://')) {
    return 'https://${trimmed.substring('http://'.length)}';
  }
  return trimmed;
}

bool _isEmojiImageUrl(String url) {
  final lower = url.toLowerCase();
  return lower.contains('face.t.sinajs.cn') ||
      lower.contains('face.sinaimg.cn') ||
      lower.contains('/expression/') ||
      lower.contains('/emoticon/');
}

String? _emojiPhraseFromAttr(String raw) {
  final text = _cleanText(raw).trim();
  if (text.isEmpty) return null;
  if (text.length >= 3 && text.startsWith('[') && text.endsWith(']')) {
    return text;
  }
  final bracketed = '[$text]';
  if (_emojiUrlByPhrase.containsKey(bracketed)) return bracketed;
  return null;
}

final _emailLead = RegExp(r'[A-Za-z0-9._%+-]$');

/// HTML → 片段列表。链接里嵌套的标签会被压平成文字，链接本身保留可点。
List<WeiboSegment> parseWeiboHtml(String html) {
  if (html.isEmpty) return const [];
  final cached = _parseCache.remove(html);
  if (cached != null) {
    _parseCache[html] = cached;
    return cached;
  }
  final source = normalizeWeiboHtml(html);
  final segments = <WeiboSegment>[];
  final buffer = StringBuffer();
  var cursor = 0;

  void appendPlainWithMentions(String text) {
    if (!text.contains('@')) {
      segments.add(WeiboTextSegment(text));
      return;
    }
    var pos = 0;
    for (final match in weiboMentionPattern.allMatches(text)) {
      if (match.start > 0 &&
          _emailLead.hasMatch(text.substring(match.start - 1, match.start))) {
        continue;
      }
      final name = match[1]!;
      if (match.start > pos) {
        segments.add(WeiboTextSegment(text.substring(pos, match.start)));
      }
      segments.add(WeiboLinkSegment(text: '@$name', url: '/n/$name'));
      pos = match.end;
    }
    if (pos < text.length) {
      segments.add(WeiboTextSegment(text.substring(pos)));
    }
  }

  void appendPlainWithMentionsAndEmoji(String text) {
    if (text.isEmpty) return;
    var cursor = 0;
    for (final match in _emojiBracketToken.allMatches(text)) {
      final token = match.group(0)!;
      final url = _emojiUrlByPhrase[token];
      if (url == null || url.isEmpty) continue;
      if (match.start > cursor) {
        appendPlainWithMentions(text.substring(cursor, match.start));
      }
      segments.add(WeiboEmojiSegment(alt: token, url: url));
      cursor = match.end;
    }
    if (cursor < text.length) {
      appendPlainWithMentions(text.substring(cursor));
    }
  }

  void flush() {
    if (buffer.isEmpty) return;
    final text = _cleanText(buffer.toString());
    buffer.clear();
    if (text.isEmpty) return;
    appendPlainWithMentionsAndEmoji(text);
  }

  for (final match in _token.allMatches(source)) {
    if (match.start > cursor) {
      buffer.write(source.substring(cursor, match.start));
    }
    cursor = match.end;
    final anchorAttrs = match[1];
    final anchorBody = match[2];
    final imageAttrs = match[3];
    if (anchorAttrs != null && anchorBody != null) {
      flush();
      final url = decodeHtmlEntities(_attributesOf(anchorAttrs)['href'] ?? '')
          .trim();
      final text = _cleanText(anchorBody.replaceAll(_tag, '')).trim();
      if (text.isEmpty) continue;
      if (url.isEmpty) {
        if (text.startsWith('@') && text.length > 1) {
          final mentionName = text.substring(1).trim();
          segments.add(WeiboLinkSegment(text: text, url: '/n/$mentionName'));
        } else {
          appendPlainWithMentionsAndEmoji(text);
        }
      } else {
        final unwrapped = unwrapSinaUrl(url) ?? url;
        final resolved = resolveWeiboLink(unwrapped) ?? unwrapped;
        final isSuper = superTopicId(resolved) != null;
        segments.add(
          WeiboLinkSegment(text: text, url: url, isSuperTopic: isSuper),
        );
      }
      continue;
    }
    if (imageAttrs != null) {
      flush();
      final attrs = _attributesOf(imageAttrs);
      final rawAlt = _cleanText(attrs['alt'] ?? '').trim();
      final rawTitle = _cleanText(attrs['title'] ?? '').trim();
      var rawSrc = attrs['src'] ?? '';
      if (rawSrc.trim().isEmpty) rawSrc = attrs['data-src'] ?? '';
      if (rawSrc.trim().isEmpty) rawSrc = attrs['data-original'] ?? '';
      final srcUrl = _absoluteImageUrl(rawSrc);
      final canonicalSrc = _canonicalEmojiUrl(srcUrl);
      var phrase =
          _emojiPhraseFromAttr(rawAlt) ?? _emojiPhraseFromAttr(rawTitle);
      phrase ??= canonicalSrc.isEmpty ? null : _emojiPhraseByUrl[canonicalSrc];
      final resolvedUrl = srcUrl.isNotEmpty
          ? srcUrl
          : (phrase == null ? '' : _emojiUrlByPhrase[phrase] ?? '');
      final looksEmoji = _isEmojiImageUrl(canonicalSrc);
      if (phrase != null && resolvedUrl.isNotEmpty) {
        if (_registerEmojiEntry(phrase, resolvedUrl)) _parseCache.clear();
        segments.add(WeiboEmojiSegment(alt: phrase, url: resolvedUrl));
      } else if (looksEmoji && resolvedUrl.isNotEmpty) {
        final alt = rawAlt.isNotEmpty ? rawAlt : rawTitle;
        if (alt.isNotEmpty) {
          if (_registerEmojiEntry(alt, resolvedUrl)) _parseCache.clear();
        }
        segments.add(WeiboEmojiSegment(alt: alt, url: resolvedUrl));
      } else if (rawAlt.isNotEmpty && resolvedUrl.isNotEmpty) {
        // 兼容旧行为：普通内联图只要带 alt 仍按表情图渲染。
        segments.add(WeiboEmojiSegment(alt: rawAlt, url: resolvedUrl));
      } else if (phrase != null) {
        segments.add(WeiboTextSegment(phrase));
      } else if (rawAlt.isNotEmpty) {
        segments.add(WeiboTextSegment(rawAlt));
      }
      continue;
    }
    final name = (match[4] ?? '').toLowerCase();
    // 段落只在闭合处换行：`<p>` 与 `</p>` 都换会多出一行空行。
    if (name == 'br' || (name == 'p' && match[0]!.startsWith('</'))) {
      buffer.write('\n');
    }
  }
  if (cursor < source.length) {
    buffer.write(source.substring(cursor));
  }
  flush();
  final result = List<WeiboSegment>.unmodifiable(segments);
  if (_parseCache.length >= _parseCacheCapacity) {
    _parseCache.remove(_parseCache.keys.first);
  }
  _parseCache[html] = result;
  return result;
}

/// 正文里「查看图片 / 查看大图 / 查看原图」这类链接文字。
const viewImageLinkLabels = {'查看图片', '查看大图', '查看原图'};

bool isViewImageLinkText(String text) =>
    viewImageLinkLabels.contains(text.trim());

/// 解出「查看图片」链接指向的图片直链；解不出返回 null。
String? viewImageLinkTarget(String url) {
  final resolved = unwrapSinaUrl(url) ?? url;
  final trimmed = resolved.trim();
  if (!isImageLink(trimmed)) return null;
  return trimmed;
}

/// 接口截断长微博末尾自带的展开链接文字。
const weiboExpandLinkLabels = {'展开', '全文', '展开全文'};

bool isWeiboExpandLinkText(String text) =>
    weiboExpandLinkLabels.contains(text.trim());

/// 是否接口截断长微博末尾自带的「展开 / 全文」链接。
/// 除了 extend/longtext 接口链接，也识别文案是展开入口、目标为单条微博详情页的链接。
bool isWeiboExpandLinkSegment(WeiboLinkSegment segment) =>
    isWeiboExpandLinkText(segment.text) &&
    (isWeiboExpandLinkUrl(segment.url) ||
        weiboExpandEntryStatusId(segment.url) != null);

/// 展开入口统一显示的文案，与行数折叠按钮的「展开全文」保持一致。
///
/// 仅用于显示层：已是「展开全文」时原样返回（保留可能存在的空白），
/// 不认识的文本也原样返回，避免把普通正文误改。
String weiboExpandAffordanceDisplayText(String text) {
  final trimmed = text.trim();
  if (!weiboExpandLinkLabels.contains(trimmed)) return text;
  if (trimmed == '展开全文') return text;
  return '展开全文';
}

final _trailingExpandLabel = RegExp(r'(展开全文|展开|全文)\s*$');

bool _isExpandAffordanceBoundary(int code) {
  return code == 0x20 ||
      code == 0x09 ||
      code == 0x0A ||
      code == 0x0D ||
      code == 0x2026 || // …
      code == 0x2E || // .
      code == 0x3002 || // 。
      code == 0xFF0C || // ，
      code == 0x2C || // ,
      code == 0xFF1B || // ；
      code == 0x3B || // ;
      code == 0xFF1A || // ：
      code == 0x3A || // :
      code == 0xFF01 || // ！
      code == 0x21 || // !
      code == 0xFF1F || // ？
      code == 0x3F || // ?
      code == 0x3001 || // 、
      code == 0x29 || // )
      code == 0xFF09 || // ）
      code == 0x5D || // ]
      code == 0x3011 || // 】
      code == 0x7E || // ~
      code == 0xFF5E; // ～
}

/// 截断长微博末尾以纯文本形式出现的「展开 / 全文」字样。
///
/// 只认正文末尾且前面是空白 / 标点 / 省略号的标签，避免把正文里正常出现的
/// 「展开」二字（例如「欢迎展开」）误判成展开链接。
({String body, String suffix}) splitTrailingExpandAffordance(String text) {
  final match = _trailingExpandLabel.firstMatch(text);
  if (match == null) return (body: text, suffix: '');
  final start = match.start;
  if (start > 0 && !_isExpandAffordanceBoundary(text.codeUnitAt(start - 1))) {
    return (body: text, suffix: '');
  }
  return (body: text.substring(0, start), suffix: text.substring(start));
}

RegExp _trailingWsPattern() => RegExp(r'\s+$');
RegExp _leadingWsPattern() => RegExp(r'^\s+');

/// 从正文片段里抽出「查看图片」类链接，返回去掉这些链接后的片段和图片直链。
/// 解不出图片直链的链接保持原样留在正文里；删掉链接后收拾相邻空白，避免末尾
/// 留 trailing 空格或把两侧英文单词粘连。
({List<WeiboSegment> segments, List<String> imageUrls}) extractViewImageLinks(
  List<WeiboSegment> segments,
) {
  if (segments.isEmpty) {
    return (segments: segments, imageUrls: const <String>[]);
  }
  final trailingWs = _trailingWsPattern();
  final leadingWs = _leadingWsPattern();
  final merged = <WeiboSegment>[];
  final urls = <String>[];
  final seen = <String>{};
  var removedAny = false;
  // 删掉链接后留下的缺口：下次遇到文本时收拾两侧空白，避免留下双空格或粘连单词。
  var gap = false;

  void appendText(String text) {
    if (text.isEmpty) return;
    if (merged.isNotEmpty && merged.last is WeiboTextSegment) {
      final prev = (merged.removeLast() as WeiboTextSegment).text;
      if (gap) {
        final leftTrail = trailingWs.firstMatch(prev)?.group(0) ?? '';
        final rightLead = leadingWs.firstMatch(text)?.group(0) ?? '';
        final boundary = '$leftTrail$rightLead';
        final left = prev.replaceFirst(trailingWs, '');
        final right = text.replaceFirst(leadingWs, '');
        if (boundary.isNotEmpty) {
          final sep = boundary.contains('\n') ? '\n' : ' ';
          merged.add(WeiboTextSegment('$left$sep$right'));
        } else if (RegExp(r'[A-Za-z0-9]$').hasMatch(left) &&
            RegExp(r'^[A-Za-z0-9]').hasMatch(right)) {
          // 两侧都是英文单词字符时补一个空格，中文直接相接保持自然。
          merged.add(WeiboTextSegment('$left $right'));
        } else {
          merged.add(WeiboTextSegment('$left$right'));
        }
        gap = false;
      } else {
        merged.add(WeiboTextSegment('$prev$text'));
      }
      return;
    }
    var value = text;
    if (gap) {
      value = value.replaceFirst(leadingWs, '');
      gap = false;
    }
    if (value.isNotEmpty) merged.add(WeiboTextSegment(value));
  }

  for (final seg in segments) {
    if (seg is WeiboLinkSegment && isViewImageLinkText(seg.text)) {
      final target = viewImageLinkTarget(seg.url);
      if (target != null) {
        removedAny = true;
        if (seen.add(target)) urls.add(target);
        gap = true;
        continue;
      }
    }
    if (seg is WeiboTextSegment) {
      appendText(seg.text);
      continue;
    }
    if (gap) {
      if (merged.isNotEmpty && merged.last is WeiboTextSegment) {
        final prev = (merged.removeLast() as WeiboTextSegment).text;
        final trimmed = prev.replaceFirst(trailingWs, '');
        if (trimmed.isNotEmpty) merged.add(WeiboTextSegment(trimmed));
      }
      gap = false;
    }
    merged.add(seg);
  }
  if (!removedAny) {
    return (segments: segments, imageUrls: const <String>[]);
  }
  if (merged.isNotEmpty && merged.last is WeiboTextSegment) {
    final last = (merged.removeLast() as WeiboTextSegment).text;
    final trimmed = last.replaceFirst(trailingWs, '');
    if (trimmed.isNotEmpty) merged.add(WeiboTextSegment(trimmed));
  }
  return (
    segments: List<WeiboSegment>.unmodifiable(merged),
    imageUrls: List<String>.unmodifiable(urls),
  );
}

bool _isRepostMentionSegment(WeiboSegment segment) =>
    segment is WeiboLinkSegment && segment.text.trimLeft().startsWith('@');

/// `//` 是否真的是转发引用标记：排除 `https://` 这类 URL 里的双斜杠。
bool _isRepostMarkerAt(String text, int index) {
  if (index < 0 || index + 1 >= text.length) return false;
  var tokenStart = index;
  while (tokenStart > 0) {
    final c = text.codeUnitAt(tokenStart - 1);
    if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D) break;
    tokenStart--;
  }
  final prefix = text.substring(tokenStart, index);
  if (prefix.contains('://')) return false;
  // `@作者://@下一层` 的冒号是转发层分隔符（含全角 `：` 与冒号后空格），
  // 不能一律当成 URL；只有 `http:` 这类协议前缀才排除。
  if (_urlSchemePrefix.hasMatch(prefix)) return false;
  return true;
}

List<int> _repostMarkerIndices(String text, {required bool followedByMention}) {
  if (!text.contains('//')) return const [];
  final markers = <int>[];
  for (var i = 0; i + 1 < text.length; i++) {
    if (text.codeUnitAt(i) != 0x2F || text.codeUnitAt(i + 1) != 0x2F) {
      continue;
    }
    final followedByAt = i + 2 < text.length && text.codeUnitAt(i + 2) == 0x40;
    final trailingBeforeMentionLink = followedByMention && i == text.length - 2;
    if (!followedByAt && !trailingBeforeMentionLink) continue;
    if (!_isRepostMarkerAt(text, i)) continue;
    markers.add(i);
  }
  return markers;
}

/// 把正文里每个 `//@某人` 引用段挪到新行开头并去掉 `//`，只留 `@某人` 开头；
/// 段落之间（含正文与第一层引用之间）插入 [WeiboParagraphBreakSegment] 控制间距。
/// 只动纯文本片段与 `@` 链接前的 `//`，不改 `@` 链接本身、表情、话题与其它链接。
/// 开头不产生空行，已有空行不重复叠加；URL 里的 `//` 与普通 `//` 不误伤。
List<WeiboSegment> applyRepostChainLineBreaks(List<WeiboSegment> segments) {
  if (segments.isEmpty) return segments;
  final out = <WeiboSegment>[];
  var changed = false;
  var hasContent = false;

  void appendParagraphBreak() {
    while (out.isNotEmpty) {
      final last = out.last;
      if (last is WeiboParagraphBreakSegment) break;
      if (last is! WeiboTextSegment) break;
      final trimmed = last.text.replaceFirst(_trailingParagraphWhitespace, '');
      if (trimmed.isEmpty) {
        out.removeLast();
        continue;
      }
      if (trimmed != last.text) {
        out[out.length - 1] = WeiboTextSegment(trimmed);
      }
      break;
    }
    if (out.isEmpty || out.last is WeiboParagraphBreakSegment) return;
    out.add(const WeiboParagraphBreakSegment());
  }

  for (var i = 0; i < segments.length; i++) {
    final segment = segments[i];
    final next = i + 1 < segments.length ? segments[i + 1] : null;
    if (segment is! WeiboTextSegment) {
      out.add(segment);
      hasContent = true;
      continue;
    }
    final markers = _repostMarkerIndices(
      segment.text,
      followedByMention: next != null && _isRepostMentionSegment(next),
    );
    if (markers.isEmpty) {
      if (segment.text.isNotEmpty) {
        out.add(segment);
        hasContent = true;
      }
      continue;
    }
    changed = true;
    var cursor = 0;
    for (final index in markers) {
      if (index < cursor) continue;
      final chunk = segment.text.substring(cursor, index);
      final trimmed = chunk.replaceFirst(_trailingParagraphWhitespace, '');
      final hasContentBeforeMarker = hasContent || trimmed.trim().isNotEmpty;
      if (hasContentBeforeMarker) {
        if (trimmed.isNotEmpty) {
          out.add(WeiboTextSegment(trimmed));
          hasContent = true;
        }
        appendParagraphBreak();
      } else if (chunk.isNotEmpty) {
        out.add(WeiboTextSegment(chunk));
        if (chunk.trim().isNotEmpty) hasContent = true;
      }
      cursor = index + 2;
    }
    final remainder = segment.text.substring(cursor);
    if (remainder.isNotEmpty) {
      out.add(WeiboTextSegment(remainder));
      if (remainder.trim().isNotEmpty) hasContent = true;
    }
  }
  return changed ? List<WeiboSegment>.unmodifiable(out) : segments;
}

/// 正文里可懒拉全文的截断层 id：来自 `statuses/extend?id=...` /
/// `statuses/longtext?id=...` 链接里的 status id，或展开文案链接指向的微博详情 id。
/// 纯文本「展开全文」没有对应 id，不会出现在结果里，保持原样交给详情页。
List<String> fetchableExpandLayerIds(List<WeiboSegment> segments) {
  if (segments.isEmpty) return const [];
  final ids = <String>[];
  final seen = <String>{};
  for (final seg in segments) {
    if (seg is! WeiboLinkSegment || !isWeiboExpandLinkSegment(seg)) continue;
    final id = weiboExpandEntryStatusId(seg.url);
    if (id != null && seen.add(id)) ids.add(id);
  }
  return List<String>.unmodifiable(ids);
}

bool _isExpandLayerWhitespace(int code) =>
    code == 0x20 ||
    code == 0x09 ||
    code == 0x0A ||
    code == 0x0D ||
    code == 0xA0;

({int index, int offset}) _skipExpandLayerWhitespace(
  List<WeiboSegment> segments,
  int index,
  int offset,
) {
  while (index < segments.length) {
    final seg = segments[index];
    if (seg is WeiboParagraphBreakSegment) {
      index++;
      offset = 0;
      continue;
    }
    if (seg is WeiboTextSegment) {
      final text = seg.text;
      var next = offset.clamp(0, text.length);
      while (next < text.length &&
          _isExpandLayerWhitespace(text.codeUnitAt(next))) {
        next++;
      }
      if (next < text.length) return (index: index, offset: next);
      index++;
      offset = 0;
      continue;
    }
    if (seg is WeiboLinkSegment) {
      if (offset < seg.text.length) return (index: index, offset: offset);
      index++;
      offset = 0;
      continue;
    }
    return (index: index, offset: offset);
  }
  return (index: segments.length, offset: 0);
}

bool _expandLayerStartsWithMention(
  List<WeiboSegment> segments,
  ({int index, int offset}) start,
) {
  if (start.index >= segments.length) return false;
  final seg = segments[start.index];
  if (seg is WeiboParagraphBreakSegment) return false;
  if (seg is WeiboLinkSegment) {
    final rest = seg.text.substring(start.offset.clamp(0, seg.text.length));
    return rest.trimLeft().startsWith('@');
  }
  if (seg is WeiboTextSegment) {
    final rest = seg.text.substring(start.offset.clamp(0, seg.text.length));
    return rest.trimLeft().startsWith('@');
  }
  return false;
}

({int index, int offset}) _layerStartBefore(
  List<WeiboSegment> segments,
  int expandIndex,
) {
  for (var j = expandIndex - 1; j >= 0; j--) {
    final seg = segments[j];
    if (seg is! WeiboTextSegment || seg is WeiboParagraphBreakSegment) continue;
    final next = j + 1 < segments.length ? segments[j + 1] : null;
    final markers = _repostMarkerIndices(
      seg.text,
      followedByMention: next != null && _isRepostMentionSegment(next),
    );
    if (markers.isEmpty) continue;
    final pos = markers.last + 2;
    if (pos >= seg.text.length) return (index: j + 1, offset: 0);
    return (index: j, offset: pos);
  }
  return (index: 0, offset: 0);
}

({int index, int offset})? _findLayerAuthorColon(
  List<WeiboSegment> segments,
  ({int index, int offset}) start,
) {
  var index = start.index;
  var offset = start.offset;
  var scanned = 0;
  while (index < segments.length && scanned < 80) {
    final seg = segments[index];
    if (seg is WeiboParagraphBreakSegment) return null;
    if (seg is WeiboLinkSegment) {
      if (offset < seg.text.length) {
        scanned += seg.text.length - offset;
      }
      index++;
      offset = 0;
      continue;
    }
    if (seg is WeiboTextSegment) {
      final text = seg.text;
      for (var i = offset; i < text.length && scanned < 80; i++, scanned++) {
        final code = text.codeUnitAt(i);
        if (code == 0x0A || code == 0x0D) return null;
        if (code == 0x3A || code == 0xFF1A) {
          return (index: index, offset: i + 1);
        }
        if (code == 0x2F &&
            i + 1 < text.length &&
            text.codeUnitAt(i + 1) == 0x2F) {
          return null;
        }
      }
      index++;
      offset = 0;
      continue;
    }
    return null;
  }
  return null;
}

({int index, int offset}) _expandLayerBodyStart(
  List<WeiboSegment> segments,
  int expandIndex,
) {
  final layerStart = _layerStartBefore(segments, expandIndex);
  final contentStart = _skipExpandLayerWhitespace(
    segments,
    layerStart.index,
    layerStart.offset,
  );
  if (!_expandLayerStartsWithMention(segments, contentStart)) {
    return layerStart;
  }
  // `//@作者:正文`：保留 `@作者:` 前缀，只替换后面的截断正文。
  return _findLayerAuthorColon(segments, contentStart) ?? layerStart;
}

List<WeiboSegment> _replaceExpandLayerRange(
  List<WeiboSegment> segments,
  ({int index, int offset}) start,
  int endIndexInclusive,
  List<WeiboSegment> replacement,
) {
  final out = <WeiboSegment>[];
  for (var j = 0; j < start.index && j < segments.length; j++) {
    out.add(segments[j]);
  }
  if (start.index < segments.length && start.offset > 0) {
    final seg = segments[start.index];
    if (seg is WeiboTextSegment) {
      final prefix = seg.text.substring(
        0,
        start.offset.clamp(0, seg.text.length),
      );
      if (prefix.isNotEmpty) out.add(WeiboTextSegment(prefix));
    }
  }
  out.addAll(replacement);
  for (var j = endIndexInclusive + 1; j < segments.length; j++) {
    out.add(segments[j]);
  }
  return out;
}

/// 把正文里带 status id 的截断层替换成懒拉回来的全文片段。
///
/// 只替换 `statuses/extend?id=...` / `statuses/longtext?id=...` 链接所在的
/// 那一层正文（保留转发链里的 `@作者:` 前缀）；没有 id 的纯文本截断层不动。
List<WeiboSegment> replaceExpandLayersWithLongText(
  List<WeiboSegment> segments,
  Map<String, String> longHtmlById,
) {
  if (segments.isEmpty || longHtmlById.isEmpty) return segments;
  final targets = <({int index, String id, String content})>[];
  for (var i = 0; i < segments.length; i++) {
    final seg = segments[i];
    if (seg is! WeiboLinkSegment || !isWeiboExpandLinkSegment(seg)) continue;
    final id = weiboExpandEntryStatusId(seg.url);
    if (id == null) continue;
    final content = longHtmlById[id];
    if (content == null || content.trim().isEmpty) continue;
    targets.add((index: i, id: id, content: content));
  }
  if (targets.isEmpty) return segments;
  var out = segments;
  for (var t = targets.length - 1; t >= 0; t--) {
    final target = targets[t];
    if (target.index >= out.length) continue;
    final seg = out[target.index];
    if (seg is! WeiboLinkSegment || !isWeiboExpandLinkSegment(seg)) continue;
    if (weiboExpandEntryStatusId(seg.url) != target.id) continue;
    final bodyStart = _expandLayerBodyStart(out, target.index);
    final replacement = parseWeiboHtml(target.content);
    out = _replaceExpandLayerRange(out, bodyStart, target.index, replacement);
  }
  return List<WeiboSegment>.unmodifiable(out);
}

/// 将正文首尾连续的超话链接从片段列表中剥离出来（保留正文中间语义相关的超话提及）。
///
/// 严格依赖 [WeiboLinkSegment.isSuperTopic]（即 `100808` + 32 位十六进制容器校验），
/// 不会误伤普通 `#话题#`、`@用户` 或外链。
({
  List<WeiboSegment> segments,
  List<({String containerId, String title, String url})> superTopics,
})
splitEdgeSuperTopics(String html) {
  final source = parseWeiboHtml(html);
  if (source.isEmpty) {
    return (
      segments: const <WeiboSegment>[],
      superTopics: const <({String containerId, String title, String url})>[],
    );
  }

  String? topicIdOf(WeiboSegment seg) {
    if (seg is! WeiboLinkSegment || !seg.isSuperTopic) return null;
    final unwrapped = unwrapSinaUrl(seg.url) ?? seg.url;
    final resolved = resolveWeiboLink(unwrapped) ?? unwrapped;
    return superTopicId(resolved);
  }

  bool isBlank(WeiboSegment seg) =>
      seg is WeiboTextSegment && seg.text.trim().isEmpty;

  String cleanTopicTitle(String raw) =>
      raw.replaceAll(RegExp(r'^#+|#+$'), '').replaceAll('\u00a0', ' ').trim();

  final extracted = <({String containerId, String title, String url})>[];
  final seen = <String>{};
  void collect(WeiboLinkSegment seg, String cid) {
    final title = cleanTopicTitle(seg.text);
    if (title.isEmpty || !seen.add(cid)) return;
    extracted.add((containerId: cid, title: title, url: seg.url));
  }

  // 剥离开头连续的超话链接（以及它们之间的纯空白）。
  var start = 0;
  var consumedStartTopic = false;
  while (start < source.length) {
    var cursor = start;
    while (cursor < source.length && isBlank(source[cursor])) {
      cursor++;
    }
    if (cursor >= source.length) break;
    final cid = topicIdOf(source[cursor]);
    if (cid == null) break;
    collect(source[cursor] as WeiboLinkSegment, cid);
    start = cursor + 1;
    consumedStartTopic = true;
  }

  // 剥离结尾连续的超话链接（以及它们之间的纯空白）。
  var end = source.length;
  var consumedEndTopic = false;
  while (end > start) {
    var cursor = end - 1;
    while (cursor >= start && isBlank(source[cursor])) {
      cursor--;
    }
    if (cursor < start) break;
    final cid = topicIdOf(source[cursor]);
    if (cid == null) break;
    collect(source[cursor] as WeiboLinkSegment, cid);
    end = cursor;
    consumedEndTopic = true;
  }

  if (extracted.isEmpty) {
    return (
      segments: source,
      superTopics: const <({String containerId, String title, String url})>[],
    );
  }

  final body = source.sublist(start, end).toList();
  // 去掉因剥离首尾超话而遗留的多余前导/尾随空白或换行。
  if (consumedStartTopic) {
    while (body.isNotEmpty && isBlank(body.first)) {
      body.removeAt(0);
    }
    if (body.isNotEmpty && body.first is WeiboTextSegment) {
      final trimmed = (body.first as WeiboTextSegment).text.trimLeft();
      if (trimmed.isEmpty) {
        body.removeAt(0);
      } else {
        body[0] = WeiboTextSegment(trimmed);
      }
    }
  }
  if (consumedEndTopic) {
    while (body.isNotEmpty && isBlank(body.last)) {
      body.removeLast();
    }
    if (body.isNotEmpty && body.last is WeiboTextSegment) {
      final trimmed = (body.last as WeiboTextSegment).text.trimRight();
      if (trimmed.isEmpty) {
        body.removeLast();
      } else {
        body[body.length - 1] = WeiboTextSegment(trimmed);
      }
    }
  }

  return (
    segments: List<WeiboSegment>.unmodifiable(body),
    superTopics:
        List<({String containerId, String title, String url})>.unmodifiable(
          extracted,
        ),
  );
}

/// 纯文本：链接只留文字，表情留 alt。
String stripHtml(String? html) {
  if (html == null || html.trim().isEmpty) return '';
  return parseWeiboHtml(html)
      .map(
        (segment) => switch (segment) {
          WeiboTextSegment(:final text) => text,
          WeiboLinkSegment(:final text) => text,
          WeiboEmojiSegment(:final alt) => alt,
        },
      )
      .join()
      .replaceAll(_trailingLineSpaces, '\n')
      .replaceAll(_excessNewlines, '\n\n')
      .trim();
}

/// 私信正文里的 emoji 是 `<img alt="[可爱]">`，纯文本要换成 alt 文本而不是占位符。
String chatPlainText(String? html) => stripHtml(html);

/// 正文里 `#话题#` 与 `@昵称` 的提取，用于发布前的联想与高亮。
final weiboTopicPattern = RegExp(r'#([^#\s]{1,40})#');
final weiboMentionPattern = RegExp(r'@([\u4e00-\u9fa5\w\-·]{1,30})');
