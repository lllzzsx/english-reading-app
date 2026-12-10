import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// 应用自更新（M21）：检查更新清单 → 下载 APK → 调起系统安装器覆盖安装。
///
/// 分发链路（与构建流水线对齐）：
/// - 版本清单 version.json 主源在自家服务器（M23 起，reading-server
///   的 GET /version），APK 本体也由服务器直供（GET /app.apk）；
///   GitHub（daily-data 分支的 version.json + Releases）降为兜底：
///   服务器拉不到时自动切过去，两边的清单格式完全一致。
/// - APK 签名与历史版本同一把永久钥匙，系统安装器接受覆盖安装、
///   数据不丢。
/// - 本机版本号走平台通道 reading_app/app 的 getVersion（原生侧读
///   PackageManager），不引第三方包。
///
/// 清单地址写死而不是跟着 feedUrl 走：更新通道是 App 的基础设施，
/// 不能被数据源设置误伤。

const kVersionManifestUrl = 'https://altare-1.tail831798.ts.net:8443/version';

/// 兜底清单（GitHub）：服务器不可达时才用。
const kVersionManifestFallbackUrl =
    'https://raw.githubusercontent.com/lllzzsx/english-reading-app/daily-data/version.json';

/// 远端版本信息（version.json 的内容）。
class RemoteVersion {
  final String version;
  final int build;
  final String apkUrl;
  final String notes;

  const RemoteVersion({
    required this.version,
    required this.build,
    required this.apkUrl,
    this.notes = '',
  });

  /// 解析清单 JSON；字段缺失/类型不对返回 null（当作没这个清单，
  /// 不拿半成品去打扰用户）。
  static RemoteVersion? tryParse(String raw) {
    try {
      final m = jsonDecode(raw);
      if (m is! Map<String, dynamic>) return null;
      final version = m['version'];
      final build = m['build'];
      final apkUrl = m['apkUrl'];
      if (version is! String || version.isEmpty) return null;
      if (build is! int || build <= 0) return null;
      if (apkUrl is! String || !apkUrl.startsWith('https://')) return null;
      final notes = m['notes'];
      return RemoteVersion(
        version: version,
        build: build,
        apkUrl: apkUrl,
        notes: notes is String ? notes : '',
      );
    } catch (_) {
      return null;
    }
  }
}

/// 本机已装版本（原生 PackageManager 口径）。
class InstalledVersion {
  final String name;
  final int code;
  const InstalledVersion({required this.name, required this.code});
}

/// 有没有新版：只认 build 号单调递增，version 字符串只作展示。
bool isUpdateAvailable(int currentBuild, int remoteBuild) =>
    remoteBuild > currentBuild;

/// 拉一段文本（可注入替身给测试用）。
typedef UpdateTextFetcher = Future<String> Function(Uri uri);

Future<String> _defaultFetch(Uri uri) async {
  final client = HttpClient();
  client.connectionTimeout = const Duration(seconds: 10);
  try {
    final req = await client.getUrl(uri);
    final resp = await req.close();
    if (resp.statusCode != 200) {
      throw HttpException('HTTP ${resp.statusCode}', uri: uri);
    }
    return resp.transform(utf8.decoder).join();
  } finally {
    client.close();
  }
}

/// 一次检查的结果：本机版本 + 远端版本（拉不到为 null）。
class UpdateCheckResult {
  final InstalledVersion? installed;
  final RemoteVersion? remote;
  const UpdateCheckResult({this.installed, this.remote});

  bool get hasUpdate =>
      installed != null &&
      remote != null &&
      isUpdateAvailable(installed!.code, remote!.build);
}

class UpdateService {
  static const _channel = MethodChannel('reading_app/app');

  final UpdateTextFetcher _fetcher;

  UpdateService({UpdateTextFetcher? fetcher})
      : _fetcher = fetcher ?? _defaultFetch;

  /// 本机版本；非 Android/通道异常时返回 null（检查随之静默放弃）。
  Future<InstalledVersion?> installedVersion() async {
    try {
      final m = await _channel.invokeMapMethod<String, dynamic>('getVersion');
      if (m == null) return null;
      final name = m['name'];
      final code = m['code'];
      if (name is! String || code is! int) return null;
      return InstalledVersion(name: name, code: code);
    } catch (_) {
      return null;
    }
  }

  /// 拉远端清单：先自家服务器，拉不到/内容不对再退 GitHub 兜底；
  /// 两边都失败返回 null。
  Future<RemoteVersion?> fetchRemote() async {
    for (final url in [kVersionManifestUrl, kVersionManifestFallbackUrl]) {
      try {
        final raw = await _fetcher(Uri.parse(url));
        final v = RemoteVersion.tryParse(raw);
        if (v != null) return v;
      } catch (_) {
        // 这一源不行就换下一源，都不行才放弃。
      }
    }
    return null;
  }

  /// 完整检查。[currentBuildOverride] 只给测试用。
  Future<UpdateCheckResult> check({int? currentBuildOverride}) async {
    final installed = currentBuildOverride != null
        ? InstalledVersion(name: '', code: currentBuildOverride)
        : await installedVersion();
    final remote = await fetchRemote();
    return UpdateCheckResult(installed: installed, remote: remote);
  }

  /// 下载目标文件（缓存目录，按 build 号分名，重复点更新不串包）。
  Future<File> _targetFile(int build) async {
    final dir = await getTemporaryDirectory();
    final sub = Directory('${dir.path}/update');
    if (!await sub.exists()) await sub.create(recursive: true);
    return File('${sub.path}/app-update-$build.apk');
  }

  /// 之前下好的包还在不在（下完没装、去开权限又回来的场景）。
  /// 太小的文件视为残缺，不算数。
  Future<File?> existingDownload(int build) async {
    final f = await _targetFile(build);
    if (await f.exists() && await f.length() > 1024 * 1024) return f;
    return null;
  }

  /// 下载 APK。[onProgress] 回调 0..1，未知总长时回调 null（转圈即可）。
  /// 失败抛异常且删掉半截文件，不留残包给下次误用。
  Future<File> download(
    RemoteVersion v,
    void Function(double? progress) onProgress,
  ) async {
    final target = await _targetFile(v.build);
    final tmp = File('${target.path}.part');
    final client = HttpClient();
    try {
      final req = await client.getUrl(Uri.parse(v.apkUrl));
      final resp = await req.close();
      if (resp.statusCode != 200) {
        throw HttpException('下载失败 HTTP ${resp.statusCode}');
      }
      final total = resp.contentLength;
      var received = 0;
      final sink = tmp.openWrite();
      await for (final chunk in resp) {
        sink.add(chunk);
        received += chunk.length;
        onProgress(total > 0 ? received / total : null);
      }
      await sink.close();
      if (await target.exists()) await target.delete();
      await tmp.rename(target.path);
      return target;
    } catch (_) {
      try {
        await tmp.delete();
      } catch (_) {
        // 半截文件删不掉也无妨，下次下载会覆盖 .part。
      }
      rethrow;
    } finally {
      client.close();
    }
  }

  /// 系统是否允许本 App 拉起安装未知来源应用（Android 8+ 的逐应用开关）。
  /// 通道异常时按允许处理，交给安装器自己报错。
  Future<bool> canInstall() async {
    try {
      return await _channel.invokeMethod<bool>('canInstall') ?? true;
    } catch (_) {
      return true;
    }
  }

  /// 打开「允许安装未知应用」的系统设置页（定位到本 App）。
  Future<void> openInstallSettings() async {
    try {
      await _channel.invokeMethod<void>('openInstallSettings');
    } catch (_) {
      // 打不开设置页不致命，用户可自己去系统设置里找。
    }
  }

  /// 调起系统安装器。返回 false = 安装器没拉起来（文件坏了/无可用组件）。
  Future<bool> install(File apk) async {
    try {
      return await _channel.invokeMethod<bool>(
            'installApk',
            {'path': apk.path},
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }
}

// ---------- 自动检查节流（一天最多主动弹一次；忽略过的版本不再弹） ----------

Future<File> _prefsFile() async {
  final dir = await getApplicationDocumentsDirectory();
  return File('${dir.path}/update_state.json');
}

Future<Map<String, dynamic>> _readPrefs() async {
  try {
    final f = await _prefsFile();
    if (!await f.exists()) return {};
    final m = jsonDecode(await f.readAsString());
    return m is Map<String, dynamic> ? m : {};
  } catch (_) {
    return {};
  }
}

String _todayString() {
  final n = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${n.year}-${two(n.month)}-${two(n.day)}';
}

/// 启动自动检查该不该跑：今天还没查过，且清单里的新版没被忽略过。
/// [remoteBuild] 传 null 时只看日期（还没拉到清单，先按日期放行）。
Future<bool> shouldAutoCheck(int? remoteBuild) async {
  final prefs = await _readPrefs();
  if (prefs['lastAutoCheckDay'] == _todayString()) return false;
  if (remoteBuild != null && prefs['dismissedBuild'] == remoteBuild) {
    return false;
  }
  return true;
}

/// 记一笔：今天查过了；[dismissedBuild] 非空 = 用户对这个版本点了
/// 「以后再说」，之后自动检查不再为它弹框（手动检查仍照常显示）。
Future<void> markAutoChecked({int? dismissedBuild}) async {
  final prefs = await _readPrefs();
  prefs['lastAutoCheckDay'] = _todayString();
  if (dismissedBuild != null) prefs['dismissedBuild'] = dismissedBuild;
  try {
    await (await _prefsFile()).writeAsString(jsonEncode(prefs));
  } catch (_) {
    // 记不上就下次多查一次，不值得报错。
  }
}
