import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

typedef Json = Map<String, dynamic>;

class ConnectionFailure implements Exception {
  const ConnectionFailure(
    this.message, {
    this.invalidSession = false,
    this.code,
  });
  final String message;
  final bool invalidSession;
  final String? code;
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
  'round_stale': '协商已更新，请查看最新结果。',
  'round_access': '仅多人任务的负责人可参与时间协商。',
  'round_window': '请选择未来一年内、尚未开始的有效时段。',
  'round_due': '协商日期不能晚于任务截止日期。',
  'round_option': '该时段已过或不再是共同空档，请重新选择。',
  'team_owner': '请先解散你创建的团队。',
  'team_access': '你已离开团队，或团队已解散。',
  'team_stale': '团队或任务已变化，请刷新后重试。',
  'team_permission': '你没有权限执行此操作。',
  'team_label': '名称或标题中含有不可见字符，请修改。',
  'team_assignees': '成员已变化，请重新选择负责人。',
  'team_partner': '请先与对方建立伙伴连接。',
  'task_limit': '每个团队最多保留 200 项任务，请先清理已完成的任务。',
  'member_limit': '成员和待确认邀请共计最多 32 人。',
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
          _messages[data['detail']] ??
              (response.statusCode == 404 && action == 'teams'
                  ? '请更新并重启电脑上的协同服务，再打开团队。'
                  : '请求未完成，请检查输入和服务地址。'),
          invalidSession: response.statusCode == 401,
          code: data['detail'] is String ? data['detail'] : null,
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
