import 'dart:io';

import 'package:english_reading_app/fav_highlight.dart';
import 'package:english_reading_app/models.dart';
import 'package:english_reading_app/pages/reader_page.dart';
import 'package:english_reading_app/sentence.dart';
import 'package:english_reading_app/services.dart';
import 'package:english_reading_app/state.dart';
import 'package:english_reading_app/store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// M13：重音词分词 + 口音归一化查词 + 正文收藏标注。

DictEntry _entry(String word, {String tier = 'ky', String? kind}) =>
    DictEntry(
      word: word,
      phonetic: '',
      pos: const [],
      translation: '',
      forms: const {},
      derivatives: const [],
      tier: tier,
      kind: kind,
    );

DictionaryService _svc() {
  final data = DataService()
    ..dict = {
      'Pokemon': _entry('Pokemon', tier: 'prop', kind: '专名'),
      'cafe': _entry('cafe', tier: 'ext'),
      'study': _entry('study'),
    }
    ..lemmaIndex = {'studies': 'study'};
  return DictionaryService(data);
}

List<String> _words(String text) {
  final tokens = tokenizeParagraph(text);
  final ordinals = wordOrdinalsOf(tokens);
  return [
    for (var i = 0; i < tokens.length; i++)
      if (ordinals[i] >= 0) tokens[i],
  ];
}

Iterable<TextSpan> _allSpans(InlineSpan span) sync* {
  if (span is TextSpan) {
    yield span;
    for (final c in span.children ?? const <InlineSpan>[]) {
      yield* _allSpans(c);
    }
  }
}

TextSpan? _spanFor(WidgetTester tester, String word) {
  final rt = tester.widgetList<RichText>(find.byWidgetPredicate((w) =>
      w is RichText && w.text.toPlainText().contains('studies'))).first;
  for (final s in _allSpans(rt.text)) {
    if (s.text == word) return s;
  }
  return null;
}

void main() {
  group('M13 · 分词：重音字母整体成词', () {
    test('Pokémon 不被 é 切断', () {
      expect(_words('Pokémon is cute.'), ['Pokémon', 'is', 'cute']);
    });

    test('分解写法（e + 组合附加符）同样整体成词', () {
      expect(_words('Poke\u0301mon appears.'), ['Poke\u0301mon', 'appears']);
    });

    test('café 与 curly 缩约连写不拆', () {
      expect(_words('The café’s menu'), ['The', 'café’s', 'menu']);
    });

    test('ASCII 行为不回归：缩约、连字符照旧', () {
      expect(_words("Don't stop the well-known band."),
          ["Don't", 'stop', 'the', 'well-known', 'band']);
    });
  });

  group('M13 · 口音归一化 stripAccents', () {
    test('预组合字符剥口音', () {
      expect(stripAccents('Pokémon'), 'Pokemon');
      expect(stripAccents('café'), 'cafe');
      expect(stripAccents('naïve'), 'naive');
      expect(stripAccents('Über'), 'Uber');
    });

    test('组合附加符去掉；纯 ASCII 原样', () {
      expect(stripAccents('Poke\u0301mon'), 'Pokemon');
      expect(stripAccents('abandon'), 'abandon');
    });
  });

  group('M13 · 查词口音路径', () {
    test('Pokémon → Pokemon（prop 路径，标题保留原词）', () {
      final r = _svc().lookup('Pokémon');
      expect(r.entry?.word, 'Pokemon');
      expect(r.via, 'prop');
      expect(r.surface, 'Pokémon');
      expect(r.lemma, 'Pokemon');
    });

    test('café → cafe（小写直查兜底）', () {
      final r = _svc().lookup('café');
      expect(r.entry?.word, 'cafe');
      expect(r.lemma, 'cafe');
    });

    test('不回归：studies 经索引还原 study', () {
      final svc = _svc();
      expect(svc.lookup('studies').lemma, 'study');
      expect(svc.resolveLemma('studies'), 'study');
    });
  });

  group('M13 · 收藏标注命中计算', () {
    test('变形词命中：收藏 study 标中 studies 与 study 本身', () {
      final svc = _svc();
      final ords = favWordOrdinals(
        'He studies hard and study works.',
        {'study'},
        svc.resolveLemma,
        enabled: true,
      );
      expect(ords, {1, 4});
    });

    test('未收藏词不标；开关关不标；收藏空不标', () {
      final svc = _svc();
      const text = 'He studies hard.';
      expect(
          favWordOrdinals(text, {'apple'}, svc.resolveLemma, enabled: true),
          isEmpty);
      expect(
          favWordOrdinals(text, {'study'}, svc.resolveLemma, enabled: false),
          isEmpty);
      expect(favWordOrdinals(text, {}, svc.resolveLemma, enabled: true),
          isEmpty);
    });
  });

  group('M13 · 标注优先级裁决', () {
    test('tapped > pick > fav > none', () {
      expect(
          resolveWordMark(tapped: true, inPickOrJump: true, isFav: true),
          WordMark.tapped);
      expect(
          resolveWordMark(tapped: false, inPickOrJump: true, isFav: true),
          WordMark.pick);
      expect(
          resolveWordMark(tapped: false, inPickOrJump: false, isFav: true),
          WordMark.fav);
      expect(
          resolveWordMark(tapped: false, inPickOrJump: false, isFav: false),
          WordMark.none);
    });
  });

  group('M13 · 阅读页收藏标注（组件）', () {
    Article art() => const Article(
          id: 'm13a',
          title: 'Study Habits',
          source: 'Test',
          url: 'https://example.com/m13',
          band: '中等',
          score: 50,
          wordCount: 30,
          minutes: 1,
          paragraphs: const ['He studies hard every single day.'],
        );

    testWidgets('收藏词变形带虚线下划线；取消收藏即时消失；关开关不标',
        (tester) async {
      final data = DataService()
        ..dict = {'study': _entry('study')}
        ..lemmaIndex = {'studies': 'study'};
      final state = AppState(
          store: AppStore.forTest(
              File('${Directory.systemTemp.path}/m13_state.json')));
      state.toggleWord('study', entry: _entry('study'));
      await tester.pumpWidget(MaterialApp(
        home: ReaderPage(
          article: art(),
          dictService: DictionaryService(data),
          state: state,
        ),
      ));
      await tester.pump();

      var span = _spanFor(tester, 'studies');
      expect(span, isNotNull);
      expect(span!.style?.decoration, TextDecoration.underline);
      expect(span.style?.decorationStyle, TextDecorationStyle.dotted);
      // 未收藏词没有下划线。
      expect(_spanFor(tester, 'hard')?.style?.decoration, isNull);

      // 阅读中途取消收藏 → 返回正文即消失（走 state 通知重建）。
      state.toggleWord('study');
      await tester.pump();
      span = _spanFor(tester, 'studies');
      expect(span?.style?.decoration, isNull);

      // 重新收藏但关掉开关 → 不标。
      state.toggleWord('study', entry: _entry('study'));
      state.highlightFavs = false;
      await tester.pumpWidget(MaterialApp(
        home: ReaderPage(
          article: art(),
          dictService: DictionaryService(data),
          state: state,
        ),
      ));
      await tester.pump();
      expect(_spanFor(tester, 'studies')?.style?.decoration, isNull);
    });
  });
}
