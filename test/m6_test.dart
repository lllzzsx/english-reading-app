import 'dart:convert';
import 'dart:io';

import 'package:english_reading_app/models.dart';
import 'package:english_reading_app/translation.dart';
import 'package:english_reading_app/tts.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

DeepSeekClient _fakeDeepSeek(
  Future<Map<String, dynamic>> Function() behavior,
) =>
    DeepSeekClient(postOverride: (url, headers, body) async => behavior());

ZhipuClient _fakeZhipu(
  Future<Map<String, dynamic>> Function() behavior,
) =>
    ZhipuClient(postOverride: (url, headers, body) async => behavior());

void main() {
  group('M6 · 双引擎都失败时各报各的错', () {
    test('formatDualEngineFailure：每家带自己的失败说明，分号隔开', () {
      final msg = formatDualEngineFailure(
        failVerb: '翻',
        failures: [
          (TranslationEngine.deepseek, 'DeepSeek 401：Invalid api key'),
          (TranslationEngine.zhipu, '智谱 网络请求失败：连不上服务器，请检查网络'),
        ],
      );
      expect(msg, contains('DeepSeek 401：Invalid api key'));
      expect(msg, contains('智谱 网络请求失败：连不上服务器，请检查网络'));
      expect(msg, contains('；'));
      expect(msg, startsWith('两个引擎都没翻成：'));
    });

    test('formatDualEngineFailure：说明没带引擎名时自动补上', () {
      final msg = formatDualEngineFailure(
        failVerb: '分析',
        failures: [
          (TranslationEngine.zhipu, '返回了空结果'),
          (TranslationEngine.deepseek, 'DeepSeek 返回了空译文，请重试'),
        ],
      );
      expect(msg, contains('智谱：返回了空结果'));
      expect(msg, contains('DeepSeek 返回了空译文，请重试'));
      expect(msg, startsWith('两个引擎都没分析成：'));
    });

    test('服务层：DeepSeek 服务端错 + 智谱网络异常 → 报错两段都在', () async {
      final service = TranslationService(
        deepseek: _fakeDeepSeek(() async => {
              'error': {'message': 'bad key'},
            }),
        zhipu: _fakeZhipu(() async => throw Exception('socket closed')),
      );
      await expectLater(
        service.translate(
          paragraph: 'Hello.',
          primary: TranslationEngine.deepseek,
          deepseekKey: 'sk-x',
          zhipuKey: 'zp-x',
        ),
        throwsA(isA<TranslationError>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('DeepSeek 返回错误：bad key'),
            contains('智谱'),
            contains('socket closed'),
          ),
        )),
      );
    });

    test('服务层：句子分析与单词补全走同一套双错文案', () async {
      final service = TranslationService(
        deepseek: _fakeDeepSeek(() async => {
              'error': {'message': 'ds down'},
            }),
        zhipu: _fakeZhipu(() async => {
              'error': {'message': 'zp down'},
            }),
      );
      await expectLater(
        service.analyzeSentence(
          sentence: 'Hello world.',
          primary: TranslationEngine.zhipu,
          deepseekKey: 'sk-x',
          zhipuKey: 'zp-x',
        ),
        throwsA(isA<TranslationError>().having(
          (e) => e.message,
          'message',
          allOf(
            startsWith('两个引擎都没分析成：'),
            contains('智谱 返回错误：zp down'),
            contains('DeepSeek 返回错误：ds down'),
          ),
        )),
      );
      await expectLater(
        service.completeWord(
          word: 'abandon',
          context: '',
          primary: TranslationEngine.deepseek,
          deepseekKey: 'sk-x',
          zhipuKey: 'zp-x',
        ),
        throwsA(isA<TranslationError>().having(
          (e) => e.message,
          'message',
          startsWith('两个引擎都没补全成：'),
        )),
      );
    });
  });

  group('M6 · 英文释义（def）解析与资产完整性', () {
    test('DictEntry.fromJson 读 def；老格式没 def 时为空串', () {
      final withDef = DictEntry.fromJson('abandon', {
        'w': 'abandon',
        'ph': "ə'bændən",
        'pos': ['vt.'],
        'tr': 'vt. 放弃',
        'def': 'v. forsake, leave behind',
        'forms': <String, String>{},
        'der': <String>[],
      });
      expect(withDef.definition, 'v. forsake, leave behind');

      final legacy = DictEntry.fromJson('abandon', {
        'w': 'abandon',
        'ph': '',
        'pos': <String>[],
        'tr': 'vt. 放弃',
        'forms': <String, String>{},
        'der': <String>[],
      });
      expect(legacy.definition, '');
    });

    test('分片资产：137 片、每片 < 84KB、key 不重叠、共 34819 词', () {
      final merged = <String, dynamic>{};
      var totalKeys = 0;
      for (var i = 0; i < 137; i++) {
        final path = 'assets/dict_${i.toString().padLeft(3, '0')}.json';
        final file = File(path);
        expect(file.existsSync(), isTrue, reason: '$path 应存在');
        expect(file.lengthSync(), lessThan(84000),
            reason: '$path 必须 < 84KB（推送通道单参数上限）');
        final part =
            jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
        totalKeys += part.length;
        merged.addAll(part);
      }
      // addAll 会吞掉重叠 key：总数对得上才证明 137 片两两不相交。
      expect(merged.length, totalKeys);
      expect(merged.length, 34819);
    });

    test('分片资产：英文释义覆盖率与抽样内容', () {
      final merged = <String, dynamic>{};
      for (var i = 0; i < 137; i++) {
        final path = 'assets/dict_${i.toString().padLeft(3, '0')}.json';
        merged.addAll(
            jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>);
      }
      var withDef = 0;
      for (final v in merged.values) {
        final def = (v as Map<String, dynamic>)['def'];
        if (def is String && def.isNotEmpty) withDef++;
      }
      // ky 层 ECDICT 实测覆盖 7399/7415，M11 后全表（含 ext/prop 的 def）
      // 共 30891；下限断言仍按 ky 口径留余量。
      expect(withDef, greaterThan(7300));
      final abandon = merged['abandon'] as Map<String, dynamic>;
      expect(abandon['def'], contains('forsake'));
      // 老字段没被 def 注入动过。
      expect(abandon['tr'], contains('放弃'));
      expect((abandon['forms'] as Map)['d'], 'abandoned');
    });
  });

  group('M6 · 单词发音兜底（speakWord 通道协议）', () {
    test('美音传 en-US、英音传 en-GB，方法名 speakWord', () async {
      final calls = <(String, dynamic)>[];
      final svc = TtsService(invokeOverride: (m, args) async {
        calls.add((m, args));
        return true;
      });
      expect(await svc.speakWord('abandon', american: true), isTrue);
      expect(await svc.speakWord('abandon', american: false), isTrue);
      expect(calls[0].$1, 'speakWord');
      expect((calls[0].$2 as Map)['text'], 'abandon');
      expect((calls[0].$2 as Map)['locale'], 'en-US');
      expect((calls[1].$2 as Map)['locale'], 'en-GB');
    });

    test('通道缺失/平台异常都返回 false，不抛错', () async {
      final missing = TtsService(
          invokeOverride: (m, args) async =>
              throw MissingPluginException('no plugin'));
      expect(await missing.speakWord('hi', american: true), isFalse);
      final broken = TtsService(
          invokeOverride: (m, args) async =>
              throw PlatformException(code: 'x'));
      expect(await broken.speakWord('hi', american: false), isFalse);
    });
  });
}
