import 'dart:convert';
import 'dart:io';

import 'sentence.dart';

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

    final Map<String, dynamic> json;
    if (postOverride != null) {
      json = await postOverride!(uri, headers, body);
    } else {
      final client = HttpClient();
      client.connectionTimeout = const Duration(seconds: 15);
      try {
        final req = await client.postUrl(uri);
        headers.forEach(req.headers.set);
        req.write(body);
        final resp = await req.close().timeout(const Duration(seconds: 30));
        final text = await resp.transform(utf8.decoder).join();
        json = jsonDecode(text) as Map<String, dynamic>;
      } finally {
        client.close();
      }
    }
    return parseChatCompletionResponse(json, engine.label);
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
    throw TranslationError('$engineLabel 返回错误：$msg');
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

  /// 主备切换的共用骨架：只尝试填了 Key 的引擎，主在前备在后；
  /// 主没 Key 就自然跳到备用；都失败时抛一条点名两家的中文说明。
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
      throw TranslationError('请先在「我的」里填写 DeepSeek 或智谱的 API Key');
    }
    String? lastFailure;
    for (final engine in attempts) {
      try {
        final text = await op(_clientFor(engine), keys[engine]!);
        return TranslationOutcome(text: text, engine: engine);
      } catch (e) {
        lastFailure =
            e is TranslationError ? e.message : '${engine.label} 网络请求失败';
      }
    }
    if (attempts.length == 2) {
      throw TranslationError(
          '两个引擎都没$failVerb成（主引擎 ${primary.label}、备用 ${backup.label}）：$lastFailure');
    }
    throw TranslationError(lastFailure ?? '失败，请重试');
  }
}

class TranslationError implements Exception {
  final String message;
  TranslationError(this.message);
  @override
  String toString() => message;
}
