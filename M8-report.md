# M8 报告 · v0.8.0+14

六个真机反馈问题的定位与修复。`flutter analyze` 无问题；`flutter test` **176/176 全过**（M7 时 166 + 本版新增 10）。未推送，推送由主代理处理。

---

## 问题 1（最高优先）· 两个引擎的 API 请求在真机上全部失败

### 确认的根因（代码实锤 + 本地复现，不是猜测）

`OpenAiChatClient.chat()`（translation.dart）旧写法是把 JSON 正文以 **String** 形式 `req.write(body)` 交给 `dart:io` 的 `HttpClientRequest`。而 `HttpClientRequest` 写 String 时用的是它的 `encoding` 属性，**默认值是 latin1**（本地 Dart 实测：新请求的 `encoding` 为 `Latin1Codec`）。latin1 编码器遇到表外字符会抛 `ArgumentError.value(整段正文, 'string', 'Contains invalid characters.')`。

三套系统提示词（翻译/句子分析/单词补全）全是中文，所以**每一个请求都在本地编码阶段就抛错、根本没发出网络请求**；两个引擎共用同一个基类，于是 DeepSeek 与智谱表现完全一致。错误对象把整段请求 JSON 挂在 invalidValue 里，而 `describeChatException` 的兜底分支把 `$error` 原样拼进展示文案——这就是截图里界面把整个请求 JSON 倒出来的原因。

用与旧代码同形的独立 Dart 程序对本地服务器复现：抛出的错误字符串与真机截图**逐字一致**（`Invalid argument (string): Contains invalid characters.: {"model":"deepseek-chat",...}`）；改成字节发送后服务器收到逐字一致的 JSON 并正常返回。

### 为什么以前的测试没测出来

M3 起所有翻译测试都注入 `postOverride` 假客户端，它直接收 String 正文，**完全绕过了真实 IOSink 编码路径**。测试全绿与真机全挂因此同时成立。

### 改法

- 新增纯函数 `buildChatRequest(...)`：真实发送与假客户端**共用同一条构建路径**。正文 `utf8.encode(jsonEncode(payload))` 成字节，真实路径用 `req.add(bodyBytes)` 发送；`Content-Type` 改为 `application/json; charset=utf-8`。
- 新增 `sanitizeApiKey()`：请求头的值同样受 dart:io 校验（非 ASCII/控制字符同类抛错），Key 进 `Authorization` 前先剔除空白与非可打印 ASCII（防粘贴混入全角字符/断行）。真 Key 本就是 ASCII 令牌，剔除只去噪声。
- 报错卫生：`describeChatException` 的兜底与 HttpException 分支、以及 `parseChatCompletionResponse` 的服务端 message，一律经 `truncateErrorBody`（压一行、≤120 字）。此前已有的「状态码 + 正文前 120 字」口径不变。现在任何异常都不会再把请求正文倒给界面。

### 回归测试（test/m8_test.dart）

- 本地 `HttpServer` + **不带 postOverride** 的真实客户端子类（只换端点）：DeepSeek 翻译、智谱 chat（补全提示词）各一条，全程走真实 HttpClient；断言服务器收到的**原始字节** UTF-8 解码后 JSON 与意图一致、系统提示词中文完好、Content-Type 带 charset、Authorization 正确。这两条测试在旧代码上必然抛 ArgumentError。
- `buildChatRequest` 字节回解一致性、Key 清洗、报错截断（复刻旧异常形状，断言文案 <220 字且不含正文尾部标记）各一条。

---

## 问题 2 · 翻译按钮去掉圆圈与背景

`_inlineTranslateButton`（reader_page.dart）：`Material` 底色由 `primaryContainer` 改为透明、去掉静止时的圆形填充/边框，只保留图案；按压反馈由 InkWell 的圆形水波纹提供。图案 15→16px，颜色由 `onPrimaryContainer` 改为主题强调色 `primary`。27×27 点击区域、Semantics/Tooltip 文案（翻译本段/查看译文/收起译文/翻译中）不变，位置（段末行内 WidgetSpan）不变。

## 问题 3 · 单词页：去掉英文释义，加例句与词根词缀

- 详情页移除了「英文释义」区块。`def` 字段与解析**保留**（数据不删；state.dart 拼 AI 补全上下文时仍在用它，本版有意不动）。
- `DictEntry` 新增两字段，解析风格与 def/cnt 一致（宽容、缺省为空、老数据不受影响）：
  - `examples`（资产键 `ex`）：`List<DictExample{text, translation}>`；每条可为纯字符串（只有英文句）或对象 `{'s': 英文, 't': 中文}`（亦认 `en`/`zh` 键）；空句与异形条目跳过。
  - `rootAffix`（资产键 `root`）：字符串，原样读入（trim）。
- 详情页新增「例句」（中文释义之后：英文句正文样式 + 中文译（若有）弱化小字）与「词根词缀」（衍生词（词典）之后）两栏，**仅在字段非空时出现**。点词弹窗未动。
- 预期状态：当前打包资产里**还没有任何词条带 ex/root**（数据由单独管线产出、后续合并），所以本版这两栏在真机上暂时看不见——这是设计内的，不是没生效；解析与渲染已由单测覆盖（合成 JSON）。

## 问题 4 · 部分文章封面加载不出来（BBC）

### BBC 那条的实查结果

内置 BBC 文章存的封面是：

```
https://ichef.bbci.co.uk/ace/branded_news/1200/cpsprodpb/28e8/live/0562ea60-ef65-11f1-8d3a-df41663ad6e4.jpg
```

形状完全正常：绝对 https 地址、无签名参数、无多余空白。**从本沙盒**（明确声明：这不是真机网络证据）带 App 同款 UA 请求该 URL 返回 HTTP 200、65,951 字节，图真实存在；Guardian 的完整签名 URL 同法测得 200、130,684 字节（期间一次 401 是人工测试时把它的 `s=` 签名截断所致，与 Guardian 本身无关）。

### 最有依据的解释

URL 与数据都没毛病，失败在**设备侧网络可达性**：主人所在的大陆校园网到 BBC 的 `ichef.bbci.co.uk` 长期不可达/被限（BBC 系服务在大陆被墙是常识量级），而 Guardian 的 `i.guim.co.uk` 可达——与截图里「Guardian 有图、BBC 占位」的分布吻合。App 加载器对这条 URL 没有做错任何事，靠重试也救不回一个到不了的主机。

### 本版做的应用侧加固

- 每轮尝试 3→**4 次**（`_loadCover` 显式传 `maxAttempts: 4`，间隔仍 0.6/1.2/2.4s 递增；`fetchCoverWithRetry` 的默认 3 不动，保住 M5 的既有测试口径）。
- 新增 `normalizeCoverUrl`（去空白；协议相对 `//host/…` 补 https），在加载入口统一规范化并作为缓存键。
- `CoverImageView` 改为有状态组件：Future 在 initState 取定，**不再在 build 里增删缓存**；失败条目由加载器自己摘除，于是重新进页面 = 自动新开一轮；失败占位**可点重试**（手动再拉一轮）。阅读页横幅同样改走统一入口、去掉 build 内删缓存。
- 计数去毒：同一 URL 的成败**每个会话只上报一次**（成功/失败各一次封顶），一个长期打不通的图源不再每次进页面都给持久化的失败计数 +1，设置页「关于」的成败计数恢复参考价值。

### 说清的边界

封面的**根本修复是服务端代理**（经主人的日本 VM 中转图源，即部署方案里的老计划），不在本版范围；本版只是把应用侧能做的重试/规范化/计数都做到位。

## 问题 5 · 搜索框与下拉抛光

（home_page.dart `_DictSearchBar`，搜索排序逻辑 `searchDict` 未动）

- 输入框：圆角 14→18；背景与柔和阴影（主题 shadowColor 10% 不透明、blur 14）移到外层容器，输入框本身无填充边框；静止时一条 outlineVariant 细边，聚焦时主题色 1.4px 边；输入与提示文字改走主题 textTheme。
- 下拉：Card 阴影由 0 改为 elevation 4（柔和投影）、圆角 18、裁剪抗锯齿；行间加缩进细分隔线；行内边距放宽到 16×6（去掉 dense）。
- 命中高亮：新增纯函数 `splitByMatch`（dict_search.dart，大小写不敏感的子串切分，可单测）；英文查询高亮单词中的命中片段（主题色 + 加粗），中文反查高亮译文首行中的命中片段；单词/音标/译文字体统一走 textTheme，四套主题下一致。

---

## 版本与验证

- 版本：0.7.1+13 → **0.8.0+14**。
- `flutter analyze`：No issues found。
- `flutter test`：**176/176 全过**（此前 166 条零回归 + 新增 10 条：请求构建 2、真实发送回归 2、报错截断 1、例句/词根解析 2、URL 规范化 1、命中切分 2）。
- 改动文件：lib/translation.dart、lib/models.dart、lib/dict_search.dart、lib/pages/reader_page.dart、lib/pages/word_page.dart、lib/pages/home_page.dart、lib/widgets/cover_image.dart、pubspec.yaml、test/m8_test.dart（新增）。

## 诚实的不足

- 问题 1 未对真实 DeepSeek/智谱端点验证（沙盒出口到不了、Key 只在主人设备上）：验证走的是**同一份客户端代码**打本地服务器，字节级断言；最后一公里要等真机点一次翻译确认。
- 问题 4 的 BBC 解释是基于「URL 健康 + 沙盒可达 + 设备环境」的推断，不是真机抓包结论；被墙的图源应用侧无解，代理方案落地前 BBC 封面大概率仍为占位（现在至少可点重试、且不再污染计数）。
- 例句/词根词缀两栏在本版无数据可显（等数据合并）；渲染只过了单测合成数据，没过真机视觉。
- 可点重试的占位用的是 GestureDetector，没有单独的无障碍按钮语义标注（小缺口）。
- v0.7.1 那次 CI 的 Analyze 步骤曾红（非阻塞）：本版在本地对当前代码 analyze 全清，未能复现 CI 的红因；若推送后 CI analyze 再红，需要看那份登录可见的日志才能定位。
