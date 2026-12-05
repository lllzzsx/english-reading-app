import 'package:flutter/material.dart';

import '../models.dart';
import '../services.dart';
import '../state.dart';
import '../store.dart';
import '../tts.dart';
import 'tier_badge.dart';

/// 点词弹窗（底部滑入）。
///
/// 规格要点（主人 2026-12-04 纠正版）：
/// - 顶部显示**所点的词本身**，永不用原形替换标题；
/// - 「原形」是弹窗内单独一栏，**可点击**：点击后直接叠出原形词自己的
///   词条弹窗（字段与普通点词弹窗完全一致），不跳页面；
/// - 衍生词同样可点击，叠出该词的弹窗；
/// - 可数性一栏仅在词条有确切数据时出现（M7 起数据来自 geminiNero 校验
///   数据集；标注存疑的词不展示这一栏，不编造）。
/// - origin：阅读页传入的出处，收藏单词时一并记下（生词本里能跳回原文）。
Future<void> showWordSheet(
  BuildContext context, {
  required LookupResult result,
  required DictionaryService dictService,
  required AppState state,
  WordOrigin? origin,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    barrierColor: Colors.black26,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _WordSheet(
      result: result,
      dictService: dictService,
      state: state,
      origin: origin,
    ),
  );
}

class _WordSheet extends StatelessWidget {
  final LookupResult result;
  final DictionaryService dictService;
  final AppState state;
  final WordOrigin? origin;

  const _WordSheet({
    required this.result,
    required this.dictService,
    required this.state,
    this.origin,
  });

  void _openWord(BuildContext context, String word) {
    // 叠出新弹窗：与普通点词走完全相同的查词与展示路径，出处保持同一处。
    showWordSheet(
      context,
      result: dictService.lookup(word),
      dictService: dictService,
      state: state,
      origin: origin,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final entry = result.entry;
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.74,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: AnimatedBuilder(
        animation: state,
        builder: (context, _) {
          final fav = entry != null && state.favWords.contains(entry.word);
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 10, 22, 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.outlineVariant,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                // 标题行：所点词本身 + 音标 + 收藏星标（带缩放动效与涟漪）
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Flexible(
                                child: Text(
                                  result.surface,
                                  style:
                                      theme.textTheme.headlineSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    fontFamily:
                                        state.appearance.fontFamily.fontFamily,
                                  ),
                                ),
                              ),
                              // 分层标注（M11）：考研词挂「考研」徽标，
                              // 专名挂 kind 小字；非考研常用词不挂任何标。
                              if (entry != null && entry.isKy) ...[
                                const SizedBox(width: 8),
                                const TierBadge(),
                              ],
                              if (entry != null &&
                                  entry.isProp &&
                                  entry.kind != null) ...[
                                const SizedBox(width: 8),
                                PropKindLabel(kind: entry.kind!),
                              ],
                            ],
                          ),
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (entry != null && entry.phonetic.isNotEmpty)
                                  Text(
                                    '/${entry.phonetic}/',
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: theme.colorScheme.primary,
                                    ),
                                  ),
                                const SizedBox(width: 6),
                                InkWell(
                                  borderRadius: BorderRadius.circular(999),
                                  onTap: () => TtsService().speakWord(
                                    result.surface,
                                    american: true,
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.all(4),
                                    child: Icon(
                                      Icons.volume_up_outlined,
                                      size: 19,
                                      color: theme.colorScheme.primary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    AnimatedScale(
                      scale: fav ? 1.15 : 1.0,
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutBack,
                      child: IconButton(
                        icon: Icon(
                          fav ? Icons.star : Icons.star_border,
                          color: fav
                              ? const Color(0xFFE8A33D)
                              : theme.colorScheme.outline,
                          size: 28,
                        ),
                        tooltip: '收藏单词',
                        onPressed: entry == null
                            ? null
                            : () => state.toggleWord(entry.word,
                                origin: origin, entry: entry),
                      ),
                    ),
                  ],
                ),
                if (entry == null) ...[
                  const SizedBox(height: 10),
                  Text('这个词还没有收录进词典。', style: theme.textTheme.bodyMedium),
                ] else ...[
                  // 原形栏：与所点词不同才出现；整行可点（涟漪），叠出原形弹窗
                  if (result.lemma != result.surface)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Material(
                        color: theme.colorScheme.primaryContainer
                            .withOpacity(0.45),
                        borderRadius: BorderRadius.circular(12),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => _openWord(context, result.lemma),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 10),
                            child: Row(
                              children: [
                                Text('原形',
                                    style: theme.textTheme.labelLarge?.copyWith(
                                      color: theme.colorScheme.primary,
                                      fontWeight: FontWeight.w700,
                                    )),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    result.lemma,
                                    style:
                                        theme.textTheme.titleMedium?.copyWith(
                                      fontWeight: FontWeight.w600,
                                      fontFamily:
                                          state.appearance.fontFamily.fontFamily,
                                    ),
                                  ),
                                ),
                                Icon(Icons.chevron_right,
                                    color: theme.colorScheme.primary),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  const SizedBox(height: 12),
                  // 词性
                  if (entry.pos.isNotEmpty)
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: entry.pos
                          .map((p) => Chip(
                                label: Text(p),
                                visualDensity: VisualDensity.compact,
                                side: BorderSide.none,
                                backgroundColor:
                                    theme.colorScheme.surfaceContainerHighest,
                              ))
                          .toList(),
                    ),
                  const SizedBox(height: 10),
                  // 中文释义
                  ...entry.translation
                      .split('\n')
                      .where((l) => l.trim().isNotEmpty)
                      .map((l) => Padding(
                            padding: const EdgeInsets.only(bottom: 5),
                            child: Text(l,
                                style: theme.textTheme.bodyLarge
                                    ?.copyWith(height: 1.45)),
                          )),
                  // 可数性（M7）：有确切数据才显示；标注存疑的结论
                  // countabilityLabel 为 null，此栏不出现（不拿猜测冒充事实）
                  if (entry.countabilityLabel != null) ...[
                    const SizedBox(height: 8),
                    _kvRow(context, '可数性', entry.countabilityLabel!),
                  ],
                  // 词形变化
                  if (entry.forms.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text('词形变化',
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w700,
                        )),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: entry.forms.entries.map((e) {
                        return Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '${formRoleLabels[e.key] ?? e.key} · ${e.value}',
                            style: theme.textTheme.bodyMedium,
                          ),
                        );
                      }).toList(),
                    ),
                  ],
                  // 衍生词/词族（0.9.5）：统一标注「单词 · 词性 · 释义」，整行可点击直接叠出跳转
                  Builder(
                    builder: (context) {
                      final ders = dictService.derivativeItemsFor(entry);
                      if (ders.isEmpty) return const SizedBox.shrink();
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 14),
                          Text('衍生词 / 同族词',
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: theme.colorScheme.primary,
                                fontWeight: FontWeight.w700,
                              )),
                          const SizedBox(height: 8),
                          for (final d in ders)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Material(
                                    color: theme.colorScheme.primary
                                        .withOpacity(0.10),
                                    borderRadius: BorderRadius.circular(999),
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(999),
                                      onTap: () => _openWord(context, d.word),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 11, vertical: 4.5),
                                        child: Text(
                                          d.word,
                                          style: theme.textTheme.bodyMedium
                                              ?.copyWith(
                                            color: theme.colorScheme.primary,
                                            fontWeight: FontWeight.w600,
                                            fontFamily: state.appearance
                                                .fontFamily.fontFamily,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (d.pos.isNotEmpty ||
                                      d.gloss.isNotEmpty) ...[
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        [
                                          if (d.pos.isNotEmpty) d.pos,
                                          if (d.gloss.isNotEmpty) d.gloss,
                                        ].join(' '),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style:
                                            theme.textTheme.bodySmall?.copyWith(
                                          color: theme
                                              .colorScheme.onSurfaceVariant,
                                          height: 1.4,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _kvRow(BuildContext context, String k, String v) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Text(k,
            style: theme.textTheme.labelLarge
                ?.copyWith(color: theme.colorScheme.primary)),
        const SizedBox(width: 12),
        Text(v, style: theme.textTheme.bodyLarge),
      ],
    );
  }
}
