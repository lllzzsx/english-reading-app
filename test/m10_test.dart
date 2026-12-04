import 'dart:io';

import 'package:english_reading_app/listen.dart';
import 'package:english_reading_app/models.dart';
import 'package:english_reading_app/pages/home_page.dart';
import 'package:english_reading_app/pages/listen_page.dart';
import 'package:english_reading_app/pages/reader_page.dart';
import 'package:english_reading_app/progress.dart';
import 'package:english_reading_app/services.dart';
import 'package:english_reading_app/state.dart';
import 'package:english_reading_app/store.dart';
import 'package:english_reading_app/translation.dart';
import 'package:english_reading_app/tts.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// M10：阅读进度/状态、状态筛选、朗读索引与 TTS 新协议、
/// 翻译 force 重翻、标题句收藏、搜索焦点回归、段落菜单新入口。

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

AppStore _testStore() =>
    AppStore.forTest(File('${Directory.systemTemp.path}/m10_state.json'));

void main() {
  group('进度口径（progress.dart）', () {
    test('比例 → 百分比：夹紧、取整、NaN 归零', () {
      expect(progressPercentFromRatio(0), 0);
      expect(progressPercentFromRatio(0.426), 43);
      expect(progressPercentFromRatio(1), 100);
      expect(progressPercentFromRatio(1.7), 100);
      expect(progressPercentFromRatio(-0.2), 0);
      expect(progressPercentFromRatio(double.nan), 0);
    });

    test('状态推导：标读完或进度 100 = 读完；>0 = 读中；0 = 未读', () {
      expect(
          readingStatusFor(markedRead: true, progressPercent: 0),
          ReadingStatus.finished);
      expect(
          readingStatusFor(markedRead: false, progressPercent: 100),
          ReadingStatus.finished);
      expect(
          readingStatusFor(markedRead: false, progressPercent: 37),
          ReadingStatus.reading);
      expect(
          readingStatusFor(markedRead: false, progressPercent: 0),
          ReadingStatus.unread);
    });

    test('按状态筛选：null 全过，指定状态只留命中的，保序', () {
      final arts = [_art(id: 'u'), _art(id: 'r'), _art(id: 'f')];
      ReadingStatus statusOf(Article a) => switch (a.id) {
            'r' => ReadingStatus.reading,
            'f' => ReadingStatus.finished,
            _ => ReadingStatus.unread,
          };
      expect(filterArticlesByStatus(arts, null, statusOf).length, 3);
      expect(
          filterArticlesByStatus(arts, ReadingStatus.reading, statusOf)
              .single
              .id,
          'r');
      expect(
          filterArticlesByStatus(arts, ReadingStatus.finished, statusOf)
              .single
              .id,
          'f');
    });
  });

  group('进度存盘编解码（store）', () {
    test('往返一致；坏值夹紧/跳过', () {
      final back = decodeReadProgress(
          encodeReadProgress({'https://e.com/a': 42, 'id-b': 100}));
      expect(back, {'https://e.com/a': 42, 'id-b': 100});
      expect(decodeReadProgress({'x': 250, 'y': 'NaN', 'z': -3}),
          {'x': 100, 'z': 0});
      expect(decodeReadProgress(null), isEmpty);
      expect(decodeReadProgress('junk'), isEmpty);
    });

    test('朗读设置存取：语速默认 1.0 并夹紧，声音名默认空', () async {
      final store = _testStore();
      expect(store.ttsRate, 1.0);
      expect(store.ttsVoiceName, '');
      await store.saveTtsRate(9.9);
      expect(store.ttsRate, 2.0);
      await store.saveTtsVoiceName('en-us-x-tpf-local');
      expect(store.ttsVoiceName, 'en-us-x-tpf-local');
    });
  });

  group('AppState 进度（只涨不跌 / dedupeKey 口径 / 状态流转）', () {
    test('recordProgress 只涨不跌，statusFor 随之流转', () {
      final state = AppState(store: _testStore());
      final a = _art();
      expect(state.statusFor(a), ReadingStatus.unread);
      expect(state.recordProgress(a, 0.4), isTrue);
      expect(state.progressFor(a), 40);
      expect(state.statusFor(a), ReadingStatus.reading);
      expect(state.recordProgress(a, 0.25), isFalse); // 回退不记
      expect(state.progressFor(a), 40);
      state.markRead(a.id);
      expect(state.statusFor(a), ReadingStatus.finished);
    });

    test('同一 URL 换 id 供稿：进度按 dedupeKey 保留', () {
      final state = AppState(store: _testStore());
      state.recordProgress(_art(id: 'old-id'), 0.6);
      final resupplied = _art(id: 'new-id'); // 同 url
      expect(state.progressFor(resupplied), 60);
      expect(state.statusFor(resupplied), ReadingStatus.reading);
    });

    test('每日合并文章库不冲掉进度与状态', () {
      final state = AppState(store: _testStore());
      final a = _art();
      state.recordProgress(a, 0.5);
      state.mergeIntoLibrary([a, _art(id: 'a2', url: 'https://e.com/a2')]);
      expect(state.progressFor(a), 50);
      expect(state.library.length, 2);
    });
  });

  group('翻译 force 重翻（M10 段落菜单）', () {
    test('普通翻译走缓存；force 跳过缓存并覆盖；force 失败保留旧缓存', () async {
      var calls = 0;
      var reply = '第一版译文';
      var fail = false;
      final fake = DeepSeekClient(postOverride: (url, headers, body) async {
        calls++;
        if (fail) throw TranslationError('模拟失败');
        return {
          'choices': [
            {
              'message': {'content': reply},
            },
          ],
        };
      });
      final state = AppState(store: _testStore(), translator: fake);
      state.apiKey = 'test-key';

      final first = await state.translateParagraph('a1', 0, 'Hello world.');
      expect(first, '第一版译文');
      expect(calls, 1);

      final cached = await state.translateParagraph('a1', 0, 'Hello world.');
      expect(cached, '第一版译文');
      expect(calls, 1); // 命中缓存，不再发请求

      reply = '第二版译文';
      final forced =
          await state.translateParagraph('a1', 0, 'Hello world.', force: true);
      expect(forced, '第二版译文');
      expect(calls, 2);
      expect(state.translationFor('a1', 0), '第二版译文');

      fail = true;
      await expectLater(
        state.translateParagraph('a1', 0, 'Hello world.', force: true),
        throwsA(isA<TranslationError>()),
      );
      expect(state.translationFor('a1', 0), '第二版译文'); // 旧缓存还在
    });
  });

  group('朗读索引（listen.dart）', () {
    final index = buildListenIndex(const [
      'Hello brave new world.',
      'Second para here.',
    ]);

    test('词的字符偏移与段长', () {
      expect(index.paraLengths, [22, 17]);
      expect(index.totalChars, 39);
      expect(index.totalWords, 7);
      final w = index.wordAt(0, 1)!;
      expect(w.start, 6);
      expect(w.end, 11); // brave
      expect(index.globalCharOf(w), 6);
      expect(index.globalCharOf(index.wordAt(1, 0)!), 22);
    });

    test('字符偏移 → 单词序号：词上取词，空隙取最近', () {
      expect(index.wordOrdinalAt(0, 0), 0);
      expect(index.wordOrdinalAt(0, 7), 1); // brave 内部
      expect(index.wordOrdinalAt(0, 5), 0); // Hello 后的空格，离前词近
      expect(index.wordOrdinalAt(1, 16), 2); // 段尾
      expect(index.wordOrdinalAt(9, 0), -1); // 越界段
    });

    test('进度比例与反查落点', () {
      expect(index.progressAt(0, 0), 0);
      expect(index.progressAt(1, 17), 1.0);
      final (para, word) = index.wordAtProgress(0.5);
      expect(para, 0);
      expect(word!.ordinal, 3); // world.（第 19 字符落在它里面）
      final (p2, w2) = index.wordAtProgress(1.0);
      expect(p2, 1);
      expect(w2!.ordinal, 2);
    });
  });

  group('TTS 新协议（tts.dart，注入假通道）', () {
    test('setRate / setVoice 把参数原样传给原生', () async {
      final seen = <String, dynamic>{};
      final svc = TtsService(invokeOverride: (m, args) async {
        seen[m] = args;
        return true;
      });
      expect(await svc.setRate(1.5), isTrue);
      expect((seen['setRate'] as Map)['rate'], 1.5);
      expect(await svc.setVoice('voice-1'), isTrue);
      expect((seen['setVoice'] as Map)['name'], 'voice-1');
    });

    test('speak 带 rate/voice 时随参数下发，不带时不下发', () async {
      dynamic args;
      final svc = TtsService(invokeOverride: (m, a) async {
        args = a;
        return true;
      });
      await svc.speak('listen-0', 'Hi.', rate: 1.25, voiceName: 'v1');
      expect((args as Map)['rate'], 1.25);
      expect((args as Map)['voice'], 'v1');
      await svc.speak('listen-1', 'Hi.');
      expect((args as Map).containsKey('rate'), isFalse);
      expect((args as Map).containsKey('voice'), isFalse);
    });

    test('listVoices 解析原生列表，坏条目跳过', () async {
      final svc = TtsService(
          invokeOverride: (m, args) async => [
                {'name': 'en-US A', 'locale': 'en-US'},
                {'name': '', 'locale': 'en-GB'},
                {'name': 'en-GB B', 'locale': 'en-GB'},
                'junk',
              ]);
      final voices = await svc.listVoices();
      expect(voices.map((v) => v.name).toList(), ['en-US A', 'en-GB B']);
      expect(voices.first.locale, 'en-US');
    });

    test('onRangeStart 经真实通道分发到回调', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final svc = TtsService();
      String? gotId;
      int? gotStart;
      int? gotEnd;
      svc.onRangeStart = (id, start, end) {
        gotId = id;
        gotStart = start;
        gotEnd = end;
      };
      const codec = StandardMethodCodec();
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        TtsService.channelName,
        codec.encodeMethodCall(const MethodCall('onRangeStart',
            {'id': 'listen-3', 'start': 12, 'end': 17})),
        (_) {},
      );
      expect(gotId, 'listen-3');
      expect(gotStart, 12);
      expect(gotEnd, 17);
    });
  });

  group('标题句收藏（para = kTitlePara）', () {
    test('句子收藏编解码保留负段号，sameSpot 按位置判重', () {
      const fav = SentenceFav(
        text: 'Climate Talks Reach a Deal',
        articleId: 'a1',
        articleTitle: 'Climate Talks Reach a Deal',
        para: kTitlePara,
        startWord: 0,
        endWord: 4,
        date: '2026-12-04',
      );
      final back = decodeSentenceFavs(encodeSentenceFavs([fav]));
      expect(back.single.para, kTitlePara);
      expect(back.single.sameSpot(fav), isTrue);
    });
  });

  group('界面（widget）', () {
    testWidgets('搜索框无长提示字（M10 第 1 项）', (tester) async {
      final data = DataService()..articles = [_art()];
      final state = AppState(store: _testStore());
      await tester.pumpWidget(MaterialApp(
        home: HomePage(
          data: data,
          dictService: DictionaryService(data),
          state: state,
        ),
      ));
      await tester.pump();
      final field = tester.widget<TextField>(find.byType(TextField).first);
      expect(field.decoration?.hintText, isNull);
    });

    testWidgets('焦点回归：查词后进文章再返回，搜索框不得恢复焦点（M10 第 2 项）',
        (tester) async {
      final data = DataService()..articles = [_art()];
      final state = AppState(store: _testStore());
      await tester.pumpWidget(MaterialApp(
        home: HomePage(
          data: data,
          dictService: DictionaryService(data),
          state: state,
        ),
      ));
      await tester.pump();

      final fieldFinder = find.byType(TextField).first;
      await tester.tap(fieldFinder);
      await tester.enterText(fieldFinder, 'abandon');
      await tester.pump();
      final before = tester.widget<TextField>(fieldFinder);
      expect(before.focusNode!.hasFocus, isTrue);

      // 点今日卡片进文章（0.9.3 卡片变高，先滚到可见再点）。
      await tester.ensureVisible(find.text('Climate Talks Reach a Deal').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Climate Talks Reach a Deal').first);
      await tester.pumpAndSettle();
      expect(find.byType(ReaderPage), findsOneWidget);

      // 返回今日页：焦点不在搜索框（键盘不会自动弹起），文本保留。
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(ReaderPage), findsNothing);
      final after = tester.widget<TextField>(fieldFinder);
      expect(after.focusNode!.hasFocus, isFalse);
      expect(after.controller!.text, 'abandon');
    });

    testWidgets('段落菜单：段尾无翻译钮；长按不拖动松手弹菜单（追加项）',
        (tester) async {
      final data = DataService();
      final state = AppState(store: _testStore());
      await tester.pumpWidget(MaterialApp(
        home: ReaderPage(
          article: _art(),
          dictService: DictionaryService(data),
          state: state,
        ),
      ));
      await tester.pump();
      // 段尾小钮已撤：正文里没有 translate 图标按钮。
      expect(find.byIcon(Icons.translate), findsNothing);

      final paraFinder = find.byWidgetPredicate((w) =>
          w is RichText &&
          w.text.toPlainText().startsWith('The quick brown fox'));
      final gesture =
          await tester.startGesture(tester.getCenter(paraFinder));
      await tester.pump(const Duration(milliseconds: 600));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('翻译本段'), findsOneWidget);
      expect(find.text('选句'), findsOneWidget);
      // 关掉菜单。
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('翻译本段'), findsNothing);
    });

    testWidgets('长按拖动进选句：浮动条出现（收藏/复制/分析）', (tester) async {
      final data = DataService();
      final state = AppState(store: _testStore());
      await tester.pumpWidget(MaterialApp(
        home: ReaderPage(
          article: _art(),
          dictService: DictionaryService(data),
          state: state,
        ),
      ));
      await tester.pump();
      final paraFinder = find.byWidgetPredicate((w) =>
          w is RichText &&
          w.text.toPlainText().startsWith('The quick brown fox'));
      // 从第一行行首的词起手、沿第一行右拖：段落中心落在第二行短行上，
      // 命中会被钳到最后一个词，拖了也换不了词（几何问题，不是逻辑）。
      final start = tester.getTopLeft(paraFinder) + const Offset(30, 10);
      final gesture = await tester.startGesture(start);
      await tester.pump(const Duration(milliseconds: 600));
      await gesture.moveBy(const Offset(220, 0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('分析'), findsOneWidget);
      expect(find.text('翻译本段'), findsNothing); // 拖动不弹段落菜单
    });

    testWidgets('标题长按松手直接进选句，不弹段落菜单（M10 第 5 项）',
        (tester) async {
      final data = DataService();
      final state = AppState(store: _testStore());
      await tester.pumpWidget(MaterialApp(
        home: ReaderPage(
          article: _art(),
          dictService: DictionaryService(data),
          state: state,
        ),
      ));
      await tester.pump();
      final titleFinder = find.byWidgetPredicate((w) =>
          w is RichText &&
          w.text.toPlainText() == 'Climate Talks Reach a Deal');
      final gesture =
          await tester.startGesture(tester.getCenter(titleFinder));
      await tester.pump(const Duration(milliseconds: 600));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('分析'), findsOneWidget); // 选句浮动条
      expect(find.text('翻译本段'), findsNothing); // 标题没有段落菜单
    });

    testWidgets('朗读模式页冒烟：控件齐备，无引擎时播放给友好提示（M10 第 6 项）',
        (tester) async {
      // 测试环境没有平台侧处理器时 MethodChannel 的 Future 不会完成
      // （挂起），所以给 reading_app/tts 装 mock：引擎不可用。
      const channel = MethodChannel('reading_app/tts');
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'isAvailable') return false;
        if (call.method == 'listVoices') return <Object?>[];
        return null;
      });
      final state = AppState(store: _testStore());
      await tester.pumpWidget(MaterialApp(
        home: ListenPage(article: _art(), state: state),
      ));
      await tester.pump();
      expect(find.text('朗读模式'), findsOneWidget);
      expect(find.byType(Slider), findsWidgets);
      expect(find.byIcon(Icons.play_circle_filled), findsOneWidget);
      await tester.tap(find.byIcon(Icons.play_circle_filled));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // 测试环境无平台通道 → isAvailable=false → 友好提示出现。
      expect(find.textContaining('系统朗读不可用'), findsOneWidget);
    });
  });
}
