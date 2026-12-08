import 'dart:async';
import 'dart:convert' show jsonDecode, utf8;
import 'dart:io';

import 'package:english_reading_app/deepgram_tts.dart';
import 'package:flutter_test/flutter_test.dart';

/// M22 测试：合成粒度与高亮计时解耦的两块新逻辑——
/// 1) 两级时间轴（SpeechTimeline）：句窗口按句权重份额切分整片
///    时长、词窗口只在所属句窗口内分配，估算误差关在句内；
/// 2) 整篇预缓存（precacheTexts）：按播放顺序逐片备齐、换会话/
///    取消后旧队列作废、失败不冒泡。

class FakeSpeechPlayer implements SpeechAudioPlayer {
  final List<String> played = [];

  @override
  Future<void> playFile(String path) async {
    played.add(path);
  }

  @override
  Future<void> stop() async {}

  @override
  Future<Duration?> position() async => null;

  @override
  Future<Duration?> duration() async => null;

  @override
  Stream<Duration> get positionStream => const Stream.empty();

  @override
  Stream<Duration> get durationStream => const Stream.empty();
}

Future<void> _until(bool Function() cond, {int tries = 300}) async {
  for (var i = 0; i < tries && !cond(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(cond(), isTrue, reason: '等待条件超时');
}

void main() {
  group('SpeechTimeline（两级时间轴）', () {
    // 句权重：S1 = 8+3+2+13 = 26，S2 = 3+6+14 = 23，S3 = 6+4+14 = 24，
    // 总 73。总时长取 7300ms 时句窗口恰为 [0,2600) [2600,4900) [4900,7300)。
    const para = 'Reading is a habit. It grows slowly. Every day counts.';
    const total = Duration(milliseconds: 7300);
    final tl = SpeechTimeline(para);

    test('句权重与句界口径对齐', () {
      expect(tl.sentenceSpans, [(0, 19), (20, 36), (37, 54)]);
      expect(tl.sentenceWeights, [26.0, 23.0, 24.0]);
      expect(tl.totalWeight, 73.0);
    });

    test('中段句的估算起点 == 其权重份额（第一级分配）', () {
      // 第二句起点 = 26/73 的总时长 = 2600ms：之前属第一句末词，
      // 过点后切到第二句且落在它的第一个词上（取样点离边界
      // ±50ms，避开浮点恰界；份额由窗口宽度本身钉死）。
      expect(tl.locate(const Duration(milliseconds: 2550), total),
          ((13, 19), (0, 19)));
      expect(tl.locate(const Duration(milliseconds: 2650), total),
          ((20, 22), (20, 36)));
      // 第三句起点 = 49/73 = 4900ms。
      expect(tl.locate(const Duration(milliseconds: 4850), total),
          ((29, 36), (20, 36)));
      expect(tl.locate(const Duration(milliseconds: 4950), total),
          ((37, 42), (37, 54)));
    });

    test('句内按词权重落词（第二级分配）', () {
      // 第一句窗口 [0,2600)：1000ms 处句内目标权重 10，
      // Reading 累计 8 不够、is 累计 11 落入 -> is (8,10)。
      expect(tl.locate(const Duration(milliseconds: 1000), total),
          ((8, 10), (0, 19)));
      // 第二句窗口 [2600,4900)：3750ms 处句内目标权重 11.5，
      // It 累计 3、grows 累计 9、slowly. 累计 23 -> slowly. (29,36)。
      expect(tl.locate(const Duration(milliseconds: 3750), total),
          ((29, 36), (20, 36)));
    });

    test('全程扫描：词窗 ⊆ 句窗、句序与词序都单调、首尾夹紧', () {
      var lastSentence = -1;
      var lastWordStart = -1;
      for (var ms = 0; ms <= 7300; ms += 100) {
        final loc = tl.locate(Duration(milliseconds: ms), total)!;
        final (word, sentence) = loc;
        expect(word.$1, greaterThanOrEqualTo(sentence.$1),
            reason: '$ms ms 处词窗越出句窗左界');
        expect(word.$2, lessThanOrEqualTo(sentence.$2),
            reason: '$ms ms 处词窗越出句窗右界');
        final si = tl.sentenceSpans.indexOf(sentence);
        expect(si, greaterThanOrEqualTo(lastSentence),
            reason: '$ms ms 处句子倒退');
        expect(word.$1, greaterThanOrEqualTo(lastWordStart),
            reason: '$ms ms 处词倒退');
        lastSentence = si;
        lastWordStart = word.$1;
      }
      expect(tl.locate(Duration.zero, total), ((0, 7), (0, 19)));
      expect(tl.locate(total, total), ((47, 54), (37, 54)));
      // 超过总时长夹在末句末词，永不跑出本片。
      expect(tl.locate(const Duration(seconds: 30), total),
          ((47, 54), (37, 54)));
    });

    test('时长不可用/无词返回 null；estimateWordRangeAt 走同一套两级分配',
        () {
      expect(tl.locate(const Duration(seconds: 1), null), isNull);
      expect(tl.locate(const Duration(seconds: 1), Duration.zero), isNull);
      expect(SpeechTimeline('   ').locate(const Duration(seconds: 1), total),
          isNull);
      // 中段句首词：单层摊时长在这里会偏到第一句末尾，两级口径
      // 精确落在第二句第一个词——解耦的核心收益。
      expect(
        estimateWordRangeAt(para,
            elapsed: const Duration(milliseconds: 2650), total: total),
        (20, 22),
      );
    });
  });

  group('precacheTexts（整篇预缓存）', () {
    late Directory tmp;
    late FakeSpeechPlayer player;
    final fetchedTexts = <String>[];
    var fetchCount = 0;
    var fetchFails = false;
    Completer<List<int>>? firstFetchGate;

    DeepgramTtsService makeService({int max = 1800}) {
      return DeepgramTtsService(
        keyProvider: () => 'test-key',
        player: player,
        cacheDirOverride: () async => tmp,
        maxChunkChars: max,
        fetchOverride: (url, headers, bodyBytes) async {
          fetchCount++;
          final body = jsonDecode(utf8.decode(bodyBytes)) as Map;
          fetchedTexts.add(body['text'] as String);
          final gate = firstFetchGate;
          if (gate != null) {
            firstFetchGate = null;
            return gate.future;
          }
          if (fetchFails) throw const DeepgramTtsException('boom');
          return <int>[1, 2, 3];
        },
      );
    }

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('m22_precache_test');
      player = FakeSpeechPlayer();
      fetchedTexts.clear();
      fetchCount = 0;
      fetchFails = false;
      firstFetchGate = null;
    });

    tearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    test('按播放顺序备齐全部段落的全部分片，备完后播放零请求', () async {
      final svc = makeService();
      svc.precacheTexts(['One. Two. Three.', 'Four. Five. Six.']);
      await _until(() => fetchedTexts.length == 2);
      expect(fetchedTexts, ['One. Two. Three.', 'Four. Five. Six.'],
          reason: '逐段逐片、顺序与播放顺序一致');
      // 备好的正是播放要查的缓存：开口播第一段不再发请求。
      expect(await svc.speak('One. Two. Three.'), isTrue);
      expect(player.played.length, 1);
      expect(fetchCount, 2, reason: '预缓存命中后播放不许再发请求');
    });

    test('多片段落按片序备齐（分片口径与播放一致）', () async {
      final svc = makeService(max: 12);
      svc.precacheTexts(['One. Two. Three. Four.']);
      await _until(() => fetchedTexts.length == 2);
      expect(fetchedTexts, ['One. Two.', 'Three. Four.']);
    });

    test('cancelPrecache 作废队列：在飞片写完后不再取下一片', () async {
      final svc = makeService(max: 12);
      final gate = Completer<List<int>>();
      firstFetchGate = gate;
      svc.precacheTexts(['One. Two. Three. Four. Five. Six.']);
      await _until(() => fetchCount == 1); // 第一片在飞（被闸门挡住）
      svc.cancelPrecache();
      gate.complete(<int>[7]); // 放行在飞片：允许它写完落盘
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(fetchCount, 1, reason: '取消后不许再取后续片');
      // 在飞片确实落了盘：单独播它零请求（后面两片并没被备）。
      expect(await svc.speak('One. Two.'), isTrue);
      expect(fetchCount, 1);
    });

    test('新一轮 precacheTexts 接管：旧队列剩余片不再备', () async {
      final svc = makeService(max: 12);
      final gate = Completer<List<int>>();
      firstFetchGate = gate;
      svc.precacheTexts(['One. Two. Three. Four. Five. Six.']);
      await _until(() => fetchCount == 1);
      // 换会话：新队列接管，旧队列作废。
      svc.precacheTexts(['New.']);
      await _until(() => fetchedTexts.contains('New.'));
      gate.complete(<int>[7]);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(fetchedTexts, ['One. Two.', 'New.'],
          reason: '旧队列的第二、三片不许再被取');
    });

    test('预缓存失败不冒泡：播到时现取现合成照常', () async {
      final svc = makeService();
      fetchFails = true;
      svc.precacheTexts(['Hello world.']);
      await _until(() => fetchCount == 1);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      fetchFails = false;
      expect(await svc.speak('Hello world.'), isTrue);
      expect(player.played.length, 1);
      expect(fetchCount, 2, reason: '预缓存没备上的片，播放时重新取');
    });
  });
}
