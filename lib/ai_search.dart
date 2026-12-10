/// AI 辅助找词（M23）：词典搜索找不到想要的词时，把中文意思、
/// 英文残片或模糊描述交给 AI，让它推荐候选词/短语。
///
/// 定位是「搜索的兜底」而不是新词典：候选点开后仍走正常查词流程
/// （词典里有就进词条页，没有就走未收录词的 AI 释义），AI 在这里
/// 只负责把人话翻译成候选词。提示词与解析纯函数都放本文件，
/// 与 word_ai.dart / word_meaning_ai.dart 同构。
library;

import 'dart:convert';

const aiWordSuggestSystemPrompt = '你是一名考研英语词汇老师。'
    '用户会给出一个中文意思、英文片段或模糊描述，请给出他最可能想找的英文单词或短语。'
    '只输出一个 JSON 数组，不要任何解释、不要 markdown 代码块。'
    '数组每项是 {"w": "英文单词或短语", "zh": "简明中文义"}，按相关性从高到低排列，最多 6 项。'
    '优先给考研词汇范围内的常用词；用户给的是中文时，给最贴切的对应词，'
    '并可补 1-2 个近义词（zh 里点明区别）；用户给的是拼写残缺或记混的英文时，'
    '按他最可能想打的词给；描述里带场景（如「作文里表示重要」）时优先给贴合场景的词。';

/// 一条 AI 推荐候选。
class AiWordSuggestion {
  final String word;
  final String zh;
  const AiWordSuggestion({required this.word, required this.zh});
}

/// 解析 AI 找词的返回（纯函数）：从原文里抠出第一个 JSON 数组逐项
/// 校验。模型不听话（没给数组、字段缺失）时返回空列表，界面按
/// 「没找到」处理，绝不把原文整段当结果展示。
List<AiWordSuggestion> parseAiWordSuggestions(String raw) {
  final start = raw.indexOf('[');
  final end = raw.lastIndexOf(']');
  if (start < 0 || end <= start) return const [];
  try {
    final decoded = jsonDecode(raw.substring(start, end + 1));
    if (decoded is! List) return const [];
    final out = <AiWordSuggestion>[];
    final seen = <String>{};
    for (final item in decoded) {
      if (item is! Map) continue;
      final w = item['w']?.toString().trim() ?? '';
      final zh = item['zh']?.toString().trim() ?? '';
      if (w.isEmpty) continue;
      if (!seen.add(w.toLowerCase())) continue;
      out.add(AiWordSuggestion(word: w, zh: zh));
      if (out.length >= 6) break;
    }
    return out;
  } catch (_) {
    return const [];
  }
}
