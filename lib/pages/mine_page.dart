import 'dart:async';

import 'package:flutter/material.dart';

import '../models/document.dart';
import '../services/reading_stats.dart';
import '../services/storage_service.dart';
import 'settings_page.dart';

/// 「我的」页（v1.29.0）
///
/// 按用户给的参考图重排：顶部四张统计卡 → 阅读活动热力图 → 分组入口列表。
///
/// 与旧设置页的关系：**不是推翻**。原来的设置项一个没少，只是从"一屏二十张卡"
/// 改成"分组入口 + 二级页"，主入口按参考图收敛成三组：
///   通用（通用 / 字体 / 同步）· 存储（清除缓存）· 技能（AI / 朗读 / 翻译 / 工具）
///
/// 每一项点进去都是原设置页里对应的那一张卡（复用，不重写）。
class MinePage extends StatefulWidget {
  const MinePage({super.key, this.onOpenDocuments, this.onOpenUrl});

  /// 「已读 N 本」点一下跳文档库
  final VoidCallback? onOpenDocuments;

  /// 设置页里「项目主页」这类外链的打开方式（透传，见 SettingsPage.onOpenUrl）
  final void Function(String url)? onOpenUrl;

  @override
  State<MinePage> createState() => _MinePageState();
}

class _MinePageState extends State<MinePage> {
  int _seconds = 0;
  int _chars = 0;
  int _finished = 0;
  int _streak = 0;
  List<List<int>> _heat = const <List<int>>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final ReadingStats stats = ReadingStats.instance;
    await stats.ensureLoaded();
    final List<Document> docs = await StorageService.instance.loadDocuments();
    if (!mounted) return;
    setState(() {
      _seconds = stats.totalSeconds;
      _chars = stats.totalChars;
      _finished = docs.where((Document d) => d.progress > 0).length;
      _streak = stats.streakDays();
      _heat = stats.heatmap(weeks: 13);
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    // 背景与卡片色都取自主题（v1.29.0）：
    // 参考图是深色，但本 app 支持亮/暗两套 —— 写死深色在亮色主题下会显脏，
    // 而且和顶栏（AppBar）撞色。用 surfaceContainer 系列，两套都正常。
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: <Widget>[
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              )
            else ...<Widget>[
              _statGrid(theme, scheme),
              const SizedBox(height: 14),
              _heatCard(theme, scheme),
            ],
            const SizedBox(height: 8),
            _group(theme, '通用', <Widget>[
              _entry(theme, scheme, Icons.palette_outlined, '通用', 'appearance'),
              _entry(theme, scheme, Icons.format_size, '字体', 'reading'),
              _entry(theme, scheme, Icons.cloud_outlined, '同步', 'network'),
            ]),
            _group(theme, '存储', <Widget>[
              _entry(theme, scheme, Icons.delete_outline, '清除缓存', 'data'),
            ]),
            _group(theme, '技能', <Widget>[
              _entry(theme, scheme, Icons.dns_outlined, 'AI 配置', 'speech'),
              _entry(theme, scheme, Icons.volume_up_outlined, '语音朗读', 'speech'),
              _entry(theme, scheme, Icons.translate, '翻译', 'network'),
              _entry(theme, scheme, Icons.extension_outlined, '技能管理', 'data'),
              _entry(theme, scheme, Icons.memory_outlined, '向量模型', 'data'),
            ]),
          ],
        ),
      ),
    );
  }

  Future<void> _push(Widget page) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => page),
    );
    if (mounted) unawaited(_load());
  }

  Widget _statGrid(ThemeData theme, ColorScheme scheme) {
    Widget card({
      required IconData icon,
      required String label,
      required String value,
      required String unit,
      VoidCallback? onTap,
    }) {
      return Expanded(
        child: Material(
          color: scheme.surfaceContainerHighest.withOpacity(0.55),
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 13, 14, 15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Icon(icon, size: 16, color: scheme.onSurfaceVariant),
                      const SizedBox(width: 6),
                      Text(label,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          )),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: <Widget>[
                      Flexible(
                        child: Text(value,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              color: scheme.onSurface,
                              fontWeight: FontWeight.w600,
                            )),
                      ),
                      if (unit.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(left: 2),
                          child: Text(unit,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              )),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    // 时长按「6分 / 1小时23分」拆成数字 + 单位，数字大、单位小
    final (String durationValue, String durationUnit) = _splitDuration(_seconds);
    final (String charValue, String charUnit) = _splitChars(_chars);

    return Column(
      children: <Widget>[
        Row(children: <Widget>[
          card(
            icon: Icons.schedule,
            label: '总时长',
            value: durationValue,
            unit: durationUnit,
          ),
          const SizedBox(width: 12),
          card(
            icon: Icons.title,
            label: '阅读字数',
            value: charValue,
            unit: charUnit,
          ),
        ]),
        const SizedBox(height: 12),
        Row(children: <Widget>[
          card(
            icon: Icons.menu_book_outlined,
            label: '已读',
            value: '$_finished',
            unit: '本',
            onTap: widget.onOpenDocuments,
          ),
          const SizedBox(width: 12),
          card(
            icon: Icons.local_fire_department_outlined,
            label: '连续阅读',
            value: '$_streak',
            unit: '天',
          ),
        ]),
      ],
    );
  }

  (String, String) _splitDuration(int seconds) {
    final String full = formatReadingDuration(seconds);
    final RegExpMatch? m = RegExp(r'^(.*?)([^\d\.]+)$').firstMatch(full);
    if (m == null) return (full, '');
    return (m.group(1)!, m.group(2)!);
  }

  (String, String) _splitChars(int chars) {
    final String full = formatReadingChars(chars);
    final RegExpMatch? m = RegExp(r'^(.*?)([^\d\.]+)$').firstMatch(full);
    if (m == null) return (full, '');
    return (m.group(1)!, m.group(2)!);
  }

  /// 阅读活动热力图
  ///
  /// 13 周 × 7 天。等级 0~4 用同一个色系的四档透明度 ——
  /// 参考图是灰阶，但这里用主题色更贴合本 app（阅读器的强调色是紫）。
  Widget _heatCard(ThemeData theme, ColorScheme scheme) {
    const List<double> alpha = <double>[0.05, 0.28, 0.48, 0.70, 1.0];
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withOpacity(0.55),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text('阅读活动',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: scheme.onSurfaceVariant,
                  )),
              const Spacer(),
              if (!_loading)
                TextButton.icon(
                  onPressed: _openDetails,
                  icon: const Icon(Icons.bar_chart, size: 15),
                  label: const Text('查看详情'),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: theme.textTheme.labelSmall,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (_heat.isEmpty)
            const SizedBox(height: 60)
          else
            LayoutBuilder(
              builder: (BuildContext ctx, BoxConstraints c) {
                final int weeks = _heat.length;
                // 方块尽量大，但整体要放得下：宽度减去间隙
                final double size =
                    ((c.maxWidth - (weeks - 1) * 3) / weeks).clamp(6.0, 18.0);
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    for (int w = 0; w < weeks; w++)
                      Padding(
                        padding: EdgeInsets.only(right: w == weeks - 1 ? 0 : 3),
                        child: Column(
                          children: <Widget>[
                            for (int d = 0; d < 7; d++)
                              Padding(
                                padding: EdgeInsets.only(bottom: d == 6 ? 0 : 3),
                                child: _cell(
                                  size,
                                  _heat[w][d],
                                  scheme,
                                  alpha,
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                );
              },
            ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: <Widget>[
              Text('少',
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: scheme.onSurfaceVariant)),
              const SizedBox(width: 5),
              for (int i = 0; i < 5; i++)
                Padding(
                  padding: const EdgeInsets.only(right: 3),
                  child: _cell(9, i, scheme, alpha),
                ),
              const SizedBox(width: 2),
              Text('多',
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: scheme.onSurfaceVariant)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _cell(
    double size,
    int level,
    ColorScheme scheme,
    List<double> alpha,
  ) {
    // -1 = 未来日期，画成完全透明（不占视觉）
    if (level < 0) {
      return SizedBox(width: size, height: size);
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: scheme.primary.withOpacity(alpha[level.clamp(0, 4)]),
        borderRadius: BorderRadius.circular(2.5),
      ),
    );
  }

  Future<void> _openDetails() async {
    final List<({DateTime day, int seconds, int chars})> days =
        ReadingStats.instance.recentDays(count: 14);
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext ctx) {
        final ThemeData t = Theme.of(ctx);
        final int maxSec = days
            .map((({DateTime day, int seconds, int chars}) d) => d.seconds)
            .fold(0, (int a, int b) => a > b ? a : b);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('最近 14 天', style: t.textTheme.titleMedium),
                const SizedBox(height: 16),
                SizedBox(
                  height: 120,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: <Widget>[
                      for (final ({DateTime day, int seconds, int chars}) d
                          in days)
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 2),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: <Widget>[
                                Text(
                                  d.seconds >= 60
                                      ? '${d.seconds ~/ 60}m'
                                      : '${d.seconds}s',
                                  style: t.textTheme.labelSmall?.copyWith(
                                    fontSize: 9,
                                    color: t.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Container(
                                  height: maxSec <= 0
                                      ? 2
                                      : (d.seconds / maxSec * 88).clamp(2.0, 88.0),
                                  decoration: BoxDecoration(
                                    color: t.colorScheme.primary
                                        .withOpacity(d.seconds > 0 ? 0.85 : 0.15),
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text('${d.day.day}',
                                    style: t.textTheme.labelSmall?.copyWith(
                                      fontSize: 9,
                                      color: t.colorScheme.onSurfaceVariant,
                                    )),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  '总计 ${formatReadingDuration(ReadingStats.instance.totalSeconds)}'
                  ' · ${formatReadingChars(ReadingStats.instance.totalChars)}'
                  ' · 连续 ${ReadingStats.instance.streakDays()} 天',
                  style: t.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _group(ThemeData theme, String title, List<Widget> children) {
    final ColorScheme scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
          child: Text(title,
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              )),
        ),
        Container(
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest.withOpacity(0.55),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            children: <Widget>[
              for (int i = 0; i < children.length; i++) ...<Widget>[
                children[i],
                if (i != children.length - 1)
                  Divider(
                    height: 1,
                    thickness: 1,
                    indent: 52,
                    color: scheme.outlineVariant.withOpacity(0.5),
                  ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _entry(
    ThemeData theme,
    ColorScheme scheme,
    IconData icon,
    String label,
    String groupId,
  ) {
    return InkWell(
      onTap: () => _push(SettingsPage(
        initialGroupId: groupId,
        onOpenUrl: widget.onOpenUrl,
      )),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 20, color: scheme.onSurfaceVariant),
            const SizedBox(width: 14),
            Expanded(
              child: Text(label,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: scheme.onSurface,
                  )),
            ),
            Icon(Icons.chevron_right,
                size: 20, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}
