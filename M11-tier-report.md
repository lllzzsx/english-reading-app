# M11 报告：两层词典合并（v0.9.8+23）

## 一句话结论

词典从「只有考研词 7,415 条」扩成三层共 **34,819 条**：考研词（ky）7,415
带「考研」徽标、非考研常用词（ext）23,617 不带标、专有名词（prop）3,787
带 kind 小字。合并前按用户真机反馈（点 doodles 查无此词）先把补充层
词频门槛从 12,000 放宽到 30,000，doodle 已入册、doodles 点查可还原命中。
`flutter analyze` 无问题、`flutter test` **251/251 全过**（基线 235 +
新增 16）。**未做任何 git/GitHub 推送，未构建 APK。**

## ⚠️ 需主代理定夺：词典资产体积涨到 2.45 倍

- dict 资产：4.68 MB（59 片）→ **11.45 MB（137 片）**，是原来的 **2.45 倍**，
  已越过「翻倍」线。涨幅几乎全来自 ext 扩围（+17,709 条 ≈ +4.15 MB）
  与 prop 扩围（+2,659 条 ≈ +0.50 MB）；ky 层只多了 tier 键（约 +0.13 MB）。
- 按扩围任务的事先约定：先按 30,000 做完、体积在此标注，**是否回缩
  （如 ext 门槛降到 20,000）由主代理/用户决定**，本轮未自行改门槛。
  回缩成本很低：`tools/build_supplement.py --ext-limit N` 重跑 +
  `tools/extend_dict_tiers.py` 重合并即可（脚本都可重跑）。
- 连带影响：App 首启要解析 11.45 MB JSON 资产，真机冷启动耗时需实测
  （见验收清单）；APK 体积同步变大。

## 一、补充层扩围（合并前置，用户点名 doodle 触发）

原 supplement 生成脚本未存档，本轮新写 `tools/build_supplement.py`
（字段生成复用 build_assets 的 parse_pos / clean_translation /
clean_definition / parse_exchange，与原口径同源）。**先用旧门槛复现
校验口径**：ext 12,000 / prop 15,000 跑出的结果与原 supplement.json /
proper.json **逐条深相等**（5,908 / 1,123 条），漏斗计数与原报告全对
（364,916 词形合格、−7,299 已收录、−110 空释义、−351,599 词频外），
确认复现无误后才放宽门槛。

| 层 | 扩围前 | 扩围后（30,000） | 增量 |
|---|---|---|---|
| ext（bnc/frq 任一 1..N） | 5,908（N=12,000） | **23,617** | +17,709 |
| prop（collins/oxford 或排名 1..N） | 1,123（N=15,000） | **3,782** | +2,659 |

- 原 5,908 / 1,123 条在新包里 **0 丢失、0 变形**（逐条深相等校验）。
- **doodle 验收**：在 ext 层，ECDICT 原行 tag=gre、bnc 26555 / frq 21799；
  条目 tr =「vi. 涂鸦, 混时间 / n. 傻子」，forms 含 s:doodles；
  合并后 `lookup('doodles')` 命中 doodle（Dart 真实资产测试在册）。
- **prop 同步放宽的判断**：增量 +2,659 条、约 +0.50 MB，绝对量可控；
  且 prop 都是文章里真会点到的人名地名，漏一个就是一次「未收录」，
  故一并放宽到 30,000。kind 分布随之更新（粗分类口径不变，地名仍是
  下限，理由见原 supplement-report.md）。

## 二、合并（tools/extend_dict_tiers.py，可重跑）

- 合并函数 `load_tier_layers / apply_tier_layers` 写进 build_assets.py，
  全新构建与外科合并共用同一套（沿 M7/M9 接线方式）。
- ky 7,415 条逐条打 tier='ky'；校验内置且全过：去掉 tier 后与合并前
  **逐字段深相等**，老覆盖数不回退（cnt 5,329 / def 7,399 / ex 7,415 /
  root 4,910）；全表 def 覆盖升至 30,891（新层条目自带）。
- **索引重建**：lemma_index 在旧表（12,189）基础上把新条目 forms 展开
  进去（旧映射优先），新增 18,787 条 → **30,976**；known_forms 重生成
  = 旧表 ∪ 全部条目键（小写）∪ 全部 forms 值，19,434 → **62,521**。
  informals→informal、doodles→doodle 均在索引内（脚本断言 + Dart 测试）。
- **分片序号改三位**：片数过百后两位序号（dict_99）不够用——这是本轮
  踩到的真坑（首跑合并因 load_current_dict 只认两位 glob 而重读失败，
  已恢复并重跑）。dict / lemma_index / known_forms 全部按现有切分规则
  （单片 < 84,000 B）重切，services.dart、pubspec.yaml、lemma_test /
  m6 / m7 / m9 的分片清单与计数断言同步更新；tools 里所有写 dict 分片
  的脚本（extend_dict_definitions / examples / countability、
  split_assets_tiny）一并切到三位命名。

| 资产 | 合并前 | 合并后 |
|---|---|---|
| dict | 59 片 / 4.68 MB | **137 片 / 11.45 MB** |
| lemma_index | 3 片（a–c） | **8 片（a–h）** |
| known_forms | 3 片（a–c） | **9 片（a–i）** |

- **推送注意（删除清单）**：仓库里旧的两位序号 dict 文件
  `assets/dict_00.json` … `assets/dict_58.json` 共 59 个已被三位序号
  取代，推送时需一并删除，否则仓库里会留一份没人引用的旧词典。

## 三、prop 手补清单（tools/build_proper_hand.py，可重跑）

核对结论：Internet / Google / Pacific / Newton / Pokemon 在 ECDICT 里
**都只有小写行、没有大写行**，prop 漏斗结构上收不到。其中 internet /
pacific 小写行带考研标签、本已在 ky 层（小写点查能命中），google /
pokemon 无标签无排名是真空白，newton 在 ext 里（物理单位义）。五词
统一按大写键补成 prop 条目，字段全部取自 ECDICT 对应小写行、经同一组
清洗函数生成（不编造释义）：

| 键 | kind | 释义来源 | 备注 |
|---|---|---|---|
| Google | 专名（规则） | ECDICT google 行「谷歌；搜索引擎技术；谷歌公司」 | 真空白补录 |
| Internet | 专名（规则） | ECDICT internet 行（[计] 已按口径剥除） | ky 层已有小写条目 |
| Pacific | **地名（编辑标注）** | ECDICT pacific 行「太平洋…」 | 规则 3 结尾字表不含「洋」，规则给专名，人工改地名 |
| Newton | **人名（编辑标注）** | ECDICT newton 行「牛顿」 | 原行只有单位义；大写 Newton 多指其人 |
| Pokemon | 专名（规则） | ECDICT pokemon 行「口袋妖怪（游戏、动画名）」 | M13 口音归一化后 Pokémon 也能命中此条 |

## 四、App 侧接入

- **DictEntry**（models.dart）：新增 `tier`（无键按 'ky' 读，老数据
  兼容）与 `kind`（仅 prop）；`isKy / isProp` 便捷判断。
- **查词**（services.dart）：大小写感知——点到的词含大写时先按原样
  直查（prop 路径，via='prop'），未命中再走原有小写流程（own-lemma →
  直查 → 索引 → 规则，次序一字未动；leaves→leave 等旧断言有回归测试
  守着）。句首大写的普通词（The）照常在小写流程命中。
- **「考研」徽标**（widgets/tier_badge.dart）：TierBadge（陶土淡底
  胶囊）与 PropKindLabel（描边小字），弹词框与单词详情页标题旁共用；
  ky 显示「考研」，prop 显示 kind，ext 什么都不显示。
- **收藏**（store.dart / state.dart）：WordFav 新增 tier 快照（收藏时
  从词条带入）；老记录无快照时 `resolvedTier` 按现词典回填、再兜底
  'ky'，编解码兼容不丢数据。生词本顶部加筛选 chips（全部 / 考研 /
  非考研，与文章库状态筛选同一形态、会话内有效），每行带对应小标。
- **复习**（review_page.dart）：顶部同款 chips；切换筛选只重组本节
  未评级队列，已评级卡不复活；本组无到期卡时显示「这个分类今天没有
  到期的词」而非「复习完成」。分组口径：prop 归非考研组。
- **搜索**（dict_search.dart）：覆盖三层（入口本来就是全词典迭代）；
  每个匹配档（前缀/包含/纠错/中文反查）内部稳定分区，ky 排 ext/prop
  前面，档间次序与档内原有排序不变。

## 五、测试

- `flutter analyze`：No issues found。
- `flutter test`：**251/251 全过**（基线 235 + M11 新增 16）：
  tier/kind 解析 3、真实资产（总数与三层计数、informal/doodle 命中、
  大写 prop 命中、大小写不回归、known_forms 含新词形）6、WordFav
  快照与老数据兼容 3、搜索考研优先 3、徽标组件 1。
- m6/m7/m9 的真实资产断言按新片数/总数更新（断言内容不变：cnt 5,329、
  ex 7,415、root 4,910 等验收数原样保留并继续通过）。

## 六、真机验收清单

1. 点 informal / doodles：能查到，informal 有释义、doodles 还原到
   doodle（原形栏可点）。
2. 点文章里的大写人名地名（如 China、Newton）：命中 prop 条目，
   标题旁有 kind 小字（地名/人名）。
3. 点考研词（如 abandon）：标题旁有「考研」陶土小徽标；点 ext 词
   （如 informal）：无任何标签。
4. 收藏一个 ext 词、一个 prop 词：生词本「非考研」筛选能筛出、
   「考研」筛选只剩 ky 词；老收藏（升级前存的）分类显示正常不丢。
5. 复习页切换全部/考研/非考研：队列按组变化，已评完的卡不复活。
6. 首页搜一个 ext 词（如 doodle）：能搜到；搜前缀混合词（如 app）：
   考研词排前面。
7. 冷启动速度：11.45 MB 词典资产加载是否有可感知的变慢。
8. 杀掉 App 重开：收藏、分类筛选（会话内筛选重置为「全部」属预期）
   与词典查词一切正常。

## 七、诚实列不足

1. **体积 2.45 倍**是本轮最大代价（见开头标注），回缩与否待定夺；
   若回缩，doodle（frq 21799）要求 ext 门槛至少留到 22,000 以上。
2. kind 粗分类的老问题延续：无标记的城市名仍多落「专名」，地名计数
   是下限；30,000 名段的 prop 条目释义/分类质量只靠漏斗口径，未抽查。
3. ext 23,617 条的 def 覆盖 91.5%（新增段 16,196/17,709），其余是
   ECDICT 本身无英文释义，未编造；cnt/ex/root 对新层全空，单词页
   这三栏按既有逻辑不显示。
4. known_forms 资产 App 代码目前并未加载（沿袭现状），本轮只按任务
   要求把数据补齐保持一致；它仍是给「App 内打分」预留的口径。
5. 搜索每档 limit 仍是 8：前缀档 ky 词多时 ext 词可能被挤出首屏，
   这是「考研优先」的预期代价，不是 bug。
6. build_assets.py 全新构建路径已接线分层合并，但未整跑一遍（与
   M7/M9 同例：实际走 extend 脚本的外科合并，两边共用同一组函数）。
