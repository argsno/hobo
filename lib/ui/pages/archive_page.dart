import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/archiver.dart';
import '../../data/models.dart';
import '../../data/repo.dart';
import '../../data/system_share.dart';
import '../routes.dart';
import '../widgets/capsule.dart';
import '../widgets/common.dart';

/// 离线归档导出页：支持单条微博（含评论）与批量列表（收藏/主页）导出 Markdown 或自包含 HTML。
class ArchiveExportPage extends StatefulWidget {
  const ArchiveExportPage({
    super.key,
    this.singleStatus,
    this.title = '导出离线归档',
    this.batchStatuses = const [],
  });

  final Status? singleStatus;
  final String title;
  final List<Status> batchStatuses;

  @override
  State<ArchiveExportPage> createState() => _ArchiveExportPageState();
}

class _ArchiveExportPageState extends State<ArchiveExportPage> {
  ArchiveFormat _format = ArchiveFormat.markdown;
  bool _includeRetweet = true;
  bool _includeComments = true;
  bool _originalOnly = false;
  int _maxCount = 50;
  bool _exporting = false;
  String _progressText = '';
  String? _exportedPath;

  Future<void> _export() async {
    if (_exporting) return;
    setState(() {
      _exporting = true;
      _progressText = '正在准备归档内容…';
      _exportedPath = null;
    });
    try {
      final repo = context.read<Repo>();
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final single = widget.singleStatus;
      String content;
      String fileName;

      if (single != null) {
        var comments = const <Comment>[];
        if (_includeComments) {
          setState(() => _progressText = '正在拉取精选评论…');
          try {
            final page = await repo.comments(
              single.id,
              mid: single.mid,
              uid: single.user?.id ?? '',
              sort: CommentSort.hot,
            );
            comments = page.items.take(20).toList();
          } on Object {
            // 评论拉取失败仍继续归档正文。
          }
        }
        content = _format == ArchiveFormat.markdown
            ? renderStatusMarkdown(
                single,
                comments: comments,
                includeRetweet: _includeRetweet,
              )
            : renderArchiveHtml(
                '@${single.user?.name ?? '微博'} 的微博',
                [single],
                commentsByStatusId: {single.id: comments},
              );
        fileName = 'hobo_${single.id}_$stamp.${_format.ext}';
      } else {
        final list = [
          for (final s in widget.batchStatuses)
            if (!_originalOnly || s.retweeted == null) s,
        ].take(_maxCount).toList();
        if (list.isEmpty) {
          showHoboToast(context, '没有可导出的微博', level: BannerLevel.warning);
          return;
        }
        setState(() => _progressText = '正在生成 ${list.length} 条微博归档…');
        content = _format == ArchiveFormat.markdown
            ? [
                for (final s in list)
                  renderStatusMarkdown(s, includeRetweet: _includeRetweet),
              ].join('\n\n---\n\n')
            : renderArchiveHtml(widget.title, list);
        fileName = 'hobo_archive_$stamp.${_format.ext}';
      }

      final file = await writeArchiveFile(fileName: fileName, content: content);
      if (!mounted) return;
      setState(() {
        _exportedPath = file.path;
        _progressText = '导出完成（共 ${(content.length / 1024).toStringAsFixed(1)} KB）';
      });
      final mime = _format == ArchiveFormat.html ? 'text/html' : 'text/markdown';
      final shared = await SystemShare.shareBytes(
        utf8.encode(content),
        filename: fileName,
        mime: mime,
      );
      if (!shared && mounted) {
        copyText(context, content);
      }
    } on Object catch (e) {
      if (mounted) {
        showHoboToast(context, '导出失败：$e', level: BannerLevel.error);
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isSingle = widget.singleStatus != null;
    return HoboPage(
      title: widget.title,
      leading: const HoboBackButton(),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          0,
          pageTopInset(context),
          0,
          pageBottomInset(context),
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: HoboCard(
              padding: const EdgeInsets.all(6),
              child: HoboCapsule<ArchiveFormat>(
                value: _format,
                onChanged: (v) => setState(() => _format = v),
                segments: const [
                  (ArchiveFormat.markdown, 'Markdown'),
                  (ArchiveFormat.html, '离线 HTML'),
                ],
              ),
            ),
          ),
          HoboSection(
            title: '导出选项',
            children: [
              HoboRow(
                title: '包含转发原博',
                trailing: Switch(
                  value: _includeRetweet,
                  onChanged: (v) => setState(() => _includeRetweet = v),
                ),
              ),
              if (isSingle)
                HoboRow(
                  title: '包含热门评论（最多 20 条）',
                  trailing: Switch(
                    value: _includeComments,
                    onChanged: (v) => setState(() => _includeComments = v),
                  ),
                )
              else ...[
                HoboRow(
                  title: '仅导出原创微博',
                  trailing: Switch(
                    value: _originalOnly,
                    onChanged: (v) => setState(() => _originalOnly = v),
                  ),
                ),
                HoboRow(
                  title: '导出数量上限',
                  subtitle: '当前可选最多 $_maxCount 条（已加载 ${widget.batchStatuses.length} 条）',
                  showChevron: true,
                  onPressed: () async {
                    final picked = await showHoboChoices<int>(
                      context,
                      title: '数量上限',
                      choices: [
                        for (final n in const [20, 50, 100, 200])
                          HoboChoice(
                            value: n,
                            label: '$n 条',
                            selected: n == _maxCount,
                          ),
                      ],
                    );
                    if (picked != null && mounted) {
                      setState(() => _maxCount = picked);
                    }
                  },
                ),
              ],
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: FilledButton(
              onPressed: _exporting ? null : () => unawaited(_export()),
              child: Text(_exporting ? '正在导出…' : '导出并分享 ${_format.label}'),
            ),
          ),
          if (_progressText.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
              child: Text(
                _exportedPath == null
                    ? _progressText
                    : '$_progressText\n已保存至：$_exportedPath',
                style: AppTextStyle.caption1.of(context).copyWith(
                  color: context.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
