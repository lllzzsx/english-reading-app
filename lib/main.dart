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
    final scheme = ColorScheme.fromSeed(
      seedColor: palette.seed,
      brightness: palette.brightness,
    ).copyWith(surface: palette.surface);
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: palette.background,
      appBarTheme: AppBarTheme(
        backgroundColor: palette.background,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: dark ? palette.surface : Colors.white,
        indicatorColor: scheme.primaryContainer,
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
