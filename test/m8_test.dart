import 'dart:convert';
import 'dart:io';

import 'package:english_reading_app/dict_search.dart';
import 'package:english_reading_app/models.dart';
import 'package:english_reading_app/translation.dart';
import 'package:english_reading_app/widgets/cover_image.dart';
import 'package:flutter_test/flutter_test.dart';

/// 本地端点版 DeepSeek 客户端：只换端点，其余（真实发送路径）全走原样。
class _LocalDeepSeek extends DeepSeekClient {
  final int port;
  _LocalDeepSeek(this.port);

  @override
  String get endpoint => 'http://127.0.0.1:$port/chat/completions';
}

/// 本地端点版智谱客户端（补全路径走 chat + 中文系统提示词）。
class _LocalZhipu extends ZhipuClient {
  final int port;
  _LocalZhipu(this.port);

  @override
  String get endpoint => 'http://127.0.0.1:$port/chat/completions';
}

/// 起一个本地假 API 服务器：记录收到的原始请求字节与请求头，
/// 回一份合法的 chat completions 响应。
Future<(HttpServer, List<int>, Map<String, String>)> _startFakeApi() async {
  final bodyBytes = <int>[];
  final headers = <String, String>{};
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    req.headers.forEach((name, values) {
      headers[name] = values.join(',');
    });
    await for (final chunk in req) {
      bodyBytes.addAll(chunk);
    }
    req.response
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'choices': [
          {
            'message': {'content': '本地服务器译文'}
          }
        ]
      }));
    await req.response.close();
  });
  return (server, bodyBytes, headers);
}

void main() {
  group('问题 1 · 请求构建（buildChatRequest）', () {
    test('正文字节解回的 JSON 与意图一致，中文提示词完好', () {
      final req = buildChatRequest(
        endpoint: 'https://api.deepseek.com/chat/completions',
        model: 'deepseek-chat',
        apiKey: 'sk-test',
        systemPrompt: '你是一名考研英语翻译。请翻译成中文。',
        userText: 'Prime Minister Mark Carney has said that…',
        maxTokens: 1000,
      );
      final decoded = jsonDecode(utf8.decode(req.bodyBytes)) as Map;
      expect(decoded['model'], 'deepseek-chat');
      final messages = decoded['messages'] as List;
      expect((messages[0] as Map)['content'], '你是一名考研英语翻译。请翻译成中文。');
      expect((messages[1] as Map)['content'],
          'Prime Minister Mark Carney has said that…');
      expect(req.headers['Content-Type'], 'application/json; charset=utf-8');
    });

    test('API Key 被清成纯 ASCII：全角字符/换行/空格不进请求头', () {
      final req = buildChatRequest(
        endpoint: 'https://example.com/chat',
        model: 'm',
        // 空格、换行、全角ｄ都不是合法 Key 字符，一律剔除（不做转写，
        // 真 Key 本就是 ASCII，混进来的只会是粘贴噪声）。
        apiKey: ' sk-ab cd\nefｄ ',
        systemPrompt: 's',
        userText: 'u',
      );
      expect(req.headers['Authorization'], 'Bearer sk-abcdef');
      expect(sanitizeApiKey('abc'), 'abc');
    });
  });

  group('问题 1 · 真实发送路径（本地服务器，回归测试）', () {
    test('DeepSeek 翻译：中文系统提示词经真实 HttpClient 发出并拿到译文',
        () async {
      final (server, bodyBytes, headers) = await _startFakeApi();
      addTearDown(() => server.close(force: true));
      final client = _LocalDeepSeek(server.port);
      // 旧代码在这里必抛 ArgumentError（latin1 编码中文正文）；
      // 修复后应正常返回服务器给的译文。
      final out = await client.translate('sk-local', 'Hello, world.');
      expect(out, '本地服务器译文');
      final decoded = jsonDecode(utf8.decode(bodyBytes)) as Map;
      final messages = decoded['messages'] as List;
      expect((messages[0] as Map)['content'], translationSystemPrompt);
      expect((messages[1] as Map)['content'], 'Hello, world.');
      expect(headers['content-type'], contains('charset=utf-8'));
      expect(headers['authorization'], 'Bearer sk-local');
    });

    test('智谱补全路径（chat + 补全提示词）同样走通真实发送', () async {
      final (server, bodyBytes, _) = await _startFakeApi();
      addTearDown(() => server.close(force: true));
      final client = _LocalZhipu(server.port);
      final out = await client.chat(
        'zp-local',
        systemPrompt: '请为单词补全例句与词根词缀。',
        userText: 'hi\n音标：/haɪ/',
        maxTokens: 1200,
      );
      expect(out, '本地服务器译文');
      final decoded = jsonDecode(utf8.decode(bodyBytes)) as Map;
      final messages = decoded['messages'] as List;
      expect((messages[0] as Map)['content'], '请为单词补全例句与词根词缀。');
    });
  });

  group('问题 1 · 报错不再倒出整个请求', () {
    test('describeChatException 兜底分支截断异常里的长数据', () {
      // 复刻旧 bug 的异常形状：ArgumentError 把整段请求 JSON 挂在后面。
      final payload = '{"model":"deepseek-chat","messages":[{"content":"'
          '${'很长的正文' * 60}TAILMARKER"}]}';
      final err = ArgumentError.value(payload, 'string', 'Contains invalid characters.');
      final te = describeChatException('DeepSeek', err);
      expect(te.message.length, lessThan(220));
      expect(te.message, isNot(contains('TAILMARKER')));
      expect(te.message, startsWith('DeepSeek 请求失败：'));
    });
  });

  group('问题 3 · 例句/词根词缀字段解析', () {
    test('ex 对象形与字符串形都能解析，root 原样读入', () {
      final e = DictEntry.fromJson('abandon', {
        'ph': 'əˈbændən',
        'pos': ['v.'],
        'tr': '放弃',
        'ex': [
          {'s': 'He abandoned the plan.', 't': '他放弃了这个计划。'},
          {'en': 'Never abandon hope.', 'zh': '永远不要放弃希望。'},
          'A plain string example.',
          '',
          {'x': 'no sentence key'},
        ],
        'root': 'a-（离开）+ bandon（控制）',
      });
      expect(e.examples, hasLength(3));
      expect(e.examples[0].text, 'He abandoned the plan.');
      expect(e.examples[0].translation, '他放弃了这个计划。');
      expect(e.examples[1].text, 'Never abandon hope.');
      expect(e.examples[1].translation, '永远不要放弃希望。');
      expect(e.examples[2].text, 'A plain string example.');
      expect(e.examples[2].translation, '');
      expect(e.rootAffix, 'a-（离开）+ bandon（控制）');
    });

    test('老数据无 ex/root 时为空，不影响其他字段', () {
      final e = DictEntry.fromJson('hi', {
        'ph': 'haɪ',
        'pos': ['interj.'],
        'tr': '喂',
        'def': 'an expression of greeting',
      });
      expect(e.examples, isEmpty);
      expect(e.rootAffix, '');
      // def 字段仍在数据里（只是详情页不再展示）。
      expect(e.definition, 'an expression of greeting');
    });
  });

  group('问题 4 · 封面 URL 规范化', () {
    test('协议相对地址补 https，首尾空白去掉，其余原样', () {
      expect(normalizeCoverUrl('//ichef.bbci.co.uk/a.jpg'),
          'https://ichef.bbci.co.uk/a.jpg');
      expect(normalizeCoverUrl('  https://i.guim.co.uk/x.jpg '),
          'https://i.guim.co.uk/x.jpg');
      expect(normalizeCoverUrl('https://ichef.bbci.co.uk/a.jpg'),
          'https://ichef.bbci.co.uk/a.jpg');
      expect(normalizeCoverUrl(''), '');
    });
  });

  group('问题 5 · 命中切分（splitByMatch）', () {
    test('英文：前缀/中间命中都切出来，大小写不敏感', () {
      expect(splitByMatch('abandon', 'aban'), [('aban', true), ('don', false)]);
      expect(splitByMatch('abandon', 'AND'),
          [('ab', false), ('and', true), ('on', false)]);
      expect(splitByMatch('abandon', 'xyz'), [('abandon', false)]);
      expect(splitByMatch('abandon', ''), [('abandon', false)]);
    });

    test('中文：译文里的命中片段切出来', () {
      expect(splitByMatch('放弃；抛弃', '放弃'),
          [('放弃', true), ('；抛弃', false)]);
    });
  });
}
