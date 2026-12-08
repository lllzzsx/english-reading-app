import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

/// 云端账号（M18）：同步 + Deepgram 中转朗读的客户端。
///
/// 隐私口径（主人定）：同步内容（设置含三个 API Key + 收藏）在
/// 手机上先加密再上传——密钥由账号密码经 PBKDF2-HMAC-SHA256
/// （10 万轮）派生，AES-256-GCM 加密；服务器只存不透明密文 +
/// updated_at，永远读不到明文。盐随机生成一次、随会话存手机本地
/// 并写进每个密文信封（登录时靠它重派生密钥验密码）；派生密钥
/// 也只存手机本地（与本地明文存 Key 同一信任级别——加密防的是
/// 服务器，不是本机）。
/// 中转朗读：Deepgram Key 不进同步密文给服务器读，而是每次请求
/// 放在 X-Deepgram-Key 头里带给服务器，服务器只用于这一次上游
/// 调用、不落库（见后端 server.py 的 /tts）。

/// 设置页预置的服务器地址：0.9.15 起改走 Tailscale Funnel 的 HTTPS
/// 入口（手机实测不挂梯子可达）；老的明文 HTTP 公网端口仍在服务，
/// 用户可在设置里手动改回（清单里只为该主机放行了 cleartext）。
const defaultCloudServerUrl = 'https://altare-1.tail831798.ts.net:8443';

/// 0.9.14 的旧默认地址（明文 HTTP）。存量安装里存的地址恰好等于它
/// 时，加载时迁移到新默认；用户手改过的任何其他地址一律不动。
const legacyCloudServerUrl = 'http://sg-sgp01.altare.global:25977';

/// PBKDF2 迭代轮数（与后端存密码摘要的量级对齐，手机上派生一次
/// 约百毫秒级，只在登录时发生）。
const syncKdfIterations = 100000;

/// 同步信封解不开：密码不对、密文损坏、格式不对一律归到这里——
/// 调用方只知道「这份云端数据解不开」，本地数据不许动。
class SyncDecryptException implements Exception {
  const SyncDecryptException();
  @override
  String toString() => '云端数据无法解密';
}

/// 同步信封加解密（纯协议层，可单测）：
/// 信封 = JSON {v, salt, nonce, data}，data = 密文 || 16 字节 GCM tag，
/// 全部 base64。盐在信封里是因为登录流程要先从信封取出盐、
/// 用输入的密码派生密钥再试解密——解得开 = 密码对得上这份数据。
class SyncCrypto {
  static final _rng = Random.secure();

  static List<int> newSalt() =>
      List<int>.generate(16, (_) => _rng.nextInt(256));

  static Pbkdf2 get _kdf =>
      Pbkdf2.hmacSha256(iterations: syncKdfIterations, bits: 256);

  static AesGcm get _aead => AesGcm.with256bits();

  /// 密码 + 盐 -> 32 字节派生密钥（登录时调用一次，会话内复用）。
  static Future<List<int>> deriveKeyBytes(
      String password, List<int> salt) async {
    final key = await _kdf.deriveKey(
      secretKey: SecretKey(utf8.encode(password)),
      nonce: salt,
    );
    return key.extractBytes();
  }

  /// 取信封里的盐（不解密）；信封坏了返回 null。
  static List<int>? envelopeSalt(String envelope) {
    try {
      final env = jsonDecode(envelope);
      if (env is! Map) return null;
      final salt = env['salt'];
      if (salt is! String) return null;
      return base64Decode(salt);
    } catch (_) {
      return null;
    }
  }

  /// 用派生密钥加密同步 payload，产出信封字符串。
  static Future<String> encryptBytes(
    List<int> keyBytes,
    List<int> salt,
    Map<String, dynamic> payload,
  ) async {
    final box = await _aead.encrypt(
      utf8.encode(jsonEncode(payload)),
      secretKey: SecretKey(keyBytes),
    );
    return jsonEncode({
      'v': 1,
      'salt': base64Encode(salt),
      'nonce': base64Encode(box.nonce),
      'data': base64Encode([...box.cipherText, ...box.mac.bytes]),
    });
  }

  /// 用派生密钥解信封；任何不对都抛 [SyncDecryptException]。
  static Future<Map<String, dynamic>> decryptBytes(
      List<int> keyBytes, String envelope) async {
    try {
      final env = jsonDecode(envelope);
      if (env is! Map) throw const SyncDecryptException();
      final nonce = base64Decode(env['nonce'] as String);
      final combined = base64Decode(env['data'] as String);
      if (combined.length <= 16) throw const SyncDecryptException();
      final cipher = combined.sublist(0, combined.length - 16);
      final mac = Mac(combined.sublist(combined.length - 16));
      final clear = await _aead.decrypt(
        SecretBox(cipher, nonce: nonce, mac: mac),
        secretKey: SecretKey(keyBytes),
      );
      final decoded = jsonDecode(utf8.decode(clear));
      if (decoded is! Map<String, dynamic>) {
        throw const SyncDecryptException();
      }
      return decoded;
    } on SyncDecryptException {
      rethrow;
    } catch (_) {
      throw const SyncDecryptException();
    }
  }
}

/// 同步方向裁决（last-write-wins，纯函数）：
/// 云端有 blob 且比本地新 -> 用云端；本地比云端新 -> 推本地；
/// 云端没 blob 但本地有数据 -> 推本地（首同步）；其余 = 已同步。
enum SyncDecision { applyRemote, pushLocal, inSync }

SyncDecision decideSync({
  required int localUpdatedAt,
  required int remoteUpdatedAt,
  required bool hasRemoteBlob,
}) {
  if (hasRemoteBlob && remoteUpdatedAt > localUpdatedAt) {
    return SyncDecision.applyRemote;
  }
  if (localUpdatedAt > remoteUpdatedAt) return SyncDecision.pushLocal;
  if (!hasRemoteBlob && localUpdatedAt > 0) return SyncDecision.pushLocal;
  return SyncDecision.inSync;
}

/// 一次云端请求的全部材料（与 buildDeepgramRequest 同款：
/// 真实发送与假客户端共用一条构建路径）。
class CloudHttpRequest {
  final String method;
  final Uri url;
  final Map<String, String> headers;
  final List<int> bodyBytes;

  const CloudHttpRequest({
    required this.method,
    required this.url,
    required this.headers,
    required this.bodyBytes,
  });

  String get body => utf8.decode(bodyBytes);
}

class CloudHttpResponse {
  final int statusCode;
  final List<int> bodyBytes;
  const CloudHttpResponse(this.statusCode, this.bodyBytes);
  String get body => utf8.decode(bodyBytes, allowMalformed: true);
}

/// 测试注入点：替换真实 HTTP 发送。
typedef CloudHttpOverride = Future<CloudHttpResponse> Function(
    CloudHttpRequest request);

/// 云端请求失败：带状态码（网络层失败时为 null），界面据此给人话。
/// [detail] 是底层异常的诊断原文（异常消息 + 试过的 URL），设置页
/// 以小字展示——截图就能分清是 DNS 查不到、超时、连接被拒、
/// TLS 握手失败还是服务器回了 HTTP 状态码（0.9.16 诊断版加）。
class CloudException implements Exception {
  final int? statusCode;
  final String? detail;
  const CloudException(this.statusCode, {this.detail});
  @override
  String toString() => detail == null
      ? 'CloudException($statusCode)'
      : 'CloudException($statusCode, $detail)';
}

/// 已知服务器地址互为备胎：HTTPS Funnel 入口 <-> 明文 HTTP 公网
/// 端口。登录时连接层失败（压根没连上）自动换另一个试；传进来的
/// 地址不是这两个已知地址之一（用户自改的）返回 null，不乱换。
String? alternateCloudServerUrl(String url) {
  final u = _base(url.trim());
  if (u == defaultCloudServerUrl) return legacyCloudServerUrl;
  if (u == legacyCloudServerUrl) return defaultCloudServerUrl;
  return null;
}

/// 连接层失败 = 没拿到任何 HTTP 响应（DNS/超时/被拒/TLS 都算）。
/// 只有这种失败才值得换地址重试；401/500 是服务器明确回话了，
/// 换个地址也是同一台服务器，没意义。
bool isConnectionLevelFailure(CloudException e) => e.statusCode == null;

/// 解析用户填的代理（云端账号卡片「代理（可空）」）：接受
/// `127.0.0.1:7890`、`http://127.0.0.1:7890`、带尾随斜杠等写法，
/// 归一成 `host:port`；空或格式不对返回 null（= 直连）。
/// 存在的原因：手机浏览器吃系统代理、Flutter 不吃——挂着
/// FlClash 之类代理时浏览器能开的地址 App 直连未必通，这时把
/// 代理地址（如 127.0.0.1:7890）填进来让云端请求也走代理。
String? parseCloudProxy(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return null;
  final scheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').firstMatch(s);
  if (scheme != null) s = s.substring(scheme.end);
  final slash = s.indexOf('/');
  if (slash >= 0) s = s.substring(0, slash);
  final at = s.lastIndexOf('@');
  if (at >= 0) s = s.substring(at + 1);
  final m = RegExp(r'^(.+):(\d{1,5})$').firstMatch(s);
  if (m == null) return null;
  final host = m.group(1)!.trim();
  final port = int.parse(m.group(2)!);
  if (host.isEmpty || port <= 0 || port > 65535) return null;
  return '$host:$port';
}

/// HttpClient.findProxy 的返回值：没代理 = DIRECT，有 = PROXY。
String cloudFindProxyValue(String? normalizedProxy) =>
    (normalizedProxy == null || normalizedProxy.isEmpty)
        ? 'DIRECT'
        : 'PROXY $normalizedProxy';

/// 把底层异常翻成一行诊断细节：异常原文（压掉换行、截断）+ URL。
String describeCloudError(Object error, Uri url) {
  var msg = error.toString().replaceAll('\n', ' ');
  if (msg.length > 300) msg = '${msg.substring(0, 300)}…';
  return '$msg @ $url';
}

String _base(String baseUrl) =>
    baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl;

Map<String, String> _authHeaders(String token) => {
      'Content-Type': 'application/json; charset=utf-8',
      'Authorization': 'Bearer $token',
    };

/// 纯函数：登录/注册请求（服务器口径：首次登录即注册并设密码）。
CloudHttpRequest buildAuthRequest(
    String baseUrl, String username, String password) {
  return CloudHttpRequest(
    method: 'POST',
    url: Uri.parse('${_base(baseUrl)}/auth'),
    headers: const {'Content-Type': 'application/json; charset=utf-8'},
    bodyBytes:
        utf8.encode(jsonEncode({'username': username, 'password': password})),
  );
}

/// 纯函数：拉同步 blob 请求。
CloudHttpRequest buildFetchSyncRequest(String baseUrl, String token) {
  return CloudHttpRequest(
    method: 'GET',
    url: Uri.parse('${_base(baseUrl)}/sync'),
    headers: _authHeaders(token),
    bodyBytes: const [],
  );
}

/// 纯函数：推同步 blob 请求（密文信封 + updated_at）。
CloudHttpRequest buildPushSyncRequest(
    String baseUrl, String token, String blob, int updatedAt) {
  return CloudHttpRequest(
    method: 'PUT',
    url: Uri.parse('${_base(baseUrl)}/sync'),
    headers: _authHeaders(token),
    bodyBytes:
        utf8.encode(jsonEncode({'blob': blob, 'updated_at': updatedAt})),
  );
}

/// 纯函数：中转朗读请求。Deepgram Key 只放请求头（服务器用完即弃）。
CloudHttpRequest buildRelayTtsRequest(
    String baseUrl, String token, String deepgramKey, String text) {
  return CloudHttpRequest(
    method: 'POST',
    url: Uri.parse('${_base(baseUrl)}/tts'),
    headers: {
      ..._authHeaders(token),
      'X-Deepgram-Key': deepgramKey,
    },
    bodyBytes: utf8.encode(jsonEncode({'text': text})),
  );
}

/// 云端客户端：登录、同步拉/推、中转朗读取音频。
/// 所有方法失败抛 [CloudException]，调用方按「同步/中转走不通」
/// 静默处理（离线优先，本地数据永远是主本）。
class CloudClient {
  final String baseUrl;
  final String token;

  /// 用户手填的代理（原始字符串，`parseCloudProxy` 归一后生效）；
  /// null/空 = 直连。作用于全部云端请求（auth/sync/tts 中转）。
  final String? proxy;
  final CloudHttpOverride? httpOverride;

  const CloudClient({
    required this.baseUrl,
    this.token = '',
    this.proxy,
    this.httpOverride,
  });

  Future<CloudHttpResponse> _send(CloudHttpRequest request) async {
    if (httpOverride != null) return httpOverride!(request);
    final client = HttpClient();
    final normalizedProxy = parseCloudProxy(proxy ?? '');
    if (normalizedProxy != null) {
      client.findProxy = (uri) => cloudFindProxyValue(normalizedProxy);
    }
    client.connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.openUrl(request.method, request.url);
      request.headers.forEach(req.headers.set);
      if (request.bodyBytes.isNotEmpty) req.add(request.bodyBytes);
      final resp = await req.close().timeout(const Duration(seconds: 60));
      final bytes = await resp.fold<List<int>>(<int>[], (acc, data) {
        acc.addAll(data);
        return acc;
      });
      return CloudHttpResponse(resp.statusCode, bytes);
    } catch (e) {
      // 网络层失败：把底层异常原文带出去，设置页小字展示可诊断。
      throw CloudException(null, detail: describeCloudError(e, request.url));
    } finally {
      client.close();
    }
  }

  /// 登录/注册：成功返回令牌；401 = 用户名或密码不对。
  Future<String> auth(String username, String password) async {
    final request = buildAuthRequest(baseUrl, username, password);
    final CloudHttpResponse resp;
    try {
      resp = await _send(request);
    } on CloudException {
      rethrow;
    } catch (e) {
      throw CloudException(null, detail: describeCloudError(e, request.url));
    }
    if (resp.statusCode != 200) {
      throw CloudException(resp.statusCode,
          detail: 'HTTP ${resp.statusCode} @ ${request.url}');
    }
    try {
      final decoded = jsonDecode(resp.body);
      final token = (decoded as Map)['token'];
      if (token is String && token.isNotEmpty) return token;
    } catch (_) {
      // 响应坏了当失败。
    }
    throw CloudException(null, detail: '服务器响应里没有令牌 @ ${request.url}');
  }

  /// 拉云端 blob：blob 为空串 = 云端还没有任何同步数据。
  Future<({String blob, int updatedAt})> fetchSync() async {
    final request = buildFetchSyncRequest(baseUrl, token);
    final CloudHttpResponse resp;
    try {
      resp = await _send(request);
    } on CloudException {
      rethrow;
    } catch (e) {
      throw CloudException(null, detail: describeCloudError(e, request.url));
    }
    if (resp.statusCode != 200) {
      throw CloudException(resp.statusCode,
          detail: 'HTTP ${resp.statusCode} @ ${request.url}');
    }
    try {
      final decoded = jsonDecode(resp.body) as Map;
      return (
        blob: (decoded['blob'] as String?) ?? '',
        updatedAt: (decoded['updated_at'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      throw CloudException(null, detail: '服务器响应解析失败 @ ${request.url}');
    }
  }

  /// 推本地 blob：返回服务器最终存下的 updated_at（LWW 裁决后）。
  Future<int> pushSync(String blob, int updatedAt) async {
    final request = buildPushSyncRequest(baseUrl, token, blob, updatedAt);
    final CloudHttpResponse resp;
    try {
      resp = await _send(request);
    } on CloudException {
      rethrow;
    } catch (e) {
      throw CloudException(null, detail: describeCloudError(e, request.url));
    }
    if (resp.statusCode != 200) {
      throw CloudException(resp.statusCode,
          detail: 'HTTP ${resp.statusCode} @ ${request.url}');
    }
    try {
      final decoded = jsonDecode(resp.body) as Map;
      return (decoded['updated_at'] as num?)?.toInt() ?? updatedAt;
    } catch (_) {
      return updatedAt;
    }
  }

  /// 中转朗读：把一段文本（App 侧已按 ≤1800 字符切好）交给服务器
  /// 合成，返回 mp3 字节。失败抛 [CloudException]，调用方回退直连。
  Future<List<int>> fetchTtsAudio(String text, String deepgramKey) async {
    final request = buildRelayTtsRequest(baseUrl, token, deepgramKey, text);
    final CloudHttpResponse resp;
    try {
      resp = await _send(request);
    } on CloudException {
      rethrow;
    } catch (e) {
      throw CloudException(null, detail: describeCloudError(e, request.url));
    }
    if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) {
      throw CloudException(resp.statusCode,
          detail: 'HTTP ${resp.statusCode} @ ${request.url}');
    }
    return resp.bodyBytes;
  }
}
