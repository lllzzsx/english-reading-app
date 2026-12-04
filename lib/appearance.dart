import 'package:flutter/material.dart';

/// 外观设置（M5 阶段 B）：主题配色 + 阅读字体，全 App 统一走这一套。
///
/// - 主题四套：纸书 / 纯白 / 青瓷 / 墨夜（深色并入主题，不再有单独的
///   深色开关；选墨夜即深色）。
/// - 字体只在设置页调：字体三选、字号 15–24 连续滑杆、粗细三选；
///   阅读页与查词详情页共用，改完即时生效、持久化（存盘格式在本文件
///   的 toJson/fromJson，store 只负责落盘）。
/// 本文件只放纯数据与映射（可单测），不依赖状态与存储。

/// 主题配色 id + 展示名。
enum AppThemeId {
  paper('paper', '纸书'),
  white('white', '纯白'),
  porcelain('porcelain', '青瓷'),
  night('night', '墨夜');

  final String id;
  final String label;
  const AppThemeId(this.id, this.label);

  static AppThemeId fromId(String? id) {
    for (final t in values) {
      if (t.id == id) return t;
    }
    return AppThemeId.paper;
  }

  bool get isDark => this == AppThemeId.night;
}

/// 阅读字体五选（M6 起内置两款开源衬线）。fontFamily 为 null = 不指定，
/// 跟随系统默认字体；'Lora' / 'Literata' 是启动时由 font_bootstrap.dart
/// 从 base64 资产（assets/fonts_b64/）解码后用 FontLoader 注册的内置
/// 字体家族名（400/500/600/700 四档真实字重），
/// 'Georgia' / 'Roboto' 是系统字体名（设备没有时自动退回平台默认）。
enum ReaderFontFamily {
  serif('serif', '系统衬线', 'Georgia'),
  sans('sans', '系统无衬线', 'Roboto'),
  lora('lora', '暖衬线·Lora', 'Lora'),
  literata('literata', '书卷·Literata', 'Literata'),
  system('system', '系统默认', null);

  final String id;
  final String label;
  final String? fontFamily;
  const ReaderFontFamily(this.id, this.label, this.fontFamily);

  static ReaderFontFamily fromId(String? id) {
    for (final f in values) {
      if (f.id == id) return f;
    }
    return ReaderFontFamily.serif;
  }
}

/// 阅读粗细三选。
enum ReaderFontWeight {
  regular('regular', '常规', FontWeight.w400),
  medium('medium', '中粗', FontWeight.w500),
  bold('bold', '粗', FontWeight.w700);

  final String id;
  final String label;
  final FontWeight weight;
  const ReaderFontWeight(this.id, this.label, this.weight);

  static ReaderFontWeight fromId(String? id) {
    for (final w in values) {
      if (w.id == id) return w;
    }
    return ReaderFontWeight.regular;
  }
}

/// 一套主题的四要素：明暗、背景、卡片面、主色种子。
/// 文字色不单独存：由 ColorScheme.fromSeed 按明暗推导（onSurface），
/// 保证四套主题下文字对比度都达标。
class AppPalette {
  final Brightness brightness;
  final Color background; // 脚手架背景
  final Color surface; // 卡片/弹层表面
  final Color seed; // 主色种子（其余色阶由 fromSeed 推导）

  const AppPalette({
    required this.brightness,
    required this.background,
    required this.surface,
    required this.seed,
  });
}

/// 四套主题的调色板（纯函数，可单测）。
AppPalette paletteFor(AppThemeId theme) {
  switch (theme) {
    case AppThemeId.paper:
      // Claude 标志暖陶纸书：暖石膏米底 (#F4F3EE) + 柔白卡面 (#FAF9F5) + 陶土赤橙主色 (#C96442)。
      return const AppPalette(
        brightness: Brightness.light,
        background: Color(0xFFF4F3EE),
        surface: Color(0xFFFAF9F5),
        seed: Color(0xFFC96442),
      );
    case AppThemeId.white:
      // Claude 极简浅白：微暖白底 (#FAF9F6) + 纯白卡面 (#FFFFFF) + 深陶红点缀 (#B85A3A)。
      return const AppPalette(
        brightness: Brightness.light,
        background: Color(0xFFFAF9F6),
        surface: Color(0xFFFFFFFF),
        seed: Color(0xFFB85A3A),
      );
    case AppThemeId.porcelain:
      // 鼠尾草灰绿（自然低饱和，与 Claude 泥土系审美一致）。
      return const AppPalette(
        brightness: Brightness.light,
        background: Color(0xFFEFF2EE),
        surface: Color(0xFFFAFCFA),
        seed: Color(0xFF4A6B5D),
      );
    case AppThemeId.night:
      // Claude 标志暖炭深色：无蓝光暖炭底 (#21201E) + 暖深灰卡面 (#2B2A27) + 暖珊瑚陶土 (#D97757)。
      return const AppPalette(
        brightness: Brightness.dark,
        background: Color(0xFF21201E),
        surface: Color(0xFF2B2A27),
        seed: Color(0xFFD97757),
      );
  }
}

/// 字号合法区间（设置页滑杆与存盘夹紧共用）。
const double kMinReaderFontSize = 15;
const double kMaxReaderFontSize = 24;

double clampReaderFontSize(double v) =>
    v.clamp(kMinReaderFontSize, kMaxReaderFontSize).toDouble();

/// 外观设置的完整快照（主题 + 字体三件套）。
class AppAppearance {
  final AppThemeId theme;
  final double fontSize;
  final ReaderFontFamily fontFamily;
  final ReaderFontWeight fontWeight;

  const AppAppearance({
    this.theme = AppThemeId.paper,
    this.fontSize = 18.5,
    this.fontFamily = ReaderFontFamily.serif,
    this.fontWeight = ReaderFontWeight.regular,
  });

  AppAppearance copyWith({
    AppThemeId? theme,
    double? fontSize,
    ReaderFontFamily? fontFamily,
    ReaderFontWeight? fontWeight,
  }) =>
      AppAppearance(
        theme: theme ?? this.theme,
        fontSize:
            fontSize == null ? this.fontSize : clampReaderFontSize(fontSize),
        fontFamily: fontFamily ?? this.fontFamily,
        fontWeight: fontWeight ?? this.fontWeight,
      );

  Map<String, dynamic> toJson() => {
        'theme': theme.id,
        'fontSize': fontSize,
        'fontFamily': fontFamily.id,
        'fontWeight': fontWeight.id,
      };

  /// 容忍读：字段缺失/类型不对/枚举值不认识一律退回默认，不让一份
  /// 坏设置把 App 起不来（与 store 的整体容错口径一致）。
  factory AppAppearance.fromJson(Map<String, dynamic> j) {
    String? asId(Object? v) => v is String ? v : null;
    final rawSize = j['fontSize'];
    return AppAppearance(
      theme: AppThemeId.fromId(asId(j['theme'])),
      fontSize: rawSize is num
          ? clampReaderFontSize(rawSize.toDouble())
          : const AppAppearance().fontSize,
      fontFamily: ReaderFontFamily.fromId(asId(j['fontFamily'])),
      fontWeight: ReaderFontWeight.fromId(asId(j['fontWeight'])),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AppAppearance &&
      other.theme == theme &&
      other.fontSize == fontSize &&
      other.fontFamily == fontFamily &&
      other.fontWeight == fontWeight;

  @override
  int get hashCode => Object.hash(theme, fontSize, fontFamily, fontWeight);
}

/// 阅读正文样式：阅读页与查词详情页共用（同一套字体设置）。
/// [height] 默认 1.55（M5 阶段 A 收紧后的行高）。
TextStyle buildReaderTextStyle(
  AppAppearance appearance, {
  Color? color,
  double height = 1.55,
}) =>
    TextStyle(
      fontSize: appearance.fontSize,
      fontFamily: appearance.fontFamily.fontFamily,
      fontWeight: appearance.fontWeight.weight,
      height: height,
      color: color,
    );
