import 'dart:io';

import 'package:english_reading_app/models.dart';
import 'package:english_reading_app/pages/listen_page.dart';
import 'package:english_reading_app/pages/reader_page.dart';
import 'package:english_reading_app/progress.dart';
import 'package:english_reading_app/services.dart';
import 'package:english_reading_app/state.dart';
import 'package:english_reading_app/store.dart';
import 'package:english_reading_app/tts.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// M10b：朗读页布局重排（标题固定/控制栏三行）、语速+音调链路、
/// 阅读位置恢复（退出再进来滑回原位）。

Article _art({
  String id = 'a1',
  String url = 'https://example.com/a1',
  String title = 'Climate Talks Reach a Deal',
  List<String> paragraphs = const [
    'The quick brown fox jumps over the lazy dog near the river bank.',
    'Scientists say the findings could reshape how cities plan for heat.',
  ],
}) =>
    Article(
      id: id,
      title: title,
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
  group('恢复位置纯函数（restoreScrollOffset）', () {
    test('读完不恢复；进度不在 2–98 不恢复；无可滚空间不恢复', () {
      expect(
          restoreScrollOffset(
              percent: 50, savedOffset: 800, maxExtent: 2000, finished: true),
          isNull);
      expect(
          restoreScrollOffset(
              percent: 1, savedOffset: 20, maxExtent: 2000, finished: false),
          isNull);
      expect(
          restoreScrollOffset(
              percent: 99, savedOffset: 1980, maxExtent: 2000, finished: false),
          isNull);
      expect(
          restoreScrollOffset(
              percent: 50, savedOffset: 800, maxExtent: 0, finished: false),
          isNull);
    });

    test('偏移与百分比一致时用像素偏移（精确），并夹进可滚范围', () {
      // 50% × 2000 = 1000，存了 1050（差 50，在容差 2000*6%+48=168 内）。
      expect(
          restoreScrollOffset(
              percent: 50, savedOffset: 1050, maxExtent: 2000, finished: false),
          1050.0);
      // 偏移略超当前可滚范围但与百分比相符（差 90 < 容差 168，
      // 内容略变短）→ 仍用偏移，只是夹到 maxExtent。
      expect(
          restoreScrollOffset(
              percent: 98, savedOffset: 2050, maxExtent: 2000, finished: false),
          2000.0);
    });

    test('偏移与百分比对不上（内容/来源变了）→ 按百分比走', () {
      // 存了 300，但百分比已到 50%（=1000）：差 700 > 容差 168，
      // 说明阅读页存的偏移已过期（如朗读模式把进度推过去了）。
      expect(
          restoreScrollOffset(
              percent: 50, savedOffset: 300, maxExtent: 2000, finished: false),
          1000.0);
    });

    test('没存过偏移 → 百分比 × 全程', () {
      expect(
          restoreScrollOffset(
              percent: 25, savedOffset: null, maxExtent: 1600, finished: false),
          400.0);
    });
  });

  group('存盘（store）：音调与滚动位置表', () {
    test('音调默认 1.0、夹紧、往返一致', () async {
      final store = _testStore('m10b_pitch.json');
      expect(store.ttsPitch, 1.0);
      await store.saveTtsPitch(0.75);
      expect(store.ttsPitch, 0.75);
      await store.saveTtsPitch(9.9);
      expect(store.ttsPitch, 2.0);
    });

    test('滚动位置编解码：大像素不夹 100、负数归零、坏值跳过', () {
      final back = decodeReadOffsets(
          encodeReadOffsets({'https://e.com/a': 4321, 'id-b': 0}));
      expect(back, {'https://e.com/a': 4321, 'id-b': 0});
      expect(decodeReadOffsets({'x': -50, 'y': 'junk', 'z': 12.9}),
          {'x': 0, 'z': 12});
      expect(decodeReadOffsets(null), isEmpty);
      expect(decodeReadOffsets('junk'), isEmpty);
    });

    test('AppState：音调设置夹紧并落盘；偏移没存过是 null', () async {
      final state = AppState(store: _testStore('m10b_state.json'));
      final a = _art();
      expect(state.ttsPitch, 1.0);
      expect(state.scrollOffsetFor(a), isNull);
      await state.setTtsPitch(1.5);
      expect(state.ttsPitch, 1.5);
      await state.setTtsPitch(0.1);
      expect(state.ttsPitch, 0.5);
      state.recordScrollOffset(a, 777);
      expect(state.scrollOffsetFor(a), 777);
      state.recordScrollOffset(a, -3);
      expect(state.scrollOffsetFor(a), 0);
    });
  });

  group('TTS 协议（tts.dart）：音调', () {
    test('setPitch 把夹紧后的参数传给原生', () async {
      final seen = <String, dynamic>{};
      final svc = TtsService(invokeOverride: (m, args) async {
        seen[m] = args;
        return true;
      });
      expect(await svc.setPitch(0.8), isTrue);
      expect((seen['setPitch'] as Map)['pitch'], 0.8);
      expect(await svc.setPitch(3.0), isTrue);
      expect((seen['setPitch'] as Map)['pitch'], 2.0);
    });

    test('speak 带 pitch 时随参数下发，不带时不下发', () async {
      dynamic args;
      final svc = TtsService(invokeOverride: (m, a) async {
        args = a;
        return true;
      });
      await svc.speak('listen-0', 'Hi.', rate: 1.25, pitch: 0.9);
      expect((args as Map)['rate'], 1.25);
      expect((args as Map)['pitch'], 0.9);
      await svc.speak('listen-1', 'Hi.');
      expect((args as Map).containsKey('pitch'), isFalse);
    });

    test('listVoices 同名去重（个别引擎会重复上报同一 Voice）', () async {
      final svc = TtsService(
          invokeOverride: (m, args) async => [
                {'name': 'en-US A', 'locale': 'en-US'},
                {'name': 'en-US A', 'locale': 'en-US'},
                {'name': 'en-GB B', 'locale': 'en-GB'},
              ]);
      final voices = await svc.listVoices();
      expect(voices.map((v) => v.name).toList(), ['en-US A', 'en-GB B']);
    });
  });

  group('朗读页布局（widget，真机尺寸 + Google 风格长声音名）', () {
    const channel = MethodChannel('reading_app/tts');
    final calls = <MethodCall>[];

    Future<AppState> pumpListen(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1200, 2598);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      calls.clear();
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'listVoices') {
          return [
            {'name': 'en-us-x-sfg#female_1-local', 'locale': 'en-US'},
            {'name': 'en-us-x-sfg#male_1-local', 'locale': 'en-US'},
            {'name': 'en-gb-x-gba#female_2-local', 'locale': 'en-GB'},
            {'name': 'en-au-x-aua#female_1-local', 'locale': 'en-AU'},
          ];
        }
        if (call.method == 'isAvailable') return true;
        return true;
      });
      final state = AppState(store: _testStore('m10b_listen.json'));
      await tester.pumpWidget(MaterialApp(
        home: ListenPage(
          article: _art(
            title:
                "Head of Canada's human rights museum resigns over Palestine exhibit controversy",
            paragraphs: const [
              'The head of the museum has resigned amid mounting controversy over an exhibition.',
              'On Thursday the chief executive told staff that she would leave after six years.',
              'The declaration was accompanied by the mass displacement of many people in 1948.',
              'Planning for the exhibition began with informal meetings and interviews in 2021.',
            ],
          ),
          state: state,
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      return state;
    }

    testWidgets('不溢出；标题在滚动区外完整显示；下拉不出屏', (tester) async {
      await pumpListen(tester);
      // M10 的实测故障：该行溢出 307px。重排后不得有任何异常。
      expect(tester.takeException(), isNull);

      // 标题不是 ListView 的孩子（固定区块），且完整落在顶栏之下。
      expect(
        find.descendant(
            of: find.byType(ListView),
            matching: find.textContaining('Palestine exhibit controversy')),
        findsNothing,
      );
      final titleRect =
          tester.getRect(find.textContaining('Palestine exhibit controversy'));
      final appBarRect = tester.getRect(find.byType(AppBar));
      expect(titleRect.top, greaterThanOrEqualTo(appBarRect.bottom));
      expect(titleRect.left, greaterThanOrEqualTo(0));
      expect(titleRect.right, lessThanOrEqualTo(400));

      // 声音下拉被 Expanded 约束在屏内（M10 时它宽 557dp 冲出屏幕）。
      final ddRect = tester.getRect(find.byType(DropdownButton<String>));
      expect(ddRect.right, lessThanOrEqualTo(400));
      expect(ddRect.left, greaterThanOrEqualTo(0));
    });

    testWidgets('语速/音调滑条有真实宽度，拖动能改值并下发通道', (tester) async {
      final state = await pumpListen(tester);
      expect(tester.takeException(), isNull);

      final rateFinder = find.byKey(const ValueKey('listen-rate-slider'));
      final pitchFinder = find.byKey(const ValueKey('listen-pitch-slider'));
      // M10 实测故障：语速滑条宽度为 0。重排后两条都应有可拖宽度。
      expect(tester.getSize(rateFinder).width, greaterThan(80));
      expect(tester.getSize(pitchFinder).width, greaterThan(80));

      await tester.drag(rateFinder, const Offset(60, 0));
      await tester.pump();
      expect(state.ttsRate, greaterThan(1.0));
      final rateCalls = calls.where((c) => c.method == 'setRate').toList();
      expect(rateCalls, isNotEmpty);
      expect((rateCalls.last.arguments as Map)['rate'], state.ttsRate);

      await tester.drag(pitchFinder, const Offset(-60, 0));
      await tester.pump();
      expect(state.ttsPitch, lessThan(1.0));
      final pitchCalls = calls.where((c) => c.method == 'setPitch').toList();
      expect(pitchCalls, isNotEmpty);
      expect((pitchCalls.last.arguments as Map)['pitch'], state.ttsPitch);
    });
  });

  group('阅读页位置恢复（widget）', () {
    Article longArticle() => _art(
          paragraphs: [
            for (var i = 0; i < 30; i++)
              'Paragraph $i opens the discussion with a fairly long sentence '
                  'that keeps going for a while so the page has real scroll '
                  'extent to move through on a small test surface today.',
          ],
        );

    testWidgets('读到一半退出，再进来自动滑回对应位置；恢复不改进度不标读完',
        (tester) async {
      final state = AppState(store: _testStore('m10b_reader.json'));
      final a = longArticle();
      state.recordProgress(a, 0.5);
      expect(state.progressFor(a), 50);

      await tester.pumpWidget(MaterialApp(
        home: ReaderPage(
          article: a,
          dictService: DictionaryService(DataService()),
          state: state,
        ),
      ));
      await tester.pumpAndSettle();

      final listView = tester.widget<ListView>(find.byType(ListView));
      final pos = listView.controller!.position;
      // 落点 ≈ 50% 全程（首帧估算有误差，给 8% 全程的宽容）。
      expect(pos.pixels, greaterThan(100));
      expect((pos.pixels - pos.maxScrollExtent * 0.5).abs(),
          lessThan(pos.maxScrollExtent * 0.08 + 60));
      // 恢复跳转是程序行为：不得把进度记成别的值、不得误标读完。
      expect(state.progressFor(a), 50);
      expect(state.statusFor(a), ReadingStatus.reading);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });

    testWidgets('已读完的文章重进从头开始，不恢复', (tester) async {
      final state = AppState(store: _testStore('m10b_reader2.json'));
      final a = longArticle();
      state.recordProgress(a, 0.5);
      state.markRead(a.id);
      expect(state.statusFor(a), ReadingStatus.finished);

      await tester.pumpWidget(MaterialApp(
        home: ReaderPage(
          article: a,
          dictService: DictionaryService(DataService()),
          state: state,
        ),
      ));
      await tester.pumpAndSettle();

      final listView = tester.widget<ListView>(find.byType(ListView));
      expect(listView.controller!.offset, 0);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  });
}
