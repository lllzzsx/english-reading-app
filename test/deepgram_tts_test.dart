import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:english_reading_app/deepgram_tts.dart';
import 'package:english_reading_app/store.dart';
import 'package:english_reading_app/tts.dart';
import 'package:flutter_test/flutter_test.dart';

/// 假播放器：记录播放顺序；autoComplete=false 时播放挂起，
/// 由测试手动 complete 或 stop() 放行（与真实实现的语义一致：
/// stop 会让进行中的 playFile 完成）。
/// position/duration 可脚本化；M20 起词级进度走位置/时长流，
/// 测试用 pushPosition/pushDuration 往流里喂事件。
class FakeSpeechPlayer implements SpeechAudioPlayer {
  final List<String> played = [];
  final List<Completer<void>> _pending = [];
  bool autoComplete = true;
  bool stopCalled = false;
  final List<Duration?> positionScript = [];
  Duration? durationValue;
  final StreamController<Duration> _posCtrl =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _durCtrl =
      StreamController<Duration>.broadcast();

  @override
  Future<void> playFile(String path) async {
    played.add(path);
    if (autoComplete) return;
    final c = Completer<void>();
    _pending.add(c);
    await c.future;
  }

  /// 手动放行当前挂起的播放（模拟自然播完一片）。
  void completeCurrent() {
    final pending = [..._pending];
    _pending.clear();
    for (final c in pending) {
      if (!c.isCompleted) c.complete();
    }
  }

  @override
  Future<void> stop() async {
    stopCalled = true;
    completeCurrent();
  }

  @override
  Future<Duration?> position() async =>
      positionScript.isEmpty ? null : positionScript.removeAt(0);

  @override
  Future<Duration?> duration() async => durationValue;

  @override
  Stream<Duration> get positionStream => _posCtrl.stream;

  @override
  Stream<Duration> get durationStream => _durCtrl.stream;

  void pushPosition(Duration d) => _posCtrl.add(d);
  void pushDuration(Duration d) => _durCtrl.add(d);
}

void main() {
  group('chunkTextForSpeech（按句分片）', () {
    test('空/纯空白文本返回空列表', () {
      expect(chunkTextForSpeech(''), isEmpty);
      expect(chunkTextForSpeech('   \n '), isEmpty);
    });

    test('短文本一整片，偏移与原文对齐', () {
      const text = 'Hello world.';
      final chunks = chunkTextForSpeech(text);
      expect(chunks.length, 1);
      expect(chunks.single.text, text);
      expect(chunks.single.start, 0);
      expect(chunks.single.end, text.length);
    });

    test('多句按上限贪心打包，只在句界断开', () {
      const text = 'One. Two. Three. Four.';
      final chunks = chunkTextForSpeech(text, maxChars: 12);
      expect(chunks.map((c) => c.text).toList(), ['One. Two.', 'Three. Four.']);
      for (final c in chunks) {
        expect(text.substring(c.start, c.end), c.text);
        expect(c.text.length, lessThanOrEqualTo(12));
      }
    });

    test('小数点不算句末', () {
      const text = 'Pi is 3.14 roughly. Yes.';
      final chunks = chunkTextForSpeech(text, maxChars: 20);
      expect(chunks.map((c) => c.text).toList(),
          ['Pi is 3.14 roughly.', 'Yes.']);
    });

    test('句末引号跟句子走', () {
      const text = 'He said "Stop." Then he left.';
      final chunks = chunkTextForSpeech(text, maxChars: 16);
      expect(chunks.map((c) => c.text).toList(),
          ['He said "Stop."', 'Then he left.']);
    });

    test('换行是软句界', () {
      const text = 'Title line\nFirst sentence here.';
      final chunks = chunkTextForSpeech(text, maxChars: 20);
      expect(chunks.map((c) => c.text).toList(),
          ['Title line', 'First sentence here.']);
    });

    test('单句超限时在词界硬切，每片不超限', () {
      const text = 'aaaa bbbb cccc dddd';
      final chunks = chunkTextForSpeech(text, maxChars: 10);
      expect(chunks.map((c) => c.text).toList(), ['aaaa bbbb', 'cccc dddd']);
      for (final c in chunks) {
        expect(text.substring(c.start, c.end), c.text);
      }
    });

    test('无空格的超长句硬切在上限处，不死循环', () {
      const text = 'abcdefghijklmnop';
      final chunks = chunkTextForSpeech(text, maxChars: 5);
      expect(chunks.map((c) => c.text).toList(),
          ['abcde', 'fghij', 'klmno', 'p']);
    });

    test('长段落：每片 ≤ 上限，拼回去等于原文（单空格口径）', () {
      const text =
          'Reading is a habit. It grows slowly, but it pays off. '
          'Every day, students open a new article and meet new words. '
          'Some words are easy; others take real effort to understand.';
      final chunks = chunkTextForSpeech(text, maxChars: 60);
      expect(chunks.length, greaterThan(1));
      for (final c in chunks) {
        expect(c.text.length, lessThanOrEqualTo(60));
        expect(text.substring(c.start, c.end), c.text);
      }
      expect(chunks.map((c) => c.text).join(' '), text);
    });

    test('默认上限就是 Deepgram 的安全线', () {
      expect(deepgramMaxChunkChars, 1800);
      final chunks = chunkTextForSpeech('Word. ' * 500);
      for (final c in chunks) {
        expect(c.text.length, lessThanOrEqualTo(deepgramMaxChunkChars));
      }
    });

    test('targetChars：一片装到目标长度才收片，一片多句（M22）', () {
      // 五句各 10 字符（句界 0/11/22/33/44），目标 25：第 1 片攒到
      // 第 3 句（长 32 ≥ 25）收片，第 2 片装剩下的两句。
      const text = 'aaaaaaaaa. aaaaaaaaa. aaaaaaaaa. aaaaaaaaa. aaaaaaaaa.';
      final chunks = chunkTextForSpeech(text, targetChars: 25);
      expect(chunks.map((c) => c.text).toList(),
          ['aaaaaaaaa. aaaaaaaaa. aaaaaaaaa.', 'aaaaaaaaa. aaaaaaaaa.']);
      expect(chunks.map((c) => (c.start, c.end)).toList(),
          [(0, 32), (33, 54)]);
      for (final c in chunks) {
        expect(text.substring(c.start, c.end), c.text);
      }
    });

    test('默认目标下短段落整段一片（M22 回归：不再一句一片）', () {
      const text = 'Reading is a habit. It grows slowly. Every day counts.';
      final chunks = chunkTextForSpeech(text);
      expect(chunks.length, 1);
      expect(chunks.single.text, text);
      expect(chunks.single.start, 0);
      expect(chunks.single.end, text.length);
    });

    test('单句比目标长时自己成片；超硬上限仍在词界硬切（M22）', () {
      const text = 'aaaa bbbb. cc.';
      final chunks = chunkTextForSpeech(text, targetChars: 5);
      expect(chunks.map((c) => c.text).toList(), ['aaaa bbbb.', 'cc.']);
      const long = 'aaaa bbbb cccc dddd';
      final cut = chunkTextForSpeech(long, maxChars: 10, targetChars: 5);
      expect(cut.map((c) => c.text).toList(), ['aaaa bbbb', 'cccc dddd']);
    });
  });

  group('deepgramCacheFileName（缓存键）', () {
    test('同文本同声音同名，换文本/换声音必然不同名', () {
      final a = deepgramCacheFileName('Hello.');
      expect(a, deepgramCacheFileName('Hello.'));
      expect(a, isNot(deepgramCacheFileName('Hello!')));
      expect(a, isNot(deepgramCacheFileName('Hello.', model: 'other')));
      expect(a, endsWith('.mp3'));
    });

    test('就是 sha1(model + 换行 + 文本) 的 hex', () {
      final expected =
          '${sha1.convert(utf8.encode('$deepgramModel\nHello.'))}.mp3';
      expect(deepgramCacheFileName('Hello.'), expected);
      // 已知向量防回归：sha1 对空串的学名值（这里验拼接口径不漂移）。
      expect(sha1.convert(utf8.encode('')).toString(),
          'da39a3ee5e6b4b0d3255bfef95601890afd80709');
    });
  });

  group('buildDeepgramRequest（请求构建）', () {
    test('端点带 model 与 mp3 编码，头是 Token 口径，正文是 UTF-8 JSON', () {
      final req = buildDeepgramRequest(apiKey: 'abc123', text: 'Hello.');
      expect(req.url.host, 'api.deepgram.com');
      expect(req.url.path, '/v1/speak');
      expect(req.url.queryParameters['model'], deepgramModel);
      expect(req.url.queryParameters['encoding'], 'mp3');
      expect(req.headers['Authorization'], 'Token abc123');
      final body = req.body;
      expect(body, '{"text":"Hello."}');
    });

    test('Key 里混进的空白/不可见字符被清掉，不许炸请求头', () {
      final req = buildDeepgramRequest(apiKey: ' ab c\n123 ', text: 'Hi.');
      expect(req.headers['Authorization'], 'Token abc123');
    });
  });

  group('DeepgramTtsService（假网络 + 假播放器）', () {
    late Directory tmp;
    late FakeSpeechPlayer player;
    var fetchCount = 0;
    var fetchFails = false;
    final fetchedTexts = <String>[];

    DeepgramTtsService makeService({String key = 'test-key', int max = 1800}) {
      return DeepgramTtsService(
        keyProvider: () => key,
        player: player,
        cacheDirOverride: () async => tmp,
        maxChunkChars: max,
        fetchOverride: (url, headers, bodyBytes) async {
          fetchCount++;
          if (fetchFails) throw const DeepgramTtsException('boom');
          fetchedTexts.add(utf8.decode(bodyBytes));
          return <int>[1, 2, 3, 4];
        },
      );
    }

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('dg_tts_test');
      player = FakeSpeechPlayer();
      fetchCount = 0;
      fetchFails = false;
      fetchedTexts.clear();
    });

    tearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    test('没填 Key 时整条路不存在：speak/speakWord 直接 false，不发请求', () async {
      final svc = makeService(key: '  ');
      expect(svc.isConfigured, isFalse);
      expect(await svc.speak('Hello.'), isFalse);
      expect(await svc.speakWord('hello'), isFalse);
      expect(fetchCount, 0);
      expect(player.played, isEmpty);
    });

    test('speak 多句打包逐片播放并回调片偏移；同文本第二次全命中缓存（M22）',
        () async {
      final svc = makeService(max: 12);
      final ranges = <(int, int)>[];
      final ok = await svc.speak('One. Two. Three. Four.',
          onChunkStart: (s, e) => ranges.add((s, e)));
      expect(ok, isTrue);
      // 硬上限 12 之内贪心打包：两句一片、两片播完（不再逐句合成）。
      expect(player.played.length, 2);
      expect(ranges, [(0, 9), (10, 22)]);
      expect(fetchCount, 2);

      player.played.clear();
      final ok2 = await svc.speak('One. Two. Three. Four.');
      expect(ok2, isTrue);
      expect(player.played.length, 2);
      expect(fetchCount, 2, reason: '缓存命中后不许再发请求');
    });

    test('缓存文件真的落盘且文件名是 sha1 口径', () async {
      final svc = makeService();
      expect(await svc.speak('Hello world.'), isTrue);
      // 缓存目录是注入目录下的 deepgram_tts 子目录（见服务实现）。
      final expected = File(
          '${tmp.path}/deepgram_tts/${deepgramCacheFileName('Hello world.')}');
      expect(await expected.exists(), isTrue);
      expect(await expected.length(), 4);
      expect(player.played.single, expected.path);
    });

    test('合成失败返回 false 且不播放（调用方据此回退系统 TTS）', () async {
      fetchFails = true;
      final svc = makeService();
      expect(await svc.speak('Hello world.'), isFalse);
      expect(player.played, isEmpty);
    });

    test('stop 打断进行中的朗读：speak 以接管成立（true）收手，不再播后续片', () async {
      player.autoComplete = false;
      final svc = makeService(max: 12);
      final future = svc.speak('One. Two. Three. Four. Five. Six.');
      // 等第一片真的开始播（中间隔着真实的缓存文件 IO，轮询等它）。
      for (var i = 0; i < 200 && player.played.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(player.played.length, 1);
      await svc.stop();
      final ok = await future;
      expect(ok, isTrue);
      expect(player.played.length, 1, reason: '打断后不许再播下一片');
    });

    test('speakWord：成功 true 并播放；失败 false', () async {
      final svc = makeService();
      expect(await svc.speakWord('habit'), isTrue);
      expect(player.played.length, 1);
      fetchFails = true;
      expect(await svc.speakWord('resilience'), isFalse);
    });

    test('空文本 speak 返回 false', () async {
      final svc = makeService();
      expect(await svc.speak('   '), isFalse);
      expect(fetchCount, 0);
    });
  });

  group('TtsService 路由（Deepgram 优先，失败回退系统 TTS）', () {
    late Directory tmp;
    late FakeSpeechPlayer player;
    var fetchFails = false;
    final nativeCalls = <String>[];

    TtsService makeTts() => TtsService(invokeOverride: (m, args) async {
          nativeCalls.add(m);
          return true;
        });

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('dg_route_test');
      player = FakeSpeechPlayer();
      fetchFails = false;
      nativeCalls.clear();
      TtsService.deepgram = DeepgramTtsService(
        keyProvider: () => 'test-key',
        player: player,
        cacheDirOverride: () async => tmp,
        fetchOverride: (url, headers, bodyBytes) async {
          if (fetchFails) throw const DeepgramTtsException('boom');
          return <int>[9, 9, 9];
        },
      );
    });

    tearDown(() async {
      TtsService.deepgram = null;
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    test('speak 走 Deepgram：不碰原生通道，done 照常回传；句范围走 '
        'onSegmentStart（M18 浅高亮，M22 起为句级估算），词范围走 '
        'onRangeStart（深高亮）', () async {
      final svc = makeTts();
      String? doneId;
      final segments = <(int, int)>[];
      final ranges = <(int, int)>[];
      svc.onUtteranceDone = (id) => doneId = id;
      svc.onSegmentStart = (id, s, e) => segments.add((s, e));
      svc.onRangeStart = (id, s, e) => ranges.add((s, e));
      final ok = await svc.speak('utt-1', 'Hello world.');
      expect(ok, isTrue);
      expect(nativeCalls, isEmpty);
      expect(player.played.length, 1);
      expect(doneId, 'utt-1');
      expect(segments, [(0, 12)]);
      // 片头词级估算先点亮第一个词（假播放器无时长，后续不推进）。
      expect(ranges, [(0, 5)]);
    });

    test('Deepgram 失败时 speak 安静回退原生 speak', () async {
      fetchFails = true;
      final svc = makeTts();
      final ok = await svc.speak('utt-2', 'Hello world.');
      expect(ok, isTrue);
      expect(nativeCalls, ['speak']);
    });

    test('speakWord 走 Deepgram；失败回退原生 speakWord', () async {
      final svc = makeTts();
      expect(await svc.speakWord('habit', american: true), isTrue);
      expect(nativeCalls, isEmpty);
      fetchFails = true;
      expect(await svc.speakWord('resilience', american: true), isTrue);
      expect(nativeCalls, ['speakWord']);
    });

    test('Deepgram 启用时 isAvailable 直接 true（不依赖系统引擎）', () async {
      final svc = TtsService(invokeOverride: (m, args) async => false);
      expect(await svc.isAvailable(), isTrue);
    });

    test('stop 同时停 Deepgram 播放器与原生通道', () async {
      final svc = makeTts();
      await svc.stop();
      expect(player.stopCalled, isTrue);
      expect(nativeCalls, ['stop']);
    });

    test('暂停打断 Deepgram 朗读时不许补发 onUtteranceDone（M20 回归：'
        '补发会被朗读页误判成读完、自动跳段接着播）', () async {
      player.autoComplete = false;
      final svc = makeTts();
      var doneCount = 0;
      svc.onUtteranceDone = (_) => doneCount++;
      final speakFuture = svc.speak('utt-pause', 'Hello world.');
      // 等第一句真的开始播（中间隔着真实的缓存文件 IO，轮询等它）。
      for (var i = 0; i < 200 && player.played.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(player.played.length, 1);
      await svc.stop();
      expect(await speakFuture, isTrue,
          reason: '被打断仍算 Deepgram 接管成立，不许回退系统 TTS 重读');
      expect(doneCount, 0, reason: '被停掉的朗读不许冒充读完');
    });

    test('Deepgram 自然读完照常发 onUtteranceDone（推进靠它）', () async {
      final svc = makeTts();
      String? doneId;
      svc.onUtteranceDone = (id) => doneId = id;
      expect(await svc.speak('utt-done', 'Hello world.'), isTrue);
      expect(doneId, 'utt-done');
    });
  });

  group('AppStore 的 Deepgram Key 存取', () {
    test('默认空；保存后读得回（与翻译 Key 同一条本地存储）', () async {
      final tmp = await Directory.systemTemp.createTemp('dg_store_test');
      try {
        final store = AppStore.forTest(File('${tmp.path}/state.json'));
        expect(store.deepgramApiKey, '');
        await store.saveDeepgramApiKey('dg-key-1');
        expect(store.deepgramApiKey, 'dg-key-1');
      } finally {
        await tmp.delete(recursive: true);
      }
    });
  });
}
