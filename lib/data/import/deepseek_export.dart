import 'dart:convert';
import 'dart:io';

import '../models.dart';
import 'zip_remote.dart';

/// DeepSeek 官方「导出对话记录」压缩包（export_format_version 3）。
/// 结构：chat_sessions/<会话>.json，图片在 chat_sessions/<会话>_files/ 里。
/// 每段会话的消息是一棵树（重新回答、改问题会分叉），按 current_message_id 取当时看到的那条线；
/// 同一个问题下的几次回答变成 ‹ 1/2 › 版本。
class DeepSeekExport {
  DeepSeekExport._(this.zip, this.sessions, this.images);

  final ZipReader zip;
  final List<ZipEntry> sessions;
  final Map<String, ZipEntry> images; // export_path → 图片

  static const _imgExt = {'jpg', 'jpeg', 'png', 'webp', 'gif'};

  static Future<DeepSeekExport> open(RangeSource src) async {
    final zip = await ZipReader.open(src);
    final sessions = <ZipEntry>[];
    final images = <String, ZipEntry>{};
    for (final e in zip.entries) {
      if (!e.name.startsWith('chat_sessions/')) continue;
      if (e.name.contains('_files/')) {
        if (_imgExt.contains(e.name.split('.').last.toLowerCase())) images[e.name] = e;
      } else if (e.name.endsWith('.json')) {
        sessions.add(e);
      }
    }
    if (sessions.isEmpty) throw ImportError('这个压缩包里没有 DeepSeek 的对话记录');
    return DeepSeekExport._(zip, sessions, images);
  }

  static String chatId(String sessionName) => 'ds-${sessionName.split('/').last.replaceAll('.json', '')}';

  int get imageBytes => images.values.fold(0, (a, e) => a + e.compSize);

  /// 读出对话。[skip] 里的（以前导入过的）跳过；[imageDir] 不为空就连图片一起存进去。
  Future<List<Chat>> run({Set<String> skip = const {}, String? imageDir, void Function(double p)? onProgress}) async {
    final todo = sessions.where((e) => !skip.contains(chatId(e.name))).toList();
    final wantImages = <String, String>{}; // export_path → 本地路径
    final textBytes = todo.fold(0, (a, e) => a + e.compSize);
    final chats = <Chat>[];

    await zip.readEach(
      todo,
      (e, data) {
        try {
          final c = convert(
            (jsonDecode(utf8.decode(data, allowMalformed: true)) as Map).cast<String, dynamic>(),
            imageDir: imageDir,
            images: wantImages,
          );
          if (c != null) chats.add(c);
        } catch (_) {
          // 某一段格式不对就跳过，不影响别的
        }
      },
      // 有图片时文字只占进度的前 10%（图片大得多）
      onBytes: (b) => onProgress?.call(b / textBytes * (imageDir == null ? 1 : .1)),
    );

    if (imageDir != null && wantImages.isNotEmpty) {
      await Directory(imageDir).create(recursive: true);
      final list = [for (final p in wantImages.keys) ?images[p]];
      final total = list.fold(0, (a, e) => a + e.compSize);
      await zip.readEach(
        list,
        (e, data) => File(wantImages[e.name]!).writeAsBytes(data),
        onBytes: (b) => onProgress?.call(.1 + .9 * b / total),
      );
    }
    onProgress?.call(1);
    return chats;
  }

  /// 一段会话 → 一段「问问」对话。
  static Chat? convert(Map<String, dynamic> j, {String? imageDir, Map<String, String>? images}) {
    final sid = j['id'] as String? ?? '';
    final raw = ((j['messages'] as List?) ?? const []).whereType<Map>().map((m) => m.cast<String, dynamic>()).toList();
    if (sid.isEmpty || raw.isEmpty) return null;
    final byId = {for (final m in raw) m['id']: m};
    final kids = <Object?, List<Map<String, dynamic>>>{};
    for (final m in raw) {
      kids.putIfAbsent(m['parent_id'], () => []).add(m);
    }

    // 从当前停留的那条消息往上走到根
    var cur = byId[j['current_message_id']] ?? raw.last;
    final path = <Map<String, dynamic>>[];
    final seen = <Object?>{};
    for (Map<String, dynamic>? m = cur; m != null && seen.add(m['id']); m = byId[m['parent_id']]) {
      path.add(m);
    }

    final msgs = <Msg>[];
    for (final m in path.reversed) {
      final at = DateTime.tryParse(m['inserted_at'] as String? ?? '')?.toLocal();
      if (m['role'] == 'USER') {
        final text = StringBuffer();
        final pics = <String>[];
        var picCount = 0;
        final files = <String>[];
        for (final f in _frags(m)) {
          switch (f['type']) {
            case 'REQUEST':
              text.write(f['content'] ?? '');
            case 'FILE':
              for (final file in ((f['files'] as List?) ?? const []).whereType<Map>()) {
                final ep = file['export_path'] as String?;
                if (file['is_image'] == true) {
                  picCount++;
                  if (imageDir != null && ep != null) {
                    final ext = ep.split('.').last.toLowerCase();
                    final local = '$imageDir/ds-${file['id'] ?? ep.hashCode}.$ext';
                    images?[ep] = local;
                    pics.add(local);
                  }
                } else {
                  files.add('〔附件：${file['file_name'] ?? '文件'}〕');
                }
              }
          }
        }
        var content = text.toString().trim();
        if (files.isNotEmpty) content = '${files.join('\n')}\n$content'.trim();
        if (imageDir == null && picCount > 0) content = '〔图片 ×$picCount〕\n$content'.trim();
        if (content.isEmpty && pics.isEmpty) continue;
        msgs.add(Msg(id: 'ds-$sid-${m['id']}', role: 'user', content: content, images: pics, at: at));
      } else if (m['role'] == 'ASSISTANT') {
        final sibs = (kids[m['parent_id']] ?? [m]).where((x) => x['role'] == 'ASSISTANT').toList();
        final versions = [for (final s in sibs) ?_version(s)];
        if (versions.isEmpty) continue;
        final idx = sibs.indexOf(m).clamp(0, versions.length - 1);
        msgs.add(Msg(id: 'ds-$sid-${m['id']}', role: 'assistant', versions: versions, cur: idx, at: at));
      }
    }
    if (msgs.isEmpty) return null;
    return Chat(
      id: 'ds-$sid',
      title: (j['title'] as String? ?? '').trim(),
      messages: msgs,
      updated: DateTime.tryParse(j['updated_at'] as String? ?? '')?.toLocal() ?? msgs.last.at,
    );
  }

  static Iterable<Map<String, dynamic>> _frags(Map<String, dynamic> m) =>
      ((m['fragments'] as List?) ?? const []).whereType<Map>().map((f) => f.cast<String, dynamic>());

  static MsgVersion? _version(Map<String, dynamic> m) {
    final content = <String>[];
    final think = <String>[];
    var ms = 0.0;
    for (final f in _frags(m)) {
      final c = (f['content'] as String? ?? '').trim();
      switch (f['type']) {
        case 'RESPONSE' || 'TEMPLATE_RESPONSE':
          if (c.isNotEmpty) content.add(c);
        case 'THINK':
          if (c.isNotEmpty) think.add(c);
          ms += ((f['elapsed_secs'] as num?) ?? 0) * 1000;
      }
    }
    var text = content.join('\n\n');
    if (text.isEmpty) {
      text = switch (m['status']) {
        'CONTENT_FILTER' => '（这条回答当时被 DeepSeek 隐藏了）',
        'INCOMPLETE' => '（这条回答当时没有写完）',
        _ => '',
      };
    }
    if (text.isEmpty && think.isEmpty) return null;
    return MsgVersion(content: text, reasoning: think.join('\n\n'), thinkMs: ms > 0 ? ms.round() : null);
  }
}
