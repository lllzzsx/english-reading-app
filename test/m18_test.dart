import 'dart:async';
import 'dart:convert' show jsonDecode, jsonEncode, utf8;
import 'dart:io';

import 'package:english_reading_app/cloud_sync.dart';
import 'package:english_reading_app/deepgram_tts.dart';
import 'package:english_reading_app/sentence.dart';
import 'package:english_reading_app/tts.dart';
import 'package:flutter_test/flutter_test.dart';

/// M18 测试：云端同步（LWW 裁决 / 请求构建 / 加密信封 / 假客户端）、
/// 中转朗读（路由与缓存）、词级时长估算、选句高亮的整片连续覆盖。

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

  @override
  Future<void> stop() async {
    stopCalled = true;
    final pending = [..._pending];
    _pending.clear();
    for (final c in pending) {
      if (!c.isCompleted) c.complete();
    }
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
  group('decideSync（last-write-wins 裁决）', () {
    test('云端更新 -> 用云端', () {
      expect(
        decideSync(localUpdatedAt: 100, remoteUpdatedAt: 200, hasRemoteBlob: true),
        SyncDecision.applyRemote,
      );
    });

    test('本地更新 -> 推本地', () {
      expect(
        decideSync(localUpdatedAt: 300, remoteUpdatedAt: 200, hasRemoteBlob: true),
        SyncDecision.pushLocal,
      );
    });

    test('一样新且云端有数据 -> 已同步', () {
      expect(
        decideSync(localUpdatedAt: 200, remoteUpdatedAt: 200, hasRemoteBlob: true),
        SyncDecision.inSync,
      );
    });

    test('云端没数据但本地有 -> 首推本地', () {
      expect(
        decideSync(localUpdatedAt: 200, remoteUpdatedAt: 0, hasRemoteBlob: false),
        SyncDecision.pushLocal,
      );
    });

    test('两边都空 -> 已同步（无事可做）', () {
      expect(
        decideSync(localUpdatedAt: 0, remoteUpdatedAt: 0, hasRemoteBlob: false),
        SyncDecision.inSync,
      );
    });

    test('云端有旧 blob、本地从没改过 -> 用云端（新设备恢复）', () {
      expect(
        decideSync(localUpdatedAt: 0, remoteUpdatedAt: 50, hasRemoteBlob: true),
        SyncDecision.applyRemote,
      );
    });
  });

  group('云端请求构建（纯函数）', () {
    test('auth：POST /auth，正文含用户名密码，无 Bearer', () {
      final req = buildAuthRequest('http://h:25977/', 'alice', 'pw-1');
      expect(req.method, 'POST');
      expect(req.url.toString(), 'http://h:25977/auth');
      expect(req.headers.containsKey('Authorization'), isFalse);
      final body = jsonDecode(req.body) as Map;
      expect(body['username'], 'alice');
      expect(body['password'], 'pw-1');
    });

    test('fetchSync：GET /sync 带 Bearer', () {
      final req = buildFetchSyncRequest('http://h:25977', 'tok123');
      expect(req.method, 'GET');
      expect(req.url.path, '/sync');
      expect(req.headers['Authorization'], 'Bearer tok123');
    });

    test('pushSync：PUT /sync 带 blob 与 updated_at', () {
      final req = buildPushSyncRequest('http://h:25977', 'tok123', 'CIPHER', 42);
      expect(req.method, 'PUT');
      expect(req.headers['Authorization'], 'Bearer tok123');
      final body = jsonDecode(req.body) as Map;
      expect(body['blob'], 'CIPHER');
      expect(body['updated_at'], 42);
    });

    test('relayTts：POST /tts，Key 只在 X-Deepgram-Key 头里', () {
      final req = buildRelayTtsRequest('http://h:25977', 'tok123', 'DGKEY', 'Hi.');
      expect(req.method, 'POST');
      expect(req.url.path, '/tts');
      expect(req.headers['Authorization'], 'Bearer tok123');
      expect(req.headers['X-Deepgram-Key'], 'DGKEY');
      final body = jsonDecode(req.body) as Map;
      expect(body['text'], 'Hi.');
      expect(req.body.contains('DGKEY'), isFalse,
          reason: 'Key 不许进正文（正文会被服务器记日志的风险面更大）');
    });
  });

  group('SyncCrypto（密码派生 + AES-GCM 信封）', () {
    final payload = <String, dynamic>{
      'settings': {'deepgram_api_key': 'SECRET-KEY', 'tts_rate': 1.0},
      'favourites': {'words': [], 'articles': ['a1'], 'sentences': []},
    };

    test('同密码往返：解回来的 payload 与原文一致', () async {
      final salt = SyncCrypto.newSalt();
      final key = await SyncCrypto.deriveKeyBytes('pw-correct', salt);
      final envelope = await SyncCrypto.encryptBytes(key, salt, payload);
      expect(envelope.contains('SECRET-KEY'), isFalse,
          reason: '信封里不许有明文 Key');
      final back = await SyncCrypto.decryptBytes(key, envelope);
      expect(back, payload);
    });

    test('信封里的盐能取出来（登录流程靠它重派生）', () async {
      final salt = SyncCrypto.newSalt();
      final key = await SyncCrypto.deriveKeyBytes('pw', salt);
      final envelope = await SyncCrypto.encryptBytes(key, salt, payload);
      expect(SyncCrypto.envelopeSalt(envelope), salt);
      expect(SyncCrypto.envelopeSalt('not json'), isNull);
    });

    test('错密码派生的密钥解不开（登录数据错误路径）', () async {
      final salt = SyncCrypto.newSalt();
      final key = await SyncCrypto.deriveKeyBytes('pw-correct', salt);
      final envelope = await SyncCrypto.encryptBytes(key, salt, payload);
      final wrongKey = await SyncCrypto.deriveKeyBytes('pw-WRONG', salt);
      await expectLater(
        SyncCrypto.decryptBytes(wrongKey, envelope),
        throwsA(isA<SyncDecryptException>()),
      );
    });

    test('密文被篡改解不开（GCM 校验）', () async {
      final salt = SyncCrypto.newSalt();
      final key = await SyncCrypto.deriveKeyBytes('pw', salt);
      final envelope = await SyncCrypto.encryptBytes(key, salt, payload);
      final env = jsonDecode(envelope) as Map<String, dynamic>;
      final data = env['data'] as String;
      env['data'] = (data[0] == 'A' ? 'B' : 'A') + data.substring(1);
      await expectLater(
        SyncCrypto.decryptBytes(key, jsonEncode(env)),
        throwsA(isA<SyncDecryptException>()),
      );
    });
  });

  group('CloudClient（假 HTTP 层）', () {
    CloudHttpOverride fakeServer({
      required Map<String, CloudHttpResponse Function(CloudHttpRequest)> routes,
      List<CloudHttpRequest>? log,
    }) {
      return (req) async {
        log?.add(req);
        final handler = routes['${req.method} ${req.url.path}'];
        if (handler == null) return CloudHttpResponse(404, utf8.encode('{}'));
        return handler(req);
      };
    }

    test('auth 成功返回令牌；401 抛 CloudException(401)', () async {
      final ok = CloudClient(
        baseUrl: 'http://h:25977',
        httpOverride: fakeServer(routes: {
          'POST /auth': (req) =>
              CloudHttpResponse(200, utf8.encode('{"token":"tok-abc"}')),
        }),
      );
      expect(await ok.auth('alice', 'pw'), 'tok-abc');

      final bad = CloudClient(
        baseUrl: 'http://h:25977',
        httpOverride: fakeServer(routes: {
          'POST /auth': (req) => CloudHttpResponse(401, utf8.encode('{}')),
        }),
      );
      await expectLater(
        bad.auth('alice', 'wrong'),
        throwsA(isA<CloudException>()
            .having((e) => e.statusCode, 'statusCode', 401)),
      );
    });

    test('fetchSync 解析 blob/updated_at；pushSync 返回服务器裁决值', () async {
      final log = <CloudHttpRequest>[];
      final client = CloudClient(
        baseUrl: 'http://h:25977',
        token: 'tok',
        httpOverride: fakeServer(
          log: log,
          routes: {
            'GET /sync': (req) => CloudHttpResponse(
                200, utf8.encode('{"blob":"CIPHER","updated_at":777}')),
            'PUT /sync': (req) =>
                CloudHttpResponse(200, utf8.encode('{"updated_at":900}')),
          },
        ),
      );
      final got = await client.fetchSync();
      expect(got.blob, 'CIPHER');
      expect(got.updatedAt, 777);
      expect(await client.pushSync('CIPHER2', 800), 900,
          reason: '服务器 LWW 拒收时返回的是它存着的更新戳');
      expect(log.first.headers['Authorization'], 'Bearer tok');
    });

    test('fetchTtsAudio 成功返回字节并带上 Key 头；失败抛错', () async {
      final log = <CloudHttpRequest>[];
      final client = CloudClient(
        baseUrl: 'http://h:25977',
        token: 'tok',
        httpOverride: fakeServer(
          log: log,
          routes: {
            'POST /tts': (req) => const CloudHttpResponse(200, [9, 8, 7]),
          },
        ),
      );
      expect(await client.fetchTtsAudio('Hello.', 'DGKEY'), [9, 8, 7]);
      expect(log.single.headers['X-Deepgram-Key'], 'DGKEY');

      final failing = CloudClient(
        baseUrl: 'http://h:25977',
        token: 'tok',
        httpOverride: fakeServer(routes: {
          'POST /tts': (req) => CloudHttpResponse(401, utf8.encode('{}')),
        }),
      );
      await expectLater(
        failing.fetchTtsAudio('Hello.', 'BAD'),
        throwsA(isA<CloudException>()),
      );
    });
  });

  group('中转朗读（DeepgramTtsService.relayFetch）', () {
    late Directory tmp;
    late FakeSpeechPlayer player;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('m18_relay_test');
      player = FakeSpeechPlayer();
    });

    tearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    DeepgramTtsService makeService({
      String key = '',
      Future<List<int>> Function(String text)? relay,
      void Function()? onDirectFetch,
    }) {
      final svc = DeepgramTtsService(
        keyProvider: () => key,
        player: player,
        cacheDirOverride: () async => tmp,
        fetchOverride: (url, headers, bodyBytes) async {
          onDirectFetch?.call();
          return <int>[5, 5, 5];
        },
      );
      svc.relayFetch = relay;
      return svc;
    }

    test('只挂中转（没本地 Key）也算已配置，音频走中转不走直连', () async {
      var relayCalls = 0;
      var directCalls = 0;
      final svc = makeService(
        relay: (text) async {
          relayCalls++;
          return <int>[1, 2, 3];
        },
        onDirectFetch: () => directCalls++,
      );
      expect(svc.isConfigured, isTrue);
      expect(await svc.speak('Hello world.'), isTrue);
      expect(relayCalls, 1);
      expect(directCalls, 0);
      expect(player.played.length, 1);
    });

    test('中转音频落盘缓存与直连共用同一 sha1 文件名', () async {
      final svc = makeService(relay: (text) async => <int>[7, 7]);
      expect(await svc.speak('Cache me.'), isTrue);
      final expected =
          File('${tmp.path}/deepgram_tts/${deepgramCacheFileName('Cache me.')}');
      expect(await expected.exists(), isTrue);
      expect(await expected.readAsBytes(), [7, 7]);
    });

    test('中转失败落回直连 Deepgram（填了 Key 时）', () async {
      var directCalls = 0;
      final svc = makeService(
        key: 'local-key',
        relay: (text) async => throw Exception('relay down'),
        onDirectFetch: () => directCalls++,
      );
      expect(await svc.speak('Fallback please.'), isTrue);
      expect(directCalls, 1);
    });

    test('中转失败且没本地 Key：整段回退（speak 返回 false）', () async {
      final svc = makeService(
        relay: (text) async => throw Exception('relay down'),
      );
      expect(await svc.speak('No way.'), isFalse);
      expect(player.played, isEmpty);
    });

    test('词级进度：位置流驱动按时长估算推进深高亮词范围（M20）', () async {
      player.autoComplete = false;
      player.durationValue = const Duration(seconds: 10);
      final svc = makeService(relay: (text) async => <int>[1]);
      final words = <(int, int)>[];
      final done = svc.speak(
        'aaaa bbbb cccc dddd eeee',
        onWordRange: (s, e) => words.add((s, e)),
      );
      // 等第一句真的开始播。
      for (var i = 0; i < 200 && player.played.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(player.played.length, 1);
      // 片头先报第一个词（位置确定，与时长无关）。
      expect(words.first, (0, 4));
      // 五词权重各 5、总 25：50% 落第三词，90% 落第五词；
      // 插值只会把位置往前推一点点，不许越过这两个落点。
      player.pushPosition(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(words, contains((10, 14)));
      player.pushPosition(const Duration(seconds: 9));
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await svc.stop();
      expect(await done, isTrue);
      expect(words.last, (20, 24));
      // 全程单调不倒退（迟到/乱序的旧位置不许把高亮拽回去）。
      for (var i = 1; i < words.length; i++) {
        expect(words[i].$1, greaterThanOrEqualTo(words[i - 1].$1));
      }
    });
  });

  group('estimateWordRangeAt（词级时长估算）', () {
    const text = 'aaaa bbbb cccc dddd';

    test('词跨度按非空白串切分', () {
      expect(speechWordSpans(text), [(0, 4), (5, 9), (10, 14), (15, 19)]);
      expect(speechWordSpans('   '), isEmpty);
    });

    test('0% 是第一个词，100% 是最后一个词', () {
      expect(
        estimateWordRangeAt(text,
            elapsed: Duration.zero, total: const Duration(seconds: 4)),
        (0, 4),
      );
      expect(
        estimateWordRangeAt(text,
            elapsed: const Duration(seconds: 4),
            total: const Duration(seconds: 4)),
        (15, 19),
      );
    });

    test('按字符份额落词：50% 落在第三个词', () {
      // 每词权重 5（4 字母 + 1 空格份额），总 20；50% = 10，
      // 累计 5、10 都不大于它，落到第三个词。
      expect(
        estimateWordRangeAt(text,
            elapsed: const Duration(seconds: 2),
            total: const Duration(seconds: 4)),
        (10, 14),
      );
    });

    test('长词占的份额更大', () {
      const t2 = 'a bbbbbbbbbb'; // 权重 2 与 11，总 13
      // 30% -> 3.9，越过第一个词（2），落在长词上。
      expect(
        estimateWordRangeAt(t2,
            elapsed: const Duration(seconds: 3),
            total: const Duration(seconds: 10)),
        (2, 12),
      );
    });

    test('逗号停顿计入权重：逗号前的词占时更久（M20）', () {
      // 'go,' 权重 = 3 词长 + 1 词间拍 + 3 逗号停顿 = 7；
      // 'stop' 5、'now' 4，总 16。40% -> 6.4 仍在第一个词里
      // （纯词长口径下 40% 早已落到 stop 上）。
      const t3 = 'go, stop now';
      expect(speechWordWeights(t3), [(0, 3, 7.0), (4, 8, 5.0), (9, 12, 4.0)]);
      expect(
        estimateWordRangeAt(t3,
            elapsed: const Duration(seconds: 4),
            total: const Duration(seconds: 10)),
        (0, 3),
      );
    });

    test('句末停顿计入权重：句号前的词占时最久（M20）', () {
      // 'End.' 权重 = 4 + 1 + 6 = 11；'Go' 3、'on' 3、'now' 4，总 21。
      // 50% -> 10.5 仍在 'End.'；60% -> 12.6 越过它落到 'Go'。
      const t4 = 'End. Go on now';
      expect(speechPauseWeight('End.'), 6.0);
      expect(speechPauseWeight('go,'), 3.0);
      expect(speechPauseWeight('plain'), 0.0);
      expect(
        estimateWordRangeAt(t4,
            elapsed: const Duration(seconds: 5),
            total: const Duration(seconds: 10)),
        (0, 4),
      );
      expect(
        estimateWordRangeAt(t4,
            elapsed: const Duration(seconds: 6),
            total: const Duration(seconds: 10)),
        (5, 7),
      );
    });

    test('收尾引号先剥掉再看标点："Stop." 按句末算（M20）', () {
      expect(speechPauseWeight('"Stop."'), 6.0);
      expect(speechPauseWeight('(wait,)'), 3.0);
      expect(speechPauseWeight('”'), 0.0);
    });

    test('elapsed 超过 total 夹在末词，永不跑出本片（M20）', () {
      expect(
        estimateWordRangeAt(text,
            elapsed: const Duration(seconds: 9),
            total: const Duration(seconds: 4)),
        (15, 19),
      );
    });

    test('时长不可用返回 null（调用方降级只亮分片）', () {
      expect(
        estimateWordRangeAt(text,
            elapsed: const Duration(seconds: 1), total: null),
        isNull,
      );
      expect(
        estimateWordRangeAt(text,
            elapsed: const Duration(seconds: 1), total: Duration.zero),
        isNull,
      );
      expect(
        estimateWordRangeAt('   ',
            elapsed: const Duration(seconds: 1),
            total: const Duration(seconds: 4)),
        isNull,
      );
    });
  });

  group('wordRangeToCharRange（选句高亮整片覆盖）', () {
    test('范围覆盖词间空格与句末标点，不吞后面的空格', () {
      const text = 'He said stop. Then left.';
      final tokens = tokenizeParagraph(text);
      final ordinals = wordOrdinalsOf(tokens);
      // 选第一句的三个词（He/said/stop.）：字符范围应从 H 到句号。
      final range = wordRangeToCharRange(tokens, ordinals, const WordRange(0, 2));
      expect(range, isNotNull);
      expect(text.substring(range!.$1, range.$2), 'He said stop.');
    });

    test('句中选段：覆盖内部空格，两端不外扩', () {
      const text = 'alpha beta gamma delta';
      final tokens = tokenizeParagraph(text);
      final ordinals = wordOrdinalsOf(tokens);
      final range = wordRangeToCharRange(tokens, ordinals, const WordRange(1, 2));
      expect(text.substring(range!.$1, range.$2), 'beta gamma');
    });

    test('没有词的范围返回 null', () {
      final tokens = tokenizeParagraph('...');
      final ordinals = wordOrdinalsOf(tokens);
      expect(wordRangeToCharRange(tokens, ordinals, const WordRange(0, 0)),
          isNull);
    });
  });

  group('TtsService 路由（M18：中转也算 Deepgram 路）', () {
    test('只挂中转时 isAvailable 为真', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final tmp = await Directory.systemTemp.createTemp('m18_route_test');
      try {
        final player = FakeSpeechPlayer();
        final svc = DeepgramTtsService(
          keyProvider: () => '',
          player: player,
          cacheDirOverride: () async => tmp,
          fetchOverride: (url, headers, bodyBytes) async => <int>[1],
        );
        svc.relayFetch = (text) async => <int>[2, 2];
        TtsService.deepgram = svc;
        expect(await TtsService().isAvailable(), isTrue);
      } finally {
        TtsService.deepgram = null;
        if (await tmp.exists()) await tmp.delete(recursive: true);
      }
    });
  });
}
