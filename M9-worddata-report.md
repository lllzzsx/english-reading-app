# M9 报告：例句 + 词根词缀数据验收与并入（v0.8.0+14 不变）

## 一句话结论

geminiNero 交付的 19 批「例句 + 词根词缀」数据**全部通过验收并已并入词典资产**：
ex 覆盖 **7,415 / 7,415**，root 覆盖 **4,910 / 7,415**；与 M8 代码同属 0.8.0 版本，
`flutter analyze` 无问题、`flutter test` **182/182 全过**（M8 基线 176 + M9 新增 6）。
**未做任何 git/GitHub 推送，未动云盘文件。**

## 验收（详见 worddata/qa-report-2.md）

- **行数/词序**：19 批逐行与基准词表（word-list.tsv，7,415 词）比对全对；
  18×400 + 215 = 7,415，一行不差。唯二「不一致」是 Sheets 把 `false`（全局 #2400）
  和 `true`（全局 #6855）布尔化成 FALSE / TRUE，位置与内容无误，合并时已还原。
  云盘里 5 张 `-OLD-BROKEN` / `-duplicate` 废稿表未读取、未采用。
- **完整性**：例句英/中为空均为 0；例句长度仅 1 条在简报 12–22 词外（assemble，11 词）；
  词根为 — 的 2,535 条、拆分为 — 的 2,720 条，最终有 root 可展示 4,910 条（66.2%）；
  带 ? 备注 29 条，逐条核过，多为她指出输入 gloss 取冷僻义、改按考研高频义造句的
  如实标注，按简报规则不算错。
- **抽查 50 条**（44 等距 + 6 定向）：例句全部自然、义项对准、中译准确；
  词源拆分全部真实（prevent = pre- + vent、revelation = re- + vel + -ation 等），
  争议词源（typhoon、stadium 等）她都留空，未发现编造。唯一小瑕疵：advice 的
  词根写法「vic（=vis，看）」应以 vis 为正——保留原样并入，不构成退回理由。

## 并入

- 合并脚本：`tools/extend_dict_examples.py`（可重跑；与 M7 的 countability 脚本
  同一套路）。`build_assets.py` 同步新增 `load_examples` / `apply_examples` /
  `compose_root` 并在 main 中接线，全新构建也会自带 ex/root，两边共用同一份函数。
- 数据形状（严格对齐 M8 的 `DictEntry` 解析）：
  - `ex` = `[{"s": 英文例句, "t": 中文翻译}]`（每词 1 条）；
  - `root` = 单字符串：「词根词缀」与「构成拆分」都有效时以「；」拼合，只有一栏
    有效时用该栏，两栏都是 — / 空则不写键。
- 脚本内置校验全过：词序对齐（7,415 行）、key 集合与顺序不变、去掉 ex/root 后
  每词条与注入前逐字段深相等（cnt 5,329 条、def 7,399 条等老字段一个没丢）、
  落盘后逐片重读深相等。
- 规范化数据存档：`worddata/merged.tsv`（带表头），Sheets 原始返回存
  `worddata/raw/batch-NN.json`。

## 分片变化

- dict 分片 **31 片 → 59 片**（每片仍 < 84,000 B，最大 83,978 B），
  词典资产总大小约 4.68 MiB。
- 同步更新了三处写死的分片清单：`lib/services.dart`、`pubspec.yaml`
  （仅资产清单，**版本号保持 0.8.0+14**）、`test/lemma_test.dart`；
  另把 `test/m6_test.dart`、`test/m7_test.dart` 里按 31 片加载真实资产的
  循环/标题改为 59 片（断言内容不变）。

## 验证

- `flutter analyze`：No issues found。
- `flutter test`：**182/182 全过**。新增 `test/m9_test.dart` 6 条：真实资产
  覆盖数（7415 / ex 7415 / root 4910）、例句英中非空、prevent 拼合串原文断言、
  false/true 布尔化还原回归、无词根词的空 root、advice 的 cnt/def 保留。

## 诚实列不足

1. **root 展示串是机械拼合**：她的「构成拆分」多数会复述「词根词缀」的语素，
   拼合后略有重复（如 prevent 一条里 pre-/vent 出现两遍）。可读但不算精修；
   要消重就得改写她的数据内容，本次按「不 editorialize 原始数据」原则没动。
2. **抽查比例有限**：词源真实性靠 50 条抽查 + 全量机器校验背书，没有逐条
   对照词源词典核完 4,910 条；advice 式的小写法瑕疵可能还有个别漏网。
3. **29 条 ? 备注没有进 App**：App 没有备注字段，备注只留在 merged.tsv 与
   QA 报告里；其中涉及「例句义项与 ECDICT gloss 首义不同」的词（如 mere、
   hinder），例句本身已抽查确认没问题。
4. **点词弹窗不展示例句/词根**：这是 M8 的既有设计（只有单词详情页展示
   examples / rootAffix），本次只供数据，未改 UI 范围。
5. build_assets.py 的全新构建路径已接线但未整跑一遍（会从 ECDICT 全量重建，
   本次实际走的是 extend 脚本的外科注入；两者共用同一组函数）。
