# M13 报告：正文收藏标注 + Pokémon 分词修复（v0.9.9+24）

在 M11（0.9.8+23）之上。`flutter analyze` 无问题、`flutter test`
**264/264 全过**（M11 后 251 + 新增 13）。**未推送、未构建 APK。**

## 一、收藏标注（用户需求）

- **样式**：主色（陶土）**虚线（点线）下划线**，粗细 1.4，不改字色、
  不占底色——深色（墨夜）/浅色主题下都只是一条细点线，低调但可辨认。
- **命中判定**：复用查词路径。新增纯逻辑 `lib/fav_highlight.dart`：
  `favWordOrdinals(段落, state.favWords, dictService.resolveLemma)`——
  每段把 token 经 DictionaryService.lookup 还原成原形，与生词本的
  原形 Set 做 O(1) 命中；段内按 token 文本缓存还原结果，重复词只查
  一次。收藏 study 能标中 studies / studied（索引/规则还原）。
- **优先级规则**（fav_highlight.resolveWordMark 裁决「面」样式）：
  点词高亮（底色+主色+加粗）> 选句/跳回高亮（琥珀底色）> 收藏标注。
  点线下划线是「线」样式、与面样式正交：收藏词未被点按时常驻，
  落在选句琥珀底色上时与底色**叠加共存**；被点按的词不再叠线。
  朗读模式的卡拉OK高亮在朗读页自有体系里，本标注未接入朗读页
  （见下「未覆盖」）。
- **接入点**：阅读页标题段与正文段落（_TappableParagraph 新增
  favOrdinals / favColor）。阅读页 build 本就由 AnimatedBuilder 监听
  AppState，**收藏增删即时反映**：读文章中途在弹词框收藏一个词，
  关掉弹框正文里该词（及变形）立刻带线；取消收藏同理消失——组件
  测试已验证这条链路（toggleWord → pump → span 样式变化）。
- **开关**：设置页新增小卡「标注已收藏的词」（默认开），经
  AppStore 的 `highlight_favs` 键持久化（老数据无此键按开处理）；
  关掉后 favWordOrdinals 直接返回空集，长文零查词成本。开关关闭、
  收藏为空时同样短路。

## 二、Pokémon 分词修复（并入本段，用户真机点到 pok 未收录）

- **根因**：分词正则只认 ASCII 字母，é 把 Pokémon 从中间切断。
- **分词**（sentence.dart）：单词字符集扩为 ASCII + 拉丁重音字母
  （Latin-1 补充与 Latin Extended-A：é è ü ñ ç 等）+ 组合附加符
  （U+0300–U+036F，兼容 é 的分解写法 e+́）。Pokémon、café 整体
  成词；缩约 's、连字符、数字的处理保持旧行为（回归测试在册）。
  该分词是全 App 共用的（阅读页、选句、朗读索引同源），朗读页的
  分词随之自动修复。
- **查词口音归一化**（services.dart）：lookup 改为三段式——
  ① 原样查（含 M11 大写 prop 路径）→ ② 剥口音再查（新增纯函数
  stripAccents：预组合字符查折叠表 é→e/ü→u/ñ→n/ç→c、æ→ae、
  ß→ss，组合附加符直接去掉；先试大写直查再试小写直查）→
  ③ 原有小写/原形流程（未命中时再对剥口音形重试一遍）。纯 ASCII
  词完全不走 ②，旧行为零变化（leaves→leave 等断言继续守着）。
- **Pokémon 本体**：M11 的 prop 手补清单里已有 Pokemon 条目
  （ECDICT pokemon 行「n. 口袋妖怪（游戏、动画名）」，kind=专名），
  本段修复后点 Pokémon 显示的就是它：surface 保留原词「Pokémon」，
  命中 Pokemon 条目（via='prop'），测试在册。

## 三、测试（新增 13 条，test/m13_test.dart）

- 分词：Pokémon 整体成词、分解写法成词、café’s 不拆、ASCII
  缩约/连字符不回归（4）。
- stripAccents：预组合/组合符/大写形（2）。
- 查词：Pokémon→Pokemon（prop，标题保留原词）、café→cafe、
  studies 不回归（3）。
- 标注命中：变形词命中 {studies, study}、未收藏/关开关/空收藏
  都不标（2）；优先级矩阵（1）。
- 组件：阅读页真渲染——studies 带 dotted 下划线、hard 无；
  取消收藏即时消失；关开关不标（1）。

## 四、未覆盖 / 说明

- **朗读页收藏标注未做**：朗读页有自己的 span 构建（_spansFor）
  与卡拉OK高亮体系，按任务约定不为此大改；其分词已随共用
  tokenizeParagraph 自动修复（Pokémon 在朗读页也不再被切断）。
- 收藏标注的命中计算在每段 build 时跑一遍查词：600 词级文章
  约数百次 Map 级查词 + 段内缓存，真机若感觉滚动掉帧可再做
  「按（文章,收藏版本）记忆化」，本版先按简单实现上。
- stripAccents 的折叠表覆盖常用拉丁字母；极冷门的预组合字符
  （如部分 Extended-B）未收，未收的字符原样保留、查词走未命中
  ——不编造映射。

## 五、真机验收清单

1. 收藏 study，打开任意含 studies/studied 的文章：变形词带陶土
   虚线下划线；点它弹词框收藏态为已收藏，取消后回正文线消失。
2. 点 Pokémon：弹词框标题是 Pokémon 本体、显示 Pokemon 条目
   释义与「专名」小字，不再是 pok 未收录。
3. 设置里关掉「标注已收藏的词」：正文所有虚线消失；重开恢复。
4. 选句划过一个收藏词：琥珀底色与虚线下划线同时在（叠加共存）；
   点按收藏词时是点词高亮、不带虚线。
5. 深色主题（墨夜）下虚线仍可辨认。
