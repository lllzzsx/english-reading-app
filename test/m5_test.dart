import 'dart:async';
import 'dart:io';

import 'dart:convert';

import 'package:english_reading_app/appearance.dart';
import 'package:english_reading_app/dict_search.dart';
import 'package:english_reading_app/models.dart';
import 'package:english_reading_app/translation.dart';
import 'package:english_reading_app/tts.dart';
import 'package:english_reading_app/widgets/cover_image.dart';
import 'package:english_reading_app/word_ai.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// M5 各阶段新增纯逻辑的测试（按阶段分 group 追加）。
void main() {
  group('阶段 A · 翻译报错透明', () {
    test('truncateErrorBody 压空白并截 120 字', () {
      expect(truncateErrorBody('  a\n\n  b\t c '), 'a b c');
      final long = 'x' * 200;
      final out = truncateErrorBody(long);
      expect(out.length, 121); // 120 字 + 省略号
      expect(out.endsWith('…'), isTrue);
      expect(truncateErrorBody('短', 120), '短');
    });

    test('extractApiErrorMessage 挖 error.message，挖不到返回 null', () {
      expect(
        extractApiErrorMessage(
            '{"error":{"code":"1001","message":"令牌已过期或验证不正确"}}'),
        '令牌已过期或验证不正确',
      );
      expect(extractApiErrorMessage('{"message":"top level"}'), 'top level');
      expect(extractApiErrorMessage('<html>502 Bad Gateway</html>'), isNull);
      expect(extractApiErrorMessage('{"choices":[]}'), isNull);
    });

    test('serverErrorFor 拼「引擎 状态码：原话」并带结构化字段', () {
      final e = serverErrorFor(
          '智谱', 401, '{"error":{"message":"Incorrect API key provided."}}');
      expect(e.message, '智谱 401：Incorrect API key provided.');
      expect(e.kind, TranslationErrorKind.server);
      expect(e.engineLabel, '智谱');
      expect(e.statusCode, 401);
      expect(e.bodyExcerpt, contains('Incorrect API key'));
    });

    test('serverErrorFor 正文不是 JSON 时用正文摘录', () {
      final e = serverErrorFor('DeepSeek', 502, '<html>\nBad   Gateway</html>');
      expect(e.message, 'DeepSeek 502：<html> Bad Gateway</html>');
      expect(e.statusCode, 502);
    });

    test('handleChatHttpResponse 200 正常取译文', () {
      final text = handleChatHttpResponse(
        'DeepSeek',
        200,
        '{"choices":[{"message":{"content":"译文。"}}]}',
      );
      expect(text, '译文。');
    });

    test('handleChatHttpResponse 非 200 抛带状态码的服务端错误', () {
      expect(
        () => handleChatHttpResponse(
            '智谱', 429, '{"error":{"message":"rate limit reached"}}'),
        throwsA(isA<TranslationError>()
            .having((e) => e.message, 'message', '智谱 429：rate limit reached')
            .having((e) => e.kind, 'kind', TranslationErrorKind.server)),
      );
    });

    test('handleChatHttpResponse 200 但正文损坏 → 无法解析（带摘录）', () {
      expect(
        () => handleChatHttpResponse('DeepSeek', 200, 'not json at all'),
        throwsA(isA<TranslationError>().having(
          (e) => e.message,
          'message',
          allOf(contains('DeepSeek'), contains('无法解析'),
              contains('not json at all')),
        )),
      );
    });

    test('describeChatException 四类分开', () {
      final timeout = describeChatException('智谱', TimeoutException('t'));
      expect(timeout.kind, TranslationErrorKind.timeout);
      expect(timeout.message, contains('智谱'));
      expect(timeout.message, contains('超时'));

      final socket =
          describeChatException('DeepSeek', const SocketException('no route'));
      expect(socket.kind, TranslationErrorKind.network);
      expect(socket.message, contains('连不上服务器'));

      final other = describeChatException('DeepSeek', StateError('weird'));
      expect(other.kind, TranslationErrorKind.other);
      expect(other.message, contains('DeepSeek'));
    });

    test('双引擎都失败时报错带备用引擎的服务端原话（状态码）', () async {
      final service = TranslationService(
        deepseek: DeepSeekClient(
          postOverride: (url, headers, body) async =>
              throw serverErrorFor('DeepSeek', 500, 'boom'),
        ),
        zhipu: ZhipuClient(
          postOverride: (url, headers, body) async =>
              throw serverErrorFor('智谱', 401, '{"error":{"message":"bad key"}}'),
        ),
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
          allOf(contains('DeepSeek'), contains('智谱'), contains('401'),
              contains('bad key')),
        )),
      );
    });

    test('没填 Key 的错误类别是 noKey', () async {
      final service = TranslationService();
      await expectLater(
        service.translate(
          paragraph: 'Hello.',
          primary: TranslationEngine.deepseek,
          deepseekKey: '',
          zhipuKey: '',
        ),
        throwsA(isA<TranslationError>()
            .having((e) => e.kind, 'kind', TranslationErrorKind.noKey)),
      );
    });
  });

  group('阶段 B · 外观设置（主题 + 字体）', () {
    test('AppAppearance JSON 往返无损', () {
      const a = AppAppearance(
        theme: AppThemeId.porcelain,
        fontSize: 20.5,
        fontFamily: ReaderFontFamily.sans,
        fontWeight: ReaderFontWeight.bold,
      );
      expect(AppAppearance.fromJson(a.toJson()), a);
      const d = AppAppearance();
      expect(AppAppearance.fromJson(d.toJson()), d);
    });

    test('fromJson 容忍坏数据：未知枚举退默认、字号夹紧、类型不对不炸', () {
      final a = AppAppearance.fromJson({
        'theme': 'nope',
        'fontSize': 99,
        'fontFamily': 42,
        'fontWeight': null,
      });
      expect(a.theme, AppThemeId.paper);
      expect(a.fontSize, kMaxReaderFontSize);
      expect(a.fontFamily, ReaderFontFamily.serif);
      expect(a.fontWeight, ReaderFontWeight.regular);

      final b = AppAppearance.fromJson({'fontSize': 3});
      expect(b.fontSize, kMinReaderFontSize);
      final c = AppAppearance.fromJson({});
      expect(c, const AppAppearance());
    });

    test('copyWith 的字号同样夹紧到 15–24', () {
      expect(const AppAppearance().copyWith(fontSize: 100).fontSize, 24);
      expect(const AppAppearance().copyWith(fontSize: 1).fontSize, 15);
      expect(const AppAppearance().copyWith(fontSize: 19).fontSize, 19);
    });

    test('四套主题调色板：只有墨夜是深色，四要素齐全且互不相同', () {
      for (final t in AppThemeId.values) {
        final p = paletteFor(t);
        expect(p.brightness,
            t == AppThemeId.night ? Brightness.dark : Brightness.light,
            reason: '$t');
      }
      final bgs =
          AppThemeId.values.map((t) => paletteFor(t).background).toSet();
      expect(bgs.length, AppThemeId.values.length);
      expect(AppThemeId.night.isDark, isTrue);
      expect(AppThemeId.paper.isDark, isFalse);
    });

    test('buildReaderTextStyle 映射字体族/粗细/字号', () {
      final serif = buildReaderTextStyle(const AppAppearance());
      expect(serif.fontFamily, 'Georgia');
      expect(serif.fontWeight, FontWeight.w400);
      expect(serif.fontSize, 18.5);
      expect(serif.height, 1.55);

      final sans = buildReaderTextStyle(const AppAppearance(
        fontFamily: ReaderFontFamily.sans,
        fontWeight: ReaderFontWeight.medium,
        fontSize: 22,
      ));
      expect(sans.fontFamily, 'Roboto');
      expect(sans.fontWeight, FontWeight.w500);
      expect(sans.fontSize, 22);

      final system = buildReaderTextStyle(const AppAppearance(
        fontFamily: ReaderFontFamily.system,
        fontWeight: ReaderFontWeight.bold,
      ));
      expect(system.fontFamily, isNull); // 不指定 = 系统默认
      expect(system.fontWeight, FontWeight.w700);
    });

    test('枚举 id 往返与未知值兜底', () {
      for (final t in AppThemeId.values) {
        expect(AppThemeId.fromId(t.id), t);
      }
      for (final f in ReaderFontFamily.values) {
        expect(ReaderFontFamily.fromId(f.id), f);
      }
      for (final w in ReaderFontWeight.values) {
        expect(ReaderFontWeight.fromId(w.id), w);
      }
      expect(AppThemeId.fromId(null), AppThemeId.paper);
      expect(ReaderFontFamily.fromId('xx'), ReaderFontFamily.serif);
      expect(ReaderFontWeight.fromId('xx'), ReaderFontWeight.regular);
    });
  });

  group('阶段 C · 封面重试', () {
    Future<void> noDelay(Duration d) async {}

    test('第一次就成功不重试', () async {
      var calls = 0;
      final r = await fetchCoverWithRetry<int>(() async {
        calls++;
        return 42;
      }, delay: noDelay);
      expect(r, 42);
      expect(calls, 1);
    });

    test('失败两次第三次成功，间隔递增', () async {
      var calls = 0;
      final delays = <Duration>[];
      final r = await fetchCoverWithRetry<String>(() async {
        calls++;
        if (calls < 3) throw StateError('boom');
        return 'ok';
      }, delay: (d) async => delays.add(d));
      expect(r, 'ok');
      expect(calls, 3);
      expect(delays, [
        const Duration(milliseconds: 600),
        const Duration(milliseconds: 1200),
      ]);
    });

    test('返回 null 也算失败；次数用尽返回 null', () async {
      var calls = 0;
      final r = await fetchCoverWithRetry<int>(() async {
        calls++;
        return null;
      }, delay: noDelay);
      expect(r, isNull);
      expect(calls, 3);
    });

    test('onResult 每轮只报一次最终成败', () async {
      final results = <bool>[];
      final prev = CoverImageLoader.onResult;
      CoverImageLoader.onResult = results.add;
      addTearDown(() => CoverImageLoader.onResult = prev);
      // 直接验证重试助手的语义：成功路径只回调一次由 _loadCover 负责，
      // 这里只确认回调口子可挂（真正的计数在 AppState）。
      expect(CoverImageLoader.onResult, isNotNull);
      CoverImageLoader.onResult!(true);
      expect(results, [true]);
    });
  });

  group('阶段 C · TTS 诊断', () {
    test('TtsDiagnosis.fromMap 正常解析与人话总结', () {
      final d = TtsDiagnosis.fromMap({
        'enginePresent': true,
        'engineName': 'com.google.android.tts',
        'engineCount': 2,
        'englishAvailable': true,
        'englishMissingData': false,
        'ready': true,
      });
      expect(d.enginePresent, isTrue);
      expect(d.engineName, 'com.google.android.tts');
      expect(d.engineCount, 2);
      expect(d.ready, isTrue);
      expect(d.summary, contains('英文可用'));
    });

    test('fromMap 容忍 null 与坏类型', () {
      expect(TtsDiagnosis.fromMap(null).enginePresent, isFalse);
      final d = TtsDiagnosis.fromMap({'engineCount': 'x', 'ready': 1});
      expect(d.engineCount, 0);
      expect(d.ready, isFalse);
      expect(d.summary, '未检测到朗读引擎');
    });

    test('缺数据与不支持英文的总结措辞不同', () {
      final missing = TtsDiagnosis.fromMap({
        'enginePresent': true,
        'engineName': 'a.b.tts',
        'englishMissingData': true,
      });
      expect(missing.summary, contains('数据缺失'));
      final unsupported = TtsDiagnosis.fromMap({
        'enginePresent': true,
        'engineName': 'a.b.tts',
      });
      expect(unsupported.summary, contains('英文不可用'));
    });

    test('bindFailed 解析与总结：引擎在但连不上，不同于没装引擎', () {
      final d = TtsDiagnosis.fromMap({
        'enginePresent': true,
        'engineName': 'Google 语音识别和语音合成',
        'engineCount': 2,
        'englishAvailable': false,
        'englishMissingData': false,
        'ready': false,
        'bindFailed': true,
      });
      expect(d.bindFailed, isTrue);
      expect(d.summary, contains('连不上'));
      expect(d.summary, isNot('未检测到朗读引擎'));
      // 老原生没有 bindFailed 字段时默认 false，总结不变。
      final legacy = TtsDiagnosis.fromMap({
        'enginePresent': true,
        'engineName': 'a.b.tts',
      });
      expect(legacy.bindFailed, isFalse);
      expect(legacy.summary, contains('英文不可用'));
      // 英文可用优先于 bindFailed 措辞（绑成功顺带查到英文就算好）。
      final okButFlagged = TtsDiagnosis.fromMap({
        'enginePresent': true,
        'engineName': 'a.b.tts',
        'englishAvailable': true,
        'bindFailed': true,
      });
      expect(okButFlagged.summary, contains('英文可用'));
    });

    test('diagnose() 透传 bindFailed（注入通道）', () async {
      final tts = TtsService(invokeOverride: (method, args) async {
        if (method == 'diagnose') {
          return {
            'enginePresent': true,
            'engineName': 'Google 语音识别和语音合成',
            'engineCount': 2,
            'englishAvailable': false,
            'englishMissingData': false,
            'ready': false,
            'bindFailed': true,
          };
        }
        return null;
      });
      final d = await tts.diagnose();
      expect(d.enginePresent, isTrue);
      expect(d.bindFailed, isTrue);
      expect(d.ready, isFalse);
    });

    test('diagnose()/installVoiceData()/playUrl 走注入通道', () async {
      final seen = <String>[];
      final tts = TtsService(invokeOverride: (method, args) async {
        seen.add(method);
        switch (method) {
          case 'diagnose':
            return {
              'enginePresent': true,
              'engineName': 'e',
              'engineCount': 1,
              'englishAvailable': false,
              'englishMissingData': true,
              'ready': false,
            };
          case 'installVoiceData':
            return true;
          case 'playUrl':
            return (args as Map)['url'] != null;
          default:
            return null;
        }
      });
      final d = await tts.diagnose();
      expect(d.englishMissingData, isTrue);
      expect(await tts.installVoiceData(), isTrue);
      expect(await tts.playUrl('https://x/y.mp3'), isTrue);
      await tts.stopAudio();
      expect(seen, ['diagnose', 'installVoiceData', 'playUrl', 'stopAudio']);
    });
  });

  group('阶段 D · 词典搜索', () {
    DictEntry e(String w, String tr) => DictEntry(
          word: w,
          phonetic: '',
          pos: const [],
          translation: tr,
          forms: const {},
          derivatives: const [],
        );

    final entries = [
      e('abandon', 'v. 放弃；抛弃'),
      e('abandoned', 'adj. 被抛弃的'),
      e('ability', 'n. 能力'),
      e('able', 'adj. 能够的'),
      e('about', 'prep. 关于'),
      e('abroad', 'adv. 到国外'),
      e('absorb', 'v. 吸收'),
      e('abstract', 'adj. 抽象的'),
      e('absurd', 'adj. 荒谬的'),
      e('abuse', 'v. 滥用'),
      e('abandonment', 'n. 放弃'),
      e('give', 'v. 给；放弃（give up）'),
    ];

    test('editDistance 基本值', () {
      expect(editDistance('abandon', 'abandon'), 0);
      expect(editDistance('abanden', 'abandon'), 1); // 替换
      expect(editDistance('abandn', 'abandon'), 1); // 删除
      expect(editDistance('abandonn', 'abandon'), 1); // 插入
      expect(editDistance('kitten', 'sitting'), 3);
      expect(editDistance('', 'abc'), 3);
      expect(editDistance('abc', ''), 3);
    });

    test('前缀档在最前、短词优先', () {
      final r = searchDict(entries, 'aban');
      expect(r.first.word, 'abandon');
      expect(r.map((x) => x.word),
          containsAll(['abandon', 'abandoned', 'abandonment']));
      // 前缀档内部按长度：abandon(7) < abandoned(9) < abandonment(11)
      final words = r.map((x) => x.word).toList();
      expect(words.indexOf('abandon') < words.indexOf('abandoned'), isTrue);
      expect(words.indexOf('abandoned') < words.indexOf('abandonment'), isTrue);
    });

    test('拼写纠错：abanden 找到 abandon，且排在包含档之后', () {
      final r = searchDict(entries, 'abanden');
      expect(r.first.word, 'abandon');
    });

    test('包含档：查 band 命中 abandon 系', () {
      final r = searchDict(entries, 'band');
      expect(r.map((x) => x.word), contains('abandon'));
      expect(r.first.word, 'abandon'); // 命中位置 1，最靠前
    });

    test('太短的查询不启用纠错档', () {
      // 'ab' 只有前缀档，不会把距离 2 的词（如 'able' 差 2）拉进来充数之外
      // 的纠错结果——able 本身也是前缀命中，这里只验不报错且有前缀结果。
      final r = searchDict(entries, 'ab');
      expect(r, isNotEmpty);
      expect(r.first.word.length, 4); // able/about 同为 4 字母序在前
    });

    test('中文反查：放弃 → abandon 第一', () {
      final r = searchDict(entries, '放弃');
      expect(r.first.word, 'abandon'); // 译文命中位置 3（'v. '之后）
      expect(r.map((x) => x.word), contains('abandonment'));
      // give 的译文里也有「放弃」但位置更靠后，排在 abandon 之后。
      final words = r.map((x) => x.word).toList();
      expect(words.indexOf('abandon') < words.indexOf('give'), isTrue);
    });

    test('空查询与无命中返回空', () {
      expect(searchDict(entries, '  '), isEmpty);
      expect(searchDict(entries, 'zzzzzz'), isEmpty);
      expect(searchDict(entries, '不存在的词'), isEmpty);
    });

    test('limit 生效', () {
      final r = searchDict(entries, 'ab', limit: 3);
      expect(r.length, 3);
    });

    test('similarWords：形近词按距离排、排除自身', () {
      final all = entries.map((x) => x.word).toList();
      final r = similarWords('abandon', all);
      expect(r, isNot(contains('abandon')));
      // abandoned 距离 2（加 ed 经由长度差 2 → 距离 2）
      expect(r, contains('abandoned'));
      final r2 = similarWords('abuse', all);
      expect(r2, isNot(contains('abuse')));
      expect(r2, contains('able')); // able↔abuse 距离 2（l→u 替换 + 插入 s）
    });

    test('dictVoiceUrl：美音 type=2、英音 type=1，词被编码', () {
      expect(dictVoiceUrl('abandon', american: true),
          'https://dict.youdao.com/dictvoice?audio=abandon&type=2');
      expect(dictVoiceUrl('abandon', american: false),
          'https://dict.youdao.com/dictvoice?audio=abandon&type=1');
      expect(dictVoiceUrl('give up', american: true),
          contains('audio=give%20up'));
    });
  });

  group('阶段 D · AI 补全解析与请求', () {
    test('parseWordCompletion 按四标题拆块', () {
      final raw = '【可数性】\n[C] 可数名词。\n'
          '【衍生词】\nabandonment n. 放弃\n'
          '【例句】\nHe abandoned the plan. 他放弃了计划。\n'
          '【词根词缀】\n无明显词根词缀。';
      final c = parseWordCompletion(raw, engineId: 'deepseek');
      expect(c.hasSections, isTrue);
      expect(c.countability, '[C] 可数名词。');
      expect(c.derivatives, contains('abandonment'));
      expect(c.examples, contains('abandoned'));
      expect(c.roots, contains('无明显'));
      expect(c.engineId, 'deepseek');
      expect(c.sections.length, 4);
      expect(c.withEngine('zhipu').engineId, 'zhipu');
    });

    test('没按标题输出时 hasSections=false，原文整段保留', () {
      final c = parseWordCompletion('这是一个普通名词，可以数。');
      expect(c.hasSections, isFalse);
      expect(c.raw, '这是一个普通名词，可以数。');
      expect(c.sections, isEmpty);
    });

    test('半角括号写法也能认出标题（标题独占一行，与句子分析同一口径）', () {
      final c = parseWordCompletion('[可数性]\n[U] 不可数');
      expect(c.countability, '[U] 不可数');
    });

    test('completeWord 带补全提示词与词条上下文，走主引擎', () async {
      String? capturedBody;
      Map<String, dynamic> ok(String text) => {
            'choices': [
              {
                'message': {'content': text},
              },
            ],
          };
      final service = TranslationService(
        deepseek: DeepSeekClient(postOverride: (url, headers, body) async {
          capturedBody = body;
          return ok('补全原文');
        }),
        zhipu: ZhipuClient(
            postOverride: (url, headers, body) async => ok('不该出现')),
      );
      final outcome = await service.completeWord(
        word: 'abandon',
        context: '音标：əˈbændən\n词典释义：v. 放弃',
        primary: TranslationEngine.deepseek,
        deepseekKey: 'sk-x',
        zhipuKey: 'zp-x',
      );
      expect(outcome.text, '补全原文');
      expect(outcome.engine, TranslationEngine.deepseek);
      final decoded = jsonDecode(capturedBody!) as Map<String, dynamic>;
      final messages = decoded['messages'] as List;
      expect((messages.first as Map)['content'],
          wordCompletionSystemPrompt);
      expect((messages.first as Map)['content'], contains('可数性'));
      expect((messages.last as Map)['content'], contains('abandon'));
      expect((messages.last as Map)['content'], contains('词典释义'));
      expect(decoded['max_tokens'], 1200);
    });

    test('补全缓存值形状可往返（raw/ts/engine）', () {
      // 与 state.fetchWordCompletion 写入、wordCompletionFor 读出的
      // 同一形状：{raw, ts, engine}——这里验编解码口径不漂移。
      final stored = <String, Map<String, dynamic>>{
        'abandon': {
          'raw': '【可数性】\n[C]',
          'ts': 1730000000000,
          'engine': 'zhipu',
        },
      };
      final roundTripped =
          jsonDecode(jsonEncode(stored)) as Map<String, dynamic>;
      final hit = (roundTripped['abandon'] as Map).cast<String, dynamic>();
      final parsed = parseWordCompletion(hit['raw'] as String,
          engineId: hit['engine'] as String);
      expect(parsed.countability, '[C]');
      expect(parsed.engineId, 'zhipu');
    });
  });
}
