import 'package:english_reading_app/number_words.dart';
import 'package:english_reading_app/sentence.dart';
import 'package:english_reading_app/widgets/number_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// M14：数字可点可选（分词/序号）、数字卡转换、搜索数字路径。

void main() {
  group('M14 · 数字分词', () {
    test('整数/千分位/小数/百分数/序数各成一个 token 且有序号', () {
      const text =
          'Sales rose 1,000 units by 50% in 2026, up 3.5 points, ranked 1st and 23rd.';
      final tokens = tokenizeParagraph(text);
      for (final n in ['1,000', '50%', '2026', '3.5', '1st', '23rd']) {
        expect(tokens, contains(n), reason: '$n 应整体成 token');
        expect(isNumberToken(n), isTrue);
      }
      final ordinals = wordOrdinalsOf(tokens);
      var selectable = 0;
      for (var i = 0; i < tokens.length; i++) {
        if (ordinals[i] >= 0) selectable++;
      }
      // 字母词 9（Sales rose units by in up points ranked and）
      // + 数字 6（1,000 / 50% / 2026 / 3.5 / 1st / 23rd）= 15。
      expect(selectable, 15);
    });

    test('选句截取包含数字（序号空间一致）', () {
      const text = 'In 2026 sales rose 50% overall.';
      final tokens = tokenizeParagraph(text);
      final count = wordOrdinalsOf(tokens).where((o) => o >= 0).length;
      expect(
        extractSentenceText(text, WordRange(0, count - 1)),
        'In 2026 sales rose 50% overall.', // 句末标点带上是既有口径
      );
    });

    test('不回归：字母词/缩约/重音词切分照旧，字母数字混排数字独立成 token', () {
      final tokens = tokenizeParagraph("Don't touch Pokémon or COVID19 data.");
      expect(tokens, contains("Don't"));
      expect(tokens, contains('Pokémon'));
      expect(tokens, contains('19'));
      expect(isNumberToken('19'), isTrue);
      expect(isNumberToken('COVID'), isFalse);
    });
  });

  group('M14 · 基数/序数/年份/小数/百分数转换', () {
    test('基数词', () {
      expect(cardinalWords(0), 'zero');
      expect(cardinalWords(5), 'five');
      expect(cardinalWords(21), 'twenty-one');
      expect(cardinalWords(123), 'one hundred twenty-three');
      expect(cardinalWords(1000), 'one thousand');
      expect(cardinalWords(1000000), 'one million');
      expect(
        cardinalWords(1234567),
        'one million two hundred thirty-four thousand '
        'five hundred sixty-seven',
      );
      expect(cardinalWords(1000000000), 'one billion');
    });

    test('序数词', () {
      expect(ordinalWords(1), 'first');
      expect(ordinalWords(2), 'second');
      expect(ordinalWords(3), 'third');
      expect(ordinalWords(4), 'fourth');
      expect(ordinalWords(12), 'twelfth');
      expect(ordinalWords(20), 'twentieth');
      expect(ordinalWords(21), 'twenty-first');
      expect(ordinalWords(123), 'one hundred twenty-third');
    });

    test('年份读法', () {
      expect(yearWords(2026), 'twenty twenty-six');
      expect(yearWords(1999), 'nineteen ninety-nine');
      expect(yearWords(1900), 'nineteen hundred');
      expect(yearWords(2000), 'two thousand');
      expect(yearWords(2005), 'two thousand five');
      expect(yearWords(999), isNull);
      expect(yearWords(2100), isNull);
    });

    test('数字卡各形态', () {
      final pct = numberCardForToken('50%')!;
      expect(pct.label, '百分数');
      expect(pct.reading, 'fifty percent');

      final dec = numberCardForToken('3.5')!;
      expect(dec.label, '小数');
      expect(dec.reading, 'three point five');

      final ord = numberCardForToken('1st')!;
      expect(ord.reading, 'first');
      expect(ord.cardinal, 'one');

      final year = numberCardForToken('2026')!;
      expect(year.reading, 'two thousand twenty-six');
      expect(year.ordinal, 'two thousand twenty-sixth');
      expect(year.yearReading, 'twenty twenty-six');

      final grouped = numberCardForToken('1,000')!;
      expect(grouped.reading, 'one thousand');
      expect(grouped.yearReading, isNull);

      expect(numberCardForToken('abc'), isNull);
      expect(numberCardForToken('9999999999999'), isNull); // 13 位超界
    });
  });

  group('M14 · 搜索数字路径', () {
    test('纯数字查询出卡', () {
      final c = numberCardForQuery('123')!;
      expect(c.token, '123');
      expect(c.reading, 'one hundred twenty-three');
    });

    test('英文数字词反查出卡（含组合形）', () {
      expect(numberCardForQuery('twenty')!.token, '20');
      expect(numberCardForQuery('twenty')!.reading, 'twenty');
      expect(numberCardForQuery('twenty-three')!.token, '23');
      expect(numberCardForQuery('two hundred')!.token, '200');
      expect(numberCardForQuery('hundred')!.token, '100');
      expect(numberCardForQuery('billion')!.token, '1000000000');
      expect(numberCardForQuery('banana'), isNull);
    });
  });

  group('M14 · 数字卡 UI', () {
    testWidgets('弹层显示本体与读法，无收藏按钮', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () => showNumberCardSheet(ctx, '123'),
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('123'), findsOneWidget);
      expect(find.text('one hundred twenty-three'), findsOneWidget);
      expect(find.text('one hundred twenty-third'), findsOneWidget);
      expect(find.byIcon(Icons.favorite), findsNothing);
      expect(find.byIcon(Icons.favorite_border), findsNothing);
    });
  });
}
