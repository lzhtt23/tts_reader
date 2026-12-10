import 'dart:async';

import 'package:flutter/material.dart';

import '../models/document.dart';
import '../services/reading_stats.dart';
import '../services/storage_service.dart';
import 'learn_page.dart';
import 'settings_page.dart';

/// 「我的」页（v1.29.2）
///
/// 版式照参考图：顶部四张统计卡 → 阅读活动热力图 → 分组入口列表。
/// **配色跟应用主题走**（参考图是深色，那是参考机开了深色模式；
/// 本 app 有自己的亮/暗主题，页面不该比别处更黑）。
///
/// 与旧设置页的关系：不是推翻。设置项一个没少，只是从"一屏二十张卡"
/// 改成"分组入口 → 二级页"，点进去用 `initialGroupId` 只展开那一组。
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
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Scaffold(
      // 页面底用主题的 surface（与文档库、发现页一致）
      backgroundColor: scheme.surface,
      body: SafeArea(
        top: false,
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
          children: <Widget>[
            if (_loading)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 60),
                child: Center(
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: scheme.primary,
                  ),
                ),
              )
            else ...<Widget>[
              _statGrid(scheme),
              const SizedBox(height: 16),
              _heatCard(scheme),
            ],
            // 入口名 = 那一组里实际有什么（v1.29.4，与 SettingsPage.groupTitles 一致）
            _group(scheme, '阅读', <Widget>[
              _entry(scheme, Icons.palette_outlined, '外观与图标',
                  SettingsPage.groupTitles['appearance']!,
                  groupId: 'appearance',
                  hint: '主题 · 背景图 · 应用图标'),
              _entry(scheme, Icons.format_size, '阅读排版',
                  SettingsPage.groupTitles['reading']!,
                  groupId: 'reading',
                  hint: '字号 · 行距 · 字体 · 阅读底色'),
              _entry(scheme, Icons.volume_up_outlined, '朗读与语音',
                  SettingsPage.groupTitles['speech']!,
                  groupId: 'speech',
                  hint: '引擎 · 语音 · 语速 · 打断'),
            ]),
            _group(scheme, '下载与存储', <Widget>[
              _entry(scheme, Icons.download_outlined, '下载与书源',
                  SettingsPage.groupTitles['network']!,
                  groupId: 'network',
                  hint: '保存位置 · 书源 · 默认首页'),
              _entry(scheme, Icons.storage_outlined, '备份与诊断',
                  SettingsPage.groupTitles['data']!,
                  groupId: 'data',
                  hint: '备份恢复 · 诊断日志'),
            ]),
            _group(scheme, 'AI', <Widget>[
              // 真正的 AI 模型配置（DeepSeek key / 模型 / 电脑桥地址）
              _entry(scheme, Icons.smart_toy_outlined, 'AI 模型', 'AI 模型配置',
                  page: const LearnSettingsPage(),
                  hint: 'DeepSeek key · 模型 · 电脑桥',
                  trailingHint: '答疑用'),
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

  // ── 统计卡 ────────────────────────────────────────────────────────────
  Widget _statGrid(ColorScheme scheme) {
    Widget card({
      required IconData icon,
      required String label,
      required String value,
      required String unit,
      VoidCallback? onTap,
    }) {
      return Expanded(
        child: Material(
          // 卡片用 surfaceContainer：比页面底深半档，亮暗两套都分得清。
          // 第一版错在 surfaceContainerHighest + 半透明，糊成一片像没上色。
          color: scheme.surfaceContainer,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Icon(icon, size: 17, color: scheme.onSurfaceVariant),
                      const SizedBox(width: 7),
                      Text(label,
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            fontSize: 13,
                          )),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: <Widget>[
                      Flexible(
                        child: Text(value,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: scheme.onSurface,
                              fontSize: 30,
                              fontWeight: FontWeight.w600,
                              height: 1.05,
                            )),
                      ),
                      if (unit.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(left: 3),
                          child: Text(unit,
                              style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: 13,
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

    final (String durationValue, String durationUnit) = _split(_seconds, true);
    final (String charValue, String charUnit) = _split(_chars, false);

    return Column(
      children: <Widget>[
        Row(children: <Widget>[
          card(
            icon: Icons.schedule,
            label: '总时长',
            value: durationValue,
            unit: durationUnit,
          ),
          const SizedBox(width: 13),
          card(
            icon: Icons.title,
            label: '阅读字数',
            value: charValue,
            unit: charUnit,
          ),
        ]),
        const SizedBox(height: 13),
        Row(children: <Widget>[
          card(
            icon: Icons.menu_book_outlined,
            label: '已读',
            value: '$_finished',
            unit: '本',
            onTap: widget.onOpenDocuments,
          ),
          const SizedBox(width: 13),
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

  (String, String) _split(int value, bool isTime) {
    final String full =
        isTime ? formatReadingDuration(value) : formatReadingChars(value);
    final RegExpMatch? m = RegExp(r'^(.*?)([^\d\.]+)$').firstMatch(full);
    if (m == null) return (full, '');
    return (m.group(1)!, m.group(2)!);
  }

  // ── 热力图 ────────────────────────────────────────────────────────────
  Widget _heatCard(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text('阅读活动',
                  style:
                      TextStyle(color: scheme.onSurfaceVariant, fontSize: 14)),
              const Spacer(),
              TextButton.icon(
                onPressed: _openDetails,
                icon: const Icon(Icons.bar_chart, size: 15),
                label: const Text('查看详情'),
                style: TextButton.styleFrom(
                  foregroundColor: scheme.primary,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  textStyle: const TextStyle(fontSize: 12.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_heat.isEmpty)
            const SizedBox(height: 70)
          else
            LayoutBuilder(
              builder: (BuildContext ctx, BoxConstraints c) {
                final int weeks = _heat.length;
                final double size =
                    ((c.maxWidth - (weeks - 1) * 3.5) / weeks).clamp(6.0, 20.0);
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    for (int w = 0; w < weeks; w++)
                      Padding(
                        padding:
                            EdgeInsets.only(right: w == weeks - 1 ? 0 : 3.5),
                        child: Column(
                          children: <Widget>[
                            for (int d = 0; d < 7; d++)
                              Padding(
                                padding:
                                    EdgeInsets.only(bottom: d == 6 ? 0 : 3.5),
                                child: _cell(scheme, size, _heat[w][d]),
                              ),
                          ],
                        ),
                      ),
                  ],
                );
              },
            ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: <Widget>[
              Text('少',
                  style: TextStyle(
                      color: scheme.onSurfaceVariant, fontSize: 11.5)),
              const SizedBox(width: 6),
              for (int i = 0; i < 5; i++)
                Padding(
                  padding: const EdgeInsets.only(right: 3.5),
                  child: _cell(scheme, 10, i),
                ),
              const SizedBox(width: 2),
              Text('多',
                  style: TextStyle(
                      color: scheme.onSurfaceVariant, fontSize: 11.5)),
            ],
          ),
        ],
      ),
    );
  }

  /// 热力图格子
  ///
  /// 用主题色阶（0 → primary 全实），和 app 的强调色一致 ——
  /// 参考图用的是中性灰阶，那是因为参考 app 的主题色本来偏灰。
  Widget _cell(ColorScheme scheme, double size, int level) {
    if (level < 0) return SizedBox(width: size, height: size);
    const List<double> alpha = <double>[0.0, 0.22, 0.42, 0.66, 1.0];
    final Color color = level == 0
        ? scheme.onSurface
            .withOpacity(scheme.brightness == Brightness.dark ? 0.12 : 0.06)
        : scheme.primary.withOpacity(alpha[level.clamp(0, 4)]);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(2.5),
      ),
    );
  }

  Future<void> _openDetails() async {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final List<({DateTime day, int seconds, int chars})> days =
        ReadingStats.instance.recentDays(count: 14);
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext ctx) {
        final ColorScheme s = Theme.of(ctx).colorScheme;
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
                Text('最近 14 天',
                    style: TextStyle(
                      color: s.onSurface,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    )),
                const SizedBox(height: 18),
                SizedBox(
                  height: 128,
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
                                  style: TextStyle(
                                      color: s.onSurfaceVariant, fontSize: 9),
                                ),
                                const SizedBox(height: 3),
                                Container(
                                  height: maxSec <= 0
                                      ? 2
                                      : (d.seconds / maxSec * 88)
                                          .clamp(2.0, 88.0),
                                  decoration: BoxDecoration(
                                    color: d.seconds > 0
                                        ? s.primary.withOpacity(0.75)
                                        : s.onSurface.withOpacity(0.08),
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                ),
                                const SizedBox(height: 5),
                                Text('${d.day.day}',
                                    style: TextStyle(
                                        color: s.onSurfaceVariant,
                                        fontSize: 9)),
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
                  style: TextStyle(color: s.onSurfaceVariant, fontSize: 12),
                ),
              ],
            ),
          ),
        );
      },
    );
    // 避免未使用的 scheme 警告（这里只用来在页面上下文取色，实际弹层另取）
    assert(scheme.brightness == scheme.brightness);
  }

  // ── 分组 ──────────────────────────────────────────────────────────────
  Widget _group(ColorScheme scheme, String title, List<Widget> children) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 22, 4, 9),
          child: Text(title,
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13)),
        ),
        Container(
          decoration: BoxDecoration(
            color: scheme.surfaceContainer,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            children: <Widget>[
              for (int i = 0; i < children.length; i++) ...<Widget>[
                children[i],
                if (i != children.length - 1)
                  Divider(
                    height: 1,
                    thickness: 1,
                    indent: 54,
                    color: scheme.outlineVariant.withOpacity(0.6),
                  ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// 一个入口
  ///
  /// 两种目标：
  /// - [groupId]：设置页里的某一组（子页只显示那一组）
  /// - [page]：直接给的完整页面（AI 模型配置不在设置页里，它有自己的页面）
  Widget _entry(
    ColorScheme scheme,
    IconData icon,
    String label,
    String title, {
    String? groupId,
    Widget? page,
    String? hint,
    String? trailingHint,
  }) {
    final target = page ??
        SettingsPage(onlyGroupId: groupId, onOpenUrl: widget.onOpenUrl);
    return InkWell(
      onTap: () => _push(target),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 21, color: scheme.onSurfaceVariant),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(label,
                      style: TextStyle(color: scheme.onSurface, fontSize: 16)),
                  if (hint != null) ...<Widget>[
                    const SizedBox(height: 2),
                    Text(hint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 11.5,
                        )),
                  ],
                ],
              ),
            ),
            if (trailingHint != null)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Text(trailingHint,
                    style: TextStyle(
                        color: scheme.onSurfaceVariant, fontSize: 11.5)),
              ),
            Icon(Icons.chevron_right, size: 20, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

}
