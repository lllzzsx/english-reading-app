import 'package:english_reading_app/phrases.dart';
import 'package:english_reading_app/sentence.dart';
import 'package:english_reading_app/word_meaning_ai.dart';
import 'package:flutter_test/flutter_test.dart';

/// M15：短语匹配（原形序列最长匹配）、AI 未收录词解析、句子定位、
/// 连字符拆分。

void main() {
group('M15 · 短语表解析与索引', () {
test('parsePhrasesJson 正常解析、坏数据降级空表', () {
final table = parsePhrasesJson({
'phrases': {
'take into account': '考虑到',
'Be Responsible For': '对……负责',
'bad': '',
'': 'x',
}
});
expect(table.length, 2);
expect(table['take into account']!.zh, '考虑到');
expect(table['be responsible for']!.zh, '对……负责');
expect(parsePhrasesJson(null), isEmpty);
expect(parsePhrasesJson('junk'), isEmpty);
expect(parsePhrasesJson({'nope': {}}), isEmpty);
});

test('indexPhrasesByWord 按每个组成词挂索引', () {
final table = parsePhrasesJson({
'phrases': {
'take into account': '考虑到',
'account for': '解释',
}
});
final byWord = indexPhrasesByWord(table);
expect(byWord['account']!.map((e) => e.phrase),
containsAll(['take into account', 'account for']));
expect(byWord['take']!.single.phrase, 'take into account');
});
});

group('M15 · 短语最长匹配', () {
final table = parsePhrasesJson({
'phrases': {
'take into account': '考虑到',
'a number of': '许多',
'number of': '……的数量',
'winnipeg-based': '总部位于温尼伯的',
}
});

test('原形序列命中（含变形还原后的原形）', () {
// 正文 took → 原形 take 后传入
final spans = matchPhraseSpans(
['we', 'take', 'into', 'account', 'the', 'cost'], table);
expect(spans.length, 1);
expect(spans.single.start, 1);
expect(spans.single.end, 3);
expect(spans.single.entry.phrase, 'take into account');
});

test('最长优先：a number of 吃掉 number of', () {
final spans =
matchPhraseSpans(['a', 'number', 'of', 'people'], table);
expect(spans.length, 1);
expect(spans.single.entry.phrase, 'a number of');
expect(spans.single.end, 2);
});

test('不重叠：命中段之后的词重新起匹配', () {
final spans = matchPhraseSpans(
['take', 'into', 'account', 'a', 'number', 'of'], table);
expect(spans.length, 2);
});

test('连字符单段短语不参与正文序列匹配', () {
final spans = matchPhraseSpans(['the', 'winnipeg-based', 'firm'], table);
expect(spans, isEmpty);
});

test('无命中与空输入', () {
expect(matchPhraseSpans(['hello', 'world'], table), isEmpty);
expect(matchPhraseSpans([], table), isEmpty);
expect(matchPhraseSpans(['take', 'into', 'account'], {}), isEmpty);
});

test('phraseSpanAt 命中判断', () {
final spans =
matchPhraseSpans(['take', 'into', 'account'], table);
expect(phraseSpanAt(spans, 1)!.entry.phrase, 'take into account');
expect(phraseSpanAt(spans, 5), isNull);
});
});

group('M15 · 连字符拆分', () {
test('hyphenParts', () {
expect(hyphenParts('winnipeg-based'), ['winnipeg', 'based']);
expect(hyphenParts('state-of-the-art'),
['state', 'of', 'the', 'art']);
expect(hyphenParts('plain'), isEmpty);
expect(hyphenParts('-lead-'), ['lead']);
});
});

group('M15 · AI 未收录词解析', () {
test('三段标题拆块', () {
const lb = '\u3010';
const rb = '\u3011';
const raw = '${lb}音标词性${rb}\n/ˈwɪnɪpeɡ beɪst/ adj.\n'
    '${lb}基本义${rb}\n总部位于温尼伯的\n'
    '${lb}语境义${rb}\n在这句话里指这家博物馆位于温尼伯。';
final m = parseAiWordMeaning(raw, engineId: 'deepseek');
expect(m.hasSections, isTrue);
expect(m.basic, '总部位于温尼伯的');
expect(m.contextual, contains('博物馆'));
expect(m.sections.map((s) => s.$1),
['音标词性', '基本义', '在本句中']);
});

test('无句子时语境义不进 sections', () {
const lb = '\u3010';
const rb = '\u3011';
const raw = '${lb}基本义${rb}\n某意思\n${lb}语境义${rb}\n无句子语境';
final m = parseAiWordMeaning(raw);
expect(m.sections.map((s) => s.$1), ['基本义']);
});

test('没按格式输出时整段保留', () {
final m = parseAiWordMeaning('就是随便一段话');
expect(m.hasSections, isFalse);
expect(m.raw, '就是随便一段话');
});
});

group('M15 · 句子定位 sentenceRangeForWord', () {
const para =
'The museum opened in 2014. It is a Winnipeg-based institution. '
'Many people visit it every year.';

test('第二句中的词 → 整句范围', () {
// 词序：The(0) museum(1) opened(2) in(3) 2014(4) It(5) is(6) a(7)
// Winnipeg-based(8) institution(9) Many(10)...
final r = sentenceRangeForWord(para, 8);
expect(r.start, 5);
expect(r.end, 9);
expect(extractRangeText(para, r),
'It is a Winnipeg-based institution.');
});

test('首句与末句边界', () {
final first = sentenceRangeForWord(para, 1);
expect(first.start, 0);
expect(first.end, 4);
final last = sentenceRangeForWord(para, 12);
expect(last.start, 10);
expect(extractRangeText(para, last),
'Many people visit it every year.');
});

test('短语原文提取（AI/短语卡的 surface）', () {
expect(extractRangeText(para, const WordRange(5, 9)),
'It is a Winnipeg-based institution.');
});
});
}
