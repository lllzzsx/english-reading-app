import 'package:english_reading_app/tts.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('TtsService（注入假通道，不碰真实平台通道）', () {
    test('isAvailable 透传原生结果', () async {
      final yes = TtsService(invokeOverride: (m, args) async => true);
      final no = TtsService(invokeOverride: (m, args) async => false);
      expect(await yes.isAvailable(), isTrue);
      expect(await no.isAvailable(), isFalse);
    });

    test('通道不存在时 isAvailable 返回 false，不抛错', () async {
      final svc = TtsService(
          invokeOverride: (m, args) async =>
              throw MissingPluginException('no plugin'));
      expect(await svc.isAvailable(), isFalse);
    });

    test('speak 把 id 和 text 原样传给原生', () async {
      String? method;
      dynamic args;
      final svc = TtsService(invokeOverride: (m, a) async {
        method = m;
        args = a;
        return true;
      });
      final ok = await svc.speak('para-2', 'Hello world.');
      expect(ok, isTrue);
      expect(method, 'speak');
      expect((args as Map)['id'], 'para-2');
      expect((args as Map)['text'], 'Hello world.');
    });

    test('speak 遇通道缺失抛 TtsUnavailable（界面给友好提示）', () async {
      final svc = TtsService(
          invokeOverride: (m, args) async =>
              throw MissingPluginException('no plugin'));
      expect(() => svc.speak('para-0', 'Hi.'), throwsA(isA<TtsUnavailable>()));
    });

    test('stop 调一次原生 stop；原生报错也被吞掉不打扰', () async {
      var calls = 0;
      final svc = TtsService(invokeOverride: (m, args) async {
        calls++;
        throw PlatformException(code: 'x');
      });
      await svc.stop(); // 不抛错就算过
      expect(calls, 1);
    });
  });
}
