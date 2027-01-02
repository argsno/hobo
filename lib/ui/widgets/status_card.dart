import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/font_scale.dart';
import '../../data/html_text.dart';
import '../../data/links.dart';
import '../../data/models.dart';
import '../../data/repo.dart';
import '../../data/settings.dart';
import '../../data/super_topic_id.dart';
import '../font_tuning.dart';
import '../theme.dart';
import 'author_remark.dart';
import 'common.dart';
import 'glyphs.dart';
import 'image_origin.dart';
import 'press_scale.dart';
import 'remote_image.dart';
import 'sex_badge.dart';
import 'weibo_text.dart';

/// 缩略图与看图页共用的 Hero tag：点开缩略图时做放大动画。
String hoboPicHeroTag(String url) => 'hobo-pic:$url';

/// 一张图在卡片与看图页里用同一个锚点 tag（优先使用带作用域的唯一 tag，防止同屏重图冲突）。
String picHeroTag(Pic pic) => pic.heroTag.isNotEmpty
    ? pic.heroTag
    : hoboPicHeroTag(pic.thumb.isNotEmpty ? pic.thumb : pic.large);

/// 正文里「查看图片」这类链接：点了直接进看图页，而不是跳网页或原微博。
bool _isViewImageLink(String text) => isViewImageLinkText(text);

/// 「查看图片」链接指向的那张图。微博把它包在 `sinaurl?u=` 里，解开后是
/// `sinaimg.cn/large/xxx.jpg` 这样的直链；解不出图片地址就返回 null。
Pic? _linkedPic(String url) {
  final target = viewImageLinkTarget(url);
  if (target == null) return null;
  return Pic(thumb: target, large: target);
}

typedef _ContentDisplaySettings = ({
  bool autoExpandText,
  bool autoLoadImages,
  bool lineBreaks,
});

/// 无 Settings 注入（单测 / 独立预览）时各开关都回退为开启。
_ContentDisplaySettings _contentDisplaySettings(BuildContext context) {
  try {
    return context.select<Settings, _ContentDisplaySettings>(
      (s) => (
        autoExpandText: s.autoExpandText,
        autoLoadImages: s.autoLoadImages,
        lineBreaks: s.repostChainLineBreaks,
      ),
    );
  } on Object {
    return (autoExpandText: true, autoLoadImages: true, lineBreaks: true);
  }
}

/// 点「查看图片」时该看哪几张：链接自己指向的那张优先，其次本条配图，
/// 最后退回转发原博的配图。
List<Pic> _viewImageTargets(Status status, String url) {
  final linked = _linkedPic(url);
  if (linked != null) return [linked];
  if (status.pics.isNotEmpty) return status.pics;
  return status.retweeted?.pics ?? const [];
}

/// 卡片锚点：收起长正文时把滚动位置对回该卡片的顶部。
class _StatusCardAnchor extends StatefulWidget {
  const _StatusCardAnchor({required this.child});

  final Widget child;

  @override
  State<_StatusCardAnchor> createState() => _StatusCardAnchorState();
}

class _StatusCardAnchorState extends State<_StatusCardAnchor> {
  final GlobalKey _key = GlobalKey();

  BuildContext? get anchorContext => _key.currentContext;

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(key: _key, child: widget.child);
  }
}

/// 卡片级手动展开全文协调器：手动点行数折叠「展开全文」时，一次性懒拉该卡片内
/// 所有截断层（主微博、可拉取的转发链层、被转发原微博），拉回后统一替换。
/// 自动展开模式不走这里，保持原有每个正文块各自懒拉的行为。
class _StatusCardLongTextHost extends StatefulWidget {
  const _StatusCardLongTextHost({
    required this.status,
    required this.builder,
    this.includeRetweeted = true,
  });

  final Status status;
  final bool includeRetweeted;
  final Widget Function(
    BuildContext context,
    Map<String, String> longHtmlById,
    Future<void> Function() onManualExpand,
    Future<bool> Function(String id) onExpandId,
  ) builder;

  @override
  State<_StatusCardLongTextHost> createState() =>
      _StatusCardLongTextHostState();
}

class _StatusCardLongTextHostState extends State<_StatusCardLongTextHost> {
  Map<String, String> _longHtmlById = const {};
  final Set<String> _requestedIds = <String>{};
  final Map<String, Future<bool>> _pendingById = {};
  final Map<String, String> _deferredHtml = {};
  int _manualBatchDepth = 0;

  @override
  void didUpdateWidget(covariant _StatusCardLongTextHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.status.id != widget.status.id ||
        oldWidget.includeRetweeted != widget.includeRetweeted) {
      _longHtmlById = const {};
      _requestedIds.clear();
      _pendingById.clear();
      _deferredHtml.clear();
      _manualBatchDepth = 0;
    }
  }

  List<String> _targetIds() {
    final ids = <String>[];
    final seen = <String>{};
    void add(String? raw) {
      final id = (raw ?? '').trim();
      if (id.isNotEmpty && seen.add(id)) ids.add(id);
    }

    void visit(Status status) {
      if (status.isLongText) add(status.id);
      for (final id in fetchableExpandLayerIds(parseWeiboHtml(status.textHtml))) {
        add(id);
      }
    }

    visit(widget.status);
    if (widget.includeRetweeted && widget.status.retweeted != null) {
      visit(widget.status.retweeted!);
    }
    return ids;
  }

  Repo? _maybeRepo() {
    try {
      return context.read<Repo>();
    } on Object {
      return null;
    }
  }

  /// 卡片级手动展开：等本卡片所有截断层都返回后再统一提交全文，交由正文容器
  /// 一次展开到最终高度；任何一层失败也只是保留截断文本，不阻塞其余层。
  Future<void> _expandAll() async {
    if (!mounted) return;
    final repo = _maybeRepo();
    if (repo == null) return;
    final ids = _targetIds();
    if (ids.isEmpty) return;
    _manualBatchDepth++;
    try {
      await Future.wait(ids.map((id) => _fetchId(repo, id)));
    } finally {
      _manualBatchDepth--;
      if (_manualBatchDepth == 0) _flushDeferredHtml();
    }
  }

  void _flushDeferredHtml() {
    if (_deferredHtml.isEmpty) return;
    final updates = Map<String, String>.from(_deferredHtml);
    _deferredHtml.clear();
    if (!mounted) return;
    setState(() {
      _longHtmlById = {..._longHtmlById, ...updates};
    });
  }

  /// 点正文内某个展开入口时按需拉取该层全文；成功返回 true。
  /// 已成功 / 正在请求 / 已失败过的 id 都复用同一份状态，避免重复请求。
  Future<bool> _expandId(String rawId) {
    final id = rawId.trim();
    if (id.isEmpty) return Future<bool>.value(false);
    final cached = _longHtmlById[id];
    if (cached != null && cached.trim().isNotEmpty) {
      return Future<bool>.value(true);
    }
    final pending = _pendingById[id];
    if (pending != null) return pending;
    if (_requestedIds.contains(id)) return Future<bool>.value(false);
    final repo = _maybeRepo();
    if (repo == null) return Future<bool>.value(false);
    return _fetchId(repo, id);
  }

  Future<bool> _fetchId(Repo repo, String rawId) {
    final id = rawId.trim();
    if (id.isEmpty) return Future<bool>.value(false);
    final cached = _longHtmlById[id];
    if (cached != null && cached.trim().isNotEmpty) {
      return Future<bool>.value(true);
    }
    final pending = _pendingById[id];
    if (pending != null) return pending;
    if (!_requestedIds.add(id)) return Future<bool>.value(false);
    late final Future<bool> future;
    future = _runFetch(repo, id).whenComplete(() {
      if (identical(_pendingById[id], future)) {
        _pendingById.remove(id);
      }
    });
    _pendingById[id] = future;
    return future;
  }

  Future<bool> _runFetch(Repo repo, String id) async {
    try {
      final content = await repo.longTextContent(id);
      if (!mounted) return false;
      if (content == null || content.trim().isEmpty) return false;
      if (_manualBatchDepth > 0) {
        _deferredHtml[id] = content;
      } else {
        setState(() {
          _longHtmlById = {..._longHtmlById, id: content};
        });
      }
      return true;
    } on Object {
      // 失败静默：保留截断版和该层展开入口。
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return _StatusCardAnchor(
      child: widget.builder(context, _longHtmlById, _expandAll, _expandId),
    );
  }
}

/// prism 版微博卡片：头部（头像 / 昵称 / 时间来源）+ 正文 + 九宫格 + 视频 + 转发块 + 操作栏。
class StatusCard extends StatelessWidget {
  const StatusCard({
    super.key,
    required this.status,
    this.onOpen,
    this.onUser,
    this.onImage,
    this.onLongPressImage,
    this.onVideo,
    this.onLongPress,
    this.onLink,
    this.onLike,
    this.onComment,
    this.onRepost,
    this.onFavorite,
    this.onMore,
    this.onOpenQuoted,
    this.onOpenArticle,
    this.onEditHistory,
    this.onQuotedEditHistory,
    this.showActions = true,
    this.showFlatDivider = true,
    this.showTopBadge = false,
    this.detail = false,
    this.selected = false,
    this.quotedBlocked = false,
    this.highlighted = false,
    this.translatedText,
    this.hiddenSuperTopicId,
    this.quietPress = false,
    this.selectable = false,
  });

  final Status status;
  final VoidCallback? onOpen;
  final ValueChanged<User>? onUser;
  final void Function(List<Pic> pics, int index)? onImage;

  /// 长按缩略图：看原图 / 存到相册 / 复制链接。
  final void Function(List<Pic> pics, int index)? onLongPressImage;
  /// 点缩略图打开播放器：第一个参数是这条微博的全部视频，第二个是当前序号。
  final void Function(List<VideoInfo> videos, int index)? onVideo;
  final VoidCallback? onLongPress;
  final ValueChanged<String>? onLink;
  final VoidCallback? onLike;
  final VoidCallback? onComment;
  final VoidCallback? onRepost;
  final VoidCallback? onFavorite;
  final VoidCallback? onMore;

  /// 点转发块时打开被引用的原微博。
  final ValueChanged<Status>? onOpenQuoted;

  /// 点头条文章卡片时打开原生阅读页。
  final ValueChanged<ArticleCardInfo>? onOpenArticle;

  /// 点击卡片右上角「已编辑」标签查看编辑历史。
  final VoidCallback? onEditHistory;

  /// 点击转发块里的「已编辑」标签查看原博编辑历史。
  final ValueChanged<Status>? onQuotedEditHistory;
  final bool showActions;

  /// 扁平列表态卡片底部是否画细分隔线：下一条前面若自带分隔提示
  /// （「新增 X 条」「上次刷到这里」），隐藏这里的线避免视觉重复。
  final bool showFlatDivider;
  final bool showTopBadge;
  final bool detail;

  /// 平板双栏里右栏正在显示这一条时描一圈主色边，列表和详情对得上。
  final bool selected;

  /// 被转发的原微博是否命中屏蔽规则（为真时折叠原博内容为低调占位）。
  final bool quotedBlocked;

  /// YAWF「高亮标记」规则命中时的轻提示边框。
  final bool highlighted;

  /// 可选的内联译文（一键翻译结果）。
  final String? translatedText;

  /// 当前上下文正在浏览的超话容器 ID（在超话详情页内传入，避免重复显示该超话标）。
  final String? hiddenSuperTopicId;

  /// 关闭卡片自身的按压缩放 / 按压色块（扁平列表与文本选择模式使用）。
  final bool quietPress;

  /// 正文进入文本选择模式（关闭「长按复制」时由调用方传入）。
  /// 包在整张卡片外层，卡片 / 链接 / 图片这些更内层的手势仍优先。
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    return _StatusCardLongTextHost(
      status: status,
      builder: (context, longHtmlById, onManualExpand, onExpandId) {
    final user = status.user;
    final edge = splitEdgeSuperTopics(status.textHtml);
    final webCardTopic = _webCardSuperTopic(status.webCard);
    final superTopics = _resolveSuperTopics(
      status,
      edge.superTopics,
      hiddenSuperTopicId,
      extra: webCardTopic,
    );
    final rawWebCard = webCardTopic == null ? status.webCard : null;
    // 带话题的微博偶尔附带一张标题就是 `#话题#`、指向 m.weibo.cn 的链接卡，
    // 话题在正文里已可点，这张卡重复出现在正文与操作栏之间，直接隐藏。
    final displayWebCard = _isTopicLinkCard(rawWebCard) ? null : rawWebCard;
    final hasBottomMeta =
        (status.visibility != null && !status.visibility!.isPublic) ||
        status.poiName.isNotEmpty ||
        (status.isVote && !detail);
    final displayMedia = stripDuplicatedRetweetedVideos(
      status.media,
      status.retweeted,
    );
    var flat = false;
    try {
      flat = context.select<Settings, bool>((s) => s.flatStatusStyle);
    } on Object {
      // 独立预览 / 单测里可能没注入 Settings，回退默认卡片风格。
    }
    final displaySettings = _contentDisplaySettings(context);
    final autoExpandText = displaySettings.autoExpandText;
    final autoLoadImages = displaySettings.autoLoadImages;
    final content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (status.isFastRepost) ...[
            _FastRepostTag(userName: status.fastRepostUser),
            const SizedBox(height: 6),
          ],
          _Header(
            status: status,
            onUser: onUser,
            onEditHistory: onEditHistory,
            showTopBadge: showTopBadge,
            showReads: detail,
          ),
          if (superTopics.isNotEmpty) ...[
            const SizedBox(height: 8),
            _SuperTopicRow(
              topics: superTopics,
              onTap: onLink == null
                  ? null
                  : (topic) => onLink!(topic.resolvedUrl),
            ),
          ],
          if (edge.segments.isNotEmpty) ...[
            SizedBox(
              height: flat
                  ? 10
                  : superTopics.isNotEmpty
                  ? 6
                  : 8,
            ),
            _StatusBody(
              statusId: status.id,
              html: status.textHtml,
              segments: edge.segments,
              plainText: status.plainText,
              style: context.tuneText(
                AppTextStyle.body,
                FontCategory.body,
                fontSize: flat ? 16.5 : 16,
                height: flat ? 1.5 : 1.42,
                color: context.colorScheme.onSurface,
              ),
              collapsedMaxLines: detail ? 400 : 10,
              longHtmlById: longHtmlById,
              onManualExpand: onManualExpand,
              onExpandId: onExpandId,
              onOpenOwner: onOpen,
              collapsible: !detail && !autoExpandText,
              autoExpandText: autoExpandText,
              autoLoadImages: autoLoadImages,
              repostLineBreaks: displaySettings.lineBreaks,
              isLongText: status.isLongText,
              existingPics: status.pics,
              heroScope: status.id.isNotEmpty ? 's:${status.id}:view' : null,
              inlineMaxVisible: detail ? null : 9,
              onInlineOverflow: onOpen,
              onLink: onLink,
              onLinkSegment: onLink == null
                  ? null
                  : (url, text) {
                      if (_isViewImageLink(text)) {
                        final pics = _viewImageTargets(status, url);
                        if (pics.isNotEmpty) {
                          onImage?.call(pics, 0);
                          return;
                        }
                      }
                      onLink?.call(url);
                    },
              onImage: onImage,
              onLongPressImage: onLongPressImage,
            ),
          ],
          if (translatedText != null && translatedText!.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: ShapeDecoration(
                color: context.colorScheme.primaryContainer.withValues(
                  alpha: 0.35,
                ),
                shape: AppShape.all(context.corner(AppCorner.sm)),
              ),
              child: Text(
                translatedText!.trim(),
                style: AppTextStyle.footnote.of(context).copyWith(
                  fontSize: 13.5,
                  height: 1.45,
                  color: context.colorScheme.onSurface,
                ),
              ),
            ),
          ],
          if (translatedText != null && translatedText!.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: ShapeDecoration(
                color: context.colorScheme.primaryContainer.withValues(
                  alpha: 0.35,
                ),
                shape: AppShape.all(context.corner(AppCorner.sm)),
              ),
              child: Text(
                translatedText!.trim(),
                style: AppTextStyle.footnote.of(context).copyWith(
                  fontSize: 13.5,
                  height: 1.45,
                  color: context.colorScheme.onSurface,
                ),
              ),
            ),
          ],
          if (displayMedia.isNotEmpty) ...[
            const SizedBox(height: 10),
            StatusMediaView(
              media: displayMedia,
              heroScope: status.id.isNotEmpty ? 's:${status.id}' : null,
              onImage: onImage,
              onLongPressImage: onLongPressImage,
              onVideo: onVideo,
              // 列表里超过九张只摆九宫格，第九张写 `+N`，点它进详情看全部。
              maxVisiblePics: detail ? null : 9,
              onOpenOverflow: detail ? null : onOpen,
            ),
          ],
          if (status.bigPic != null) ...[
            const SizedBox(height: 10),
            _BigPicBlock(
              bigPic: status.bigPic!,
              anchorTag: status.id.isNotEmpty
                  ? 'big:${status.id}:${status.bigPic!.url}'
                  : null,
              onTap: (pic) => onImage?.call([pic], 0),
            ),
          ],
          if (status.article != null) ...[
            const SizedBox(height: 10),
            _ArticleCardBlock(
              article: status.article!,
              onTap: () {
                if (onOpenArticle != null) {
                  onOpenArticle!(status.article!);
                } else if (status.article!.url.isNotEmpty) {
                  onLink?.call(status.article!.url);
                }
              },
            ),
          ] else if (status.liveCard != null) ...[
            const SizedBox(height: 10),
            _LiveCardBlock(
              card: status.liveCard!,
              onTap: () {
                if (status.liveCard!.url.isNotEmpty) {
                  onLink?.call(status.liveCard!.url);
                }
              },
            ),
          ] else if (status.audioCard != null) ...[
            const SizedBox(height: 10),
            _AudioCardBlock(
              card: status.audioCard!,
              onTap: () {
                if (status.audioCard!.url.isNotEmpty) {
                  onLink?.call(status.audioCard!.url);
                }
              },
            ),
          ] else if (displayWebCard != null) ...[
            const SizedBox(height: 10),
            _WebCardBlock(
              card: displayWebCard,
              onTap: () {
                if (displayWebCard.url.isNotEmpty) {
                  onLink?.call(displayWebCard.url);
                }
              },
            ),
          ],
          if (hasBottomMeta) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (status.isPaid) const _PaidTag(),
                if (status.poiName.isNotEmpty)
                  _PoiTag(
                    name: status.poiName,
                    onTap: status.poiUrl.isEmpty
                        ? null
                        : () => onLink?.call(status.poiUrl),
                  ),
                if (status.isVote && !detail) _VoteTag(voteId: status.voteId),
                if (status.visibility != null && !status.visibility!.isPublic)
                  _VisibilityTag(label: status.visibility!.label),
              ],
            ),
          ],
          if (status.retweeted != null) ...[
            const SizedBox(height: 10),
            if (quotedBlocked)
              Container(
                width: double.infinity,
                padding: flat
                    ? const EdgeInsets.all(12)
                    : const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                decoration: flat
                    ? ShapeDecoration(
                        color: context.colorScheme.surfaceContainerHighest
                            .withValues(alpha: 0.45),
                        shape: RoundedSuperellipseBorder(
                          borderRadius: AppRadius.all(12),
                          side: BorderSide(
                            color: context.colorScheme.outlineVariant
                                .withValues(alpha: 0.55),
                            width: 0.8,
                          ),
                        ),
                      )
                    : ShapeDecoration(
                        color: context.colorScheme.surfaceContainerHigh
                            .withValues(alpha: 0.45),
                        shape: AppShape.all(context.corner(AppCorner.md)),
                      ),
                child: Text(
                  '原微博已被屏蔽规则隐藏',
                  style: AppTextStyle.caption1.of(context).copyWith(
                    color: context.colorScheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              RetweetBlock(
                status: status.retweeted!,
                heroScope: 'rt:${status.id}:${status.retweeted!.id}',
                longHtmlById: longHtmlById,
                onManualExpand: onManualExpand,
                onExpandId: onExpandId,
                collapsible: !detail,
                hiddenSuperTopicId: hiddenSuperTopicId,
                flat: flat,
                onOpen: onOpenQuoted == null
                    ? null
                    : () => onOpenQuoted!(status.retweeted!),
                onUser: onUser,
                onImage: onImage,
                onLongPressImage: onLongPressImage,
                onVideo: onVideo,
                onLink: onLink,
                onEditHistory: onQuotedEditHistory == null
                    ? null
                    : () => onQuotedEditHistory!(status.retweeted!),
              ),
          ],
          if (showActions) ...[
            // 列表页操作栏上下留白收紧：原 12dp 加上 32dp 行高，视觉上离正文
            // 和卡片底边都空出一大截。扁平风格反而要松一点，贴近国际版。
            SizedBox(height: detail ? 12 : (flat ? 10 : 4)),
            ActionRow(
              status: status,
              onLike: onLike,
              onComment: onComment,
              onRepost: onRepost,
              onFavorite: onFavorite,
              onMore: onMore,
              compact: !detail,
              flat: flat,
            ),
          ],
          if (user == null) const SizedBox.shrink(),
          // 扁平列表态：细分隔线放在操作栏下方（条目之间），贴近国际版。
          if (flat && !detail && showActions && showFlatDivider) ...[
            const SizedBox(height: 6),
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(
                    color: context.colorScheme.outlineVariant.withValues(
                      alpha: 0.4,
                    ),
                    width: 0.8,
                  ),
                ),
              ),
              child: const SizedBox(width: double.infinity, height: 0),
            ),
          ],
        ],
    );
    if (flat) {
      final accent = selected || highlighted;
      final surface = HoboCard(
        onPressed: onOpen,
        onLongPress: onLongPress,
        // 列表态的底部留白压到 2dp：分隔线上方原本还有 12dp 项间距 + 8dp
        // 卡片底距，视觉上离上一条的操作栏太远；详情页保持上下对称。
        padding: EdgeInsets.fromLTRB(
          accent ? 9 : 0,
          detail ? 8 : 12,
          accent ? 9 : 0,
          detail ? 8 : (flat ? 0 : 2),
        ),
        fill: const Color(0x00000000),
        border: BorderSide.none,
        pressScale: 1,
        quietPress: quietPress || flat || selectable,
        child: content,
      );
      // 扁平风格下没有卡片边框：选中 / 高亮改用左侧一道细主色线提示。
      final card = !accent
          ? surface
          : DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: context.colorScheme.primary.withValues(alpha: 0.65),
                    width: 3,
                  ),
                ),
              ),
              child: surface,
            );
      return selectable ? HoboSelectionArea(child: card) : card;
    }
    final card = HoboCard(
      onPressed: onOpen,
      onLongPress: onLongPress,
      padding: const EdgeInsets.all(16),
      selected: selected || highlighted,
      quietPress: quietPress || selectable,
      child: content,
    );
    return selectable ? HoboSelectionArea(child: card) : card;
      },
    );
  }
}

/// 一条微博（主卡或转发块）的正文区：按开关懒拉截断长微博全文、内联「查看图片」
/// 链接，并在需要时给 `//@某人` 引用分行；最后交给行数折叠容器渲染。
class _StatusBody extends StatefulWidget {
  const _StatusBody({
    required this.statusId,
    required this.html,
    required this.segments,
    required this.plainText,
    required this.style,
    required this.collapsedMaxLines,
    required this.collapsible,
    required this.autoExpandText,
    required this.autoLoadImages,
    required this.repostLineBreaks,
    required this.isLongText,
    required this.existingPics,
    this.longHtmlById,
    this.onManualExpand,
    this.onExpandId,
    this.onOpenOwner,
    this.onLink,
    this.onLinkSegment,
    this.onImage,
    this.onLongPressImage,
    this.heroScope,
    this.inlineMaxVisible,
    this.onInlineOverflow,
  });

  final String statusId;
  final String html;
  final List<WeiboSegment> segments;
  final String plainText;
  final TextStyle style;
  final int collapsedMaxLines;
  final bool collapsible;
  final bool autoExpandText;
  final bool autoLoadImages;
  final bool repostLineBreaks;
  final bool isLongText;
  final List<Pic> existingPics;
  final Map<String, String>? longHtmlById;
  final Future<void> Function()? onManualExpand;
  final Future<bool> Function(String id)? onExpandId;

  /// 无 id 纯文本展开入口回退时打开所属微博详情（主卡即本条，转发块即原博）。
  final VoidCallback? onOpenOwner;
  final ValueChanged<String>? onLink;
  final void Function(String url, String text)? onLinkSegment;
  final void Function(List<Pic> pics, int index)? onImage;
  final void Function(List<Pic> pics, int index)? onLongPressImage;
  final String? heroScope;
  final int? inlineMaxVisible;
  final VoidCallback? onInlineOverflow;

  @override
  State<_StatusBody> createState() => _StatusBodyState();
}

class _StatusBodyState extends State<_StatusBody> {
  String? _longHtml;
  String? _requestedId;
  bool _autoFetchFailed = false;
  final Set<String> _loadingExpandIds = <String>{};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scheduleLongTextFetch();
  }

  @override
  void didUpdateWidget(covariant _StatusBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.statusId != widget.statusId ||
        oldWidget.html != widget.html ||
        oldWidget.isLongText != widget.isLongText) {
      _longHtml = null;
      _requestedId = null;
      _autoFetchFailed = false;
      _loadingExpandIds.clear();
    }
    _scheduleLongTextFetch();
  }

  void _handleExpandTap(String url, String text) {
    unawaited(_resolveExpandEntry(url, text));
  }

  Future<void> _resolveExpandEntry(String url, String text) async {
    final trimmedUrl = url.trim();
    final linkId = trimmedUrl.isEmpty
        ? null
        : weiboExpandEntryStatusId(trimmedUrl);
    final ownerId = widget.isLongText ? widget.statusId.trim() : '';
    final targetId = linkId ?? (ownerId.isEmpty ? null : ownerId);
    if (targetId == null) {
      _fallbackExpandEntry(trimmedUrl, text);
      return;
    }
    if (_loadingExpandIds.contains(targetId)) return;
    final fetch = widget.onExpandId;
    if (fetch == null) {
      _fallbackExpandEntry(trimmedUrl, text, targetId: targetId);
      return;
    }
    if (mounted) {
      setState(() => _loadingExpandIds.add(targetId));
    }
    var ok = false;
    try {
      ok = await fetch(targetId);
    } on Object {
      ok = false;
    }
    if (!mounted) return;
    setState(() => _loadingExpandIds.remove(targetId));
    if (!ok) {
      _fallbackExpandEntry(trimmedUrl, text, targetId: targetId);
    }
  }

  void _fallbackExpandEntry(String url, String text, {String? targetId}) {
    final trimmedUrl = url.trim();
    if (trimmedUrl.isNotEmpty) {
      final fallbackId = targetId ?? weiboExpandEntryStatusId(trimmedUrl);
      final unwrapped = unwrapSinaUrl(trimmedUrl) ?? trimmedUrl;
      final resolved = resolveWeiboLink(unwrapped) ?? unwrapped;
      final isDetailLink = weiboStatusId(resolved) != null;
      final targetUrl = isDetailLink || fallbackId == null
          ? trimmedUrl
          : 'https://m.weibo.cn/detail/$fallbackId';
      final segment = widget.onLinkSegment;
      if (segment != null) {
        segment(targetUrl, text);
        return;
      }
      final link = widget.onLink;
      if (link != null) {
        link(targetUrl);
        return;
      }
    }
    final openOwner = widget.onOpenOwner;
    if (openOwner != null) {
      openOwner();
      return;
    }
    final ownerId = widget.statusId.trim();
    final link = widget.onLink;
    if (link != null && ownerId.isNotEmpty) {
      link('https://m.weibo.cn/detail/$ownerId');
    }
  }

  Repo? _maybeRepo() {
    try {
      return context.read<Repo>();
    } on Object {
      return null;
    }
  }

  void _scheduleLongTextFetch() {
    if (!widget.autoExpandText || !widget.isLongText) return;
    final id = widget.statusId.trim();
    if (id.isEmpty || _requestedId == id) return;
    _requestedId = id;
    _autoFetchFailed = false;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _requestedId != id || widget.statusId.trim() != id) {
        return;
      }
      if (!widget.autoExpandText || !widget.isLongText) {
        _requestedId = null;
        return;
      }
      final repo = _maybeRepo();
      if (repo == null) {
        if (mounted) setState(() => _autoFetchFailed = true);
        return;
      }
      final content = await repo.longTextContent(id);
      if (!mounted || _requestedId != id || widget.statusId.trim() != id) {
        return;
      }
      if (content == null || content.trim().isEmpty) {
        setState(() => _autoFetchFailed = true);
        return;
      }
      setState(() {
        _longHtml = content;
        _autoFetchFailed = false;
      });
    });
  }

  String _urlKey(String raw) {
    final trimmed = raw.trim();
    if (trimmed.startsWith('http://')) {
      return 'https://${trimmed.substring('http://'.length)}';
    }
    return trimmed;
  }

  List<Pic> _inlinePics(List<String> urls) {
    if (urls.isEmpty) return const [];
    final seen = <String>{};
    for (final pic in widget.existingPics) {
      if (pic.large.trim().isNotEmpty) seen.add(_urlKey(pic.large));
      if (pic.thumb.trim().isNotEmpty) seen.add(_urlKey(pic.thumb));
    }
    final out = <Pic>[];
    for (final url in urls) {
      final key = _urlKey(url);
      if (key.isEmpty || !seen.add(key)) continue;
      out.add(Pic(thumb: url, large: url));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final autoLongHtml =
        widget.autoExpandText &&
            _longHtml != null &&
            _longHtml!.trim().isNotEmpty
        ? _longHtml
        : null;
    final manualLongHtml = widget.longHtmlById?[widget.statusId.trim()];
    final resolvedOwnLong =
        autoLongHtml ??
        (manualLongHtml != null && manualLongHtml.trim().isNotEmpty
            ? manualLongHtml
            : null);
    final useLong = resolvedOwnLong != null;
    final effectiveHtml = useLong ? resolvedOwnLong : widget.html;
    var segments = useLong
        ? splitEdgeSuperTopics(resolvedOwnLong).segments
        : widget.segments;
    if (segments.isEmpty && effectiveHtml.isNotEmpty) {
      segments = parseWeiboHtml(effectiveHtml);
    }
    final baseSegments = segments;
    if (widget.longHtmlById != null && widget.longHtmlById!.isNotEmpty) {
      segments = replaceExpandLayersWithLongText(
        segments,
        widget.longHtmlById!,
      );
    }
    final hasManualExpandedText =
        !widget.autoExpandText &&
        (resolvedOwnLong != null || !identical(segments, baseSegments));
    var inlineUrls = const <String>[];
    if (widget.autoLoadImages) {
      final extracted = extractViewImageLinks(segments);
      segments = extracted.segments;
      inlineUrls = extracted.imageUrls;
    }
    if (widget.repostLineBreaks) {
      segments = applyRepostChainLineBreaks(segments);
    }
    final inlinePics = _inlinePics(inlineUrls);
    final effectivePlain = useLong
        ? stripHtml(effectiveHtml)
        : widget.plainText;
    final autoFetchPending =
        widget.autoExpandText &&
        widget.isLongText &&
        widget.statusId.trim().isNotEmpty &&
        !useLong &&
        !_autoFetchFailed;
    final highlightExpand =
        (!widget.autoExpandText || _autoFetchFailed) &&
        (widget.isLongText ||
            segments.any(
              (seg) =>
                  seg is WeiboLinkSegment && isWeiboExpandLinkSegment(seg),
            ));
    final body = _CollapsibleWeiboText(
      html: effectiveHtml,
      segments: segments,
      plainText: effectivePlain,
      style: widget.style,
      collapsedMaxLines: widget.collapsedMaxLines,
      collapsible: widget.collapsible,
      highlightExpandAffordance: highlightExpand,
      onManualExpand: !widget.autoExpandText
          ? widget.onManualExpand
          : null,
      expandWhenAvailable: hasManualExpandedText,
      expandLoading: _loadingExpandIds.isNotEmpty,
      onLink: widget.onLink,
      onLinkSegment: widget.onLinkSegment,
      onExpandTap: _handleExpandTap,
    );
    // 自动展开模式下全文到达前不展示截断正文：先放加载占位，全文就绪后
    // 用平滑尺寸 + 淡入接上，避免先看到截断再整段换成全文的闪烁。
    final content = autoFetchPending
        ? _AutoLongTextPlaceholder(
            key: const ValueKey('auto-long-loading'),
            textScaler: MediaQuery.textScalerOf(context),
            style: widget.style,
          )
        : widget.autoExpandText
        ? _AutoLongTextReveal(
            key: const ValueKey('auto-long-content'),
            animate: useLong,
            child: body,
          )
        : body;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        content,
        if (!autoFetchPending && inlinePics.isNotEmpty) ...[
          const SizedBox(height: 8),
          PicGrid(
            pics: inlinePics,
            heroScope: widget.heroScope,
            maxVisible: widget.inlineMaxVisible,
            onOverflowTap: widget.onInlineOverflow,
            onOpen: widget.onImage,
            onLongPress: widget.onLongPressImage,
          ),
        ],
      ],
    );
  }
}

/// 自动展开全文尚未返回时的占位：不把截断文本先亮出来，保留一行加载提示。
class _AutoLongTextPlaceholder extends StatelessWidget {
  const _AutoLongTextPlaceholder({
    super.key,
    required this.textScaler,
    required this.style,
  });

  final TextScaler textScaler;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final lineHeight =
        textScaler.scale(style.fontSize ?? 16) * (style.height ?? 1.42);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: lineHeight * 0.5),
      child: Text('正在加载全文…', style: expandAffordanceTextStyle(context)),
    );
  }
}

/// 自动展开全文到达后淡入 + 平滑变高，避免内容/高度硬跳。
class _AutoLongTextReveal extends StatefulWidget {
  const _AutoLongTextReveal({
    super.key,
    required this.animate,
    required this.child,
  });

  final bool animate;
  final Widget child;

  @override
  State<_AutoLongTextReveal> createState() => _AutoLongTextRevealState();
}

class _AutoLongTextRevealState extends State<_AutoLongTextReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
    value: widget.animate ? 0 : 1,
  );
  late final Animation<double> _opacity = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOut,
  );

  @override
  void initState() {
    super.initState();
    if (widget.animate) _controller.forward();
  }

  @override
  void didUpdateWidget(covariant _AutoLongTextReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animate != oldWidget.animate) {
      _controller.value = widget.animate ? 0 : 1;
      if (widget.animate) _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final duration = context.motionDuration(const Duration(milliseconds: 180));
    return AnimatedSize(
      duration: duration,
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: FadeTransition(opacity: _opacity, child: widget.child),
    );
  }
}

/// 超长正文折叠 / 展开容器：只在列表态启用，真实测量文字是否超过 [collapsedMaxLines]。
class _CollapsibleWeiboText extends StatefulWidget {
  const _CollapsibleWeiboText({
    required this.html,
    this.segments,
    required this.plainText,
    required this.style,
    required this.collapsedMaxLines,
    required this.collapsible,
    this.highlightExpandAffordance = false,
    this.onManualExpand,
    this.expandWhenAvailable = false,
    this.expandLoading = false,
    this.onLink,
    this.onLinkSegment,
    this.onExpandTap,
  });

  final String html;
  final List<WeiboSegment>? segments;
  final String plainText;
  final TextStyle style;
  final int collapsedMaxLines;
  final bool collapsible;
  final bool highlightExpandAffordance;
  final Future<void> Function()? onManualExpand;

  /// 手动展开全文拉回本层全文后自动展开行数折叠，避免拉回后仍停在折叠态。
  final bool expandWhenAvailable;

  /// 正文内展开入口正在拉取全文时显示轻量反馈。
  final bool expandLoading;
  final ValueChanged<String>? onLink;
  final void Function(String url, String text)? onLinkSegment;
  final void Function(String url, String text)? onExpandTap;

  @override
  State<_CollapsibleWeiboText> createState() => _CollapsibleWeiboTextState();
}

class _CollapsibleWeiboTextState extends State<_CollapsibleWeiboText> {
  bool _expanded = false;
  bool _manualExpandPending = false;

  @override
  void initState() {
    super.initState();
    _expanded = widget.expandWhenAvailable;
  }

  @override
  void didUpdateWidget(covariant _CollapsibleWeiboText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_manualExpandPending &&
        !oldWidget.expandWhenAvailable &&
        widget.expandWhenAvailable) {
      _expanded = true;
    }
  }

  String _measureText() {
    final segments = widget.segments ?? parseWeiboHtml(widget.html);
    if (segments.isEmpty) return widget.plainText;
    final buffer = StringBuffer();
    for (final seg in segments) {
      switch (seg) {
        case WeiboTextSegment(:final text):
          buffer.write(text);
        case WeiboLinkSegment(:final text):
          buffer.write(text);
        case WeiboEmojiSegment(:final alt):
          buffer.write(alt.isEmpty ? '图' : alt);
      }
    }
    return buffer.toString();
  }

  double _collapseTopOverlay(BuildContext context) {
    var inset = MediaQuery.maybePaddingOf(context)?.top ?? 0.0;
    final topScope = context
        .getInheritedWidgetOfExactType<TopInsetScope>()
        ?.inset;
    if (topScope != null && topScope > inset) inset = topScope;
    final floating = context
        .getInheritedWidgetOfExactType<FloatingBarScope>()
        ?.inset;
    if (floating != null && floating > inset) inset = floating;
    return inset;
  }

  ({ScrollPosition position, double offset})? _captureCollapseAnchor() {
    final anchorState = context
        .findAncestorStateOfType<_StatusCardAnchorState>();
    final targetContext = anchorState?.anchorContext ?? context;
    final target = targetContext.findRenderObject();
    if (target == null || !target.attached) return null;
    ScrollableState? scrollable = Scrollable.maybeOf(targetContext);
    while (scrollable != null) {
      final direction = scrollable.axisDirection;
      if (direction == AxisDirection.up || direction == AxisDirection.down) {
        break;
      }
      scrollable = Scrollable.maybeOf(scrollable.context);
    }
    if (scrollable == null) return null;
    final position = scrollable.position;
    if (!position.hasPixels || !position.hasViewportDimension) return null;
    final viewport = RenderAbstractViewport.maybeOf(target);
    if (viewport == null) return null;
    final reveal = viewport.getOffsetToReveal(target, 0.0).offset;
    final overlay = _collapseTopOverlay(context);
    return (position: position, offset: reveal - overlay);
  }

  void _jumpToCollapseAnchor(
    ({ScrollPosition position, double offset}) anchor,
  ) {
    final position = anchor.position;
    if (!position.hasContentDimensions ||
        !position.hasPixels ||
        !position.hasViewportDimension) {
      return;
    }
    final target = anchor.offset
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    if ((position.pixels - target).abs() < 0.5) return;
    position.jumpTo(target);
  }

  Future<void> _toggleExpanded() async {
    if (_manualExpandPending) return;
    final willExpand = !_expanded;
    if (willExpand) {
      final expand = widget.onManualExpand;
      if (expand == null) {
        setState(() => _expanded = true);
        return;
      }
      // 先保持折叠态并显示加载文案，等全文（或失败）返回后一次展开到最终高度。
      setState(() => _manualExpandPending = true);
      try {
        await expand();
      } on Object {
        // 拉取失败也要展开到截断文本，入口仍保留在正文里。
      }
      if (!mounted) return;
      setState(() {
        _manualExpandPending = false;
        _expanded = true;
      });
      return;
    }
    // 收起前先记下卡片顶部的绝对滚动位置，并立刻定位过去；随后同一帧内
    // 折叠正文高度，卡片顶部仍停在原处。帧末再按新的 maxScrollExtent 校正一次，
    // 覆盖 sliver 列表高度骤变和列表末尾滚动范围变小的情况。
    final anchor = _captureCollapseAnchor();
    if (anchor != null) _jumpToCollapseAnchor(anchor);
    setState(() => _expanded = false);
    if (anchor != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _jumpToCollapseAnchor(anchor);
      });
    }
  }

  Widget _expandLoadingIndicator(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 2),
      child: Text(
        '正在加载全文…',
        style: expandAffordanceTextStyle(context),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.collapsible) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          WeiboText(
            html: widget.html,
            segments: widget.segments,
            style: widget.style,
            maxLines: 10000,
            highlightExpandAffordance: widget.highlightExpandAffordance,
            onLink: widget.onLink,
            onLinkSegment: widget.onLinkSegment,
            onExpandTap: widget.onExpandTap,
          ),
          if (widget.expandLoading || _manualExpandPending)
            _expandLoadingIndicator(context),
        ],
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        var overflows = false;
        if (maxWidth.isFinite && maxWidth > 0) {
          final text = _measureText();
          if (text.length > 60) {
            final painter = TextPainter(
              text: TextSpan(text: text, style: widget.style),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
              maxLines: widget.collapsedMaxLines,
            )..layout(maxWidth: maxWidth);
            overflows = painter.didExceedMaxLines;
            painter.dispose();
          }
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            WeiboText(
              html: widget.html,
              segments: widget.segments,
              style: widget.style,
              maxLines: _expanded ? 10000 : widget.collapsedMaxLines,
              highlightExpandAffordance: widget.highlightExpandAffordance,
              onLink: widget.onLink,
              onLinkSegment: widget.onLinkSegment,
              onExpandTap: widget.onExpandTap,
            ),
            if (widget.expandLoading || _manualExpandPending)
              _expandLoadingIndicator(context),
            if (overflows || _expanded)
              GestureDetector(
                onTap: _toggleExpanded,
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.only(top: 5, bottom: 2, right: 12),
                  child: Text(
                    _expanded ? '收起' : '展开全文',
                    style: expandAffordanceTextStyle(context),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.status,
    this.onUser,
    this.onEditHistory,
    this.showTopBadge = false,
    this.showReads = false,
  });

  final Status status;
  final ValueChanged<User>? onUser;
  final VoidCallback? onEditHistory;
  final bool showTopBadge;
  final bool showReads;

  @override
  Widget build(BuildContext context) {
    final user = status.user;
    final uid = user?.id ?? '';
    final authorName = remarkNameOf(context, uid, user?.name ?? '微博');
    final hasRemark = hasRemarkOf(context, uid);
    var flat = false;
    try {
      flat = context.select<Settings, bool>((s) => s.flatStatusStyle);
    } on Object {
      // 独立预览 / 单测里可能没注入 Settings，按卡片风格处理。
    }
    // 扁平风格对齐微博国际版：时间来源一行灰字，不再把精确时间与 IP 属地
    // 全塞进来，避免头部一行过于拥挤。
    final meta = flat
        ? [
            formatWeiboTime(status.createdAt),
            if (status.source.isNotEmpty) status.source,
          ].join(' ')
        : joinMeta([
            formatWeiboTime(status.createdAt),
            // 「1小时前」这类相对时间再补一条准确发布时间。
            if (isRelativeWeiboTime(status.createdAt))
              formatWeiboTimeExact(status.createdAt),
            status.source,
            if (status.region.isNotEmpty) status.region,
          ]);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Avatar(
          url: user?.avatar ?? '',
          size: 40,
          onTap: user == null ? null : () => onUser?.call(user),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // 只有头像和昵称这一小块进博主主页；昵称右侧与时间行的空白
              // 不拦手势，让点击落到卡片上打开原博。
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: user == null ? null : () => onUser?.call(user),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        authorName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.tuneText(
                          AppTextStyle.subheadline,
                          FontCategory.author,
                          emphasized: true,
                          fontSize: 15,
                          color: context.colorScheme.onSurface,
                        ),
                      ),
                    ),
                    if (hasRemark)
                      AuthorRemarkMark(
                        color: context.colorScheme.onSurfaceVariant,
                      ),
                    if (!flat &&
                        user != null &&
                        SexBadge.supports(user.sex)) ...[
                      const SizedBox(width: 4),
                      SexBadge(sex: user.sex),
                    ],
                    if (user?.verified == true) ...[
                      const SizedBox(width: 4),
                      const VerifiedBadge(),
                    ],
                    if (user != null && user.membership != Membership.none) ...[
                      const SizedBox(width: 4),
                      MemberBadge(svip: user.membership == Membership.svip),
                    ],
                    if (!flat && user?.fanBadge != null) ...[
                      const SizedBox(width: 4),
                      FanBadgeChip(badge: user!.fanBadge!),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 2),
              Text(
                meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.caption1.of(context).copyWith(
                  fontSize: 12,
                  color: context.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        if (showReads && status.reads > 0)
          Padding(
            padding: const EdgeInsets.only(left: 6),
            child: _ReadsTag(reads: status.reads),
          ),
        if (showTopBadge && status.isTop)
          const Padding(
            padding: EdgeInsets.only(left: 6),
            child: _TopBadge(),
          ),
        if (status.isEdited)
          Padding(
            padding: const EdgeInsets.only(left: 6),
            child: _EditedTag(onTap: onEditHistory),
          ),
      ],
    );
  }
}

/// 详情页卡片右上角的阅读量标签。
class _ReadsTag extends StatelessWidget {
  const _ReadsTag({required this.reads});

  final int reads;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final countText = formatCount(reads);
    final fg = scheme.onSurfaceVariant;
    final bg = scheme.surfaceContainerHighest.withValues(alpha: 0.7);
    return Semantics(
      label: '阅读量 $countText',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: ShapeDecoration(color: bg, shape: AppShape.full),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            GlyphIcon(Glyphs.eye, size: 11, color: fg),
            const SizedBox(width: 3),
            Text(
              '阅读 $countText',
              maxLines: 1,
              style: AppTextStyle.caption2.of(context).copyWith(
                fontSize: 11,
                fontWeight: FontWeight.w400,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 卡片右上角与转发块里的「已编辑」标签：支持直接点击查看编辑历史。
class _EditedTag extends StatelessWidget {
  const _EditedTag({this.onTap, this.compact = false});

  final VoidCallback? onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final clickable = onTap != null;
    final fg = clickable ? scheme.primary : scheme.onSurfaceVariant;
    final bg = clickable
        ? scheme.primaryContainer.withValues(alpha: 0.55)
        : scheme.surfaceContainerHighest.withValues(alpha: 0.7);
    final pill = Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 7,
        vertical: compact ? 2 : 3,
      ),
      decoration: ShapeDecoration(color: bg, shape: AppShape.full),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          GlyphIcon(HoboGlyphs.edit, size: compact ? 10 : 11, color: fg),
          const SizedBox(width: 3),
          Text(
            '已编辑',
            style: AppTextStyle.caption2.of(context).copyWith(
              fontSize: compact ? 10 : 11,
              fontWeight: clickable ? FontWeight.w500 : FontWeight.w400,
              color: fg,
            ),
          ),
        ],
      ),
    );
    if (!clickable) return pill;
    return Semantics(
      button: true,
      label: '查看编辑历史',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: pill,
        ),
      ),
    );
  }
}

/// 话题链接卡：部分带话题的微博会附带一条 `page_info` 网页卡，标题就是
/// `#话题#`、链接指向 m.weibo.cn 的话题页。话题本身在正文中已经可点，
/// 这张卡只是重复入口，不再展示。普通外链网页摘要卡不受影响。
bool _isTopicLinkCard(WebCardInfo? card) {
  if (card == null) return false;
  final title = card.title.replaceAll('\u00a0', ' ').trim();
  if (title.length >= 3 && title.startsWith('#') && title.endsWith('#')) {
    return true;
  }
  final uri = Uri.tryParse(card.url.trim());
  if (uri == null) return false;
  final host = uri.host.toLowerCase();
  final path = uri.path.toLowerCase();
  return (host == 'm.weibo.cn' || host == 'weibo.cn') &&
      path.startsWith('/k/');
}

/// 兼容旧缓存：若 `status.webCard` 仍是一张指向超话容器的 `【超话】` 网页摘要卡，
/// 提升为超话眉标并隐藏冗余灰卡。
SuperTopicBadge? _webCardSuperTopic(WebCardInfo? card) {
  if (card == null) return null;
  final raw = card.url.trim();
  if (raw.isEmpty) return null;
  final unwrapped = unwrapSinaUrl(raw) ?? raw;
  final resolved = resolveWeiboLink(unwrapped) ?? unwrapped;
  var cid = superTopicId(resolved);
  if (cid == null) {
    final uri = Uri.tryParse(resolved);
    if (uri != null &&
        uri.host.toLowerCase() == 'm.weibo.cn' &&
        uri.path.startsWith('/p/')) {
      cid = normalizedSuperTopicId(uri.path.substring('/p/'.length).split('/').first);
    }
  }
  if (cid == null) return null;
  final title = card.title
      .replaceFirst(RegExp(r'^(?:【超话】|\[超话\])\s*'), '')
      .replaceAll(RegExp(r'^#+|#+$'), '')
      .replaceAll('\u00a0', ' ')
      .trim();
  if (title.isEmpty) return null;
  return SuperTopicBadge(containerId: cid, title: title, url: card.url);
}

/// 汇总一条微博的结构化超话（来自 `tag_struct` 与缓存）及正文首尾剥离出的超话，
/// 按容器 ID 去重并排除当前所在超话页面上下文（[hiddenSuperTopicId]）。
List<SuperTopicBadge> _resolveSuperTopics(
  Status status,
  List<({String containerId, String title, String url})> edgeTopics,
  String? hiddenSuperTopicId, {
  SuperTopicBadge? extra,
}) {
  final hidden = hiddenSuperTopicId == null
      ? null
      : normalizedSuperTopicId(hiddenSuperTopicId);
  final out = <SuperTopicBadge>[];
  final seen = <String>{};
  void add(String rawCid, String title, String url) {
    final cid = normalizedSuperTopicId(rawCid) ?? rawCid.trim().toLowerCase();
    if (cid.isEmpty || cid == hidden || !seen.add(cid)) return;
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) return;
    out.add(SuperTopicBadge(containerId: cid, title: cleanTitle, url: url));
  }

  for (final topic in status.superTopics) {
    add(topic.containerId, topic.title, topic.url);
  }
  for (final edge in edgeTopics) {
    add(edge.containerId, edge.title, edge.url);
  }
  if (extra != null) add(extra.containerId, extra.title, extra.url);
  return out;
}

class _SuperTopicRow extends StatelessWidget {
  const _SuperTopicRow({required this.topics, this.onTap});

  final List<SuperTopicBadge> topics;
  final ValueChanged<SuperTopicBadge>? onTap;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final topic in topics)
          _SuperTopicChip(
            topic: topic,
            onTap: onTap == null ? null : () => onTap!(topic),
          ),
      ],
    );
  }
}

/// 超话胶囊：复用 [HoboGlyphs.superTopic] 双环钻石图标。
/// 方案 B 中作为主卡正文上方眉标，转发块则使用 [compact] 轻量样式。
class _SuperTopicChip extends StatelessWidget {
  const _SuperTopicChip({
    required this.topic,
    this.onTap,
    this.compact = false,
  });

  final SuperTopicBadge topic;
  final VoidCallback? onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final fg = scheme.primary;
    final bg = scheme.primary.withValues(alpha: dark ? 0.16 : 0.10);
    final borderSide = compact
        ? BorderSide.none
        : BorderSide(color: scheme.primary.withValues(alpha: dark ? 0.30 : 0.22));
    final chip = Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 8,
        vertical: compact ? 2 : 3,
      ),
      decoration: ShapeDecoration(
        color: bg,
        shape: RoundedSuperellipseBorder(
          borderRadius: AppRadius.full,
          side: borderSide,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          GlyphIcon(HoboGlyphs.superTopic, size: compact ? 10 : 12, color: fg),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              topic.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.caption1.of(context).copyWith(
                fontSize: compact ? 10.5 : 12,
                fontWeight: FontWeight.w500,
                height: 1.25,
                color: fg,
              ),
            ),
          ),
          if (!compact) ...[
            const SizedBox(width: 1),
            GlyphIcon(Glyphs.chevronForward, size: 11, color: fg),
          ],
        ],
      ),
    );
    if (onTap == null) return chip;
    return Semantics(
      button: true,
      label: '进入超话 ${topic.title}',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: chip,
      ),
    );
  }
}

class _VisibilityTag extends StatelessWidget {
  const _VisibilityTag({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: ShapeDecoration(
        color: context.colorScheme.primaryContainer.withValues(alpha: 0.6),
        shape: AppShape.full,
      ),
      child: Text(
        label,
        style: AppTextStyle.caption2.of(context).copyWith(
          fontSize: 11,
          color: context.colorScheme.onPrimaryContainer,
        ),
      ),
    );
  }
}

/// 九宫格。单图按原图比例完整显示（竖图不裁切），两张/四张走两列，其余三列。
///
/// 给了 [maxVisible] 且图片更多时只摆前 [maxVisible] 张，最后一格盖遮罩写剩余张数
/// （总数 14 → 显示 `+5`），点它走 [onOverflowTap] 去详情页看全部。
class PicGrid extends StatelessWidget {
  const PicGrid({
    super.key,
    required this.pics,
    this.onOpen,
    this.onLongPress,
    this.hero = true,
    this.heroScope,
    this.maxWidthFactor = 1,
    this.maxVisible,
    this.onOverflowTap,
    this.overlayBuilder,
    this.canInteract,
  });

  final List<Pic> pics;
  final void Function(List<Pic> pics, int index)? onOpen;

  /// 长按缩略图（看原图 / 存到相册）。
  final void Function(List<Pic> pics, int index)? onLongPress;

  /// 可选：为图格叠加标记层（编辑历史的「新增 / 删除」）。返回值直接放进图格的
  /// Stack 顶层，可返回 `Positioned.fill(...)` 等定位组件；返回 null 表示不加。
  final Widget? Function(int index, Pic pic)? overlayBuilder;

  /// 可选：第 [index] 张图是否响应点击 / 长按；返回 false 时仅作展示（如已删除的旧图）。
  final bool Function(int index, Pic pic)? canInteract;

  /// 是否启用 Hero 展开动画。配合 [heroScope] 为每处上下文生成唯一 tag，
  /// 转发块与评论区也能安全参与无缝展开动画。
  final bool hero;

  /// Hero 作用域前缀（如微博 id、转发块 id、评论 id），避免同屏重图冲突。
  final String? heroScope;

  /// 整格最宽占可用宽度的比例：评论区的图比正文小一号。
  final double maxWidthFactor;

  /// 最多摆多少张，超出时最后一格显示 `+N`；null 表示不折叠（详情页看全部）。
  final int? maxVisible;

  /// 点 `+N` 那一格：跳去微博详情看全部图片。
  final VoidCallback? onOverflowTap;

  List<Pic> get _taggedPics {
    if (!hero) return pics;
    final scope = heroScope;
    if (scope == null || scope.isEmpty) return pics;
    return [
      for (var i = 0; i < pics.length; i++)
        pics[i].heroTag.isNotEmpty
            ? pics[i]
            : pics[i].withHeroTag('$scope#$i:${picHeroTag(pics[i])}'),
    ];
  }

  int _columnsFor(int count) => count == 1
      ? 1
      : (count == 2 || count == 4)
      ? 2
      : 3;

  @override
  Widget build(BuildContext context) {
    if (pics.isEmpty) return const SizedBox.shrink();
    final items = _taggedPics;
    final limit = maxVisible;
    final overflow = limit != null && limit > 0 && items.length > limit;
    final shown = overflow ? items.sublist(0, limit) : items;
    final moreLabel = overflow ? '+${items.length - limit}' : null;
    final columns = _columnsFor(shown.length);
    return LayoutBuilder(
      builder: (context, constraints) {
        final full = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 320.0;
        // 宽栏（平板单栏 / 双栏右半边）里单图不跟着一路放大：上限走
        // [mediaMaxWidthFor]，手机上的可用宽度远小于它，尺寸逐像素不变。
        final available = mediaMaxWidthFor(full) * maxWidthFactor;
        if (shown.length == 1) {
          final pic = items.first;
          final enabled = canInteract == null || canInteract!(0, pic);
          final ratio = pic.width > 0 && pic.height > 0
              ? pic.width / pic.height
              : 3 / 4;
          // 竖图不放大、不裁切：按原比例缩到卡片左侧，和参考图的单图观感一致。
          final portrait = ratio < 1;
          return Align(
            alignment: AlignmentDirectional.centerStart,
            child: SizedBox(
              width: available,
              child: Row(
                children: [
                  Flexible(
                    child: FractionallySizedBox(
                      widthFactor: portrait ? 0.52 : 1.0,
                      alignment: AlignmentDirectional.centerStart,
                      child: _SinglePic(
                        pic: pic,
                        hero: hero,
                        aspectRatio: ratio.clamp(0.55, 2.2),
                        width: available * (portrait ? 0.52 : 1.0),
                        onTap: onOpen == null || !enabled
                            ? null
                            : () => onOpen!(items, 0),
                        onLongPress: onLongPress == null || !enabled
                            ? null
                            : () => onLongPress!(items, 0),
                        overlay: overlayBuilder?.call(0, pic),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        }
        // 卡片宽是确定的，按格宽下采样解码，九宫格不再整张原图进显存。
        final cellWidth = (available - 4.0 * (columns - 1)) / columns;
        final rows = <Widget>[];
        for (var row = 0; row * columns < shown.length; row++) {
          final slice = shown.skip(row * columns).take(columns).toList();
          rows.add(
            Padding(
              padding: EdgeInsets.only(top: row == 0 ? 0 : 4),
              child: SizedBox(
                width: available,
                child: Row(
                  children: [
                    for (var col = 0; col < columns; col++) ...[
                      if (col > 0) const SizedBox(width: 4),
                      Expanded(
                        child: col < slice.length
                            ? () {
                                final index = row * columns + col;
                                final pic = slice[col];
                                final enabled = canInteract == null ||
                                    canInteract!(index, pic);
                                // 折叠时最后一格显示 `+N`，点了去微博详情看全部。
                                final isMoreTile =
                                    overflow && index == shown.length - 1;
                                VoidCallback? onTap;
                                if (isMoreTile) {
                                  onTap =
                                      onOverflowTap ??
                                      (onOpen == null
                                          ? null
                                          : () => onOpen!(items, index));
                                } else if (onOpen != null) {
                                  onTap = () => onOpen!(items, index);
                                }
                                return _PicTile(
                                  pic: pic,
                                  hero: hero,
                                  width: cellWidth > 0 ? cellWidth : null,
                                  moreLabel: isMoreTile ? moreLabel : null,
                                  onTap: enabled ? onTap : null,
                                  onLongPress: onLongPress == null || !enabled
                                      ? null
                                      : () => onLongPress!(items, index),
                                  overlay: overlayBuilder?.call(index, pic),
                                );
                              }()
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: rows,
        );
      },
    );
  }
}

/// 单图预览：按原图比例完整显示，竖图不裁切；列表内用 mw690 尺寸解码，看图页再拉原图。
class _SinglePic extends StatelessWidget {
  const _SinglePic({
    required this.pic,
    required this.aspectRatio,
    required this.width,
    this.hero = true,
    this.onTap,
    this.onLongPress,
    this.overlay,
  });

  final Pic pic;
  final double aspectRatio;
  final double width;
  final bool hero;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// 叠在图片最上层的标记（如编辑历史的「新增 / 删除」）。
  final Widget? overlay;

  @override
  Widget build(BuildContext context) {
    final raw = pic.large.isNotEmpty ? pic.large : pic.thumb;
    // 动图不能走 sizedImageUrl 降级成 /mw690/：微博 CDN 对部分动图的缩略档只返回首帧静图。
    final url = pic.isGif ? raw : sizedImageUrl(raw, 690);
    // 超长截屏在列表里只露出一小段比例框，限制解码宽度避免单张就打爆内存图片缓存。
    final isTallLong = pic.width > 0 && pic.height > pic.width * 3;
    final radius = context.corner(AppCorner.md);
    final image = RemoteImage(
      url: url,
      width: width,
      maxCacheWidth: isTallLong ? 480 : 1080,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.medium,
      placeholderColor: context.colorScheme.surfaceContainerHighest,
    );
    Widget tile = ImagePressFeedback(
      cornerRadius: radius,
      enabled: onTap != null || onLongPress != null,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: AspectRatio(
          aspectRatio: aspectRatio,
          child: Stack(
            fit: StackFit.expand,
            children: [
              image,
              if (pic.isLive)
                const Positioned(
                  right: 8,
                  top: 8,
                  child: _LiveBadge(),
                )
              else if (pic.isGif)
                const Positioned(
                  right: 8,
                  top: 8,
                  child: _GifBadge(),
                ),
              ?overlay,
            ],
          ),
        ),
      ),
    );
    if (hero) {
      tile = ImageOriginAnchor(
        tag: picHeroTag(pic),
        cornerRadius: radius,
        fit: BoxFit.cover,
        child: tile,
      );
    }
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: tile,
    );
  }
}

class _LiveBadge extends StatelessWidget {
  const _LiveBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: const ShapeDecoration(
        color: Color(0x99000000),
        shape: AppShape.full,
      ),
      child: Text(
        'LIVE',
        style: AppTextStyle.caption2.of(context).copyWith(
          fontSize: 9,
          fontWeight: FontWeight.w700,
          color: const Color(0xFFFFFFFF),
        ),
      ),
    );
  }
}

class _GifBadge extends StatelessWidget {
  const _GifBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: const ShapeDecoration(
        color: Color(0x99000000),
        shape: AppShape.full,
      ),
      child: Text(
        'GIF',
        style: AppTextStyle.caption2.of(context).copyWith(
          fontSize: 9,
          fontWeight: FontWeight.w700,
          color: const Color(0xFFFFFFFF),
        ),
      ),
    );
  }
}

class _PicTile extends StatelessWidget {
  const _PicTile({
    required this.pic,
    this.hero = true,
    this.width,
    this.onTap,
    this.onLongPress,
    this.moreLabel,
    this.overlay,
  });

  final Pic pic;
  final bool hero;
  final double? width;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// 超出九宫格时最后一格盖一层暗色遮罩并写 `+N`。
  final String? moreLabel;

  /// 叠在图片最上层的标记（如编辑历史的「新增 / 删除」）。
  final Widget? overlay;

  @override
  Widget build(BuildContext context) {
    final url = pic.thumb.isNotEmpty ? pic.thumb : pic.large;
    final isTallLong = pic.width > 0 && pic.height > pic.width * 3;
    final radius = context.corner(AppCorner.md);
    final image = RemoteImage(
      url: url,
      width: width,
      height: null,
      maxCacheWidth: isTallLong ? 360 : 720,
      fit: BoxFit.cover,
      placeholderColor: context.colorScheme.surfaceContainerHighest,
    );
    Widget tile = ImagePressFeedback(
      cornerRadius: radius,
      enabled: onTap != null || onLongPress != null,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: AspectRatio(
          aspectRatio: 1,
          child: Stack(
            fit: StackFit.expand,
            children: [
              image,
              if (moreLabel != null && moreLabel!.isNotEmpty) ...[
                const Positioned.fill(
                  child: ColoredBox(color: Color(0x99000000)),
                ),
                Positioned.fill(
                  child: Center(
                    child: Text(
                      moreLabel!,
                      style: const TextStyle(
                        color: Color(0xFFFFFFFF),
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        height: 1.1,
                      ),
                    ),
                  ),
                ),
              ],
              if (pic.isLive)
                const Positioned(
                  right: 6,
                  top: 6,
                  child: _LiveBadge(),
                )
              else if (pic.isGif)
                const Positioned(
                  right: 6,
                  top: 6,
                  child: _GifBadge(),
                ),
              ?overlay,
            ],
          ),
        ),
      ),
    );
    if (hero && moreLabel == null) {
      tile = ImageOriginAnchor(
        tag: picHeroTag(pic),
        cornerRadius: radius,
        fit: BoxFit.cover,
        child: tile,
      );
    }
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: tile,
    );
  }
}

/// 卡片上的媒体区（方案 B）：
/// - 纯图片：保持原样走 [PicGrid]（不改变纯图帖行为与 Hero tag）；
/// - 单视频：自适应比例（钳制 `[0.75, 16/9]`）+ 底部暗角渐变标题 + 右下 `▶ 时长`；
/// - 2 个视频：2 列并排（均明确横屏用 `4:3`，否则 `4:5`），画面中央通透；
/// - 1 视频 + 1 图：`1 大 + 1 小` 横排（视频居左主位 `1.35:1`，图片居右）；
/// - 3 个视频：`1 大 + 2 小` 焦点栅格；
/// - 4+ 个视频 / 3+ 项混排：首个视频置顶 `16:9` 主画幅 + 下方等宽缩略条（最多 4 格，
///   多余项在第 4 格叠加 `+N`，点 `+N` 或底部提示可原位展开为 3 列 `1:1` 完整网格）。
class StatusMediaView extends StatefulWidget {
  const StatusMediaView({
    super.key,
    required this.media,
    this.heroScope,
    this.onImage,
    this.onLongPressImage,
    this.onVideo,
    this.compact = false,
    this.maxVisiblePics,
    this.onOpenOverflow,
  });

  final List<StatusMedia> media;

  /// Hero 作用域前缀；为空时本块不参与展开动画（避免同屏重图撞 tag）。
  final String? heroScope;
  final void Function(List<Pic> pics, int index)? onImage;
  final void Function(List<Pic> pics, int index)? onLongPressImage;

  /// 打开播放器：带上这条微博的全部视频与当前是第几个。
  final void Function(List<VideoInfo> videos, int index)? onVideo;

  /// 转发块内使用紧凑尺寸。
  final bool compact;

  /// 纯图帖子最多摆几张，超出时最后一格盖遮罩写 `+N`；null 表示全部展示。
  final int? maxVisiblePics;

  /// 点 `+N` 那一格：进微博详情看全部图片。
  final VoidCallback? onOpenOverflow;

  @override
  State<StatusMediaView> createState() => _StatusMediaViewState();
}

class _StatusMediaViewState extends State<StatusMediaView> {
  static const double _gap = 3.0;
  static const double _innerRadius = 4.0;
  bool _expanded = false;

  @override
  void didUpdateWidget(covariant StatusMediaView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.media.length != widget.media.length ||
        oldWidget.heroScope != widget.heroScope) {
      _expanded = false;
    }
  }

  ({
    List<_IndexedMedia> items,
    List<Pic> pics,
    List<VideoInfo> videos,
  })
  _indexMedia() {
    final hero = widget.heroScope != null && widget.heroScope!.isNotEmpty;
    final scope = widget.heroScope;
    final items = <_IndexedMedia>[];
    final pics = <Pic>[];
    final videos = <VideoInfo>[];
    for (final raw in widget.media) {
      if (raw.video != null) {
        final v = raw.video!;
        final vIdx = videos.length;
        videos.add(v);
        items.add(_IndexedMedia.video(v, vIdx));
      } else if (raw.pic != null) {
        var p = raw.pic!;
        final pIdx = pics.length;
        if (hero && scope != null && p.heroTag.isEmpty) {
          p = p.withHeroTag('$scope#p$pIdx:${picHeroTag(p)}');
        }
        pics.add(p);
        items.add(_IndexedMedia.pic(p, pIdx));
      }
    }
    return (items: items, pics: pics, videos: videos);
  }

  static bool _isVideoLandscape(VideoInfo video) {
    final q = video.current;
    if (q == null || q.width <= 0 || q.height <= 0) return false;
    return q.width / q.height > 1.2;
  }

  static double? _videoAspect(VideoInfo video) {
    final q = video.current;
    if (q == null || q.width <= 0 || q.height <= 0) return null;
    return (q.width / q.height).clamp(0.75, 16 / 9);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.media.isEmpty) return const SizedBox.shrink();
    final indexed = _indexMedia();
    final items = indexed.items;
    final pics = indexed.pics;
    final videos = indexed.videos;
    final hero = widget.heroScope != null && widget.heroScope!.isNotEmpty;

    // 纯图片保持 PicGrid 原样渲染，确保既有行为与 Hero 作用域不变。
    if (videos.isEmpty) {
      return PicGrid(
        pics: [
          for (final item in widget.media)
            if (item.pic != null) item.pic!,
        ],
        heroScope: widget.heroScope,
        hero: hero,
        maxVisible: widget.maxVisiblePics,
        onOverflowTap: widget.onOpenOverflow,
        onOpen: widget.onImage,
        onLongPress: widget.onLongPressImage,
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final full = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width - 64;
        final available = mediaMaxWidthFor(full);
        final outerRadius = context.corner(AppCorner.md);

        if (items.length == 1) {
          final video = videos.single;
          final rawAspect = _videoAspect(video);
          final portrait = rawAspect != null && rawAspect < 1;
          final boxWidth = available * (portrait ? 0.68 : 1.0);
          return Align(
            alignment: AlignmentDirectional.centerStart,
            child: SizedBox(
              width: boxWidth,
              child: _VideoBlock(
                key: const ValueKey('video-tile-1'),
                video: video,
                aspectRatio: rawAspect ?? (16 / 9),
                width: boxWidth,
                onTap: () => widget.onVideo?.call(videos, 0),
              ),
            ),
          );
        }

        if (items.length == 2) {
          if (pics.isEmpty) {
            final bothLandscape =
                _isVideoLandscape(videos[0]) && _isVideoLandscape(videos[1]);
            final ratio = bothLandscape ? (4 / 3) : (4 / 5);
            final cellW = (available - _gap) / 2;
            return Align(
              alignment: AlignmentDirectional.centerStart,
              child: SizedBox(
                width: available,
                child: _buildTwoVideoRow(
                  items: items,
                  videos: videos,
                  cellWidth: cellW,
                  aspectRatio: ratio,
                  outerRadius: outerRadius,
                ),
              ),
            );
          }
          // 1 视频 + 1 图片：视频居左占更大比例（1.35 : 1），图片居右。
          final videoItem = items.firstWhere((e) => e.isVideo);
          final picItem = items.firstWhere((e) => !e.isVideo);
          final height = widget.compact
              ? (available * 0.48).clamp(124.0, 320.0)
              : (available * 0.50).clamp(148.0, 360.0);
          final leftW = (available - _gap) * (135 / 235);
          final rightW = available - _gap - leftW;
          return Align(
            alignment: AlignmentDirectional.centerStart,
            child: SizedBox(
              width: available,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(outerRadius),
                child: SizedBox(
                  height: height,
                  child: Row(
                    children: [
                      Expanded(
                        flex: 135,
                        child: _buildTile(
                          item: videoItem,
                          pics: pics,
                          videos: videos,
                          hero: hero,
                          width: leftW,
                          showVideoOrder: false,
                        ),
                      ),
                      const SizedBox(width: _gap),
                      Expanded(
                        flex: 100,
                        child: _buildTile(
                          item: picItem,
                          pics: pics,
                          videos: videos,
                          hero: hero,
                          width: rightW,
                          showVideoOrder: false,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }

        // 3 个视频：方案 B 的「1 大 + 2 小」焦点栅格。
        if (items.length == 3 && pics.isEmpty) {
          final height = widget.compact
              ? (available * 0.56).clamp(148.0, 340.0)
              : (available * 0.60).clamp(168.0, 400.0);
          final leftW = (available - _gap) * (155 / 255);
          final rightW = available - _gap - leftW;
          return Align(
            alignment: AlignmentDirectional.centerStart,
            child: SizedBox(
              width: available,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(outerRadius),
                child: SizedBox(
                  height: height,
                  child: Row(
                    children: [
                      Expanded(
                        flex: 155,
                        child: _buildTile(
                          item: items[0],
                          pics: pics,
                          videos: videos,
                          hero: hero,
                          width: leftW,
                          showVideoOrder: true,
                        ),
                      ),
                      const SizedBox(width: _gap),
                      Expanded(
                        flex: 100,
                        child: Column(
                          children: [
                            Expanded(
                              child: _buildTile(
                                item: items[1],
                                pics: pics,
                                videos: videos,
                                hero: hero,
                                width: rightW,
                                showVideoOrder: true,
                                small: true,
                              ),
                            ),
                            const SizedBox(height: _gap),
                            Expanded(
                              child: _buildTile(
                                item: items[2],
                                pics: pics,
                                videos: videos,
                                hero: hero,
                                width: rightW,
                                showVideoOrder: true,
                                small: true,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }

        // 4+ 个视频 或 3+ 项混排：方案 B「首个视频置顶 16:9 + 下方缩略条」。
        final heroItem = items.firstWhere((e) => e.isVideo);
        final rest = items.where((e) => !identical(e, heroItem)).toList();
        final hasOverflow = rest.length > 4;

        if (_expanded) {
          return Align(
            alignment: AlignmentDirectional.centerStart,
            child: SizedBox(
              width: available,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildExpandedGrid(
                    items: items,
                    pics: pics,
                    videos: videos,
                    hero: hero,
                    available: available,
                    outerRadius: outerRadius,
                  ),
                  _buildFooter(
                    context,
                    itemsCount: items.length,
                    videoCount: videos.length,
                    picCount: pics.length,
                    canToggleExpand: hasOverflow,
                  ),
                ],
              ),
            ),
          );
        }

        final visibleRest = rest.take(4).toList();
        final stripCols = visibleRest.length;
        final stripCellW = (available - _gap * (stripCols - 1)) / stripCols;
        return Align(
          alignment: AlignmentDirectional.centerStart,
          child: SizedBox(
            width: available,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(outerRadius),
                  child: Column(
                    children: [
                      _HeroVideoTile(
                        key: ValueKey('video-tile-${heroItem.videoIndex + 1}'),
                        video: heroItem.video!,
                        width: available,
                        position: heroItem.videoIndex + 1,
                        total: videos.length,
                        compact: widget.compact,
                        onTap: () =>
                            widget.onVideo?.call(videos, heroItem.videoIndex),
                      ),
                      const SizedBox(height: _gap),
                      Row(
                        children: [
                          for (var i = 0; i < stripCols; i++) ...[
                            if (i > 0) const SizedBox(width: _gap),
                            Expanded(
                              child: AspectRatio(
                                aspectRatio: 1,
                                child: _buildTile(
                                  item: visibleRest[i],
                                  pics: pics,
                                  videos: videos,
                                  hero: hero,
                                  width: stripCellW,
                                  showVideoOrder: videos.length > 1,
                                  small: true,
                                  overflowLabel:
                                      hasOverflow && i == stripCols - 1
                                      ? '+${rest.length - (stripCols - 1)}'
                                      : null,
                                  onOverflowTap:
                                      hasOverflow && i == stripCols - 1
                                      ? () => setState(() => _expanded = true)
                                      : null,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
                _buildFooter(
                  context,
                  itemsCount: items.length,
                  videoCount: videos.length,
                  picCount: pics.length,
                  canToggleExpand: hasOverflow,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildTwoVideoRow({
    required List<_IndexedMedia> items,
    required List<VideoInfo> videos,
    required double cellWidth,
    required double aspectRatio,
    required double outerRadius,
  }) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(outerRadius),
      child: Row(
        children: [
          for (var i = 0; i < 2; i++) ...[
            if (i > 0) const SizedBox(width: _gap),
            Expanded(
              child: AspectRatio(
                aspectRatio: aspectRatio,
                child: _buildTile(
                  item: items[i],
                  pics: const [],
                  videos: videos,
                  hero: false,
                  width: cellWidth,
                  showVideoOrder: true,
                  small: widget.compact,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildExpandedGrid({
    required List<_IndexedMedia> items,
    required List<Pic> pics,
    required List<VideoInfo> videos,
    required bool hero,
    required double available,
    required double outerRadius,
  }) {
    const columns = 3;
    final cellW = (available - _gap * (columns - 1)) / columns;
    final rows = <Widget>[];
    for (var row = 0; row * columns < items.length; row++) {
      final slice = items.skip(row * columns).take(columns).toList();
      rows.add(
        Padding(
          padding: EdgeInsets.only(top: row == 0 ? 0 : _gap),
          child: Row(
            children: [
              for (var col = 0; col < columns; col++) ...[
                if (col > 0) const SizedBox(width: _gap),
                Expanded(
                  child: col < slice.length
                      ? AspectRatio(
                          aspectRatio: 1,
                          child: _buildTile(
                            item: slice[col],
                            pics: pics,
                            videos: videos,
                            hero: hero,
                            width: cellW,
                            showVideoOrder: videos.length > 1,
                            small: true,
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ],
          ),
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(outerRadius),
      child: Column(children: rows),
    );
  }

  Widget _buildTile({
    required _IndexedMedia item,
    required List<Pic> pics,
    required List<VideoInfo> videos,
    required bool hero,
    required double width,
    required bool showVideoOrder,
    bool small = false,
    String? overflowLabel,
    VoidCallback? onOverflowTap,
  }) {
    final child = item.isVideo
        ? _UnifiedVideoTile(
            key: ValueKey('video-tile-${item.videoIndex + 1}'),
            video: item.video!,
            width: width,
            position: item.videoIndex + 1,
            total: videos.length,
            showOrder: showVideoOrder && overflowLabel == null,
            showDecorations: overflowLabel == null,
            small: small,
            overflowLabel: overflowLabel,
            onTap: onOverflowTap ??
                () => widget.onVideo?.call(videos, item.videoIndex),
          )
        : _UnifiedPicTile(
            pic: item.pic!,
            width: width,
            hero: hero && overflowLabel == null,
            showBadge: overflowLabel == null,
            overflowLabel: overflowLabel,
            onTap: onOverflowTap ??
                (widget.onImage == null
                    ? null
                    : () => widget.onImage!(pics, item.picIndex)),
            onLongPress: overflowLabel != null || widget.onLongPressImage == null
                ? null
                : () => widget.onLongPressImage!(pics, item.picIndex),
          );
    return ClipRRect(
      borderRadius: BorderRadius.circular(_innerRadius),
      child: child,
    );
  }

  Widget _buildFooter(
    BuildContext context, {
    required int itemsCount,
    required int videoCount,
    required int picCount,
    required bool canToggleExpand,
  }) {
    final scheme = context.colorScheme;
    final muted = scheme.onSurfaceVariant.withValues(alpha: 0.78);
    final label = picCount == 0
        ? '共 $videoCount 段视频 · 焦点收束'
        : '共 $itemsCount 项媒体 · $videoCount 视频 $picCount 图';
    final style = AppTextStyle.caption2.of(context).copyWith(
      fontSize: 11,
      color: muted,
    );
    return Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
          if (canToggleExpand)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.only(left: 8, top: 2, bottom: 2),
                child: Text(
                  _expanded ? '收起 ∧' : '展开全部 ›',
                  style: style.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            )
          else
            Text('点缩略格切换 ›', style: style),
        ],
      ),
    );
  }
}

class _IndexedMedia {
  const _IndexedMedia.pic(Pic this.pic, this.picIndex)
    : video = null,
      videoIndex = -1;
  const _IndexedMedia.video(VideoInfo this.video, this.videoIndex)
    : pic = null,
      picIndex = -1;

  final Pic? pic;
  final int picIndex;
  final VideoInfo? video;
  final int videoIndex;

  bool get isVideo => video != null;
}

/// 焦点主视频：16:9 横画幅 + 底部暗角渐变标题 + 右下 `▶ 时长` + 居中轻量播放钮。
class _HeroVideoTile extends StatelessWidget {
  const _HeroVideoTile({
    super.key,
    required this.video,
    required this.width,
    required this.position,
    required this.total,
    required this.compact,
    required this.onTap,
  });

  final VideoInfo video;
  final double width;
  final int position;
  final int total;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final duration = video.durationLabel;
    final caption = video.title.isNotEmpty
        ? video.title
        : (total > 1 ? '第 $position 段' : '');
    return Semantics(
      button: true,
      label: total > 1 ? '第 $position 个视频，共 $total 个' : '播放视频',
      child: GestureDetector(
        onTap: onTap,
        child: PressScale(
          scale: hoboMediaPressScale,
          child: ClipRRect(
            borderRadius: const BorderRadius.vertical(
              bottom: Radius.circular(5),
            ),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  RemoteImage(
                    url: video.cover,
                    width: width,
                    fit: BoxFit.cover,
                    placeholderColor: const Color(0xFF1A1A1A),
                  ),
                  if (caption.isNotEmpty || duration.isNotEmpty)
                    const Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: 76,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Color(0x00000000),
                              Color(0xBA000000),
                            ],
                          ),
                        ),
                      ),
                    ),
                  Center(child: _PlayBadge(size: compact ? 36 : 42)),
                  if (caption.isNotEmpty)
                    Positioned(
                      left: 10,
                      right: duration.isNotEmpty ? 72 : 10,
                      bottom: 9,
                      child: Text(
                        caption,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.caption1.of(context).copyWith(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: const Color(0xFFFFFFFF),
                        ),
                      ),
                    ),
                  if (duration.isNotEmpty)
                    Positioned(
                      right: 8,
                      bottom: 7,
                      child: _PlayDurationPill(label: duration),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 统一栅格里的视频格：中央画面保持干净通透，右上小播放微标 + 左下 `▶ 时长` + 可选左上极简序号。
class _UnifiedVideoTile extends StatelessWidget {
  const _UnifiedVideoTile({
    super.key,
    required this.video,
    required this.width,
    required this.position,
    required this.total,
    required this.showOrder,
    required this.showDecorations,
    required this.small,
    this.overflowLabel,
    required this.onTap,
  });

  final VideoInfo video;
  final double width;
  final int position;
  final int total;
  final bool showOrder;
  final bool showDecorations;
  final bool small;
  final String? overflowLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final duration = video.durationLabel;
    final hasOverflow = overflowLabel != null;
    return Semantics(
      button: true,
      label: hasOverflow
          ? '展开全部媒体'
          : (total > 1 ? '第 $position 个视频，共 $total 个' : '播放视频'),
      child: GestureDetector(
        onTap: onTap,
        child: PressScale(
          scale: hoboMediaPressScale,
          child: Stack(
            fit: StackFit.expand,
            children: [
              RemoteImage(
                url: video.cover,
                width: width,
                fit: BoxFit.cover,
                placeholderColor: const Color(0xFF1A1A1A),
              ),
              if (showDecorations) ...[
                if (showOrder)
                  Positioned(
                    left: small ? 4 : 6,
                    top: small ? 4 : 6,
                    child: _IndexPill(index: position, small: small),
                  ),
                Positioned(
                  right: small ? 4 : 6,
                  top: small ? 4 : 6,
                  child: _CornerPlayBadge(size: small ? 19 : 22),
                ),
                if (duration.isNotEmpty)
                  Positioned(
                    left: small ? 4 : 6,
                    bottom: small ? 4 : 6,
                    child: _PlayDurationPill(label: duration, small: small),
                  ),
              ],
              if (hasOverflow) _OverflowOverlay(label: overflowLabel!),
            ],
          ),
        ),
      ),
    );
  }
}

/// 统一栅格里的图片格：保留 Hero 飞行动画与 LIVE 徽标，支持末格 `+N` 遮罩。
class _UnifiedPicTile extends StatelessWidget {
  const _UnifiedPicTile({
    required this.pic,
    required this.width,
    required this.hero,
    required this.showBadge,
    this.overflowLabel,
    this.onTap,
    this.onLongPress,
  });

  final Pic pic;
  final double width;
  final bool hero;
  final bool showBadge;
  final String? overflowLabel;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final url = pic.thumb.isNotEmpty ? pic.thumb : pic.large;
    final isTallLong = pic.width > 0 && pic.height > pic.width * 3;
    final image = RemoteImage(
      url: url,
      width: width,
      height: null,
      maxCacheWidth: isTallLong ? 360 : 720,
      fit: BoxFit.cover,
      placeholderColor: context.colorScheme.surfaceContainerHighest,
    );
    Widget tile = ImagePressFeedback(
      cornerRadius: _StatusMediaViewState._innerRadius,
      enabled: onTap != null || onLongPress != null,
      child: Stack(
        fit: StackFit.expand,
        children: [
          image,
          if (showBadge && pic.isLive)
            const Positioned(
              right: 5,
              top: 5,
              child: _LiveBadge(),
            ),
          if (overflowLabel != null) _OverflowOverlay(label: overflowLabel!),
        ],
      ),
    );
    if (hero) {
      tile = ImageOriginAnchor(
        tag: picHeroTag(pic),
        cornerRadius: _StatusMediaViewState._innerRadius,
        fit: BoxFit.cover,
        child: tile,
      );
    }
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: tile,
    );
  }
}

class _OverflowOverlay extends StatelessWidget {
  const _OverflowOverlay({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0x85000000),
      child: Center(
        child: Text(
          label,
          style: AppTextStyle.title3.of(context).copyWith(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: const Color(0xFFFFFFFF),
          ),
        ),
      ),
    );
  }
}

class _IndexPill extends StatelessWidget {
  const _IndexPill({required this.index, this.small = false});

  final int index;
  final bool small;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(minWidth: small ? 16 : 18),
      height: small ? 16 : 18,
      padding: EdgeInsets.symmetric(horizontal: small ? 4 : 5),
      alignment: Alignment.center,
      decoration: const ShapeDecoration(
        color: Color(0x7A000000),
        shape: AppShape.full,
      ),
      child: Text(
        '$index',
        style: AppTextStyle.caption2.of(context).copyWith(
          fontSize: small ? 9.5 : 10,
          fontWeight: FontWeight.w600,
          color: const Color(0xF0FFFFFF),
        ),
      ),
    );
  }
}

class _CornerPlayBadge extends StatelessWidget {
  const _CornerPlayBadge({this.size = 22});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: const ShapeDecoration(
        color: Color(0x8F000000),
        shape: AppShape.full,
      ),
      child: Padding(
        padding: const EdgeInsets.only(left: 1.5),
        child: GlyphIcon(
          HoboGlyphs.play,
          size: size * 0.5,
          color: const Color(0xFFFFFFFF),
        ),
      ),
    );
  }
}

/// 一体化「▶ 时长」小胶囊：黑底白字，避免把播放图标与时长拆成两个互相遮挡的角标。
class _PlayDurationPill extends StatelessWidget {
  const _PlayDurationPill({required this.label, this.small = false});

  final String label;
  final bool small;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: small ? 4.5 : 6,
        vertical: small ? 1.5 : 2,
      ),
      decoration: const ShapeDecoration(
        color: Color(0x9E000000),
        shape: AppShape.full,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          GlyphIcon(
            HoboGlyphs.play,
            size: small ? 8 : 9,
            color: const Color(0xFFFFFFFF),
          ),
          const SizedBox(width: 2.5),
          Text(
            label,
            style: AppTextStyle.caption2.of(context).copyWith(
              fontSize: small ? 9 : 10,
              fontWeight: FontWeight.w600,
              color: const Color(0xFFFFFFFF),
            ),
          ),
        ],
      ),
    );
  }
}

class _VideoBlock extends StatelessWidget {
  const _VideoBlock({
    super.key,
    required this.video,
    this.aspectRatio = 16 / 9,
    required this.width,
    required this.onTap,
  });

  final VideoInfo video;
  final double aspectRatio;
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final duration = video.durationLabel;
    return GestureDetector(
      onTap: onTap,
      child: PressScale(
        scale: hoboMediaPressScale,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(context.corner(AppCorner.md)),
          child: AspectRatio(
            aspectRatio: aspectRatio,
            child: Stack(
              fit: StackFit.expand,
              children: [
                RemoteImage(
                  url: video.cover,
                  width: width,
                  fit: BoxFit.cover,
                  placeholderColor: const Color(0xFF1A1A1A),
                ),
                if (video.title.isNotEmpty || duration.isNotEmpty)
                  const Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 76,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Color(0x00000000),
                            Color(0xBA000000),
                          ],
                        ),
                      ),
                    ),
                  ),
                const Center(child: _PlayBadge()),
                if (video.title.isNotEmpty)
                  Positioned(
                    left: 10,
                    right: duration.isNotEmpty ? 72 : 10,
                    bottom: 9,
                    child: Text(
                      video.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.caption1.of(context).copyWith(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: const Color(0xFFFFFFFF),
                      ),
                    ),
                  ),
                if (duration.isNotEmpty)
                  Positioned(
                    right: 8,
                    bottom: 7,
                    child: _PlayDurationPill(label: duration),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PlayBadge extends StatelessWidget {
  const _PlayBadge({this.size = 46});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: const ShapeDecoration(
        color: Color(0x73000000),
        shape: AppShape.full,
      ),
      child: Padding(
        padding: const EdgeInsets.only(left: 3),
        child: GlyphIcon(
          HoboGlyphs.play,
          size: size * 0.48,
          color: const Color(0xFFFFFFFF),
        ),
      ),
    );
  }
}

class _BigPicBlock extends StatelessWidget {
  const _BigPicBlock({
    required this.bigPic,
    required this.onTap,
    this.anchorTag,
  });

  final BigPicInfo bigPic;
  final ValueChanged<Pic> onTap;
  final String? anchorTag;

  @override
  Widget build(BuildContext context) {
    final pic = Pic(
      thumb: bigPic.url,
      large: bigPic.url,
      heroTag: anchorTag ?? '',
    );
    final radius = context.corner(AppCorner.md);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width - 64;
        Widget tile = ImagePressFeedback(
          cornerRadius: radius,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: RemoteImage(
                url: sizedImageUrl(bigPic.url, 690),
                width: width,
                fit: BoxFit.cover,
              ),
            ),
          ),
        );
        if (anchorTag != null && anchorTag!.isNotEmpty) {
          tile = ImageOriginAnchor(
            tag: anchorTag!,
            cornerRadius: radius,
            fit: BoxFit.cover,
            child: tile,
          );
        }
        return GestureDetector(
          onTap: () => onTap(pic),
          child: tile,
        );
      },
    );
  }
}

class _TopBadge extends StatelessWidget {
  const _TopBadge();

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: ShapeDecoration(
        color: scheme.primary.withValues(alpha: 0.14),
        shape: AppShape.full,
      ),
      child: Text(
        '置顶',
        style: AppTextStyle.caption2.of(context).copyWith(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: scheme.primary,
        ),
      ),
    );
  }
}

class _ArticleCardBlock extends StatelessWidget {
  const _ArticleCardBlock({required this.article, required this.onTap});

  final ArticleCardInfo article;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: PressScale(
        scale: hoboMediaPressScale,
        child: Container(
          decoration: ShapeDecoration(
            color: scheme.surfaceContainerHigh.withValues(alpha: 0.65),
            shape: styleShape(context, AppCorner.md),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (article.cover.isNotEmpty)
                AspectRatio(
                  aspectRatio: 16 / 9,
                  child: RemoteImage(
                    url: article.cover,
                    fit: BoxFit.cover,
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: ShapeDecoration(
                            color: scheme.primary.withValues(alpha: 0.14),
                            shape: AppShape.full,
                          ),
                          child: Text(
                            '头条文章',
                            style: AppTextStyle.caption2.of(context).copyWith(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: scheme.primary,
                            ),
                          ),
                        ),
                        if (article.authorName.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              article.authorName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyle.caption2.of(context).copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      article.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.subheadline
                          .of(context, emphasized: true)
                          .copyWith(color: scheme.onSurface, height: 1.32),
                    ),
                    if (article.summary.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        article.summary,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.caption1.of(context).copyWith(
                          color: scheme.onSurfaceVariant,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WebCardBlock extends StatelessWidget {
  const _WebCardBlock({required this.card, required this.onTap});

  final WebCardInfo card;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: PressScale(
        scale: hoboMediaPressScale,
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: ShapeDecoration(
            color: scheme.surfaceContainerHigh.withValues(alpha: 0.6),
            shape: styleShape(context, AppCorner.md),
          ),
          child: Row(
            children: [
              if (card.cover.isNotEmpty) ...[
                RemoteImage(
                  url: card.cover,
                  width: 56,
                  height: 56,
                  radius: context.corner(AppCorner.sm),
                  fit: BoxFit.cover,
                ),
                const SizedBox(width: 10),
              ] else ...[
                Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: ShapeDecoration(
                    color: scheme.primary.withValues(alpha: 0.12),
                    shape: styleShape(context, AppCorner.sm),
                  ),
                  child: GlyphIcon(
                    HoboGlyphs.link,
                    size: 20,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      card.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.footnote
                          .of(context, emphasized: true)
                          .copyWith(color: scheme.onSurface, height: 1.3),
                    ),
                    if (card.site.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        card.site,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.caption2.of(context).copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PoiTag extends StatelessWidget {
  const _PoiTag({required this.name, this.onTap});

  final String name;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final tag = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: ShapeDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.65),
        shape: AppShape.full,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          GlyphIcon(HoboGlyphs.location, size: 12, color: scheme.primary),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.caption2.of(context).copyWith(
                fontSize: 11,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
    if (onTap == null) return tag;
    return GestureDetector(onTap: onTap, child: tag);
  }
}

class _VoteTag extends StatelessWidget {
  const _VoteTag({this.voteId});

  final String? voteId;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: ShapeDecoration(
        color: scheme.primary.withValues(alpha: dark ? 0.16 : 0.10),
        shape: AppShape.full,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          GlyphIcon(HoboGlyphs.vote, size: 12, color: scheme.primary),
          const SizedBox(width: 3),
          Text(
            '投票',
            style: AppTextStyle.caption2.of(context).copyWith(
              fontSize: 11,
              fontWeight: FontWeight.w500,
              color: scheme.primary,
            ),
          ),
        ],
      ),
    );
  }
}

class RetweetBlock extends StatelessWidget {
  const RetweetBlock({
    super.key,
    required this.status,
    this.heroScope,
    this.onOpen,
    this.onUser,
    this.onImage,
    this.onLongPressImage,
    this.onVideo,
    this.onLink,
    this.onEditHistory,
    this.collapsible = true,
    this.hiddenSuperTopicId,
    this.flat = false,
    this.longHtmlById,
    this.onManualExpand,
    this.onExpandId,
  });

  final Status status;
  final String? heroScope;

  /// 点整块转发内容都进原微博，不只昵称可点。
  final VoidCallback? onOpen;
  final ValueChanged<User>? onUser;
  final void Function(List<Pic> pics, int index)? onImage;
  final void Function(List<Pic> pics, int index)? onLongPressImage;
  final void Function(List<VideoInfo> videos, int index)? onVideo;
  final ValueChanged<String>? onLink;
  final VoidCallback? onEditHistory;
  final bool collapsible;
  final String? hiddenSuperTopicId;

  /// 微博扁平风格下转发块改用浅色底 + 细边框的引用卡片（对齐微博国际版）。
  final bool flat;

  /// 卡片级手动展开缓存的全文（按 status id）；为空时转发块自己维护。
  final Map<String, String>? longHtmlById;
  final Future<void> Function()? onManualExpand;
  final Future<bool> Function(String id)? onExpandId;

  @override
  Widget build(BuildContext context) {
    final parentMap = longHtmlById;
    if (parentMap != null) {
      return _buildBlock(
        context,
        parentMap,
        onManualExpand ?? () async {},
        onExpandId,
      );
    }
    return _StatusCardLongTextHost(
      status: status,
      includeRetweeted: false,
      builder: (context, map, onExpand, onExpandId) =>
          _buildBlock(context, map, onExpand, onExpandId),
    );
  }

  Widget _buildBlock(
    BuildContext context,
    Map<String, String> longHtmlById,
    Future<void> Function() onManualExpand,
    Future<bool> Function(String id)? onExpandId,
  ) {
    final isM3 = context.isM3;
    final edge = splitEdgeSuperTopics(status.textHtml);
    final superTopics = _resolveSuperTopics(
      status,
      edge.superTopics,
      hiddenSuperTopicId,
    );
    final displaySettings = _contentDisplaySettings(context);
    final autoExpandText = displaySettings.autoExpandText;
    final autoLoadImages = displaySettings.autoLoadImages;
    final baseHeroScope =
        heroScope ?? (status.id.isNotEmpty ? 'rt:${status.id}' : null);
    return GestureDetector(
      onTap: onOpen,
      behavior: HitTestBehavior.opaque,
      child: Container(
        // 扁平风格对齐微博国际版：原微博包进浅色底 + 细边框的圆角引用块。
        padding: flat ? const EdgeInsets.all(12) : const EdgeInsets.all(10),
        decoration: flat
            ? ShapeDecoration(
                color: context.colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.45,
                ),
                shape: RoundedSuperellipseBorder(
                  borderRadius: AppRadius.all(12),
                  side: BorderSide(
                    color: context.colorScheme.outlineVariant.withValues(
                      alpha: 0.55,
                    ),
                    width: 0.8,
                  ),
                ),
              )
            : ShapeDecoration(
                color: isM3
                    ? context.colorScheme.surfaceContainerHigh
                    : context.colorScheme.surfaceContainerHigh
                        .withValues(alpha: 0.6),
                shape: styleShape(context, isM3 ? M3Corner.md : AppCorner.md),
              ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: GestureDetector(
                          onTap: status.user == null
                              ? null
                              : () => onUser?.call(status.user!),
                          child: Text(
                            '@${remarkNameOf(context, status.user?.id ?? '', status.user?.name ?? '')}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.tuneText(
                              AppTextStyle.caption1,
                              FontCategory.author,
                              emphasized: flat,
                              fontSize: flat ? 14.5 : 12,
                              color: flat
                                  ? context.colorScheme.onSurface
                                  : context.colorScheme.primary,
                            ),
                          ),
                        ),
                      ),
                      if (status.isEdited) ...[
                        const SizedBox(width: 6),
                        _EditedTag(onTap: onEditHistory, compact: true),
                      ],
                    ],
                  ),
                ),
                // 国际版引用卡片：右上角带原微博发布时间。
                if (flat) ...[
                  const SizedBox(width: 8),
                  Text(
                    formatWeiboTime(status.createdAt),
                    maxLines: 1,
                    style: AppTextStyle.caption1.of(context).copyWith(
                      fontSize: 12.5,
                      color: context.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (superTopics.length == 1) ...[
                  const SizedBox(width: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 168),
                    child: _SuperTopicChip(
                      topic: superTopics.single,
                      compact: true,
                      onTap: onLink == null
                          ? null
                          : () => onLink!(superTopics.single.resolvedUrl),
                    ),
                  ),
                ],
              ],
            ),
            if (superTopics.length > 1) ...[
              const SizedBox(height: 5),
              Wrap(
                spacing: 5,
                runSpacing: 4,
                children: [
                  for (final topic in superTopics)
                    _SuperTopicChip(
                      topic: topic,
                      compact: true,
                      onTap: onLink == null
                          ? null
                          : () => onLink!(topic.resolvedUrl),
                    ),
                ],
              ),
            ],
            if (edge.segments.isNotEmpty) ...[
              SizedBox(height: flat ? 2 : 4),
              _StatusBody(
                statusId: status.id,
                html: status.textHtml,
                segments: edge.segments,
                plainText: status.plainText,
                style: context.tuneText(
                  AppTextStyle.body,
                  FontCategory.retweet,
                  fontSize: flat ? 15 : 14,
                  height: flat ? 1.45 : 1.4,
                  color: flat
                      ? context.colorScheme.onSurface
                      : context.colorScheme.onSurfaceVariant,
                ),
                collapsedMaxLines: collapsible ? 6 : 400,
                longHtmlById: longHtmlById,
                onManualExpand: onManualExpand,
                onExpandId: onExpandId,
                onOpenOwner: onOpen,
                collapsible: collapsible && !autoExpandText,
                autoExpandText: autoExpandText,
                autoLoadImages: autoLoadImages,
                repostLineBreaks: displaySettings.lineBreaks,
                isLongText: status.isLongText,
                existingPics: status.pics,
                heroScope: baseHeroScope == null
                    ? null
                    : '$baseHeroScope:view',
                inlineMaxVisible: collapsible ? 9 : null,
                onInlineOverflow: onOpen,
                onLink: onLink,
                onLinkSegment: onLink == null
                    ? null
                    : (url, text) {
                        if (_isViewImageLink(text)) {
                          final pics = _viewImageTargets(status, url);
                          if (pics.isNotEmpty) {
                            onImage?.call(pics, 0);
                            return;
                          }
                        }
                        onLink?.call(url);
                      },
                onImage: onImage,
                onLongPressImage: onLongPressImage,
              ),
            ],
          if (status.media.isNotEmpty) ...[
              const SizedBox(height: 6),
              StatusMediaView(
                media: status.media,
                heroScope: heroScope ?? (status.id.isNotEmpty ? 'rt:${status.id}' : null),
                compact: true,
                maxVisiblePics: collapsible ? 9 : null,
                onOpenOverflow: onOpen,
                onImage: onImage,
                onLongPressImage: onLongPressImage,
                onVideo: onVideo,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 操作栏：转发 / 评论 / 赞（详情页再加收藏与更多）。
class ActionRow extends StatelessWidget {
  const ActionRow({
    super.key,
    required this.status,
    this.onLike,
    this.compact = true,
    this.onComment,
    this.onRepost,
    this.onFavorite,
    this.onMore,
    this.flat = false,
  });

  final Status status;
  final VoidCallback? onLike;
  final bool compact;

  /// 微博扁平风格（对齐国际版的轻量操作栏）。
  final bool flat;
  final VoidCallback? onComment;
  final VoidCallback? onRepost;
  final VoidCallback? onFavorite;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    // 列表页（compact）适当收窄转发/评论/点赞按钮行高，详情页仍保持原高度。
    // 扁平列表态对齐国际版：操作栏靠右，上下再多留一点空。
    final flatEnd = flat && compact;
    final buttonHeight = compact ? (flatEnd ? 34.0 : 28.0) : 40.0;
    final repostButton = _ActionButton(
      glyph: HoboGlyphs.repost,
      label: compact ? '${status.reposts}' : '转发 ${status.reposts}',
      semanticLabel: '转发 ${status.reposts}',
      height: buttonHeight,
      flat: flat,
      onPressed: onRepost,
    );
    final commentButton = _ActionButton(
      glyph: HoboGlyphs.comment,
      label: compact ? '${status.comments}' : '评论 ${status.comments}',
      semanticLabel: '评论 ${status.comments}',
      height: buttonHeight,
      flat: flat,
      onPressed: onComment,
    );
    final likeButton = _ActionButton(
      glyph: HoboGlyphs.like,
      label: compact ? '${status.attitudes}' : '赞 ${status.attitudes}',
      semanticLabel: status.liked
          ? '取消赞 ${status.attitudes}'
          : '赞 ${status.attitudes}',
      filled: status.liked,
      animateFill: true,
      height: buttonHeight,
      flat: flat,
      color: status.liked ? context.colorScheme.error : null,
      onPressed: onLike,
    );
    // 参考三组图标在卡片里均分宽度居中，右侧留给收藏与「更多」。
    // 扁平列表态仿国际版靠右紧凑排列。
    final row = Row(
      mainAxisAlignment: flatEnd
          ? MainAxisAlignment.end
          : MainAxisAlignment.start,
      children: [
        if (flatEnd) ...[
          repostButton,
          const SizedBox(width: 24),
          commentButton,
          const SizedBox(width: 24),
          likeButton,
        ] else ...[
          Expanded(child: Center(child: repostButton)),
          Expanded(child: Center(child: commentButton)),
          Expanded(child: Center(child: likeButton)),
        ],
        if (onFavorite != null)
          Padding(
            padding: const EdgeInsets.only(left: 8),
            child: _ActionButton(
              glyph: HoboGlyphs.bookmark,
              label: status.favorited ? '已收藏' : '收藏',
              semanticLabel: status.favorited ? '取消收藏' : '收藏',
              filled: status.favorited,
              animateFill: true,
              height: buttonHeight,
              flat: flat,
              color: status.favorited ? context.colorScheme.primary : null,
              onPressed: onFavorite,
            ),
          ),
        if (onMore != null)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onMore,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: GlyphIcon(
                HoboGlyphs.more,
                size: 20,
                color: context.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
    // 宽栏里三个按钮均分整行会被拉到彼此很远：限到 460 更像一条操作栏。
    // 手机上可用宽度本来就小于它，布局逐像素不变。
    return Align(
      alignment: flatEnd ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SizedBox(width: double.infinity, child: row),
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.glyph,
    required this.label,
    required this.semanticLabel,
    this.onPressed,
    this.color,
    this.filled = false,
    this.animateFill = false,
    this.height = 40,
    this.flat = false,
  });

  final Glyph glyph;
  final String label;
  final String semanticLabel;
  final VoidCallback? onPressed;
  final Color? color;

  /// 操作按钮行高；列表页用 28，详情页保持 40。
  final double height;

  /// 微博扁平风格：图标与数字略放大，更接近国际版的底部操作栏。
  final bool flat;

  /// 描边图标在点亮时由外向内填满，而不是换一枚图标硬切。
  final bool filled;

  /// 仅点赞 / 收藏等可切换状态的按钮才挂载 [AnimatedGlyph]（双 AnimationController）。
  final bool animateFill;

  @override
  Widget build(BuildContext context) {
    final tint = color ?? context.colorScheme.onSurfaceVariant;
    final content = SizedBox(
      height: height,
      child: Padding(
        // 扁平列表态靠右紧凑排列，按钮内不再额外留左右热区。
        padding: EdgeInsets.symmetric(
          horizontal: flat ? 0 : (context.isM3 ? 10 : 0),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ActionGlyph(
              glyph: glyph,
              filled: filled,
              animateFill: animateFill,
              color: tint,
              size: flat ? 18 : 17,
            ),
            SizedBox(width: flat ? 6 : 4),
            Text(
              label,
              style: AppTextStyle.caption1.of(context).copyWith(
                fontSize: flat ? 13 : 12,
                color: tint,
              ),
            ),
          ],
        ),
      ),
    );
    return Semantics(
      button: true,
      label: semanticLabel,
      onTap: onPressed,
      excludeSemantics: true,
      child: context.isM3
          ? PressSurface(
              fill: const Color(0x00000000),
              shape: styleShape(context, M3Corner.full, isFull: true),
              inkColor: tint,
              onPressed: onPressed,
              child: content,
            )
          : GestureDetector(
              onTap: onPressed,
              behavior: HitTestBehavior.opaque,
              child: content,
            ),
    );
  }
}

/// 图标本体：可切换态用 prism 的 [AnimatedGlyph] 做填充过渡，普通按钮直接画静态描边。
class _ActionGlyph extends StatelessWidget {
  const _ActionGlyph({
    required this.glyph,
    required this.filled,
    required this.animateFill,
    required this.color,
    this.size = 17,
  });

  final Glyph glyph;
  final bool filled;
  final bool animateFill;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final icon = IconTheme.merge(
      data: IconThemeData(color: color, size: size),
      child: !animateFill || context.disableAnimations
          ? GlyphIcon(glyph, fill: filled ? 1 : 0)
          : AnimatedGlyph(glyph: glyph, filled: filled),
    );
    return icon;
  }
}

class _FastRepostTag extends StatelessWidget {
  const _FastRepostTag({required this.userName});

  final String userName;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final label = userName.isEmpty ? '快转微博' : '$userName 快转了';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        GlyphIcon(HoboGlyphs.repost, size: 12, color: scheme.primary),
        const SizedBox(width: 4),
        Text(
          label,
          style: AppTextStyle.caption2.of(context).copyWith(
            fontSize: 11.5,
            fontWeight: FontWeight.w500,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _PaidTag extends StatelessWidget {
  const _PaidTag();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: ShapeDecoration(
        color: const Color(0x26E8B339),
        shape: AppShape.full,
      ),
      child: Text(
        'V+ 专属',
        style: AppTextStyle.caption2.of(context).copyWith(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: const Color(0xFFC08600),
        ),
      ),
    );
  }
}

class _LiveCardBlock extends StatelessWidget {
  const _LiveCardBlock({required this.card, this.onTap});

  final LiveCardInfo card;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return PressSurface(
      fill: scheme.surfaceContainerHigh.withValues(alpha: 0.55),
      shape: AppShape.all(context.corner(AppCorner.md)),
      padding: const EdgeInsets.all(10),
      onPressed: onTap,
      child: Row(
        children: [
          if (card.cover.isNotEmpty)
            ClipRRect(
              borderRadius: BorderRadius.circular(context.corner(AppCorner.sm)),
              child: SizedBox(
                width: 96,
                height: 60,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    RemoteImage(url: card.cover, width: 96, height: 60),
                    Positioned(
                      left: 4,
                      top: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1.5,
                        ),
                        decoration: ShapeDecoration(
                          color: card.isLive
                              ? const Color(0xFFE53935)
                              : const Color(0x99000000),
                          shape: AppShape.full,
                        ),
                        child: Text(
                          card.statusLabel,
                          style: const TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFFFFFFFF),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            Container(
              width: 48,
              height: 48,
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: card.isLive
                    ? const Color(0x26E53935)
                    : scheme.surfaceContainerHighest,
                shape: AppShape.all(context.corner(AppCorner.sm)),
              ),
              child: GlyphIcon(
                HoboGlyphs.play,
                size: 20,
                color: card.isLive
                    ? const Color(0xFFE53935)
                    : scheme.onSurfaceVariant,
              ),
            ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  card.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.subheadline.of(context).copyWith(
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  card.viewerCount > 0
                      ? '${card.statusLabel} · ${formatCount(card.viewerCount)} 人观看'
                      : card.statusLabel,
                  style: AppTextStyle.caption1.of(context).copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AudioCardBlock extends StatelessWidget {
  const _AudioCardBlock({required this.card, this.onTap});

  final AudioCardInfo card;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final dur = card.duration > Duration.zero
        ? '${card.duration.inMinutes}:${(card.duration.inSeconds % 60).toString().padLeft(2, '0')}'
        : '';
    return PressSurface(
      fill: scheme.surfaceContainerHigh.withValues(alpha: 0.55),
      shape: AppShape.all(context.corner(AppCorner.md)),
      padding: const EdgeInsets.all(10),
      onPressed: onTap,
      child: Row(
        children: [
          if (card.cover.isNotEmpty)
            ClipRRect(
              borderRadius: BorderRadius.circular(context.corner(AppCorner.sm)),
              child: RemoteImage(url: card.cover, width: 52, height: 52),
            )
          else
            Container(
              width: 52,
              height: 52,
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: scheme.primary.withValues(alpha: 0.14),
                shape: AppShape.all(context.corner(AppCorner.sm)),
              ),
              child: GlyphIcon(
                HoboGlyphs.play,
                size: 20,
                color: scheme.primary,
              ),
            ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  card.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.subheadline.of(context).copyWith(
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    if (card.artist.isNotEmpty) card.artist,
                    if (dur.isNotEmpty) dur,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption1.of(context).copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          GlyphIcon(
            Glyphs.chevronForward,
            size: 16,
            color: scheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }
}
