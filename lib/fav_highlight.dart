import 'sentence.dart';

/// 收藏标注（M13）：已收藏的词在正文里带一条持续可见的点线下划线。
/// 本文件只放纯逻辑（命中计算 + 优先级裁决），样式落在阅读页：
/// 收藏标注 = TextDecoration.underline + dotted + 主色（陶土），
/// 不占底色，所以深浅主题下都只是给词加一条细点线。

/// 一个词的「面」样式（底色/字色/字重）归谁。优先级（高 → 低）：
/// tapped 点词高亮（底色+主色+加粗）> pick 选句/跳回高亮（琥珀底色）
/// > fav（无面样式，退回正文基样式）> none。
/// 收藏的点线下划线是「线」样式，与面样式正交：fav 命中且该词未被
/// 点按时常驻——落在正文基样式上是细点线，落在选句琥珀底色上则
/// 点线与底色叠加共存；被点按的词高亮已足够醒目，不再叠线。
/// 本函数只裁决面样式，阅读页按下划线规则另行叠加。
enum WordMark { none, fav, pick, tapped }

WordMark resolveWordMark({
  required bool tapped,
  required bool inPickOrJump,
  required bool isFav,
}) {
  if (tapped) return WordMark.tapped;
  if (inPickOrJump) return WordMark.pick;
  if (isFav) return WordMark.fav;
  return WordMark.none;
}

/// 一段正文里应打收藏标注的词序号集合（单词序号口径，与
/// tokenizeParagraph / wordOrdinalsOf 一致）。
///
/// [favLemmas] 是生词本收藏的原形集合（state.favWords，Set 逐词
/// O(1) 查询）；[lemmaOf] 复用 DictionaryService 的查词路径把正文
/// 词形还原成原形（收藏 study 能标中 studies / studied）。段内按
/// token 文本缓存还原结果，同一词反复出现只查一次。
/// 开关关闭或收藏为空时直接返回空集，不做任何查词（长文零成本）。
Set<int> favWordOrdinals(
  String text,
  Set<String> favLemmas,
  String Function(String token) lemmaOf, {
  required bool enabled,
}) {
  if (!enabled || favLemmas.isEmpty) return const {};
  final tokens = tokenizeParagraph(text);
  final ordinals = wordOrdinalsOf(tokens);
  final cache = <String, String>{};
  final out = <int>{};
  for (var i = 0; i < tokens.length; i++) {
    final ord = ordinals[i];
    if (ord < 0) continue;
    final lemma = cache.putIfAbsent(tokens[i], () => lemmaOf(tokens[i]));
    if (favLemmas.contains(lemma)) out.add(ord);
  }
  return out;
}
