import 'dart:async';

import 'package:flutter/material.dart';

import 'appearance.dart';
import 'font_bootstrap.dart';
import 'pages/home_page.dart';
import 'services.dart';
import 'state.dart';
import 'store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 内置字体（Lora / Literata）运行时注册：base64 资产解码后走
  // FontLoader，必须赶在第一帧用到字体前完成；失败自动退回系统
  // 字体、不阻塞启动（见 font_bootstrap.dart）。
  await loadBundledFonts();
  final data = DataService();
  await data.load();
  // M3：先从本地存储恢复收藏/已读/设置/译文缓存，再启动界面。
  final store = await AppStore.load();
  final state = AppState(store: store);
  await state.init();
  // 每日文章：先用上次缓存的远程数据替换内置样例（不等网络）；
  // 今天的补拉在 HomePage 打开后由 checkDailyFeed 触发。
  await state.applyCachedFeed(data);
  // 文章库播种：当前文章（内置样例或缓存的远程数据）先收进库，
  // 保证第一次打开就有文章库，收藏的文章从此长期有原文可回。
  state.mergeIntoLibrary(data.articles);
  // 云端同步启动拉取（M18）：登录过才有动作；全程静默失败
  // （离线优先，本地是主本），不挡首屏。
  unawaited(state.cloudSyncNow());
  runApp(ReadingApp(data: data, state: state));
}

class ReadingApp extends StatefulWidget {
  final DataService data;
  final AppState state;
  const ReadingApp({super.key, required this.data, required this.state});

  @override
  State<ReadingApp> createState() => _ReadingAppState();
}

class _ReadingAppState extends State<ReadingApp> {
  late final DictionaryService dictService = DictionaryService(widget.data);

  /// 按当前主题四要素（明暗/背景/卡片/主色）拼整套 ThemeData（M5 阶段 B）。
  ThemeData _themeFor(AppPalette palette) {
    final dark = palette.brightness == Brightness.dark;
    final baseScheme = ColorScheme.fromSeed(
      seedColor: palette.seed,
      brightness: palette.brightness,
    );
    // 锁定 Claude 风格的暖中性文字、极细暖灰边框与纯正陶土主色，
    // 避免 Material 3 自动推导把主色漂灰或给深色模式混入冷蓝调。
    final scheme = baseScheme.copyWith(
      primary: palette.seed,
      surface: palette.surface,
      onSurface: dark ? const Color(0xFFECEAE4) : const Color(0xFF1F1E1D),
      onSurfaceVariant:
          dark ? const Color(0xFFA8A49B) : const Color(0xFF5E5B54),
      outline: dark ? const Color(0xFF8C887E) : const Color(0xFF7B776E),
      outlineVariant:
          dark ? const Color(0xFF3C3A35) : const Color(0xFFE4E1D8),
      surfaceContainerHighest:
          dark ? const Color(0xFF33322E) : const Color(0xFFECEAE2),
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: palette.background,
      appBarTheme: AppBarTheme(
        backgroundColor: palette.background,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant.withOpacity(dark ? 0.45 : 0.65),
        thickness: 0.8,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: palette.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        height: 68,
        indicatorColor: scheme.primary.withOpacity(dark ? 0.24 : 0.12),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(
            color: selected ? scheme.primary : scheme.onSurfaceVariant,
            size: 23,
          );
        }),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? scheme.primary : scheme.onSurfaceVariant,
          );
        }),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.state,
      builder: (context, _) {
        final palette = paletteFor(widget.state.appearance.theme);
        final theme = _themeFor(palette);
        return MaterialApp(
          title: '考研阅读',
          debugShowCheckedModeBanner: false,
          theme: theme,
          darkTheme: theme,
          themeMode: palette.brightness == Brightness.dark
              ? ThemeMode.dark
              : ThemeMode.light,
          home: HomePage(
            data: widget.data,
            dictService: dictService,
            state: widget.state,
          ),
        );
      },
    );
  }
}
