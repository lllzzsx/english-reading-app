import 'dart:io';

import 'package:english_reading_app/deepgram_tts.dart' show sentenceSpansFor;
import 'package:english_reading_app/listen.dart';
import 'package:english_reading_app/models.dart';
import 'package:english_reading_app/pages/listen_page.dart';
import 'package:english_reading_app/state.dart';
import 'package:english_reading_app/store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// M21：朗读进度记录 + 进朗读页自动朗读。
/// - 存档点（段/句/段内字符偏移）随播放推进更新、暂停/退出落盘；
/// - 进页恢复到存档位置（正文定位 + 从存档字符处开口自动朗读）；
/// - 没有存档从头自动朗读；整篇听完清存档，下次从头；
/// - 暂停后迟到的 done 不许跳段（M20 纪律在自动朗读下仍成立）；
/// - 朗读进度只存本机，不进云端同步 payload。

Article _art({
  String id = 'a1',
  String url = 'https://example.com/a1',
  List<String> paragraphs = const [
    'Alpha bravo charlie delta. Echo foxtrot golf hotel.',
    'India juliet kilo lima. Mike november oscar papa.',
    'Quebec romeo sierra tango. Uniform victor whiskey xray.',
  ],
}) =>
    Article(
      id: id,
      title: 'Test Article',
      source: 'BBC',
      url: url,
      band: '中等',
      score: 50,
      wordCount: 120,
      minutes: 1,
      paragraphs: paragraphs,
    );

AppStore _testStore(String name) =>
    AppStore.forTest(File('${Directory.systemTemp.path}/$name'));

void main() {
  group('句序号映射（sentenceIndexAtChar）', () {
    final spans = sentenceSpansFor('One two. Three four five. Six.');

    test('句内取该句，句间空隙取前一句，越界夹紧', () {
      expect(spans.length, 3);
      expect(sentenceIndexAtChar(spans, 0), 0);
      expect(sentenceIndexAtChar(spans, spans[0].$1 + 2), 0);
      // 第二句句首（词起点）落在第二句。
      expect(sentenceIndexAtChar(spans, spans[1].$1), 1);
      // 句间空格（第一句结束到第二句开始之间）归前一句。
      final gap = spans[0].$2;
      if (gap < spans[1].$1) {
        expect(sentenceIndexAtChar(spans, gap), 0);
      }
      expect(sentenceIndexAtChar(spans, spans[2].$1 + 1), 2);
      expect(sentenceIndexAtChar(spans, 99999), 2);
      expect(sentenceIndexAtChar(const [], 10), 0);
    });
  });

  group('恢复点映射（listenResumePoint）', () {
    final paras = _art().paragraphs;
    final lengths = paras.map((p) => p.length).toList();
    final spans = [for (final p in paras) sentenceSpansFor(p)];

    test('偏移还在段内：原样精确恢复', () {
      final mikeAt = paras[1].indexOf('Mike');
      final (para, char) = listenResumePoint(
        saved: ListenProgress(para: 1, sentence: 1, charOffset: mikeAt),
        paraLengths: lengths,
        sentenceSpans: spans,
      );
      expect(para, 1);
      expect(char, mikeAt);
      expect(paras[para].substring(char), startsWith('Mike'));
    });

    test('段越界夹到最后一段；偏移越过段尾退到存档句句首', () {
      final (para, char) = listenResumePoint(
        saved: const ListenProgress(para: 9, sentence: 1, charOffset: 9999),
        paraLengths: lengths,
        sentenceSpans: spans,
      );
      expect(para, 2);
      expect(char, spans[2][1].$1);
      expect(paras[2].substring(char), startsWith('Uniform'));
    });

    test('句也没了（空段）夹到段尾；无段落回 (0, 0)', () {
      final (para, char) = listenResumePoint(
        saved: const ListenProgress(para: 0, sentence: 3, charOffset: 50),
        paraLengths: const [0, 10],
        sentenceSpans: const [[], []],
      );
      expect(para, 0);
      expect(char, 0);
      expect(
        listenResumePoint(
          saved: const ListenProgress(para: 2, sentence: 0, charOffset: 5),
          paraLengths: const [],
          sentenceSpans: const [],
        ),
        (0, 0),
      );
    });
  });

  group('朗读进度存盘（store 编解码）', () {
    test('往返一致；坏条目跳过、坏字段与负数归零', () {
      const point = ListenProgress(para: 2, sentence: 1, charOffset: 87);
      final back = decodeListenProgress(encodeListenProgress({'k1': point}));
      expect(back, {'k1': point});
      final messy = decodeListenProgress({
        'ok': {'p': 1, 's': 0, 'c': 12},
        'junk': 'not-a-map',
        'neg': {'p': -3, 's': -1, 'c': -9},
        'partial': {'p': 4},
      });
      expect(messy['ok'],
          const ListenProgress(para: 1, sentence: 0, charOffset: 12));
      expect(messy.containsKey('junk'), isFalse);
      expect(messy['neg'],
          const ListenProgress(para: 0, sentence: 0, charOffset: 0));
      expect(messy['partial'],
          const ListenProgress(para: 4, sentence: 0, charOffset: 0));
      expect(decodeListenProgress(null), isEmpty);
      expect(decodeListenProgress('junk'), isEmpty);
    });

    test('store 往返：saveListenProgress -> loadListenProgress', () async {
      final store = _testStore('m21_store.json');
      expect(store.loadListenProgress(), isEmpty);
      await store.saveListenProgress({
        'https://e.com/a':
            const ListenProgress(para: 1, sentence: 1, charOffset: 24),
      });
      expect(
        store.loadListenProgress()['https://e.com/a'],
        const ListenProgress(para: 1, sentence: 1, charOffset: 24),
      );
    });
  });

  group('AppState 朗读进度（记录/清除/落盘/不同步）', () {
    test('record -> persist 落盘；clear 后落盘消失；dedupeKey 口径', () async {
      final store = _testStore('m21_state.json');
      final state = AppState(store: store);
      final a = _art();
      expect(state.listenProgressFor(a), isNull);

      const point = ListenProgress(para: 1, sentence: 1, charOffset: 24);
      state.recordListenProgress(a, point);
      expect(state.listenProgressFor(a), point);
      // 同 URL 换 id 供稿，存档按 dedupeKey 还在。
      expect(state.listenProgressFor(_art(id: 'new-id')), point);

      await state.persistProgress();
      expect(store.loadListenProgress()[a.dedupeKey], point);

      state.clearListenProgress(a);
      expect(state.listenProgressFor(a), isNull);
      await state.persistProgress();
      expect(store.loadListenProgress().containsKey(a.dedupeKey), isFalse);
    });

    test('朗读进度不进云端同步 payload', () {
      final state = AppState(store: _testStore('m21_sync.json'));
      state.recordListenProgress(
          _art(), const ListenProgress(para: 2, sentence: 0, charOffset: 40));
      final payload = state.buildSyncPayload();
      expect(payload.keys.toSet(), {'settings', 'favourites'});
    });
  });

  group('朗读页（widget）：恢复 + 自动朗读', () {
    const channel = MethodChannel('reading_app/tts');
    final calls = <MethodCall>[];

    Future<void> sendNative(
        WidgetTester tester, String method, Map<String, dynamic> args) async {
      final data = const StandardMethodCodec()
          .encodeMethodCall(MethodCall(method, args));
      await tester.binding.defaultBinaryMessenger
          .handlePlatformMessage('reading_app/tts', data, (ByteData? _) {});
    }

    Future<AppState> pumpListen(
      WidgetTester tester, {
      ListenProgress? saved,
      String storeName = 'm21_listen.json',
    }) async {
      calls.clear();
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'listVoices') {
          return [
            {'name': 'en-us-x-sfg#female_1-local', 'locale': 'en-US'},
          ];
        }
        return true;
      });
      final state = AppState(store: _testStore(storeName));
      final a = _art();
      if (saved != null) state.recordListenProgress(a, saved);
      await tester.pumpWidget(MaterialApp(
        home: ListenPage(article: a, state: state),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      return state;
    }

    List<MethodCall> speakCalls() =>
        calls.where((c) => c.method == 'speak').toList();

    testWidgets('没存档：进页自动从头朗读', (tester) async {
      await pumpListen(tester, storeName: 'm21_fresh.json');
      expect(tester.takeException(), isNull);
      final speaks = speakCalls();
      expect(speaks, hasLength(1));
      expect((speaks.single.arguments as Map)['text'],
          'Alpha bravo charlie delta. Echo foxtrot golf hotel.');
      expect(find.text('第 1 / 3 段'), findsOneWidget);
    });

    testWidgets('有存档：恢复到存档段句并从存档字符处自动续听', (tester) async {
      final a = _art();
      final mikeAt = a.paragraphs[1].indexOf('Mike');
      await pumpListen(
        tester,
        saved: ListenProgress(para: 1, sentence: 1, charOffset: mikeAt),
        storeName: 'm21_restore.json',
      );
      expect(tester.takeException(), isNull);
      final speaks = speakCalls();
      expect(speaks, hasLength(1));
      expect((speaks.single.arguments as Map)['text'],
          'Mike november oscar papa.');
      expect(find.text('第 2 / 3 段'), findsOneWidget);
    });

    testWidgets('暂停后迟到的 done 不跳段；存档停在恢复点', (tester) async {
      final a = _art();
      final mikeAt = a.paragraphs[1].indexOf('Mike');
      final state = await pumpListen(
        tester,
        saved: ListenProgress(para: 1, sentence: 1, charOffset: mikeAt),
        storeName: 'm21_pause.json',
      );
      expect(speakCalls(), hasLength(1));
      final spokenId = (speakCalls().single.arguments as Map)['id'] as String;

      // 按暂停：应下发 stop，且状态落成已暂停。
      await tester.tap(find.byIcon(Icons.pause_circle_filled));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(calls.where((c) => c.method == 'stop'), isNotEmpty);
      expect(find.byIcon(Icons.play_circle_filled), findsOneWidget);

      // 迟到的 done（暂停前那句的）到达：不许被误判成读完跳段。
      await sendNative(tester, 'onUtteranceDone', {'id': spokenId});
      await tester.pump();
      expect(speakCalls(), hasLength(1)); // 没有新开口 = 没跳段
      expect(find.text('第 2 / 3 段'), findsOneWidget);
      // 存档仍停在恢复点（暂停时记的），没被推进。
      expect(state.listenProgressFor(a),
          ListenProgress(para: 1, sentence: 1, charOffset: mikeAt));
    });

    testWidgets('逐段听到结尾：存档清除、标记读完', (tester) async {
      final state = await pumpListen(tester, storeName: 'm21_finish.json');
      final a = _art();
      expect(speakCalls(), hasLength(1));

      // 第一段读完 -> 自动读第二段，存档推进到第二段段首。
      var id = (speakCalls().last.arguments as Map)['id'] as String;
      await sendNative(tester, 'onUtteranceDone', {'id': id});
      await tester.pump();
      expect(speakCalls(), hasLength(2));
      expect(state.listenProgressFor(a),
          const ListenProgress(para: 1, sentence: 0, charOffset: 0));

      // 第二段读完 -> 第三段；第三段读完 -> 收尾清存档。
      id = (speakCalls().last.arguments as Map)['id'] as String;
      await sendNative(tester, 'onUtteranceDone', {'id': id});
      await tester.pump();
      expect(speakCalls(), hasLength(3));
      id = (speakCalls().last.arguments as Map)['id'] as String;
      await sendNative(tester, 'onUtteranceDone', {'id': id});
      await tester.pump();
      expect(speakCalls(), hasLength(3)); // 没再开口
      expect(state.listenProgressFor(a), isNull); // 存档已清
      expect(state.progressFor(a), 100);
      expect(state.readArticles.contains(a.id), isTrue);
      expect(find.byIcon(Icons.play_circle_filled), findsOneWidget);
    });
  });
}
