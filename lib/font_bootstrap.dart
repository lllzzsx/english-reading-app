import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 内置字体运行时注册（M6 附记）：Lora / Literata 两家 × 400/500/600/700。
///
/// 原方案是二进制 TTF + pubspec `fonts:` 声明，但推送通道只收 UTF-8
/// 文本、二进制文件推不上去，改为：TTF 以 base64 纯文本存放在
/// assets/fonts_b64/*.b64，启动时解码后用 services 的 FontLoader 按
/// 家族名注册。家族名与 appearance.dart 里 ReaderFontFamily 的
/// fontFamily（'Lora' / 'Literata'）保持一致；同一家族的四档字重
/// 注册进同一个 FontLoader，引擎按字体文件自带的 OS/2 字重元数据
/// 做 FontWeight 匹配，设置页的粗细选择行为与 pubspec 方案无差别。
///
/// 失败容忍：任何一个文件解码/注册失败只跳过该文件，其余照常；
/// 整体异常也只记日志，绝不抛错、绝不阻塞启动（退回系统字体）。

/// 一个待注册的字体文件：家族名 + 名义字重 + base64 资产路径。
class BundledFontFile {
  final String family;
  final int weight;
  final String asset;
  const BundledFontFile(this.family, this.weight, this.asset);
}

/// 字体清单（2 家族 × 4 字重），测试与加载共用同一份。
const List<BundledFontFile> bundledFontManifest = [
  BundledFontFile('Lora', 400, 'assets/fonts_b64/lora_regular.b64'),
  BundledFontFile('Lora', 500, 'assets/fonts_b64/lora_medium.b64'),
  BundledFontFile('Lora', 600, 'assets/fonts_b64/lora_semibold.b64'),
  BundledFontFile('Lora', 700, 'assets/fonts_b64/lora_bold.b64'),
  BundledFontFile('Literata', 400, 'assets/fonts_b64/literata_regular.b64'),
  BundledFontFile('Literata', 500, 'assets/fonts_b64/literata_medium.b64'),
  BundledFontFile('Literata', 600, 'assets/fonts_b64/literata_semibold.b64'),
  BundledFontFile('Literata', 700, 'assets/fonts_b64/literata_bold.b64'),
];

/// 解码并注册全部内置字体。main() 在 runApp 前 await 本函数；
/// 资产都在本地、体积小，正常情况毫秒级完成。任何失败都被吞掉
/// 并退回系统字体，不影响启动。[bundle] 仅供测试注入。
Future<void> loadBundledFonts({AssetBundle? bundle}) async {
  final assetBundle = bundle ?? rootBundle;
  final byFamily = <String, List<BundledFontFile>>{};
  for (final file in bundledFontManifest) {
    byFamily.putIfAbsent(file.family, () => []).add(file);
  }
  await Future.wait(byFamily.entries.map((entry) async {
    try {
      final loader = FontLoader(entry.key);
      var added = 0;
      for (final file in entry.value) {
        try {
          final text = await assetBundle.loadString(file.asset);
          final bytes = base64Decode(text.trim());
          loader.addFont(Future.value(ByteData.view(
            bytes.buffer,
            bytes.offsetInBytes,
            bytes.lengthInBytes,
          )));
          added++;
        } catch (e) {
          debugPrint('内置字体 ${file.asset} 解码失败，跳过：$e');
        }
      }
      if (added > 0) {
        await loader.load();
      }
    } catch (e) {
      debugPrint('内置字体家族 ${entry.key} 注册失败，退回系统字体：$e');
    }
  }));
}
