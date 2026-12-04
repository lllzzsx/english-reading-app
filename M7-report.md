# M7 报告（v0.7.0+12）

基线：v0.6.0+11。内容：把 geminiNero 的可数性数据集（经 QA 全量校验 +
77 项抽查）合并进词典，弹窗/详情页/生词本三处展示。
结果：`flutter analyze` 无问题；`flutter test` **166/166 通过**（基线 152 +
新增 14），词形还原 20/20 含在内。未推送 GitHub，未动 `.github/workflows`、
未动原生（Kotlin/Manifest）代码。

## 1. 先修数据源：remove

`countability/merged.tsv` 里 `remove` 原标 `U / —`，抽查（spotcheck-report.md）
证实牛津/朗文均标 [C,U]（正式用法，如 at one remove）。已改 TSV 本行：
`remove → C,U / removes`，备注写明修正来源。修正后全集分布：
**C 2,969 · U 1,064 · C,U 1,296**（QA 原始计数 U 1,065 / C,U 1,295，
正好挪了一个词）。

## 2. 合并进词典资产

- 新脚本 `tools/extend_dict_countability.py`（仿 M6 的 extend 模式）：
  合并现有分片 → 注入 → 全套校验 → 同一套贪心算法重切。合并逻辑本体
  放在 `build_assets.py` 的 `load_countability` / `apply_countability`，
  脚本与全新构建共用一份实现；build_assets 的 main 已挂钩：merged.tsv
  在就自动合并，不在就照旧不带 cnt。
- 编码：词条新增 `cnt` 键（键序 w, ph, pos, tr, forms, def, **cnt**, der），
  值 `"C"` / `"U"` / `"C,U"`；她备注里打了 `?` 的存疑行追加 `"?"` 后缀
  （如 `"U?"`）——数据照存，展示层一律不露（见 §3）。
- **覆盖：5,329 / 7,415 词条带 cnt（71.9%）**，TSV 5,329 行全部命中词典、
  零未命中；其中**存疑 624 个**（QA 原数 625，含已修正的 remove），
  可展示 4,705 个。其余 2,086 个词条是动词/形容词等非名词，本就没有
  可数性数据，不显示。
- 分片 **30 → 31 片**，每片 < 84,000 字节（最大 83,988）；services.dart、
  lemma_test.dart、pubspec.yaml 三处清单已同步，m6_test 的分片计数
  期望已由 30 改为 31。

## 3. 复数修正与补缺（按她的数据，抽查证实优于 ECDICT）

- **修正 26 处** forms['s']（QA 名单 37 词中实际改动主形的部分）：
  buffalo buffalos→buffaloes、datum datums→data、fish fishes→fish、
  folk folks→folk、fowl fowls→fowl、friday fridays→Fridays、
  fruit fruits→fruit、german germans→Germans、goldfish →goldfish、
  madame madames→mesdames、medium mediums→media、
  mosquito mosquitos→mosquitoes、motto mottos→mottoes、
  negro negros→negroes、offspring offsprings→offspring、
  person persons→people、salmon salmons→salmon、sheep sheeps→sheep、
  spacecraft →spacecraft、stadium stadia→stadiums、
  thursday/tuesday/wednesday →首字母大写、torpedo →torpedoes、
  tuna tunas→tuna、volcano volcanos→volcanoes。
- QA 名单其余 11 词（bureau、cannon、cargo、focus、formula、index、
  maximum、minimum、spectrum、squid、symposium）她给的是斜杠变体串，
  主形与词典原本一致，无需改动。
- **补缺 204 处**：词典原本没有 's' 形的名词，按她的复数补上
  （如 aircraft→aircraft、bacteria→bacteria、accessary→accessaries），
  此前这些词在详情页连复数都不显示。
- 斜杠变体只存主形（如 indices/indexes 只存 indices）：forms 的值要能
  被查词跳转用，塞变体串会把跳转弄坏；变体信息留在 merged.tsv 里。

## 4. 展示（三处同一口径）

`DictEntry` 新增 `countability`（'C'/'U'/'C,U'）、`countabilityUncertain`
与展示文案 getter `countabilityLabel`：无数据或存疑 → null；确切 →
「可数名词 · 复数 apples」/「不可数名词」/「可数·不可数 · 复数 removes」
（复数取修正后的 forms['s']）。

- **查词详情页**（word_page）：词性行下方新增「可数性」一行（label +
  文案，无框，与 M6 去框风格一致）；顺手改了 AI 补全的引导文案——
  不再说「词典里没有的可数性」。
- **点词弹窗**（word_sheet）：用 M3 预留的栏位，条件由 `countability != null`
  换成 `countabilityLabel != null`，存疑词不出现这一栏。
- **生词本**：state.toggleWord 快照由原始码改为展示文案
  （`entry?.countabilityLabel`），存疑/无数据为 null；导出 Markdown
  跟着受益。M7 之前收藏的老记录可数性仍为 null（快照语义，不回填）。

## 5. 新增测试（test/m7_test.dart，14 个）

- cnt 解析：'C,U' 确切、'U?' 存疑照存、老数据无 cnt 键 → null；
- countabilityLabel 五态：可数带复数、C,U 带复数、不可数不带复数、
  存疑恒 null、无数据 null；
- 真实资产：覆盖数 5,329 / 存疑 624 / 可展示 4,705；remove 已修正
  （C,U + removes + 文案）；apple 文案；abandon 存疑不展示；
  information 不可数；sheep/person 复数修正落盘。

## 诚实短板

- **可数性是按词条给的，不是按义项**：C,U 的词哪个义项可数、哪个不可数，
  她的备注里有（如 word 的「消息」义不可数），但备注没有随数据进 App
  资产——App 只展示结论与复数，不展示备注原文。
- **624 个存疑词留白**：按既定规范不展示。要消掉这批留白，需要拿朗文/
  牛津再过一轮（数据在 merged.tsv 的 note 里带着 ? 标记，随时可再派活）。
- **lemma_index / own_lemma 未随复数修正重建**：索引里可能还留着
  'sheeps'→sheep 这类旧映射（点到仍落回 sheep，无害）；新补的 204 个
  复数形多数是规则 -s 形，点词时规则兜底能还原，少数不规则形
  （如 axes→axis/axe）靠 own-lemma 原有断言，未逐个核对。
- 本轮零原生改动，但 APK 仍需 CI 构建验证（本机沙箱打不了包，
  与前几轮同一限制）；Dart 侧 analyze/test 全绿。
