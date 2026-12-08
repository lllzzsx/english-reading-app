import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:english_reading_app/deepgram_tts.dart';
import 'package:flutter_test/flutter_test.dart';

/// M20 测试：朗读事故修复的端到端映射钉死——多句段落经
/// DeepgramTtsService（一句一片）朗读时，分片偏移必须与句界
/// 完全一致，词级深高亮的全局字符范围必须落在「当前句」内、
/// 单调不倒退、最后一句的末词正好收在段尾。这是主人反馈
/// 「单词高亮有时候和声音不符」的回归防线：映射错位一格，
/// 这里就会红。

class FakeSpeechPlayer implements SpeechAudioPlayer {
  final List<String> played = [];
  final List<Completer<void>> _pending = [];
  bool stopCalled = false;
  Duration? durationValue;
  final StreamController<Duration> _posCtrl =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _durCtrl =
      StreamController<Duration>.broadcast();

  @override
  Future<void> playFile(String path) async {
    played.add(path);
    final c = Completer<void>();
    _pending.add(c);
    await c.future;
  }

  /// 手动放行当前挂起的播放（模拟这一句自然播完）。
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
  Future<Duration?> position() async => null;

  @override
  Future<Duration?> duration() async => durationValue;

  @override
  Stream<Duration> get positionStream => _posCtrl.stream;

  @override
  Stream<Duration> get durationStream => _durCtrl.stream;

  void pushPosition(Duration d) => _posCtrl.add(d);
  void pushDuration(Duration d) => _durCtrl.add(d);
}

Future<void> _until(bool Function() cond, {int tries = 200}) async {
  for (var i = 0; i < tries && !cond(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(cond(), isTrue, reason: '等待条件超时');
}

void main() {
  group('M20 多句段落：分片=句界，词高亮全局映射不错位', () {
    late Directory tmp;
    late FakeSpeechPlayer player;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('m20_map_test');
      player = FakeSpeechPlayer();
      player.durationValue = const Duration(seconds: 4);
    });

    tearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    test('三句段落逐句播：分片偏移==句界，词范围落在当前句内且单调', () async {
      const para = 'Reading is a habit. It grows slowly. Every day counts.';
      final svc = DeepgramTtsService(
        keyProvider: () => 'test-key',
        player: player,
        cacheDirOverride: () async => tmp,
        fetchOverride: (url, headers, bodyBytes) async => <int>[1, 2, 3],
      );
      final sentences = sentenceSpansFor(para);
      expect(sentences, [(0, 19), (20, 36), (37, 54)]);

      final chunkStarts = <(int, int)>[];
      final words = <(int, int)>[];
      final done = svc.speak(
        para,
        onChunkStart: (s, e) => chunkStarts.add((s, e)),
        onWordRange: (s, e) => words.add((s, e)),
      );

      // 第一句：分片范围 == 第一句句界；片头先亮第一个词。
      await _until(() => player.played.length == 1);
      expect(chunkStarts, [(0, 19)]);
      expect(words.first, (0, 7)); // Reading

      // 位置推到 3.9s / 总 4s：估算夹在本片内，末词正好是本句末词。
      player.pushPosition(const Duration(milliseconds: 3900));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(words.last, (13, 19)); // habit.
      for (final w in words) {
        expect(w.$1, greaterThanOrEqualTo(0));
        expect(w.$2, lessThanOrEqualTo(19),
            reason: '第一句的词高亮不许越界到下一句');
      }

      // 第二句：分片范围 == 第二句句界；首词全局偏移 = 句首。
      player.completeCurrent();
      await _until(() => player.played.length == 2);
      expect(chunkStarts, [(0, 19), (20, 36)]);
      expect(words.last, (20, 22)); // It（全局偏移，不是片内偏移）
      player.pushPosition(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(words.last, (29, 36)); // slowly.（全局 20 + 片内 (9,16)）

      // 第三句：末词收在段尾。
      player.completeCurrent();
      await _until(() => player.played.length == 3);
      expect(chunkStarts, [(0, 19), (20, 36), (37, 54)]);
      player.pushPosition(const Duration(milliseconds: 3900));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(words.last, (37 + 10, 54)); // counts.

      player.completeCurrent();
      expect(await done, isTrue);
      expect(player.played.length, 3, reason: '一句一片，三句三播');

      // 全程：每个词范围都被某句完整包含，且所属句序号单调不倒退。
      var lastSentence = -1;
      for (final w in words) {
        var owner = -1;
        for (var i = 0; i < sentences.length; i++) {
          final (s, e) = sentences[i];
          if (w.$1 >= s && w.$2 <= e) owner = i;
        }
        expect(owner, greaterThanOrEqualTo(0),
            reason: '词范围 $w 不被任何一句完整包含——映射错位');
        expect(owner, greaterThanOrEqualTo(lastSentence),
            reason: '词高亮倒退回前面的句子');
        lastSentence = owner;
      }
      // 全局字符起点单调不倒退。
      for (var i = 1; i < words.length; i++) {
        expect(words[i].$1, greaterThanOrEqualTo(words[i - 1].$1));
      }
    });

    test('utf8 请求正文是当前句原文（合成内容与高亮口径一致）', () async {
      final fetched = <String>[];
      final svc = DeepgramTtsService(
        keyProvider: () => 'test-key',
        player: player,
        cacheDirOverride: () async => tmp,
        fetchOverride: (url, headers, bodyBytes) async {
          fetched.add(utf8.decode(bodyBytes));
          return <int>[9];
        },
      );
      final done = svc.speak('One here. Two there.');
      await _until(() => player.played.length == 1);
      player.completeCurrent();
      await _until(() => player.played.length == 2);
      player.completeCurrent();
      expect(await done, isTrue);
      expect(fetched.length, 2);
      expect(fetched[0], contains('One here.'));
      expect(fetched[1], contains('Two there.'));
    });
  });
}
