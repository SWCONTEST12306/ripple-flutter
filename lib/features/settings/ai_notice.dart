import 'package:material_ui/material_ui.dart';

import '../notifications/notification_model_page.dart';

const aiBlockedCode = 'debug_blocked';

/// 所有 AI 功能的统一失败提示。
///
/// 返回 true 表示已经弹出了统一提示，调用方不需要再显示自己的错误。
Future<bool> showAiFailureNotice(
  BuildContext context, {
  required String code,
}) async {
  if (code == aiBlockedCode) {
    await _showBlockedNotice(context);
    return true;
  }
  if (code == 'model_missing' || code == 'model_storage_unavailable') {
    await _showMissingModelNotice(context);
    return true;
  }
  return false;
}

Future<void> _showBlockedNotice(BuildContext context) async {
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('调试模式已开启'),
      content: const Text(
        '已生成请求日志，但没有发送模型请求。'
        '可在「设置 → 开发 → 日志」里查看提示词和参数。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('知道了'),
        ),
      ],
    ),
  );
}

Future<void> _showMissingModelNotice(BuildContext context) async {
  if (!context.mounted) return;
  final configure = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('还没有配置 AI 模型'),
      content: const Text('请先在「设置 · AI 模型设置」里填写模型服务。'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('稍后'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('去设置'),
        ),
      ],
    ),
  );
  if (configure == true && context.mounted) {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const NotificationModelPage()),
    );
  }
}
