import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../llm/deepseek_source.dart';
import '../llm/key_detect.dart';
import '../llm/key_profiles.dart';
import '../llm/model_catalog.dart';
import 'action_log.dart';

typedef KeyImportNotice = ({String text, String? profileId, String? undoId});

class KeyImportNotifications extends Notifier<KeyImportNotice?> {
  @override
  KeyImportNotice? build() => null;
  void show(String text, {String? profileId, String? undoId}) =>
      state = (text: text, profileId: profileId, undoId: undoId);
}

final keyImportNoticeProvider = NotifierProvider<KeyImportNotifications, KeyImportNotice?>(KeyImportNotifications.new);

Future<String> importChatKeys(Ref ref, String text) async {
  final matches = keyMatches(text).toList();
  if (matches.isEmpty) return text;
  final multipleKeys = matches.where((match) => !isWebCredential(match[0]!)).length > 1;
  final buffer = StringBuffer();
  var last = 0;
  for (final match in matches) {
    if (!ref.mounted) return redactKeys(text);
    buffer.write(text.substring(last, match.start));
    last = match.end;
    final value = match[0]!;
    final notice = ref.read(keyImportNoticeProvider.notifier);
    if (isWebCredential(value)) {
      buffer.write('［已隐藏网页登录凭证］');
      notice.show(webCredentialHint);
      continue;
    }
    try {
      var context = text;
      if (multipleKeys) {
        final startOfLine = match.start == 0 ? 0 : text.lastIndexOf('\n', match.start - 1) + 1;
        final endOfLine = text.indexOf('\n', match.end);
        final line = text.substring(startOfLine, endOfLine < 0 ? text.length : endOfLine);
        context = keyMatches(line).length == 1 ? line : '';
      }
      final imported = await ref.read(actionLogProvider.notifier).importKey(keyWithContext(value, context));
      if (!ref.mounted) return redactKeys(text);
      final profile = imported.profile;
      final receipt = imported.receipt;
      final name = profile.provider == 'unidentified' ? '待识别' : profile.name;
      buffer.write('［已导入钥匙：$name · ${maskKey(value)}］');
      if (profile.baseUrl.isEmpty) {
        notice.show(unknownKeyHint, undoId: receipt?.id);
      } else {
        notice.show('已导入 $name 钥匙，正在验证…', undoId: receipt?.id);
        unawaited(verifyChatKey(ref, profile, value, receipt?.id));
      }
    } catch (_) {
      buffer.write('［钥匙已隐藏，导入失败］');
      if (ref.mounted) notice.show('钥匙没存好，请到设置里再试一次');
    }
  }
  return (buffer..write(text.substring(last))).toString();
}

Future<void> verifyChatKey(Ref ref, KeyProfile profile, String key, String? undoId) async {
  final store = ref.read(keyProfilesProvider.notifier);
  try {
    final source = DeepSeekSource(key, base: profile.baseUrl, platform: profile.provider);
    final models = chatModelsOf(await source.listModels());
    if (!ref.mounted) return;
    final current = ref.read(keyProfilesProvider).profiles.where((p) => p.id == profile.id).firstOrNull;
    if (current == null || !current.keys.contains(key)) return;
    if (models.isNotEmpty) {
      await store.change(
        (data) => (
          (
            profiles: [
              for (final p in data.profiles)
                if (p.id == profile.id && p.keys.contains(key) && p.baseUrl == profile.baseUrl)
                  p.edit({'models': models})
                else
                  p,
            ],
            active: data.active,
          ),
          null,
        ),
      );
    }
    if (ref.mounted) {
      ref.read(keyImportNoticeProvider.notifier).show('可以用了，要切过去吗？', profileId: profile.id, undoId: undoId);
    }
  } catch (_) {
    if (!ref.mounted || !ref.read(keyProfilesProvider).profiles.any((p) => p.id == profile.id && p.keys.contains(key))) {
      return;
    }
    ref.read(keyImportNoticeProvider.notifier).show('已保存钥匙，暂时没验证成功', undoId: undoId);
  }
}
