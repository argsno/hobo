/// 屏蔽与白名单规则体系：关键词 / 正则 / 用户（优先 UID）/ 话题，白名单优先放行。
///
/// 规则模型与匹配语义对齐 TiebaFrosted v1.6.0，持久化在 `Store` 的 `blocks.json`。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'models.dart';
import 'settings.dart';
import 'store.dart';

enum BlockRuleType {
  keyword('关键词'),
  user('用户'),
  topic('话题'),
  source('来源小尾巴'),
  noRetweetUser('不看转发');

  const BlockRuleType(this.label);

  final String label;

  static BlockRuleType fromIndex(int index) =>
      values[index.clamp(0, values.length - 1)];

  static BlockRuleType fromName(String? raw) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return keyword;
  }
}

/// 命中黑名单规则后的处理动作（对标 YAWF 过滤动作）。
enum BlockAction {
  hide('彻底隐藏'),
  collapse('折叠提示'),
  highlight('高亮标记');

  const BlockAction(this.label);

  final String label;

  static BlockAction fromName(String? raw) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return hide;
  }
}

class BlockRule {
  const BlockRule({
    this.id = 0,
    required this.type,
    required this.value,
    this.label = '',
    this.isRegex = false,
    this.isWhitelist = false,
    this.action = BlockAction.hide,
    this.createdAt = 0,
    this.hitCount = 0,
  });

  final int id;
  final BlockRuleType type;
  final String value;

  /// 规则展示别名（按 UID 屏蔽用户时记录当时昵称，便于列表中认出是谁）。
  final String label;
  final bool isRegex;
  final bool isWhitelist;

  /// 命中动作：隐藏 / 折叠成单行提示（可点开）/ 高亮标记。
  final BlockAction action;
  final int createdAt;

  /// 本机累计命中次数（仅统计黑名单/白名单生效时匹配到的不同条目）。
  final int hitCount;

  String get displayTitle => label.trim().isNotEmpty ? label.trim() : value;

  BlockRule copyWith({
    int? id,
    BlockRuleType? type,
    String? value,
    String? label,
    bool? isRegex,
    bool? isWhitelist,
    BlockAction? action,
    int? createdAt,
    int? hitCount,
  }) => BlockRule(
    id: id ?? this.id,
    type: type ?? this.type,
    value: value ?? this.value,
    label: label ?? this.label,
    isRegex: isRegex ?? this.isRegex,
    isWhitelist: isWhitelist ?? this.isWhitelist,
    action: action ?? this.action,
    createdAt: createdAt ?? this.createdAt,
    hitCount: hitCount ?? this.hitCount,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type.name,
    'value': value,
    if (label.isNotEmpty) 'label': label,
    if (isRegex) 'is_regex': true,
    if (isWhitelist) 'is_whitelist': true,
    if (action != BlockAction.hide) 'action': action.name,
    'created_at': createdAt,
    if (hitCount > 0) 'hit_count': hitCount,
  };

  factory BlockRule.fromJson(Map<String, dynamic> o) {
    final rawType = o['type'];
    final type = rawType is num
        ? BlockRuleType.fromIndex(rawType.toInt())
        : BlockRuleType.fromName(rawType?.toString());
    int asInt(Object? raw) {
      if (raw is num) return raw.toInt();
      return int.tryParse(raw?.toString() ?? '') ?? 0;
    }

    bool asBool(Object? raw) {
      if (raw is bool) return raw;
      if (raw is num) return raw != 0;
      return raw?.toString().toLowerCase() == 'true';
    }

    return BlockRule(
      id: asInt(o['id']),
      type: type,
      value: o['value']?.toString().trim() ?? '',
      label: o['label']?.toString().trim() ?? '',
      isRegex: asBool(o['is_regex']),
      isWhitelist: asBool(o['is_whitelist']),
      action: BlockAction.fromName(o['action']?.toString()),
      createdAt: asInt(o['created_at']),
      hitCount: asInt(o['hit_count']).clamp(0, 1 << 30),
    );
  }
}

/// 判定被转发的原微博是否属于「已删除 / 不可见」空转发。
bool looksLikeEmptyRetweet(Status status) {
  final rt = status.retweeted;
  if (rt == null) return false;
  final text = rt.plainText.trim();
  if (text.isEmpty && rt.media.isEmpty) return true;
  return text.contains('抱歉，此微博已被作者删除') ||
      text.contains('该微博已不可见') ||
      text.contains('此微博已不可见') ||
      text.contains('由于作者设置，你暂时没有这条微博的查看权限');
}

/// 常见的购物 / 返利 / 带货推广特征域名与链接关键字。
final _promoLinkPattern = RegExp(
  r'(taobao\.com|tmall\.com|tb\.cn|uland\.taobao\.com|click\.simba\.taobao\.com|'
  r's\.click\.taobao\.com|jd\.com|3\.cn|union-click\.jd\.com|pinduoduo\.com|'
  r'yangkeduo\.com|pddpic\.com|vip\.com|suning\.com|xiaohongshu\.com/goods|'
  r'weibo\.com/aj/v6/buy|mall\.weibo\.com|e\.weibo\.com)',
  caseSensitive: false,
);

/// 明显的带货推广文案提示（保守匹配，降低误伤正常分享的概率）。
final _promoPhrasePattern = RegExp(
  r'(领券立减|点击购买|秒杀链接|小黄车|商品链接|同款链接|券后价|直达链接|淘口令)',
  caseSensitive: false,
);

/// 判断单条微博（含转发原博）是否疑似推广 / 购物外链。
bool looksLikePromoLinkStatus(Status status) {
  bool check(Status s) {
    if (s.textHtml.isNotEmpty && _promoLinkPattern.hasMatch(s.textHtml)) {
      return true;
    }
    final plain = s.plainText;
    if (plain.isNotEmpty &&
        (_promoLinkPattern.hasMatch(plain) ||
            _promoPhrasePattern.hasMatch(plain))) {
      return true;
    }
    return false;
  }

  if (check(status)) return true;
  final rt = status.retweeted;
  return rt != null && check(rt);
}

class _CompiledRule {
  _CompiledRule(this.rule)
    : lowerValue = _normalizeValue(rule.type, rule.value),
      lowerLabel = rule.label.trim().toLowerCase(),
      regex = rule.type == BlockRuleType.keyword && rule.isRegex
          ? _tryCompile(rule.value)
          : null;

  final BlockRule rule;
  final String lowerValue;
  final String lowerLabel;
  final RegExp? regex;

  static String _normalizeValue(BlockRuleType type, String raw) {
    final trimmed = raw.trim();
    if (type == BlockRuleType.topic) {
      return trimmed.replaceAll(RegExp(r'^#+|#+$'), '').trim().toLowerCase();
    }
    return trimmed.toLowerCase();
  }

  static RegExp? _tryCompile(String pattern) {
    final trimmed = pattern.trim();
    if (trimmed.isEmpty) return null;
    try {
      return RegExp(trimmed, caseSensitive: false);
    } on FormatException {
      return null;
    }
  }

  bool matchesUser(User? user) {
    if (user == null ||
        (rule.type != BlockRuleType.user &&
            rule.type != BlockRuleType.noRetweetUser)) {
      return false;
    }
    final uid = user.id.trim().toLowerCase();
    final name = user.name.trim().toLowerCase();
    if (lowerValue.isEmpty) return false;
    if (uid.isNotEmpty && uid == lowerValue) return true;
    // 老规则或用户手动填昵称时兼容按昵称精确匹配。
    if (name.isNotEmpty && name == lowerValue) return true;
    return false;
  }

  bool matchesSource(String source) {
    if (rule.type != BlockRuleType.source ||
        source.isEmpty ||
        lowerValue.isEmpty) {
      return false;
    }
    return source.toLowerCase().contains(lowerValue);
  }

  bool matchesText(String text) {
    if (text.isEmpty || lowerValue.isEmpty) return false;
    switch (rule.type) {
      case BlockRuleType.keyword:
        if (rule.isRegex) {
          return regex?.hasMatch(text) ?? false;
        }
        return text.toLowerCase().contains(lowerValue);
      case BlockRuleType.topic:
        final lower = text.toLowerCase();
        return lower.contains('#$lowerValue#') || lower.contains(lowerValue);
      case BlockRuleType.user:
      case BlockRuleType.noRetweetUser:
      case BlockRuleType.source:
        return false;
    }
  }
}

/// 规则评估结果：允许放行、彻底隐藏、折叠成提示条、或高亮标记。
class BlockEvalResult {
  const BlockEvalResult({
    this.action,
    this.ruleId,
    this.reason = '',
  });

  static const allow = BlockEvalResult();

  final BlockAction? action;
  final int? ruleId;
  final String reason;

  bool get shouldHide => action == BlockAction.hide;
  bool get shouldCollapse => action == BlockAction.collapse;
  bool get shouldHighlight => action == BlockAction.highlight;
}

/// 预编译的屏蔽匹配器：列表滚动过滤时避免重复编译正则。
class BlockMatcher {
  BlockMatcher({
    required this.enabled,
    required this.blockVideoStatus,
    this.blockRetweetStatus = false,
    this.blockPromoLinks = false,
    this.blockEmptyRetweet = false,
    this.blockFastRepost = false,
    required List<BlockRule> rules,
  }) : _white = [
         for (final r in rules)
           if (r.isWhitelist && r.value.trim().isNotEmpty) _CompiledRule(r),
       ],
       _black = [
         for (final r in rules)
           if (!r.isWhitelist && r.value.trim().isNotEmpty) _CompiledRule(r),
       ];

  static final BlockMatcher empty = BlockMatcher(
    enabled: false,
    blockVideoStatus: false,
    blockRetweetStatus: false,
    blockPromoLinks: false,
    blockEmptyRetweet: false,
    blockFastRepost: false,
    rules: const [],
  );

  final bool enabled;
  final bool blockVideoStatus;
  final bool blockRetweetStatus;
  final bool blockPromoLinks;
  final bool blockEmptyRetweet;
  final bool blockFastRepost;
  final List<_CompiledRule> _white;
  final List<_CompiledRule> _black;

  bool get isActive =>
      enabled &&
      (blockVideoStatus ||
          blockRetweetStatus ||
          blockPromoLinks ||
          blockEmptyRetweet ||
          blockFastRepost ||
          _black.isNotEmpty);

  /// 完整评估单条微博命中动作（白名单优先放行）。
  BlockEvalResult evaluateStatus(Status status) {
    if (!enabled) return BlockEvalResult.allow;
    if (_findRuleForStatus(_white, status) != null) return BlockEvalResult.allow;
    if (blockFastRepost && status.isFastRepost) {
      return const BlockEvalResult(action: BlockAction.hide, reason: '快转微博');
    }
    if (blockEmptyRetweet && looksLikeEmptyRetweet(status)) {
      return const BlockEvalResult(action: BlockAction.hide, reason: '原博已删除');
    }
    if (blockRetweetStatus && status.retweeted != null) {
      return const BlockEvalResult(action: BlockAction.hide, reason: '转发微博');
    }
    if (blockVideoStatus &&
        (status.videos.isNotEmpty ||
            status.retweeted?.videos.isNotEmpty == true)) {
      return const BlockEvalResult(action: BlockAction.hide, reason: '视频微博');
    }
    if (blockPromoLinks && looksLikePromoLinkStatus(status)) {
      return const BlockEvalResult(action: BlockAction.hide, reason: '推广外链');
    }
    final hit = _findRuleForStatus(_black, status);
    if (hit == null) return BlockEvalResult.allow;
    final reason = switch (hit.rule.type) {
      BlockRuleType.source => '来源：${hit.rule.displayTitle}',
      BlockRuleType.noRetweetUser => '不看 @${hit.rule.displayTitle} 的转发',
      BlockRuleType.user => '用户：${hit.rule.displayTitle}',
      BlockRuleType.topic => '话题：#${hit.rule.displayTitle}#',
      BlockRuleType.keyword => '规则：${hit.rule.displayTitle}',
    };
    return BlockEvalResult(
      action: hit.rule.action,
      ruleId: hit.rule.id,
      reason: reason,
    );
  }

  /// 判断单条微博是否应隐藏。白名单命中优先放行。
  bool shouldBlockStatus(Status status) => evaluateStatus(status).shouldHide;

  /// 返回命中的黑名单规则 id（若由白名单放行或内置开关命中则返回 null）。
  int? matchedBlackRuleIdForStatus(Status status) {
    if (!enabled) return null;
    if (_findRuleForStatus(_white, status) != null) return null;
    return _findRuleForStatus(_black, status)?.rule.id;
  }

  /// 判断被转发的原微博本身是否命中屏蔽（仅看原博内容与作者）。
  bool shouldBlockQuoted(Status quoted) {
    if (!enabled) return false;
    if (_findRuleForStatus(_white, quoted) != null) return false;
    if (blockPromoLinks && looksLikePromoLinkStatus(quoted)) return true;
    final hit = _findRuleForStatus(_black, quoted);
    return hit != null && hit.rule.action == BlockAction.hide;
  }

  /// 判断单条评论（或楼中楼回复）是否应隐藏。
  bool shouldBlockComment(Comment comment) {
    if (!enabled) return false;
    if (_findMatchComment(_white, comment) != null) return false;
    return _findMatchComment(_black, comment) != null;
  }

  int? matchedBlackRuleIdForComment(Comment comment) {
    if (!enabled) return null;
    if (_findMatchComment(_white, comment) != null) return null;
    return _findMatchComment(_black, comment);
  }

  /// 判断热搜条目是否应隐藏（仅关键词/正则/话题规则生效）。
  bool shouldBlockHotItem(HotItem item) {
    if (!enabled || _black.isEmpty) return false;
    final title = item.title;
    if (title.isEmpty) return false;
    for (final c in _white) {
      if ((c.rule.type == BlockRuleType.keyword ||
              c.rule.type == BlockRuleType.topic) &&
          c.matchesText(title)) {
        return false;
      }
    }
    for (final c in _black) {
      if ((c.rule.type == BlockRuleType.keyword ||
              c.rule.type == BlockRuleType.topic) &&
          c.rule.action == BlockAction.hide &&
          c.matchesText(title)) {
        return true;
      }
    }
    return false;
  }

  _CompiledRule? _findRuleForStatus(List<_CompiledRule> rules, Status status) {
    if (rules.isEmpty) return null;
    final text = status.plainText;
    final rt = status.retweeted;
    final rtText = rt?.plainText ?? '';
    for (final c in rules) {
      switch (c.rule.type) {
        case BlockRuleType.user:
          if (c.matchesUser(status.user) || c.matchesUser(rt?.user)) {
            return c;
          }
        case BlockRuleType.noRetweetUser:
          if (rt != null && c.matchesUser(status.user)) {
            return c;
          }
        case BlockRuleType.source:
          if (c.matchesSource(status.source) ||
              (rt != null && c.matchesSource(rt.source))) {
            return c;
          }
        case BlockRuleType.keyword:
        case BlockRuleType.topic:
          if (c.matchesText(text) ||
              (rtText.isNotEmpty && c.matchesText(rtText))) {
            return c;
          }
      }
    }
    return null;
  }

  int? _findMatchComment(List<_CompiledRule> rules, Comment comment) {
    if (rules.isEmpty) return null;
    final text = comment.plainText;
    final reply = comment.reply;
    final replyText = reply?.plainText ?? '';
    for (final c in rules) {
      switch (c.rule.type) {
        case BlockRuleType.user:
          if (c.matchesUser(comment.user) || c.matchesUser(reply?.user)) {
            return c.rule.id;
          }
        case BlockRuleType.source:
          if (c.matchesSource(comment.source) ||
              (reply != null && c.matchesSource(reply.source))) {
            return c.rule.id;
          }
        case BlockRuleType.noRetweetUser:
          break;
        case BlockRuleType.keyword:
        case BlockRuleType.topic:
          if (c.matchesText(text) ||
              (replyText.isNotEmpty && c.matchesText(replyText))) {
            return c.rule.id;
          }
      }
    }
    return null;
  }
}

/// 屏蔽规则状态容器，供界面通过 `context.watch<BlockList>()` 实时过滤。
class BlockList extends ChangeNotifier {
  BlockList(this._store, this._settings) {
    _rules = List<BlockRule>.from(_store.blocks());
    _nextId = _rules.fold<int>(0, (maxId, r) => r.id > maxId ? r.id : maxId) + 1;
    _settings.addListener(_onSettingsChanged);
    _rebuildMatcher();
  }

  final Store _store;
  final Settings _settings;

  late List<BlockRule> _rules;
  int _nextId = 1;
  BlockMatcher _matcher = BlockMatcher.empty;
  final Set<String> _countedHitKeys = <String>{};
  Timer? _hitSaveTimer;
  bool _disposed = false;

  List<BlockRule> get rules => List.unmodifiable(_rules);
  BlockMatcher get matcher => _matcher;

  void _onSettingsChanged() {
    if (_matcher.enabled != _settings.enableBlock ||
        _matcher.blockVideoStatus != _settings.blockVideoStatus ||
        _matcher.blockRetweetStatus != _settings.blockRetweetStatus ||
        _matcher.blockPromoLinks != _settings.blockPromoLinks ||
        _matcher.blockEmptyRetweet != _settings.blockEmptyRetweet ||
        _matcher.blockFastRepost != _settings.blockFastRepost) {
      _rebuildMatcher();
      if (!_disposed) notifyListeners();
    }
  }

  void _rebuildMatcher() {
    _matcher = BlockMatcher(
      enabled: _settings.enableBlock,
      blockVideoStatus: _settings.blockVideoStatus,
      blockRetweetStatus: _settings.blockRetweetStatus,
      blockPromoLinks: _settings.blockPromoLinks,
      blockEmptyRetweet: _settings.blockEmptyRetweet,
      blockFastRepost: _settings.blockFastRepost,
      rules: _rules,
    );
  }

  void _persistAndNotify() {
    _store.saveBlocks(_rules);
    _rebuildMatcher();
    if (!_disposed) notifyListeners();
  }

  /// 记录一次规则命中（按 `ruleId:itemKey` 去重且防抖落盘，不触发构建期 notifyListeners）。
  void recordHit(int ruleId, String itemKey) {
    if (ruleId <= 0 || itemKey.isEmpty || _disposed) return;
    if (_countedHitKeys.length > 4000) _countedHitKeys.clear();
    if (!_countedHitKeys.add('$ruleId:$itemKey')) return;
    final idx = _rules.indexWhere((r) => r.id == ruleId);
    if (idx < 0) return;
    final old = _rules[idx];
    _rules[idx] = old.copyWith(hitCount: old.hitCount + 1);
    _hitSaveTimer?.cancel();
    _hitSaveTimer = Timer(const Duration(seconds: 2), () {
      if (!_disposed) _store.saveBlocks(_rules);
    });
  }

  /// 清零所有规则的命中统计。
  void resetHitCounts() {
    var changed = false;
    for (var i = 0; i < _rules.length; i++) {
      if (_rules[i].hitCount != 0) {
        _rules[i] = _rules[i].copyWith(hitCount: 0);
        changed = true;
      }
    }
    _countedHitKeys.clear();
    if (changed) _persistAndNotify();
  }

  /// 单独导出规则 JSON（不含账号 Cookie）。
  String exportRulesJson() => const JsonEncoder.withIndent('  ').convert({
    'schema': 'hobo-block-rules',
    'version': 1,
    'exported_at': DateTime.now().millisecondsSinceEpoch,
    'enable_block': _settings.enableBlock,
    'block_video_status': _settings.blockVideoStatus,
    'block_retweet_status': _settings.blockRetweetStatus,
    'block_promo_links': _settings.blockPromoLinks,
    'rules': [for (final r in _rules) r.toJson()],
  });

  /// 导入规则 JSON（兼容纯数组或 `hobo-block-rules` 包装对象），返回实际新增/更新条数。
  int importRulesJson(String raw, {bool replace = false}) {
    final decoded = jsonDecode(raw);
    final List<dynamic> list;
    if (decoded is List) {
      list = decoded;
    } else if (decoded is Map && decoded['rules'] is List) {
      list = decoded['rules'] as List<dynamic>;
    } else {
      throw const FormatException('无法识别的规则 JSON 格式');
    }
    if (replace) {
      _rules.clear();
      _nextId = 1;
      _countedHitKeys.clear();
    }
    var count = 0;
    for (final item in list) {
      if (item is! Map) continue;
      final rule = BlockRule.fromJson({
        for (final e in item.entries) e.key.toString(): e.value,
      });
      if (rule.value.trim().isEmpty) continue;
      if (rule.type == BlockRuleType.keyword &&
          rule.isRegex &&
          validateBlockRegex(rule.value) != null) {
        continue;
      }
      final existingIdx = _rules.indexWhere(
        (r) =>
            r.type == rule.type &&
            r.isWhitelist == rule.isWhitelist &&
            r.isRegex == rule.isRegex &&
            r.value.toLowerCase() == rule.value.toLowerCase(),
      );
      if (existingIdx >= 0) {
        _rules[existingIdx] = _rules[existingIdx].copyWith(
          label: rule.label.isNotEmpty
              ? rule.label
              : _rules[existingIdx].label,
        );
      } else {
        _rules.add(
          rule.copyWith(
            id: _nextId++,
            createdAt: rule.createdAt > 0
                ? rule.createdAt
                : DateTime.now().millisecondsSinceEpoch,
          ),
        );
      }
      count++;
    }
    _persistAndNotify();
    return count;
  }

  /// 供整包恢复逻辑直接替换全部规则。
  void replaceAllRules(List<BlockRule> nextRules) {
    _rules = [for (final r in nextRules) if (r.value.trim().isNotEmpty) r];
    _nextId =
        _rules.fold<int>(0, (maxId, r) => r.id > maxId ? r.id : maxId) + 1;
    _countedHitKeys.clear();
    _persistAndNotify();
  }

  @override
  void dispose() {
    _disposed = true;
    _hitSaveTimer?.cancel();
    _settings.removeListener(_onSettingsChanged);
    super.dispose();
  }

  bool isUserBlocked(String uid) {
    final clean = uid.trim();
    if (clean.isEmpty) return false;
    return _rules.any(
      (r) =>
          !r.isWhitelist &&
          r.type == BlockRuleType.user &&
          r.value.trim() == clean,
    );
  }

  BlockRule addRule({
    required BlockRuleType type,
    required String value,
    String label = '',
    bool isRegex = false,
    bool isWhitelist = false,
    BlockAction action = BlockAction.hide,
  }) {
    final cleanValue = value.trim();
    final cleanLabel = label.trim();
    final existingIdx = _rules.indexWhere(
      (r) =>
          r.type == type &&
          r.isWhitelist == isWhitelist &&
          r.isRegex == isRegex &&
          r.value.toLowerCase() == cleanValue.toLowerCase(),
    );
    if (existingIdx >= 0) {
      final updated = _rules[existingIdx].copyWith(
        label: cleanLabel.isNotEmpty ? cleanLabel : _rules[existingIdx].label,
        action: action,
      );
      _rules[existingIdx] = updated;
      _persistAndNotify();
      return updated;
    }
    final rule = BlockRule(
      id: _nextId++,
      type: type,
      value: cleanValue,
      label: cleanLabel,
      isRegex: isRegex,
      isWhitelist: isWhitelist,
      action: action,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    _rules.insert(0, rule);
    _persistAndNotify();
    return rule;
  }

  bool isUserNoRetweet(String uid) {
    final clean = uid.trim();
    if (clean.isEmpty) return false;
    return _rules.any(
      (r) =>
          !r.isWhitelist &&
          r.type == BlockRuleType.noRetweetUser &&
          r.value.trim() == clean,
    );
  }

  /// 一键「不看 TA 的转发」（保留其原创微博）。
  bool toggleNoRetweetUser(User user) {
    final uid = user.id.trim();
    if (uid.isEmpty) return false;
    final exists = isUserNoRetweet(uid);
    if (exists) {
      _rules.removeWhere(
        (r) =>
            !r.isWhitelist &&
            r.type == BlockRuleType.noRetweetUser &&
            r.value.trim() == uid,
      );
      _persistAndNotify();
      return false;
    }
    addRule(type: BlockRuleType.noRetweetUser, value: uid, label: user.name);
    return true;
  }

  void updateRule(BlockRule rule) {
    final idx = _rules.indexWhere((r) => r.id == rule.id);
    if (idx < 0) return;
    _rules[idx] = rule;
    _persistAndNotify();
  }

  void removeRule(int id) {
    final before = _rules.length;
    _rules.removeWhere((r) => r.id == id);
    if (_rules.length != before) _persistAndNotify();
  }

  /// 一键屏蔽 / 取消屏蔽某个用户（按 UID 存储并记录昵称作别名）。
  /// 返回 true 表示现在处于已屏蔽状态，false 表示已取消屏蔽。
  bool toggleBlockUser(User user) {
    final uid = user.id.trim();
    if (uid.isEmpty) return false;
    final existing = _rules
        .where(
          (r) =>
              !r.isWhitelist &&
              r.type == BlockRuleType.user &&
              r.value.trim() == uid,
        )
        .toList();
    if (existing.isNotEmpty) {
      _rules.removeWhere(
        (r) =>
            !r.isWhitelist &&
            r.type == BlockRuleType.user &&
            r.value.trim() == uid,
      );
      _persistAndNotify();
      return false;
    }
    addRule(type: BlockRuleType.user, value: uid, label: user.name);
    return true;
  }

  void clear() {
    if (_rules.isEmpty) return;
    _rules.clear();
    _persistAndNotify();
  }
}

/// 校验用户输入的正则字符串是否合法；空串或合法正则返回 null，非法返回错误说明。
String? validateBlockRegex(String pattern) {
  final trimmed = pattern.trim();
  if (trimmed.isEmpty) return '请输入匹配内容';
  try {
    RegExp(trimmed, caseSensitive: false);
    return null;
  } on FormatException catch (e) {
    return '正则表达式无效：${e.message}';
  }
}
