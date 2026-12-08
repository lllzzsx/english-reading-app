import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';

import 'package:english_reading_app/cloud_sync.dart';
import 'package:flutter_test/flutter_test.dart';

/// M19 测试（0.9.16 连通性诊断）：代理字符串解析与 findProxy 裁决、
/// 备用地址互换、连接层失败判定、异常细节透传（设置页小字展示）。

void main() {
  group('parseCloudProxy（代理字符串解析）', () {
    test('裸 host:port 原样归一', () {
      expect(parseCloudProxy('127.0.0.1:7890'), '127.0.0.1:7890');
      expect(parseCloudProxy('  127.0.0.1:7890  '), '127.0.0.1:7890');
    });

    test('带 scheme / 尾随斜杠也能解析', () {
      expect(parseCloudProxy('http://127.0.0.1:7890'), '127.0.0.1:7890');
      expect(parseCloudProxy('http://127.0.0.1:7890/'), '127.0.0.1:7890');
      expect(parseCloudProxy('socks5://10.0.0.2:1080'), '10.0.0.2:1080');
    });

    test('主机名形式也行', () {
      expect(parseCloudProxy('proxy.local:3128'), 'proxy.local:3128');
    });

    test('空 / 格式不对一律 null（= 直连）', () {
      expect(parseCloudProxy(''), isNull);
      expect(parseCloudProxy('   '), isNull);
      expect(parseCloudProxy('127.0.0.1'), isNull, reason: '没端口');
      expect(parseCloudProxy('127.0.0.1:abc'), isNull, reason: '端口非数字');
      expect(parseCloudProxy(':7890'), isNull, reason: '没主机');
      expect(parseCloudProxy('127.0.0.1:0'), isNull, reason: '端口 0 无效');
      expect(parseCloudProxy('127.0.0.1:70000'), isNull, reason: '端口越界');
      expect(parseCloudProxy('随便写点啥'), isNull);
    });
  });

  group('cloudFindProxyValue（findProxy 裁决）', () {
    test('没代理直连，有代理走 PROXY', () {
      expect(cloudFindProxyValue(null), 'DIRECT');
      expect(cloudFindProxyValue(''), 'DIRECT');
      expect(cloudFindProxyValue('127.0.0.1:7890'), 'PROXY 127.0.0.1:7890');
    });

    test('解析 + 裁决串起来：用户填 http:// 也能用', () {
      expect(cloudFindProxyValue(parseCloudProxy('http://127.0.0.1:7890')),
          'PROXY 127.0.0.1:7890');
      expect(cloudFindProxyValue(parseCloudProxy('')), 'DIRECT');
    });
  });

  group('alternateCloudServerUrl（已知地址互为备胎）', () {
    test('HTTPS Funnel <-> 明文 HTTP 互换', () {
      expect(alternateCloudServerUrl(defaultCloudServerUrl),
          legacyCloudServerUrl);
      expect(alternateCloudServerUrl(legacyCloudServerUrl),
          defaultCloudServerUrl);
    });

    test('带尾随斜杠也认', () {
      expect(alternateCloudServerUrl('$defaultCloudServerUrl/'),
          legacyCloudServerUrl);
    });

    test('用户自改的未知地址不乱换', () {
      expect(alternateCloudServerUrl('http://192.168.1.5:9000'), isNull);
      expect(alternateCloudServerUrl(''), isNull);
    });
  });

  group('isConnectionLevelFailure（换址重试的触发条件）', () {
    test('没拿到 HTTP 响应（statusCode null）才算连接层失败', () {
      expect(isConnectionLevelFailure(const CloudException(null)), isTrue);
      expect(isConnectionLevelFailure(const CloudException(401)), isFalse);
      expect(isConnectionLevelFailure(const CloudException(500)), isFalse);
      expect(isConnectionLevelFailure(const CloudException(404)), isFalse);
    });
  });

  group('describeCloudError（诊断细节拼装）', () {
    test('含异常原文与试过的 URL', () {
      final d = describeCloudError(
        const SocketException('Failed host lookup'),
        Uri.parse('https://example.test:8443/auth'),
      );
      expect(d, contains('Failed host lookup'));
      expect(d, contains('https://example.test:8443/auth'));
    });

    test('换行压平、超长截断', () {
      final d = describeCloudError(
        Exception('a\nb${'x' * 400}'),
        Uri.parse('http://h:1/auth'),
      );
      expect(d.contains('\n'), isFalse);
      expect(d.length, lessThan(330));
    });
  });

  group('CloudClient 异常细节透传（假 HTTP 层）', () {
    test('底层抛 SocketException：auth 抛出带细节的 CloudException', () async {
      final client = CloudClient(
        baseUrl: 'https://example.test:8443',
        httpOverride: (req) async =>
            throw const SocketException('Failed host lookup: example.test'),
      );
      await expectLater(
        client.auth('alice', 'pw'),
        throwsA(isA<CloudException>()
            .having((e) => e.statusCode, 'statusCode', isNull)
            .having((e) => e.detail, 'detail', contains('Failed host lookup'))
            .having((e) => e.detail, 'detail',
                contains('https://example.test:8443/auth'))),
      );
    });

    test('HTTP 状态失败也带细节（状态码 + URL）', () async {
      final client = CloudClient(
        baseUrl: 'http://h:25977',
        httpOverride: (req) async =>
            CloudHttpResponse(500, utf8.encode('boom')),
      );
      await expectLater(
        client.auth('alice', 'pw'),
        throwsA(isA<CloudException>()
            .having((e) => e.statusCode, 'statusCode', 500)
            .having((e) => e.detail, 'detail', contains('HTTP 500'))
            .having((e) => e.detail, 'detail', contains('http://h:25977/auth'))),
      );
    });

    test('fetchSync 的网络失败同样带细节', () async {
      final client = CloudClient(
        baseUrl: defaultCloudServerUrl,
        token: 'tok',
        httpOverride: (req) async =>
            throw const HttpException('Connection closed'),
      );
      await expectLater(
        client.fetchSync(),
        throwsA(isA<CloudException>()
            .having((e) => e.statusCode, 'statusCode', isNull)
            .having((e) => e.detail, 'detail', contains('Connection closed'))
            .having((e) => e.detail, 'detail', contains('/sync'))),
      );
    });

    test('代理参数可传（直连/代理两种构建都不炸，请求构建不变）', () async {
      String? seenUrl;
      final client = CloudClient(
        baseUrl: 'http://h:25977',
        proxy: 'http://127.0.0.1:7890',
        httpOverride: (req) async {
          seenUrl = req.url.toString();
          return CloudHttpResponse(
              200, utf8.encode(jsonEncode({'token': 'tok-1'})));
        },
      );
      expect(await client.auth('alice', 'pw'), 'tok-1');
      expect(seenUrl, 'http://h:25977/auth');
    });
  });
}
