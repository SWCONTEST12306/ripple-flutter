import 'package:flutter/services.dart';

class NotificationModel {
  const NotificationModel(this.baseUrl, this.model);

  static const defaultUrl = 'https://api.deepseek.com';
  static const defaultModel = 'deepseek-flash';
  static const _channel = MethodChannel('ripple/model');

  final Uri baseUrl;
  final String model;

  static Uri? parseUrl(String value) {
    final text = value.trim();
    final uri = Uri.tryParse(text);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.authority.contains('@') ||
        uri.hasQuery ||
        uri.hasFragment ||
        RegExp(r'\s').hasMatch(text)) {
      return null;
    }
    final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
    return uri.replace(path: path);
  }

  static Future<NotificationModel?> read() async {
    final saved = await _channel.invokeMapMethod<String, Object?>('read');
    if (saved == null) return null;
    final url = parseUrl(saved['url'] as String);
    if (url == null) throw const FormatException('请重新填写模型服务地址。');
    return NotificationModel(url, saved['model'] as String);
  }

  /// 读取模型配置；没有保存或不完整时返回默认占位配置。
  ///
  /// 是否允许发请求（包括调试开关开启时的无密钥阻断）统一交给原生层判断，
  /// 界面不再在调用 AI 前各自判断有没有填写密钥。
  static Future<NotificationModel> readOrDefault() async {
    try {
      final saved = await read();
      if (saved != null) return saved;
    } catch (_) {
      // 配置不完整或通道不可用时，使用默认占位配置继续交给原生层处理。
    }
    return NotificationModel(Uri.parse(defaultUrl), defaultModel);
  }

  Future<void> save(String? credential) => _channel.invokeMethod('save', {
    'url': baseUrl.toString(),
    'model': model,
    'credential': ?credential,
  });

  static Future<void> remove() => _channel.invokeMethod('remove');
}
