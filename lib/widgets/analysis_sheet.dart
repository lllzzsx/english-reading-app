import 'package:flutter/material.dart';

import '../sentence.dart';
import '../state.dart';
import '../translation.dart';

/// 句子分析弹窗：从底部滑入，分五块展示（中文翻译 / 句子主干 /
/// 从句与修饰成分 / 重点词汇 / 语法点）。
/// 打开时先查本地缓存——命中直接展示不花钱；没命中且填了 Key 才发请求
/// （双引擎主备切换在 state.analyzeSentence 里）；没 Key 不发请求，
/// 只提示去「我的」里填。分析过的句子在弹窗角落标实际用的引擎。
void showSentenceAnalysisSheet(
  BuildContext context, {
  required AppState state,
  required String sentence,
}) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _AnalysisSheet(state: state, sentence: sentence),
  );
}

class _AnalysisSheet extends StatefulWidget {
  final AppState state;
  final String sentence;
  const _AnalysisSheet({required this.state, required this.sentence});

  @override
  State<_AnalysisSheet> createState() => _AnalysisSheetState();
}

class _AnalysisSheetState extends State<_AnalysisSheet> {
  SentenceAnalysis? _result;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _result = widget.state.analysisFor(widget.sentence);
    if (_result == null) {
      if (widget.state.hasAnyTranslationKey) {
        _run();
      } else {
        _error = '请先在「我的」里填写 DeepSeek 或智谱的 API Key，再来分析句子';
      }
    }
  }

  Future<void> _run() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await widget.state.analyzeSentence(widget.sentence);
      if (!mounted) return;
      setState(() => _result = r);
    } on TranslationError catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = '分析失败，请检查网络后重试');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final result = _result;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.82,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(Icons.analytics_outlined,
                      size: 20, color: theme.colorScheme.primary),
                  const SizedBox(width: 8),
                  Text('句子分析',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700)),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest
                      .withOpacity(0.5),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  widget.sentence,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontFamily: 'Georgia',
                    height: 1.6,
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              if (_loading)
                const Center(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: 28),
                    child: Column(
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 12),
                        Text('正在分析这句…'),
                      ],
                    ),
                  ),
                )
              else if (_error != null)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_error!,
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(color: theme.colorScheme.error)),
                    if (widget.state.hasAnyTranslationKey) ...[
                      const SizedBox(height: 10),
                      FilledButton.tonal(
                        onPressed: _run,
                        child: const Text('重试'),
                      ),
                    ],
                  ],
                )
              else if (result != null) ...[
                if (result.hasSections) ...[
                  _section(context, '中文翻译', result.translation),
                  _section(context, '句子主干', result.trunk),
                  _section(context, '从句与修饰成分', result.clauses),
                  _section(context, '重点词汇', result.vocab),
                  _section(context, '语法点', result.grammar),
                ] else
                  // 模型没按标题格式返回：整段原文展示，不假装拆好了。
                  Text(result.raw,
                      style: theme.textTheme.bodyMedium?.copyWith(height: 1.7)),
                if (result.engineId.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Text(
                      '由 ${TranslationEngine.fromId(result.engineId).label} 分析',
                      style: theme.textTheme.labelSmall
                          ?.copyWith(color: theme.colorScheme.outline),
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _section(BuildContext context, String title, String body) {
    if (body.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 4,
                height: 15,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 7),
              Text(title,
                  style: theme.textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w700)),
            ],
          ),
          const SizedBox(height: 5),
          Text(body, style: theme.textTheme.bodyMedium?.copyWith(height: 1.7)),
        ],
      ),
    );
  }
}
