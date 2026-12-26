import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/settings.dart';
import '../routes.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import 'onboarding_page.dart';

/// MD Glass 界面风格预览与切换子页（由设置 → 外观组首进入）。
class UiStyleSettingsPage extends StatefulWidget {
  const UiStyleSettingsPage({super.key});

  @override
  State<UiStyleSettingsPage> createState() => _UiStyleSettingsPageState();
}

class _UiStyleSettingsPageState extends State<UiStyleSettingsPage> {
  bool _previewChip = true;
  bool _previewSwitch = true;

  String _colorStyleLabel(ColorStyle style) => switch (style) {
    ColorStyle.vivid => '鲜明 (Vivid)',
    ColorStyle.tinted => '微染 (Tinted)',
    ColorStyle.soft => '柔和 (Soft)',
    ColorStyle.monochrome => '单色 (Monochrome)',
    ColorStyle.expressive => '表现力 (Expressive)',
    ColorStyle.fidelity => '品牌保真 (Fidelity)',
  };

  String _colorStyleSubtitle(ColorStyle style) => switch (style) {
    ColorStyle.vivid => '高饱和强调色，界面底色保持中性',
    ColorStyle.tinted => '增强中性面主题色微染，氛围沉浸',
    ColorStyle.soft => '克制柔和色调，护眼耐看',
    ColorStyle.monochrome => '纯黑白灰极简单色',
    ColorStyle.expressive => 'M3 Expressive 默认：大胆互补色相搭配，层次更具张力',
    ColorStyle.fidelity => '忠实还原种子原色（微博橙等品牌色）',
  };

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<Settings>();
    final scheme = context.colorScheme;
    final isM3 = settings.isM3;
    final availableStyles = isM3
        ? ColorStyle.values
        : const [
            ColorStyle.vivid,
            ColorStyle.tinted,
            ColorStyle.soft,
            ColorStyle.monochrome,
          ];

    return HoboPage(
      title: 'MD Glass 界面风格',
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
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _LivePreviewSandbox(
              previewChip: _previewChip,
              previewSwitch: _previewSwitch,
              onChipChanged: (v) => setState(() => _previewChip = v),
              onSwitchChanged: (v) => setState(() => _previewSwitch = v),
            ),
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: HoboCard(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _StyleOptionTile(
                          selected: !isM3,
                          title: 'Prism 液态玻璃',
                          subtitle: '默认 · 磨砂折射',
                          icon: Glyphs.palette,
                          onTap: () => settings.applyUiStyle(UiStyle.prism),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _StyleOptionTile(
                          selected: isM3,
                          title: 'M3 Expressive',
                          subtitle: '2.0 · 色调毛玻璃',
                          icon: Glyphs.sparkles,
                          onTap: () => settings.applyUiStyle(UiStyle.material3),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '配色方案按风格各自独立存档，来回切换互不串味，全部液态玻璃参数无损保留。',
                    style: AppTextStyle.caption1
                        .of(context)
                        .copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ),
          HoboSection(
            title: isM3 ? 'M3 配色与视觉' : 'Prism 配色与材质',
            children: [
              HoboRow(
                title: isM3 ? '配色风格（M3 独立存档）' : '配色风格（Prism 独立存档）',
                subtitle: _colorStyleLabel(settings.activeColorStyle),
                leading: const GlyphIcon(HoboGlyphs.palette, size: 20),
                showChevron: true,
                onPressed: () async {
                  final picked = await showHoboChoices<ColorStyle>(
                    context,
                    title: '配色风格',
                    choices: [
                      for (final style in availableStyles)
                        HoboChoice(
                          value: style,
                          label: _colorStyleLabel(style),
                          subtitle: _colorStyleSubtitle(style),
                          selected: style == settings.activeColorStyle,
                        ),
                    ],
                  );
                  if (picked != null) settings.applyActiveColorStyle(picked);
                },
              ),
              HoboRow(
                title: 'AMOLED 纯黑深色',
                subtitle: '深色模式下启用纯黑背景与分层容器（双风格共享）',
                leading: const GlyphIcon(HoboGlyphs.moon, size: 20),
                trailing: Switch(
                  value: settings.pureBlack,
                  onChanged: settings.applyPureBlack,
                ),
              ),
              HoboRow(
                title: '对比度档位',
                subtitle: '当前：${settings.contrastLevel.label}（双风格共享）',
                leading: const GlyphIcon(Glyphs.tune, size: 20),
                showChevron: true,
                onPressed: () async {
                  final picked = await showHoboChoices<M3ContrastLevel>(
                    context,
                    title: '选择对比度档位',
                    choices: [
                      for (final level in M3ContrastLevel.values)
                        HoboChoice(
                          value: level,
                          label: level.label,
                          subtitle: switch (level) {
                            M3ContrastLevel.standard => '默认均衡对比度',
                            M3ContrastLevel.medium => '适度提高前景与背景层次差异',
                            M3ContrastLevel.high => '最大化可读性与无障碍对比度',
                          },
                          selected: settings.contrastLevel == level,
                        ),
                    ],
                  );
                  if (picked != null) settings.applyContrastLevel(picked);
                },
              ),
              if (isM3)
                HoboRow(
                  title: 'M3 底栏形态',
                  subtitle: '当前：${settings.m3DockLayout.label}（Prism 底栏与液态玻璃参数已保留）',
                  leading: const GlyphIcon(Glyphs.eye, size: 20),
                  showChevron: true,
                  onPressed: () async {
                    final picked = await showHoboChoices<M3DockLayout>(
                      context,
                      title: 'M3 底栏形态',
                      choices: [
                        for (final layout in M3DockLayout.values)
                          HoboChoice(
                            value: layout,
                            label: layout.label,
                            subtitle: layout == M3DockLayout.fixed
                                ? '默认：76dp 通栏贴底色调毛玻璃'
                                : '64dp 悬浮毛玻璃胶囊（与液态玻璃底栏等宽居中对齐）',
                            selected: settings.m3DockLayout == layout,
                          ),
                      ],
                    );
                    if (picked != null) settings.applyM3DockLayout(picked);
                  },
                )
              else
                HoboRow(
                  title: '底栏液态玻璃样式',
                  subtitle: dockGlassSummary(
                    glassEnabled: settings.glassEnabled,
                    style: settings.dockGlassStyle,
                    frost: settings.dockFrostAmount,
                    refraction: settings.dockRefractionAmount,
                  ),
                  leading: const GlyphIcon(Glyphs.eye, size: 20),
                  showChevron: true,
                  onPressed: () => openDockGlassSettings(context),
                ),
            ],
          ),
          if (isM3)
            HoboSection(
              title: 'M3 毛玻璃透明',
              children: [_M3GlassControls(settings: settings)],
            ),
          HoboSection(
            title: '2.0 指南',
            children: [
              HoboRow(
                title: '重温 2.0 欢迎页与使用指南',
                subtitle: '重新体验 MD Glass 双风格实时对比与效率小贴士',
                leading: const GlyphIcon(Glyphs.sparkles, size: 20),
                showChevron: true,
                onPressed: () => openV2Onboarding(context),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _LivePreviewSandbox extends StatelessWidget {
  const _LivePreviewSandbox({
    required this.previewChip,
    required this.previewSwitch,
    required this.onChipChanged,
    required this.onSwitchChanged,
  });

  final bool previewChip;
  final bool previewSwitch;
  final ValueChanged<bool> onChipChanged;
  final ValueChanged<bool> onSwitchChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final isM3 = context.isM3;
    final settings = context.watch<Settings>();
    if (isM3) {
      final barRadius = settings.m3DockLayout == M3DockLayout.floating
          ? BorderRadius.circular(M3Corner.full)
          : BorderRadius.zero;
      return ClipRRect(
        borderRadius: BorderRadius.circular(context.corner(M3Corner.xl)),
        child: Stack(
          children: [
            const Positioned.fill(child: M3GlassPreviewBackdrop()),
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                M3GlassSurface(
                  tier: M3GlassTier.chrome,
                  baseAlpha: 0.74,
                  baseSigma: 16.0,
                  borderEdges: M3GlassBorderEdges.bottom,
                  grouped: false,
                  enableSheen: false,
                  animate: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'MD3 毛玻璃 · ${settings.m3GlassMode.label}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyle.footnote
                                .of(context, emphasized: true)
                                .copyWith(color: scheme.onSurface),
                          ),
                        ),
                        Text(
                          settings.m3GlassMode == M3GlassMode.off
                              ? '纯色实底'
                              : '${(settings.m3GlassOpacity * 100).round()}% · 模糊 ${(settings.m3GlassBlur * 100).round()}%',
                          style: AppTextStyle.caption1
                              .of(context, emphasized: true)
                              .copyWith(color: scheme.primary),
                        ),
                        const SizedBox(width: 8),
                        Switch(
                          value: previewSwitch,
                          onChanged: onSwitchChanged,
                        ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const HoboSampleStatusCard(),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          FilterChip(
                            label: '实时筛选',
                            selected: previewChip,
                            onSelected: onChipChanged,
                          ),
                          FilledButton(
                            onPressed: () {},
                            child: const Text('主按钮'),
                          ),
                          FilledTonalButton(
                            onPressed: () {},
                            child: const Text('次按钮'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: settings.m3DockLayout == M3DockLayout.floating
                      ? const EdgeInsets.fromLTRB(16, 0, 16, 12)
                      : EdgeInsets.zero,
                  child: M3GlassSurface(
                    tier: M3GlassTier.chrome,
                    baseAlpha: settings.m3DockLayout == M3DockLayout.floating
                        ? 0.72
                        : 0.76,
                    baseSigma: settings.m3DockLayout == M3DockLayout.floating
                        ? 20.0
                        : 18.0,
                    borderRadius: barRadius,
                    borderEdges: settings.m3DockLayout == M3DockLayout.floating
                        ? M3GlassBorderEdges.all
                        : M3GlassBorderEdges.top,
                    grouped: false,
                    enableSheen: settings.m3DockLayout == M3DockLayout.floating,
                    animate: false,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceAround,
                        children: [
                          for (final (i, label) in const [
                            '首页',
                            '动态',
                            '消息',
                            '我的',
                          ].indexed)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 4,
                              ),
                              decoration: ShapeDecoration(
                                color: i == 0
                                    ? scheme.secondaryContainer.withValues(
                                        alpha: 0.90,
                                      )
                                    : const Color(0x00000000),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    M3Corner.full,
                                  ),
                                ),
                              ),
                              child: Text(
                                label,
                                style: AppTextStyle.caption2
                                    .of(context, emphasized: i == 0)
                                    .copyWith(
                                      color: i == 0
                                          ? scheme.onSecondaryContainer
                                          : scheme.onSurfaceVariant,
                                    ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: SurfaceLevel.page.colorOf(scheme),
        shape: styleShape(
          context,
          AppCorner.xl,
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.35)),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  'Prism 液态玻璃 实时预览',
                  style: AppTextStyle.footnote
                      .of(context, emphasized: true)
                      .copyWith(color: scheme.onSurfaceVariant),
                ),
                const Spacer(),
                Switch(value: previewSwitch, onChanged: onSwitchChanged),
              ],
            ),
            const SizedBox(height: 10),
            const HoboSampleStatusCard(),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilterChip(
                  label: '实时筛选',
                  selected: previewChip,
                  onSelected: onChipChanged,
                ),
                FilledButton(
                  onPressed: () {},
                  child: const Text('主按钮'),
                ),
                FilledTonalButton(
                  onPressed: () {},
                  child: const Text('次按钮'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _M3GlassControls extends StatelessWidget {
  const _M3GlassControls({required this.settings});

  final Settings settings;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final caption = AppTextStyle.caption1
        .of(context)
        .copyWith(color: scheme.onSurfaceVariant);
    final config = settings.m3GlassConfig;
    final opacityPct = (settings.m3GlassOpacity * 100).round();
    final blurPct = (settings.m3GlassBlur * 100).round();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SegmentedControl<M3GlassMode>(
            value: settings.m3GlassMode,
            onChanged: settings.applyM3GlassMode,
            segments: const [
              (M3GlassMode.off, '关闭'),
              (M3GlassMode.subtle, '轻雾通透'),
              (M3GlassMode.full, '沉浸毛玻璃'),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('一键预设', style: caption),
              for (final preset in M3GlassPreset.values)
                FilterChip(
                  label: preset.label,
                  selected: preset.matches(config),
                  onSelected: (_) => settings.applyM3GlassPreset(preset),
                ),
            ],
          ),
          if (settings.m3GlassMode != M3GlassMode.off) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Text(
                  '表面不透明度',
                  style: AppTextStyle.subheadline
                      .of(context)
                      .copyWith(fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                Text(
                  '$opacityPct%',
                  style: AppTextStyle.subheadline.of(context).copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            Slider(
              value: settings.m3GlassOpacity,
              min: M3GlassConfig.minOpacity,
              max: M3GlassConfig.maxOpacity,
              divisions: 55,
              label: '$opacityPct%',
              onChanged: settings.applyM3GlassOpacity,
            ),
            if (settings.m3GlassOpacity < 0.62)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  '极低透明度在复杂背景图下可能降低文字清晰度',
                  style: caption.copyWith(color: scheme.error),
                ),
              ),
            const SizedBox(height: 6),
            Row(
              children: [
                Text(
                  '磨砂模糊度',
                  style: AppTextStyle.subheadline
                      .of(context)
                      .copyWith(fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                Text(
                  '$blurPct%',
                  style: AppTextStyle.subheadline.of(context).copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            Slider(
              value: settings.m3GlassBlur,
              min: M3GlassConfig.minBlurScale,
              max: M3GlassConfig.maxBlurScale,
              divisions: 15,
              label: '$blurPct%',
              onChanged: settings.applyM3GlassBlur,
            ),
            Text(
              '仅作用于顶栏、底栏、弹窗与弹层；滚动列表卡片永不挂独立模糊。',
              style: caption,
            ),
          ],
        ],
      ),
    );
  }
}

class _StyleOptionTile extends StatelessWidget {
  const _StyleOptionTile({
    required this.selected,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.onTap,
  });

  final bool selected;
  final String title;
  final String subtitle;
  final Glyph icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final bg = selected ? scheme.primaryContainer : scheme.surfaceContainerHigh;
    final fg = selected ? scheme.onPrimaryContainer : scheme.onSurface;
    final subFg = selected
        ? scheme.onPrimaryContainer.withValues(alpha: 0.8)
        : scheme.onSurfaceVariant;
    final shape = styleShape(
      context,
      context.isM3 ? M3Corner.md : AppCorner.md,
      side: selected
          ? BorderSide(color: scheme.primary, width: 1.5)
          : BorderSide.none,
    );
    return PressSurface(
      onPressed: onTap,
      shape: shape,
      fill: bg,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              GlyphIcon(icon, size: 17, color: selected ? scheme.primary : fg),
              const Spacer(),
              if (selected)
                GlyphIcon(Glyphs.check, size: 16, color: scheme.primary),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.footnote
                .of(context, emphasized: true)
                .copyWith(color: fg),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.caption2.of(context).copyWith(color: subFg),
          ),
        ],
      ),
    );
  }
}
