import 'package:flutter/material.dart';

import '../state.dart';
import '../translation.dart';

/// AI 未收录词释义块（M15）：词卡/短语卡共用。
///
/// 行为：缓存里有结果就直接展示（挂「AI 生成」标 + 引擎名）；
/// 没有给一个查询按钮；缓存的语境义与当前句子对不上时只展示
/// 基本义，并给「按本句重新查询」。没填任何 Key 时按钮禁用，
/// 提示去设置页。查询走 state 的双引擎 + 缓存，同词同句不重复
/// 花钱。
class AiMeaningBlock extends StatefulWidget {
  final String word;
  final String sentence;
  final AppState state;

  const AiMeaningBlock({
    super.key,
    required this.word,
    required this.sentence,
    required this.state,
  });

  @override
  State<AiMeaningBlock> createState() => _AiMeaningBlockState();
}

class _AiMeaningBlockState extends State<AiMeaningBlock> {
  bool _loading = false;
  String? _error;

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await widget.state.fetchAiWordMeaning(
        widget.word,
        sentence: widget.sentence,
      );
    } on TranslationError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = '查询失败，请重试');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = widget.state;
    final cached = state.aiWordMeaningFor(widget.word);
    final cachedSentence = state.aiWordSentenceFor(widget.word);
    // 语境义只对查询时那句算数：当前句子不同就不展示旧语境义。
    final contextOk = widget.sentence.isEmpty ||
        cachedSentence == null ||
        cachedSentence == widget.sentence;
    final hasKey = state.hasAnyTranslationKey;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              'AI 查询',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: theme.colorScheme.primary,
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: theme.colorScheme.secondaryContainer,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                'AI 生成',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSecondaryContainer,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (cached != null && cached.engineId.isNotEmpty) ...[
              const SizedBox(width: 8),
              Text(
                cached.engineId == 'zhipu' ? '智谱 GLM' : 'DeepSeek',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.outline),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        if (cached != null) ...[
          if (cached.hasSections) ...[
            if (cached.phonPos.isNotEmpty && cached.phonPos != '不详') ...[
              Text(cached.phonPos,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: theme.colorScheme.outline)),
              const SizedBox(height: 6),
            ],
            if (cached.basic.isNotEmpty)
              Text(cached.basic,
                  style: theme.textTheme.bodyLarge?.copyWith(height: 1.5)),
            if (contextOk &&
                cached.contextual.isNotEmpty &&
                cached.contextual != '无句子语境') ...[
              const SizedBox(height: 8),
              Text(
                '在本句中',
                style: theme.textTheme.bodyMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 2),
              Text(cached.contextual,
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.5)),
            ],
          ] else
            Text(cached.raw,
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.5)),
          const SizedBox(height: 10),
        ],
        if (_loading)
          const Row(
            children: [
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              SizedBox(width: 10),
              Text('正在问 AI…'),
            ],
          )
        else if (cached == null || !contextOk)
          OutlinedButton.icon(
            onPressed: hasKey ? _fetch : null,
            icon: const Icon(Icons.auto_awesome, size: 18),
            label: Text(cached == null ? '用 AI 查这个词' : '按本句重新查询'),
          ),
        if (!hasKey && cached == null) ...[
          const SizedBox(height: 6),
          Text(
            '在设置页填了 DeepSeek 或智谱的 Key 后可用',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.outline),
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 6),
          Text(
            _error!,
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.error),
          ),
        ],
      ],
    );
  }
}
