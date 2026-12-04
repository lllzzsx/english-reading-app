import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:english_reading_app/font_bootstrap.dart';

/// 每个 .b64 资产解码后应得的 TTF 字节数（= 原始静态 TTF 文件大小，
/// 转换时逐字节比对过）。资产被误改/截断时这张表会立刻报错。
const Map<String, int> _expectedDecodedLengths = {
  'assets/fonts_b64/lora_regular.b64': 47396,
  'assets/fonts_b64/lora_medium.b64': 47452,
  'assets/fonts_b64/lora_semibold.b64': 47480,
  'assets/fonts_b64/lora_bold.b64': 47112,
  'assets/fonts_b64/literata_regular.b64': 48464,
  'assets/fonts_b64/literata_medium.b64': 48516,
  'assets/fonts_b64/literata_semibold.b64': 48568,
  'assets/fonts_b64/literata_bold.b64': 49056,
};

/// 永远读不到资产的假 bundle，用来验加载的失败容忍。
class _BrokenBundle extends AssetBundle {
  @override
  Future<ByteData> load(String key) =>
      Future.error(StateError('broken bundle'));

  @override
  Future<String> loadString(String key, {bool cache = true}) =>
      Future.error(StateError('broken bundle'));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('bundledFontManifest', () {
    test('覆盖 2 个家族 × 4 档字重，共 8 个文件', () {
      expect(bundledFontManifest, hasLength(8));
      final byFamily = <String, Set<int>>{};
      for (final f in bundledFontManifest) {
        byFamily.putIfAbsent(f.family, () => {}).add(f.weight);
      }
      expect(byFamily.keys, containsAll(<String>['Lora', 'Literata']));
      for (final entry in byFamily.entries) {
        expect(entry.value, {400, 500, 600, 700},
            reason: '${entry.key} 应有 400/500/600/700 四档');
      }
      // 清单里的资产路径两两不重，且与完整性表一一对应。
      final assets = bundledFontManifest.map((f) => f.asset).toSet();
      expect(assets, hasLength(8));
      expect(assets, _expectedDecodedLengths.keys.toSet());
    });
  });

  group('base64 资产完整性', () {
    test('全部 .b64 解码后是等长的真 TTF（sfnt 魔数 + 字节数）', () async {
      for (final entry in _expectedDecodedLengths.entries) {
        final text = await rootBundle.loadString(entry.key);
        final bytes = base64Decode(text.trim());
        expect(bytes.length, entry.value, reason: '${entry.key} 解码长度不符');
        // TTF 的 sfnt 版本号固定为 0x00010000。
        expect(bytes.sublist(0, 4), [0x00, 0x01, 0x00, 0x00],
            reason: '${entry.key} 缺 TTF 魔数');
      }
    });

    test('lora_regular 往返：解码字节与预期长度、魔数一致', () async {
      final text =
          await rootBundle.loadString('assets/fonts_b64/lora_regular.b64');
      final bytes = base64Decode(text.trim());
      expect(bytes.length, 47396);
      expect(bytes[0], 0x00);
      expect(bytes[1], 0x01);
      expect(bytes[2], 0x00);
      expect(bytes[3], 0x00);
    });
  });

  group('loadBundledFonts 失败容忍', () {
    test('资产全读不到时不抛错、正常返回', () async {
      await expectLater(
        loadBundledFonts(bundle: _BrokenBundle()),
        completes,
      );
    });

    test('真实资产走一遍完整注册流程不抛错', () async {
      await expectLater(loadBundledFonts(), completes);
    });
  });
}
