import 'package:flutter/material.dart';

import '../state.dart';
import '../translation.dart';

/// AI 查词/补全块（M15 起，词卡/短语卡共用；M16 扩到已收录词）。
///
/// 行为：缓存里有结果就直接展示（挂「AI 生成」标 + 引擎名）；
/// 没有给一个查询按钮；缓存的语境义/成分与当前句子对不上时不展示
/// 这两块，并给「按本句重新查询」。没填任何 Key 时按钮禁用，
/// 提示去设置页。查询走 state 的双引擎 + 缓存，同词同句不重复
/// 花钱。
///
/// [contextOnly]（M16）：词已收录、词典内容在卡上已有时用——只展示
/// 「在本句中」+「成分作用」两块，不重复 AI 的音标/基本义；标题与
/// 按钮文案换成「AI 补全」。M15 时期的旧缓存没有成分块，补全模式下
/// 会多给一个重新查询按钮把成分补上。
class AiMeaningBlock extends StatefulWidget {
  final String word;
  final String sentence;
  final AppState state;
  final bool contextOnly;

  const AiMeaningBlock({
    super.key,
    required this.word,
    required this.sentence,
    required this.state,
    this.contextOnly = false,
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
      // 同句旧缓存缺成分块（M15 时期缓存）时直查补上，别被缓存短路。
      final cachedNow = widget.state.aiWordMeaningFor(widget.word);
      final force = cachedNow != null &&
          cachedNow.role.isEmpty &&
          widget.state.aiWordSentenceFor(widget.word) == widget.sentence;
      await widget.state.fetchAiWordMeaning(
        widget.word,
        sentence: widget.sentence,
        force: force,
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
    // 语境义/成分只对查询时那句算数：当前句子不同就不展示旧结果。
    final contextOk = widget.sentence.isEmpty ||
        cachedSentence == null ||
        cachedSentence == widget.sentence;
    // 补全模式下，M15 时期的旧缓存没有成分块：给一次重新查询的机会。
    final needRole = widget.contextOnly &&
        cached != null &&
        contextOk &&
        cached.role.isEmpty;
    final hasKey = state.hasAnyTranslationKey;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              widget.contextOnly ? 'AI 补全' : 'AI 查询',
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
            if (!widget.contextOnly) ...[
              if (cached.phonPos.isNotEmpty && cached.phonPos != '不详') ...[
                Text(cached.phonPos,
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: theme.colorScheme.outline)),
                const SizedBox(height: 6),
              ],
              if (cached.basic.isNotEmpty)
                Text(cached.basic,
                    style: theme.textTheme.bodyLarge?.copyWith(height: 1.5)),
            ],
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
            if (contextOk &&
                cached.role.isNotEmpty &&
                cached.role != '无句子语境') ...[
              const SizedBox(height: 8),
              Text(
                '成分作用',
                style: theme.textTheme.bodyMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 2),
              Text(cached.role,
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
        else if (cached == null || !contextOk || needRole)
          OutlinedButton.icon(
            onPressed: hasKey ? _fetch : null,
            icon: const Icon(Icons.auto_awesome, size: 18),
            label: Text(cached == null
                ? (widget.contextOnly ? 'AI 补全：文中义与成分作用' : '用 AI 查这个词')
                : (!contextOk ? '按本句重新查询' : '重新查询（补成分作用）')),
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
