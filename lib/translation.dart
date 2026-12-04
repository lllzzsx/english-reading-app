import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'sentence.dart';
import 'word_ai.dart';

/// 翻译引擎。两个引擎都是 OpenAI 兼容的 chat completions 接口，
/// 差别只在端点、模型和报错时报谁的名字。
enum TranslationEngine {
  deepseek('deepseek', 'DeepSeek'),
  zhipu('zhipu', '智谱');

  /// 存进本地设置/译文缓存里的稳定标识。
  final String id;

  /// 界面展示名（译文区块角落的小字标注用）。
  final String label;

  const TranslationEngine(this.id, this.label);

  static TranslationEngine fromId(String? id) =>
      id == 'zhipu' ? TranslationEngine.zhipu : TranslationEngine.deepseek;
}

/// 两个引擎共用同一条系统提示词：只翻被点的那一段，只输出译文。
/// 保持一致是为了主备切换时译文风格不跳变。
const translationSystemPrompt =
    '你是一名考研英语翻译。请把用户给出的英文段落翻译成自然流畅的中文，只输出译文本身，不要加解释、不要加标题、不要重复英文原文。';

typedef ChatPostOverride = Future<Map<String, dynamic>> Function(
    Uri url, Map<String, String> headers, String body);

/// OpenAI 兼容 chat completions 客户端基类。
/// API Key 由调用方传入，绝不写死在代码里。
abstract class OpenAiChatClient {
  final ChatPostOverride? postOverride;

  OpenAiChatClient({this.postOverride});

  String get endpoint;
  String get model;
  TranslationEngine get engine;

  Future<String> translate(String apiKey, String paragraph) => chat(
        apiKey,
        systemPrompt: translationSystemPrompt,
        userText: paragraph,
      );

  /// 通用一次问答：调用方给系统提示词与用户文本（段落翻译、句子分析共用）。
  Future<String> chat(
    String apiKey, {
    required String systemPrompt,
    required String userText,
    int maxTokens = 1000,
  }) async {
    final uri = Uri.parse(endpoint);
    final headers = {
      'Content-Type': 'application/json',
      'Authorization': 'Bearer $apiKey',
    };
    final body = jsonEncode({
      'model': model,
      'temperature': 0.3,
      'max_tokens': maxTokens,
      'messages': [
        {'role': 'system', 'content': systemPrompt},
        {'role': 'user', 'content': userText},
      ],
    });

    if (postOverride != null) {
      final json = await postOverride!(uri, headers, body);
      return parseChatCompletionResponse(json, engine.label);
    }
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.postUrl(uri);
      headers.forEach(req.headers.set);
      req.write(body);
      final resp = await req.close().timeout(const Duration(seconds: 30));
      final text = await resp.transform(utf8.decoder).join();
      // 状态码与正文一起交给纯函数处理：非 200 时报错带引擎名 + 状态码
      // + 正文原话（M5 阶段 A：报错透明，不再只显示「网络请求失败」）。
      return handleChatHttpResponse(engine.label, resp.statusCode, text);
    } catch (e) {
      if (e is TranslationError) rethrow;
      // 超时 / 连不上 / 其他传输层异常 → 按类别翻成带引擎名的中文说明。
      throw describeChatException(engine.label, e);
    } finally {
      client.close();
    }
  }
}

/// DeepSeek 翻译客户端：只翻被点的那一段，译文由调用方缓存，不重复花钱。
class DeepSeekClient extends OpenAiChatClient {
  DeepSeekClient({super.postOverride});

  @override
  String get endpoint => 'https://api.deepseek.com/chat/completions';

  @override
  String get model => 'deepseek-chat';

  @override
  TranslationEngine get engine => TranslationEngine.deepseek;
}

/// 智谱 GLM 翻译客户端（备用引擎）：glm-4-flash 是免费档，
/// 主人有免费额度，拿来当 DeepSeek 的备份正合适。
class ZhipuClient extends OpenAiChatClient {
  ZhipuClient({super.postOverride});

  @override
  String get endpoint =>
      'https://open.bigmodel.cn/api/paas/v4/chat/completions';

  @override
  String get model => 'glm-4-flash';

  @override
  TranslationEngine get engine => TranslationEngine.zhipu;
}

/// 纯函数：从 OpenAI 兼容的 chat completions 响应里取出译文。
/// 成功返回 choices[0].message.content；失败按 error.message 抛中文说明，
/// 说明里带引擎名，主人在界面上能看出是哪家报的错。
String parseChatCompletionResponse(
    Map<String, dynamic> json, String engineLabel) {
  final error = json['error'];
  if (error is Map) {
    final msg = (error['message'] as String?) ?? '未知错误';
    throw TranslationError(
      '$engineLabel 返回错误：$msg',
      kind: TranslationErrorKind.server,
      engineLabel: engineLabel,
    );
  }
  final choices = json['choices'];
  if (choices is List && choices.isNotEmpty) {
    final first = choices.first;
    if (first is Map) {
      final message = first['message'];
      if (message is Map) {
        final content = (message['content'] as String?)?.trim() ?? '';
        if (content.isNotEmpty) return content;
      }
    }
  }
  throw TranslationError('$engineLabel 返回了空译文，请重试');
}

/// 兼容旧入口（M3 测试在用）：等价于以 DeepSeek 之名解析。
String parseDeepSeekResponse(Map<String, dynamic> json) =>
    parseChatCompletionResponse(json, TranslationEngine.deepseek.label);

/// 纯函数：把响应正文压成一行并截到 [max] 字（报错展示用）。
/// 换行/连续空白压成单个空格，超长截断并加省略号。
String truncateErrorBody(String body, [int max = 120]) {
  final oneLine = body.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (oneLine.length <= max) return oneLine;
  return '${oneLine.substring(0, max)}…';
}

/// 纯函数：试着从响应正文里挖出 API 自己的 error.message；
/// 正文不是那种 JSON 时返回 null（调用方退回用正文原文摘录）。
String? extractApiErrorMessage(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map) {
      final error = decoded['error'];
      if (error is Map) {
        final msg = error['message'];
        if (msg is String && msg.trim().isNotEmpty) return msg.trim();
      }
      final msg = decoded['message'];
      if (msg is String && msg.trim().isNotEmpty) return msg.trim();
    }
  } catch (_) {
    // 不是 JSON 就没得挖。
  }
  return null;
}

/// 纯函数：拼一条服务端报错——「引擎名 状态码：原话」。
/// 原话优先用 API 的 error.message，挖不到就用正文前 120 字。
/// 结构化字段（引擎/状态码/正文摘录）同时挂在错误对象上，界面与测试可取。
TranslationError serverErrorFor(
    String engineLabel, int statusCode, String body) {
  final excerpt = truncateErrorBody(extractApiErrorMessage(body) ?? body);
  return TranslationError(
    '$engineLabel $statusCode：$excerpt',
    kind: TranslationErrorKind.server,
    engineLabel: engineLabel,
    statusCode: statusCode,
    bodyExcerpt: truncateErrorBody(body),
  );
}

/// 纯函数：处理一次真实 HTTP 响应——200 就按 chat completions 解析取译文；
/// 非 200 抛带状态码与正文原话的服务端错误；200 但正文不是合法 JSON 时
/// 抛「返回内容无法解析」（带正文摘录，方便对着原话排查）。
String handleChatHttpResponse(
    String engineLabel, int statusCode, String bodyText) {
  if (statusCode != 200) {
    throw serverErrorFor(engineLabel, statusCode, bodyText);
  }
  final Map<String, dynamic> json;
  try {
    final decoded = jsonDecode(bodyText);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('not a JSON object');
    }
    json = decoded;
  } on FormatException {
    throw TranslationError(
      '$engineLabel 返回内容无法解析：${truncateErrorBody(bodyText)}',
      kind: TranslationErrorKind.other,
      engineLabel: engineLabel,
      statusCode: statusCode,
      bodyExcerpt: truncateErrorBody(bodyText),
    );
  }
  return parseChatCompletionResponse(json, engineLabel);
}

/// 纯函数：把传输层异常按类别翻成带引擎名的中文说明——
/// 超时、连不上（Socket/握手）、其他三类分开，不再一律「网络请求失败」。
TranslationError describeChatException(String engineLabel, Object error) {
  if (error is TimeoutException) {
    return TranslationError(
      '$engineLabel 请求超时，请稍后重试',
      kind: TranslationErrorKind.timeout,
      engineLabel: engineLabel,
    );
  }
  if (error is SocketException || error is HandshakeException) {
    return TranslationError(
      '$engineLabel 网络请求失败：连不上服务器，请检查网络',
      kind: TranslationErrorKind.network,
      engineLabel: engineLabel,
    );
  }
  if (error is HttpException) {
    return TranslationError(
      '$engineLabel 网络请求失败：${error.message}',
      kind: TranslationErrorKind.network,
      engineLabel: engineLabel,
    );
  }
  return TranslationError(
    '$engineLabel 请求失败：$error',
    kind: TranslationErrorKind.other,
    engineLabel: engineLabel,
  );
}

/// 纯函数：拼「两个引擎都失败」的用户可见报错——每家各报各的错，
/// 形如「两个引擎都没翻成：DeepSeek 401：…；智谱 网络请求失败：…」。
/// [failures] 是 (引擎, 该引擎的失败说明) 列表，按尝试顺序（主在前）；
/// 单条说明若没带引擎名前缀（少数兜底文案），这里补上「引擎名：」，
/// 保证每一段都能对上号。
String formatDualEngineFailure({
  required String failVerb,
  required List<(TranslationEngine, String)> failures,
}) {
  final parts = failures.map((f) {
    final label = f.$1.label;
    final msg = f.$2.trim();
    return msg.startsWith(label) ? msg : '$label：$msg';
  }).toList();
  return '两个引擎都没$failVerb成：${parts.join('；')}';
}

/// 一次翻译的结果：译文 + 实际干活的引擎（界面标注、缓存记录用）。
class TranslationOutcome {
  final String text;
  final TranslationEngine engine;
  const TranslationOutcome({required this.text, required this.engine});
}

/// 双引擎翻译服务：按主人选的主引擎先翻，主引擎不行就自动切备用引擎
/// 重试一次。切换条件：主引擎报错（网络错误、HTTP/接口返回错误都算）、
/// 或主引擎没填 Key 但备用填了（直接用备用，不算失败）。
/// 两个都没填 Key、或两个都失败时，抛一条友好的中文说明。
class TranslationService {
  final DeepSeekClient deepseek;
  final ZhipuClient zhipu;

  TranslationService({DeepSeekClient? deepseek, ZhipuClient? zhipu})
      : deepseek = deepseek ?? DeepSeekClient(),
        zhipu = zhipu ?? ZhipuClient();

  OpenAiChatClient _clientFor(TranslationEngine e) =>
      e == TranslationEngine.deepseek ? deepseek : zhipu;

  Future<TranslationOutcome> translate({
    required String paragraph,
    required TranslationEngine primary,
    required String deepseekKey,
    required String zhipuKey,
  }) =>
      _runWithFailover(
        primary: primary,
        deepseekKey: deepseekKey,
        zhipuKey: zhipuKey,
        op: (client, key) => client.translate(key, paragraph),
        failVerb: '翻',
      );

  /// 句子分析：与翻译同一套主备切换，只是换分析提示词、输出上限放宽。
  /// 返回的是模型原文（五段标题格式），拆块在 sentence.dart 的纯函数里做。
  Future<TranslationOutcome> analyzeSentence({
    required String sentence,
    required TranslationEngine primary,
    required String deepseekKey,
    required String zhipuKey,
  }) =>
      _runWithFailover(
        primary: primary,
        deepseekKey: deepseekKey,
        zhipuKey: zhipuKey,
        op: (client, key) => client.chat(
          key,
          systemPrompt: sentenceAnalysisSystemPrompt,
          userText: sentence,
          maxTokens: 2000,
        ),
        failVerb: '分析',
      );

  /// AI 单词补全（M5 阶段 D）：与翻译/句子分析同一套主备切换，
  /// 换补全提示词；用户文本带上词条已知的音标与释义，帮模型对准词义。
  /// 返回模型原文（四段标题格式），拆块在 word_ai.dart 的纯函数里做。
  Future<TranslationOutcome> completeWord({
    required String word,
    required String context,
    required TranslationEngine primary,
    required String deepseekKey,
    required String zhipuKey,
  }) =>
      _runWithFailover(
        primary: primary,
        deepseekKey: deepseekKey,
        zhipuKey: zhipuKey,
        op: (client, key) => client.chat(
          key,
          systemPrompt: wordCompletionSystemPrompt,
          userText: context.isEmpty ? word : '$word\n$context',
          maxTokens: 1200,
        ),
        failVerb: '补全',
      );

  /// 主备切换的共用骨架：只尝试填了 Key 的引擎，主在前备在后；
  /// 主没 Key 就自然跳到备用；都失败时抛一条点名两家、且每家各报
  /// 各错的中文说明（M6：不再只报最后一家，主人能看出是两家都挂了
  /// 还是各挂各的）。
  Future<TranslationOutcome> _runWithFailover({
    required TranslationEngine primary,
    required String deepseekKey,
    required String zhipuKey,
    required Future<String> Function(OpenAiChatClient client, String key) op,
    required String failVerb,
  }) async {
    final keys = <TranslationEngine, String>{
      TranslationEngine.deepseek: deepseekKey.trim(),
      TranslationEngine.zhipu: zhipuKey.trim(),
    };
    final backup = primary == TranslationEngine.deepseek
        ? TranslationEngine.zhipu
        : TranslationEngine.deepseek;
    final attempts =
        [primary, backup].where((e) => (keys[e] ?? '').isNotEmpty).toList();
    if (attempts.isEmpty) {
      throw TranslationError(
        '请先在「我的」里填写 DeepSeek 或智谱的 API Key',
        kind: TranslationErrorKind.noKey,
      );
    }
    final failures = <(TranslationEngine, String)>[];
    for (final engine in attempts) {
      try {
        final text = await op(_clientFor(engine), keys[engine]!);
        return TranslationOutcome(text: text, engine: engine);
      } catch (e) {
        // TranslationError 自带原话（状态码/服务端消息）直接用；
        // 其他异常（假客户端测试、通道异常）按类别翻成带引擎名的说明。
        failures.add((
          engine,
          e is TranslationError
              ? e.message
              : describeChatException(engine.label, e).message,
        ));
      }
    }
    if (failures.length == 2) {
      throw TranslationError(formatDualEngineFailure(
        failVerb: failVerb,
        failures: failures,
      ));
    }
    throw TranslationError(
        failures.isEmpty ? '失败，请重试' : failures.first.$2);
  }
}

/// 翻译/分析失败的类别（M5 阶段 A：四类分开文案，界面不再一律
/// 显示「网络请求失败」）：没填 Key / 网络连不上 / 超时 / 服务端报错 / 其他。
enum TranslationErrorKind { noKey, network, timeout, server, other }

class TranslationError implements Exception {
  /// 直接展示给主人看的完整中文说明（服务端错误带「引擎 状态码：原话」）。
  final String message;

  final TranslationErrorKind kind;

  /// 报错的引擎展示名（DeepSeek / 智谱）；与具体引擎无关时为 null。
  final String? engineLabel;

  /// HTTP 状态码（仅服务端错误有）。
  final int? statusCode;

  /// 响应正文摘录（压成一行、截 120 字；仅服务端/解析错误有）。
  final String? bodyExcerpt;

  TranslationError(
    this.message, {
    this.kind = TranslationErrorKind.other,
    this.engineLabel,
    this.statusCode,
    this.bodyExcerpt,
  });

  @override
  String toString() => message;
}
