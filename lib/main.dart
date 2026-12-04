import 'package:flutter/material.dart';

import 'pages/home_page.dart';
import 'services.dart';
import 'state.dart';
import 'store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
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

  ThemeData _theme(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF0F766E),
      brightness: brightness,
    ).copyWith(
      surface: dark ? const Color(0xFF1B1E24) : const Color(0xFFFFFDF8),
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor:
          dark ? const Color(0xFF121417) : const Color(0xFFFAF6EF),
      appBarTheme: AppBarTheme(
        backgroundColor:
            dark ? const Color(0xFF121417) : const Color(0xFFFAF6EF),
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: dark ? const Color(0xFF1B1E24) : Colors.white,
        indicatorColor: scheme.primaryContainer,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.state,
      builder: (context, _) => MaterialApp(
        title: '考研阅读',
        debugShowCheckedModeBanner: false,
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        themeMode: widget.state.darkMode ? ThemeMode.dark : ThemeMode.light,
        home: HomePage(
          data: widget.data,
          dictService: dictService,
          state: widget.state,
        ),
      ),
    );
  }
}
