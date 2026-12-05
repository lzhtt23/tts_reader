import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../features/pdf_reading/open_reading_screen.dart';
import '../features/pdf_reading/pdf_read_session.dart';
import '../models/document.dart';
import '../services/crash_log.dart';
import '../services/storage_service.dart';
import '../tts/tts_manager.dart';

/// 「预览」一本书（v1.24.0）
///
/// BookOrbit / 局域网对端拿到的书，先看再决定要不要留下。
///
/// ## 为什么需要一个包装页，而不是直接 push ReaderPage
///
/// 预览的书**不在文档库里**，退出后临时文件就该删掉。这需要三件事同时发生：
/// 1. 若正在朗读这本书 → 先停（否则引擎还在读一个马上要删的文件）；
/// 2. 若 PDF 会话持有它 → 清掉；
/// 3. 删临时文件。
/// 这些都是"页面销毁时"的动作，所以包一层 State 最稳。
///
/// ## 数据隔离
///
/// 阅读页会照常触发进度写回、文本模式、PDF 位置、裁剪、书签 —— 那些写入口
/// 在 [StorageService] 里按 `preview:` 前缀统一拦掉了（见 `isPreviewId`）。
/// 所以这里**不需要**给 ReaderPage 加一堆 if，预览文档天然不落库。
class PreviewBookPage extends StatefulWidget {
  const PreviewBookPage({
    super.key,
    required this.tempPath,
    required this.title,
    required this.type,
  });

  /// 已下载好的临时文件
  final String tempPath;
  final String title;
  final DocumentType type;

  @override
  State<PreviewBookPage> createState() => _PreviewBookPageState();
}

class _PreviewBookPageState extends State<PreviewBookPage> {
  late final Document _document = Document(
    // 前缀必须在：StorageService 靠它判断"这是预览，别写库"
    id: '${StorageService.previewIdPrefix}${DateTime.now().microsecondsSinceEpoch}',
    title: widget.title,
    path: widget.tempPath,
    type: widget.type,
    importedAt: DateTime.now(),
  );

  bool _cleaned = false;

  @override
  void dispose() {
    unawaited(_cleanup());
    super.dispose();
  }

  /// 停朗读 / 清 PDF 会话 / 删临时文件
  ///
  /// 顺序不能反：先让引擎松手，再删文件；删不掉也不影响用户（临时目录会被系统清）。
  Future<void> _cleanup() async {
    if (_cleaned) return;
    _cleaned = true;
    final String path = widget.tempPath;
    final String id = _document.id;
    try {
      if (TtsManager.instance.holdsDocument(id)) {
        await TtsManager.instance.stop();
      }
    } catch (e) {
      CrashLog.mark('预览[清理] 停朗读失败：$e');
    }
    try {
      if (PdfReadSession.instance.documentId == id) {
        await PdfReadSession.instance.clear();
      }
    } catch (e) {
      CrashLog.mark('预览[清理] 清 PDF 会话失败：$e');
    }
    // 给引擎/渲染器一点时间释放句柄（Android 上偶发占用）
    await Future<void>.delayed(const Duration(milliseconds: 250));
    for (int i = 0; i < 3; i++) {
      try {
        final File f = File(path);
        if (!f.existsSync()) return;
        f.deleteSync();
        CrashLog.mark('预览[清理] 已删除临时文件');
        return;
      } catch (e) {
        if (i == 2) CrashLog.mark('预览[清理] 删除失败（不影响使用）：$e');
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Column(
      children: <Widget>[
        // 一条常驻提示：不看这条，用户会以为"书已经存下了"
        Material(
          color: scheme.secondaryContainer,
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
              child: Row(
                children: <Widget>[
                  Icon(Icons.visibility_outlined,
                      size: 16, color: scheme.onSecondaryContainer),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '预览模式 · 退出后不保留，也不记进度',
                      style: theme.textTheme.labelMedium
                          ?.copyWith(color: scheme.onSecondaryContainer),
                    ),
                  ),
                  IconButton(
                    tooltip: '退出预览',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ],
              ),
            ),
          ),
        ),
        Expanded(child: openReadingScreen(_document)),
      ],
    );
  }
}
