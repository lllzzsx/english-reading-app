import 'package:english_reading_app/update.dart';
import 'package:flutter_test/flutter_test.dart';

/// M21 应用自更新：清单解析 + 版本比较 + 检查流程（替身拉取）。
void main() {
  group('RemoteVersion.tryParse', () {
    test('完整清单解析成功', () {
      final v = RemoteVersion.tryParse(
        '{"version":"0.9.20","build":35,'
        '"apkUrl":"https://example.com/app-release.apk","notes":"修复朗读"}',
      );
      expect(v, isNotNull);
      expect(v!.version, '0.9.20');
      expect(v.build, 35);
      expect(v.apkUrl, 'https://example.com/app-release.apk');
      expect(v.notes, '修复朗读');
    });

    test('notes 缺失时默认为空串', () {
      final v = RemoteVersion.tryParse(
        '{"version":"1.0.0","build":2,"apkUrl":"https://example.com/a.apk"}',
      );
      expect(v, isNotNull);
      expect(v!.notes, '');
    });

    test('字段缺失/类型不对一律 null', () {
      expect(RemoteVersion.tryParse('{}'), isNull);
      expect(
        RemoteVersion.tryParse(
            '{"version":"1.0","build":"35","apkUrl":"https://x/a.apk"}'),
        isNull,
      );
      expect(
        RemoteVersion.tryParse(
            '{"version":"1.0","build":0,"apkUrl":"https://x/a.apk"}'),
        isNull,
      );
      expect(
        RemoteVersion.tryParse(
            '{"version":"","build":3,"apkUrl":"https://x/a.apk"}'),
        isNull,
      );
      // apkUrl 必须是 https，防清单被劫持后推任意来源的包。
      expect(
        RemoteVersion.tryParse(
            '{"version":"1.0","build":3,"apkUrl":"http://x/a.apk"}'),
        isNull,
      );
      expect(RemoteVersion.tryParse('not json'), isNull);
      expect(RemoteVersion.tryParse('[1,2]'), isNull);
    });
  });

  group('isUpdateAvailable', () {
    test('只认 build 单调递增', () {
      expect(isUpdateAvailable(34, 35), isTrue);
      expect(isUpdateAvailable(35, 35), isFalse);
      expect(isUpdateAvailable(36, 35), isFalse);
    });
  });

  group('UpdateService.check', () {
    test('远端更新时 hasUpdate 为真', () async {
      final svc = UpdateService(
        fetcher: (_) async =>
            '{"version":"0.9.20","build":35,'
            '"apkUrl":"https://example.com/app-release.apk"}',
      );
      final r = await svc.check(currentBuildOverride: 34);
      expect(r.hasUpdate, isTrue);
      expect(r.remote!.build, 35);
    });

    test('同版或拉不到清单时不误报', () async {
      final same = UpdateService(
        fetcher: (_) async =>
            '{"version":"0.9.19","build":34,'
            '"apkUrl":"https://example.com/app-release.apk"}',
      );
      expect((await same.check(currentBuildOverride: 34)).hasUpdate, isFalse);

      final broken = UpdateService(
        fetcher: (_) async => throw Exception('offline'),
      );
      final r = await broken.check(currentBuildOverride: 34);
      expect(r.remote, isNull);
      expect(r.hasUpdate, isFalse);
    });

    test('主源（服务器）挂了自动退 GitHub 兜底（M23）', () async {
      final seen = <String>[];
      final svc = UpdateService(
        fetcher: (uri) async {
          seen.add(uri.host);
          if (uri.host.contains('tail831798')) {
            throw Exception('server down');
          }
          return '{"version":"0.9.21","build":36,'
              '"apkUrl":"https://example.com/app-release.apk"}';
        },
      );
      final v = await svc.fetchRemote();
      expect(v, isNotNull);
      expect(v!.build, 36);
      expect(seen.length, 2);
    });
  });
}
