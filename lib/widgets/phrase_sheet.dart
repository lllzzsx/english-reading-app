import 'package:flutter/material.dart';

import '../phrases.dart';
import '../services.dart';
import '../state.dart';
import '../tts.dart';
import 'ai_meaning.dart';
import 'word_sheet.dart';

/// 短语卡（M15）：阅读里点中短语、或在单词页/词卡的「常用短语」
/// 栏点一条短语时弹出。
///
/// 内容：短语原文（阅读里点开时是文中实际出现的形态）、原形
/// （与原文不同才显示）、中文义（短语表自带）；表里没有的短语
/// （如连字符复合词走这里）给 AI 查询块兜底。「组成单词」一栏
/// 逐个可点，点开走普通词卡（可叠层）。
Future<void> showPhraseSheet(
  BuildContext context, {
  required String surfaceText,
  PhraseEntry? entry,
  required DictionaryService dictService,
  required AppState state,
  String sentence = '',
}) {
  if (state.autoSpeakWord) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      TtsService().speakWord(surfaceText, american: true);
    });
  }
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => _PhraseSheet(
      surfaceText: surfaceText,
      entry: entry,
      dictService: dictService,
      state: state,
      sentence: sentence,
    ),
  );
}

class _PhraseSheet extends StatelessWidget {
  final String surfaceText;
  final PhraseEntry? entry;
  final DictionaryService dictService;
  final AppState state;
  final String sentence;

  const _PhraseSheet({
    required this.surfaceText,
    required this.entry,
    required this.dictService,
    required this.state,
    required this.sentence,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final e = entry;
    // 组成单词：有短语条目用原形组成；没有条目时拆原文
    // （空格/连字符都拆），如 winnipeg-based → winnipeg / based。
    final parts = e?.words ??
        surfaceText
            .split(RegExp(r'[\s-]+'))
            .where((w) => w.isNotEmpty)
            .toList();
    final showCanonical =
        e != null && e.phrase != surfaceText.trim().toLowerCase();
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.82,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      surfaceText,
                      style: theme.textTheme.headlineSmall
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.volume_up_outlined),
                    tooltip: '朗读',
                    onPressed: () =>
                        TtsService().speakWord(surfaceText, american: true),
                  ),
                ],
              ),
              if (showCanonical) ...[
                const SizedBox(height: 2),
                Text(
                  '原形：${e.phrase}',
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: theme.colorScheme.outline),
                ),
              ],
              const SizedBox(height: 14),
              if (e != null) ...[
                Text(
                  '意思',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(e.zh,
                    style: theme.textTheme.bodyLarge?.copyWith(height: 1.5)),
              ] else ...[
                Text(
                  '这个短语还没有收录。',
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: theme.colorScheme.outline),
                ),
                const SizedBox(height: 12),
                AiMeaningBlock(
                  word: surfaceText,
                  sentence: sentence,
                  state: state,
                ),
              ],
              if (parts.length > 1) ...[
                const SizedBox(height: 18),
                Text(
                  '组成单词',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final part in parts)
                      ActionChip(
                        label: Text(part),
                        avatar: const Icon(Icons.search, size: 16),
                        onPressed: () => showWordSheet(
                          context,
                          result: dictService.lookup(part),
                          dictService: dictService,
                          state: state,
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
