import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

typedef Json = Map<String, dynamic>;

class ConnectionFailure implements Exception {
  const ConnectionFailure(this.message, {this.invalidSession = false});
  final String message;
  final bool invalidSession;
  @override
  String toString() => message;
}

class ServerAddress {
  ServerAddress._(this.origin, this.pin);
  final String origin;
  final String pin;
  String get address => pin.isEmpty ? origin : '$origin#$pin';

  factory ServerAddress.parse(String input) {
    final uri = Uri.tryParse(input.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.hasQuery ||
        uri.userInfo.isNotEmpty ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.port < 1 ||
        uri.port > 65535 ||
        (uri.hasFragment &&
            !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(uri.fragment))) {
      throw const ConnectionFailure('请粘贴完整的 HTTPS 服务地址，局域网地址需包含 # 后的证书指纹。');
    }
    return ServerAddress._(uri.origin, uri.fragment.toLowerCase());
  }
}

class Identity {
  const Identity(this.server, this.id, this.name, this.token);
  final ServerAddress server;
  final String id, name, token;
  Json toJson() => {
    'server': server.address,
    'id': id,
    'name': name,
    'token': token,
  };
  factory Identity.read(Json data) => Identity(
    ServerAddress.parse(data['server']),
    data['id'],
    data['name'],
    data['token'],
  );
}

const _messages = {
  'session': '此身份已失效，请重置本机身份。',
  'self': '不能使用自己的邀请码。',
  'duplicate': '双方已连接或已有待处理申请。',
  'invite': '邀请码无效、已使用或已过期，请对方重新生成。',
  'stale': '这条连接已变化，请刷新后查看。',
  'slow_down': '请求太频繁，请稍后重试。',
  'name': '请使用 1 到 24 个普通字符作为昵称。',
};

class ConnectionApi {
  const ConnectionApi();

  Future<Identity> register(ServerAddress server, String name) async {
    final data = await _send(server, 'register', null, {'name': name});
    return Identity(server, data['id'], data['name'], data['token']);
  }

  Future<Json> call(Identity identity, String action, [Json body = const {}]) =>
      _send(identity.server, action, identity.token, body);

  Future<Json> _send(
    ServerAddress server,
    String action,
    String? token,
    Json body,
  ) async {
    final pinned = server.pin.isNotEmpty;
    final client = HttpClient(
      context: pinned ? SecurityContext(withTrustedRoots: false) : null,
    )..connectionTimeout = const Duration(seconds: 5);
    if (pinned) {
      client.badCertificateCallback = (certificate, host, port) =>
          sha256.convert(certificate.der).toString() == server.pin &&
          certificate.endValidity.isAfter(DateTime.now()) &&
          certificate.startValidity.isBefore(DateTime.now());
    }
    Future<Json> exchange() async {
      final request = await client.postUrl(
        Uri.parse('${server.origin}/v1/$action'),
      );
      request.followRedirects = false;
      request.headers.contentType = ContentType.json;
      if (token != null) request.headers.set('Authorization', 'Bearer $token');
      request.add(utf8.encode(jsonEncode(body)));
      final response = await request.close();
      final buffer = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (buffer.length + chunk.length > 1024 * 1024) {
          throw const ConnectionFailure('服务返回的数据过大。');
        }
        buffer.add(chunk);
      }
      final data = jsonDecode(utf8.decode(buffer.takeBytes()));
      if (data is! Json) throw const FormatException();
      if (response.statusCode != 200) {
        throw ConnectionFailure(
          _messages[data['detail']] ?? '请求未完成，请检查输入和服务地址。',
          invalidSession: response.statusCode == 401,
        );
      }
      return data;
    }

    try {
      return await exchange().timeout(const Duration(seconds: 9));
    } on HandshakeException {
      throw const ConnectionFailure('无法验证协同服务证书，请核对地址、指纹和设备时间。');
    } on TimeoutException {
      throw const ConnectionFailure('连接超时，请检查网络和协同服务。');
    } on IOException {
      throw const ConnectionFailure('暂时连不上协同服务。请检查网络、服务地址和端口。');
    } on FormatException {
      throw const ConnectionFailure('没有收到有效的涟漪响应，请检查服务地址。');
    } finally {
      client.close(force: true);
    }
  }
}
