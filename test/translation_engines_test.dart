import 'dart:convert';

import 'package:english_reading_app/translation.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _okJson(String text) => {
      'choices': [
        {
          'message': {'content': text},
        },
      ],
    };

DeepSeekClient _fakeDeepSeek(
  Future<Map<String, dynamic>> Function() behavior, {
  void Function()? onCall,
}) {
  return DeepSeekClient(
    postOverride: (url, headers, body) async {
      onCall?.call();
      return behavior();
    },
  );
}

ZhipuClient _fakeZhipu(
  Future<Map<String, dynamic>> Function() behavior, {
  void Function()? onCall,
}) {
  return ZhipuClient(
    postOverride: (url, headers, body) async {
      onCall?.call();
      return behavior();
    },
  );
}

void main() {
  group('智谱客户端', () {
    test('请求打到智谱端点、带 glm-4-flash 和同一条翻译提示词', () async {
      Uri? capturedUrl;
      Map<String, String>? capturedHeaders;
      String? capturedBody;
      final client = ZhipuClient(
        postOverride: (url, headers, body) async {
          capturedUrl = url;
          capturedHeaders = headers;
          capturedBody = body;
          return _okJson('智谱译文');
        },
      );
      final out = await client.translate('zp-test-key', 'Hello world.');
      expect(out, '智谱译文');
      expect(capturedUrl.toString(),
          'https://open.bigmodel.cn/api/paas/v4/chat/completions');
      expect(capturedHeaders?['Authorization'], 'Bearer zp-test-key');
      final decoded = jsonDecode(capturedBody!) as Map<String, dynamic>;
      expect(decoded['model'], 'glm-4-flash');
      final messages = decoded['messages'] as List;
      expect((messages.first as Map)['content'],
          contains('考研英语翻译')); // 与 DeepSeek 版同一条系统提示词
      expect((messages.last as Map)['content'], 'Hello world.');
    });

    test('智谱报错响应抛带「智谱」字样的中文说明', () {
      const json = {
        'error': {'code': '1001', 'message': '令牌已过期或验证不正确'},
      };
      expect(
        () => parseChatCompletionResponse(json, TranslationEngine.zhipu.label),
        throwsA(isA<TranslationError>().having(
          (e) => e.message,
          'message',
          allOf(contains('智谱'), contains('令牌已过期')),
        )),
      );
    });

    test('智谱空响应抛错，不返回空串', () {
      expect(
        () => parseChatCompletionResponse(
            {'choices': []}, TranslationEngine.zhipu.label),
        throwsA(isA<TranslationError>()),
      );
    });
  });

  group('双引擎主备切换', () {
    test('主引擎（DeepSeek）报错 → 自动切智谱，标注智谱', () async {
      final service = TranslationService(
        deepseek: _fakeDeepSeek(() async => {
              'error': {'message': 'Service temporarily unavailable.'},
            }),
        zhipu: _fakeZhipu(() async => _okJson('备用译文')),
      );
      final outcome = await service.translate(
        paragraph: 'Hello.',
        primary: TranslationEngine.deepseek,
        deepseekKey: 'sk-x',
        zhipuKey: 'zp-x',
      );
      expect(outcome.text, '备用译文');
      expect(outcome.engine, TranslationEngine.zhipu);
    });

    test('主引擎网络异常（抛非 TranslationError）→ 也切备用', () async {
      final service = TranslationService(
        deepseek: _fakeDeepSeek(() async => throw Exception('socket closed')),
        zhipu: _fakeZhipu(() async => _okJson('网络兜底译文')),
      );
      final outcome = await service.translate(
        paragraph: 'Hello.',
        primary: TranslationEngine.deepseek,
        deepseekKey: 'sk-x',
        zhipuKey: 'zp-x',
      );
      expect(outcome.engine, TranslationEngine.zhipu);
    });

    test('主引擎没填 Key、备用填了 → 直接用备用，主引擎一次都不调', () async {
      var deepseekCalls = 0;
      final service = TranslationService(
        deepseek: _fakeDeepSeek(() async => _okJson('不该出现的译文'),
            onCall: () => deepseekCalls++),
        zhipu: _fakeZhipu(() async => _okJson('直接备用')),
      );
      final outcome = await service.translate(
        paragraph: 'Hello.',
        primary: TranslationEngine.deepseek,
        deepseekKey: '',
        zhipuKey: 'zp-x',
      );
      expect(outcome.text, '直接备用');
      expect(outcome.engine, TranslationEngine.zhipu);
      expect(deepseekCalls, 0);
    });

    test('主引擎选智谱且成功 → 用智谱，DeepSeek 不被调用', () async {
      var deepseekCalls = 0;
      final service = TranslationService(
        deepseek: _fakeDeepSeek(() async => _okJson('不该出现的译文'),
            onCall: () => deepseekCalls++),
        zhipu: _fakeZhipu(() async => _okJson('智谱主引擎译文')),
      );
      final outcome = await service.translate(
        paragraph: 'Hello.',
        primary: TranslationEngine.zhipu,
        deepseekKey: 'sk-x',
        zhipuKey: 'zp-x',
      );
      expect(outcome.text, '智谱主引擎译文');
      expect(outcome.engine, TranslationEngine.zhipu);
      expect(deepseekCalls, 0);
    });

    test('两个引擎都失败 → 抛友好报错，两个名字都提到', () async {
      final service = TranslationService(
        deepseek: _fakeDeepSeek(() async => {
              'error': {'message': 'bad key'},
            }),
        zhipu: _fakeZhipu(() async => {
              'error': {'message': 'also bad'},
            }),
      );
      expect(
        () => service.translate(
          paragraph: 'Hello.',
          primary: TranslationEngine.deepseek,
          deepseekKey: 'sk-x',
          zhipuKey: 'zp-x',
        ),
        throwsA(isA<TranslationError>().having(
          (e) => e.message,
          'message',
          allOf(contains('DeepSeek'), contains('智谱')),
        )),
      );
    });

    test('两个 Key 都没填 → 不发请求，提示去设置页填 Key', () async {
      var calls = 0;
      final service = TranslationService(
        deepseek:
            _fakeDeepSeek(() async => _okJson('x'), onCall: () => calls++),
        zhipu: _fakeZhipu(() async => _okJson('x'), onCall: () => calls++),
      );
      expect(
        () => service.translate(
          paragraph: 'Hello.',
          primary: TranslationEngine.deepseek,
          deepseekKey: '',
          zhipuKey: '  ',
        ),
        throwsA(isA<TranslationError>().having(
          (e) => e.message,
          'message',
          contains('API Key'),
        )),
      );
      expect(calls, 0);
    });

    test('只填了主引擎且它失败 → 报错就是主引擎的错，不假装切过', () async {
      final service = TranslationService(
        deepseek: _fakeDeepSeek(() async => {
              'error': {'message': 'quota exceeded'},
            }),
        zhipu: _fakeZhipu(() async => _okJson('不该出现的译文')),
      );
      expect(
        () => service.translate(
          paragraph: 'Hello.',
          primary: TranslationEngine.deepseek,
          deepseekKey: 'sk-x',
          zhipuKey: '',
        ),
        throwsA(isA<TranslationError>().having(
          (e) => e.message,
          'message',
          contains('quota exceeded'),
        )),
      );
    });
  });
}
