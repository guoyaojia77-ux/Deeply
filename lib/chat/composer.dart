import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:material_ui/material_ui.dart';

import '../core/appearance.dart';
import '../core/pick_file.dart';
import '../core/sheet.dart';
import '../core/surface.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../data/chat_store.dart';
import '../data/models.dart';
import '../ext/incoming.dart' show detectIncomingKind, importPackFile, incomingKindName;
import '../ext/pack_files.dart' show ExtError;
import '../ext/skill_pack.dart';
import '../kernel/api.dart';
import '../kernel/icons.dart';
import '../kernel/slots.dart';
import '../llm/model_source.dart';
import '../plugins/host.dart';
import '../speech/asr.dart';
import 'attach.dart';
import 'chat_controller.dart';
import 'message_view.dart' show FileChip, showMenuSheet;

/// 输入框：平时是粗胶囊（＋ 文字 麦克风），点进去展开成圆角矩形（文字在上，按钮在下）。
/// 有字后麦克风变发送；回复中变停止。
class Composer extends ConsumerStatefulWidget {
  const Composer({super.key, this.hint = '问点什么'});
  final String hint;

  @override
  ComposerState createState() => ComposerState();
}

class ComposerState extends ConsumerState<Composer> with WidgetsBindingObserver {
  final _ctl = TextEditingController();
  final _focus = FocusNode();
  final _fieldKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _ctl.addListener(_rebuild);
    _focus.addListener(_rebuild);
    WidgetsBinding.instance.addObserver(this);
    _plugins = ref.read(pluginHostProvider.notifier)..inputSink = _setInput;
  }

  late final PluginHost _plugins;

  /// 插件改输入框文字（空字符串 = 清空）。
  void _setInput(String text) {
    if (!mounted) return;
    _ctl.text = text;
    _ctl.selection = TextSelection.collapsed(offset: text.length);
    if (text.isNotEmpty) _focus.requestFocus();
  }

  bool _kbWasOpen = false;

  /// 用返回键或下滑收起键盘时，输入框也跟着变回胶囊。
  /// （Scaffold 会把键盘高度从 MediaQuery 里拿掉，所以直接看窗口。）
  @override
  void didChangeMetrics() {
    if (!mounted) return;
    final kb = View.of(context).viewInsets.bottom > 0;
    if (_kbWasOpen && !kb && _focus.hasFocus) _focus.unfocus();
    _kbWasOpen = kb;
  }

  void _rebuild() => setState(() {});

  @override
  void dispose() {
    if (_plugins.inputSink == _setInput) _plugins.inputSink = null;
    WidgetsBinding.instance.removeObserver(this);
    if (_mic != _Mic.off) Asr.instance.stop();
    _ctl.dispose();
    _focus.dispose();
    super.dispose();
  }

  final _imgs = <String>[];
  final _files = <Attachment>[];
  static const _imageLimit = 9;
  static const _fileLimit = 5;
  bool _picking = false;
  bool _reading = false;
  bool _helping = false;
  int _draftRevision = 0;

  VoidCallback editWithdrawn(Msg message) {
    final value = _ctl.value;
    final images = [..._imgs];
    final files = [..._files];
    _replaceAttachments(message.images, message.files);
    _show(message.content);
    _focus.requestFocus();
    return () {
      if (!mounted) return;
      _replaceAttachments(images, files);
      _ctl.value = value.copyWith(composing: TextRange.empty);
    };
  }

  void _replaceAttachments(List<String> images, List<Attachment> files) {
    if (_mic != _Mic.off) Asr.instance.stop();
    _session++;
    _draftRevision++;
    setState(() {
      _mic = _Mic.off;
      _picking = false;
      _reading = false;
      _helping = false;
      _imgs
        ..clear()
        ..addAll(images);
      _files
        ..clear()
        ..addAll(files);
    });
  }

  bool get _hasText => _ctl.text.trim().isNotEmpty || _imgs.isNotEmpty || _files.isNotEmpty;

  // ── 语音输入：点话筒开始，说的话实时出现在输入框里；再点一下停 ──
  _Mic _mic = _Mic.off;
  String _said = ''; // 已经说完的几句（含开始前框里原有的字）
  int _session = 0; // 发送后作废迟到的识别结果

  String _join(String a, String b) {
    if (a.isEmpty || b.isEmpty) return a + b;
    return RegExp(r'[，。！？、,.!?\s]$').hasMatch(a) ? a + b : '$a，$b';
  }

  void _show(String text) {
    _ctl.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  Future<void> _toggleMic() async {
    if (_mic == _Mic.preparing) return;
    if (_mic == _Mic.on) return _stopMic();
    HapticFeedback.selectionClick();
    _said = _ctl.text;
    setState(() => _mic = _Mic.preparing);
    final id = ++_session;
    try {
      final ok = await Asr.instance.start((text, isFinal) {
        if (!mounted || id != _session) return;
        if (isFinal) {
          _said = _join(_said, text);
          _show(_said);
        } else {
          _show(_join(_said, text));
        }
      });
      if (!mounted || id != _session) return;
      if (!ok) {
        setState(() => _mic = _Mic.off);
        showToast(context, '需要麦克风权限，去系统设置里允许一下');
        return;
      }
      setState(() => _mic = _Mic.on);
    } catch (_) {
      if (!mounted || id != _session) return;
      setState(() => _mic = _Mic.off);
      showToast(context, '语音没打开，再试一次');
    }
  }

  Future<void> _stopMic() async {
    setState(() => _mic = _Mic.off);
    HapticFeedback.selectionClick();
    await Asr.instance.stop(); // 最后半句会以 isFinal 回来
  }

  Future<void> _pick(ImageSource src) async {
    final remaining = _imageLimit - _imgs.length;
    if (remaining <= 0) {
      showToast(context, '最多 9 张，多的没加');
      return;
    }
    final revision = _draftRevision;
    final copied = <File>[];
    _picking = true;
    try {
      final picker = ImagePicker();
      final images = src == ImageSource.camera
          ? [?await picker.pickImage(source: src, maxWidth: 1600, maxHeight: 1600, imageQuality: 82)]
          : await picker.pickMultiImage(limit: remaining, maxWidth: 1600, maxHeight: 1600, imageQuality: 82);
      if (images.isEmpty || !mounted || revision != _draftRevision) return;
      final dir = Directory('${(await getApplicationSupportDirectory()).path}/images');
      await dir.create(recursive: true);
      for (final image in images.take(remaining)) {
        if (!mounted || revision != _draftRevision) return;
        copied.add(await File(image.path).copy('${dir.path}/${newId()}.jpg'));
      }
      if (!mounted || revision != _draftRevision) return;
      setState(() => _imgs.addAll(copied.map((file) => file.path)));
      copied.clear();
      if (images.length > remaining) showToast(context, '最多 9 张，多的没加');
    } catch (_) {
      if (mounted && revision == _draftRevision) showToast(context, src == ImageSource.camera ? '打不开相机' : '打不开相册');
    } finally {
      if (mounted && revision == _draftRevision) _picking = false;
      for (final file in copied) {
        try {
          await file.delete();
        } on FileSystemException {
          // 已清理或系统无法删除。
        }
      }
    }
  }

  /// 按选择顺序读取，整批只显示一个进度和一条结果。
  Future<void> _pickFile() async {
    final revision = _draftRevision;
    _picking = true;
    final picked = await pickManyFiles(context);
    final added = <Attachment>[];
    final failed = <String>[];
    String? singleError;
    var tooMany = false;
    var tooLong = false;
    final single = picked.length == 1;
    try {
      if (picked.isEmpty || !mounted || revision != _draftRevision) return;
      setState(() => _reading = true);
      for (final file in picked) {
        if (!mounted || revision != _draftRevision) return;
        final read = file.read;
        if (read == null) {
          failed.add(file.name);
          singleError = file.error;
          continue;
        }
        final full = _files.length + added.length >= _fileLimit;
        final remaining = attachCharLimit - _files.followedBy(added).fold<int>(0, (n, file) => n + file.text.length);
        if (!single && (full || remaining <= 0)) {
          if (full) {
            tooMany = true;
          } else {
            tooLong = true;
          }
          continue;
        }
        try {
          final bytes = await read();
          if (!mounted || revision != _draftRevision) return;
          if (single && !await _readOrImport(file.name, bytes)) return;
          if (!mounted || revision != _draftRevision) return;
          if (full) {
            tooMany = true;
          } else if (remaining <= 0) {
            tooLong = true;
          } else {
            final attachment = await readAttachment(bytes, file.name, charLimit: remaining);
            if (attachment.truncated) tooLong = true;
            if (attachment.text.isNotEmpty) added.add(attachment);
          }
        } on AttachError catch (e) {
          failed.add(file.name);
          singleError = e.message;
        } catch (_) {
          failed.add(file.name);
          singleError = '读不了这个文件';
        }
      }
      if (!mounted || revision != _draftRevision) return;
      if (added.isNotEmpty) {
        setState(() => _files.addAll(added));
        _focus.requestFocus();
      }
      final summary = [
        if (added.isNotEmpty || !single) '加了 ${added.length} 个',
        if (failed.isNotEmpty)
          if (single && singleError != null)
            singleError
          else
            '${failed.length} 个读不了：${failed.take(3).join('、')}${failed.length > 3 ? '…' : ''}',
        if (tooMany) '最多 5 个文件，多的没加',
        if (tooLong) '文件合计最多 ${attachCharLimit ~/ 10000} 万字，超出的没加',
      ];
      if (summary.isNotEmpty) showToast(context, summary.join('，'));
    } finally {
      if (mounted && revision == _draftRevision) {
        setState(() {
          _picking = false;
          _reading = false;
        });
      }
      for (final file in picked) {
        await file.discardCache();
      }
    }
  }

  Future<bool> _readOrImport(String name, Uint8List bytes) async {
    final revision = _draftRevision;
    final kind = detectIncomingKind(bytes, name);
    if (kind != null) {
      // 技能、插件、角色卡、主题、宠物包：可以直接装进 Deeply
      final lower = name.toLowerCase();
      final readable = lower.endsWith('.md') || lower.endsWith('.json') || lower.endsWith('.txt');
      final how = await showMenuSheet(context, [
        (Icons.download_done_rounded, '导入到 Deeply（这是${incomingKindName(kind)}）', 'import', false),
        if (readable) (Icons.description_outlined, '当成普通文件，发给 AI 读', 'read', false),
      ]);
      if (!mounted || how == null || revision != _draftRevision) return false;
      if (how == 'import') {
        try {
          await importPackFile(context, ref, bytes, name, kind);
        } on ExtError catch (e) {
          if (mounted) showToast(context, e.message);
        } catch (_) {
          if (mounted) showToast(context, '没导入成功，再试一次');
        }
        return false;
      }
    }
    return true;
  }

  Future<void> _plusMenu() async {
    if (_picking) return;
    final chat = ref.read(chatsProvider.notifier).byId(ref.read(currentChatProvider));
    final rp = chat?.mode == 'rp';
    // 插件：所有导入的包里的快捷指令
    final actions = [
      for (final p in ref.read(skillsProvider).values)
        if (p.enabled) ...p.actions,
    ];
    // 插件插槽（composer.plus）
    final plusCtx = <String, Object?>{'chatId': chat?.id, 'input': _ctl.text};
    final slotItems = await slotMenuItems(ref, SlotId.composerPlus, plusCtx);
    if (!mounted) return;
    final hasSlotWidgets = ref.read(slotsProvider).of(SlotId.composerPlus).any((c) => c.build != null);
    final pick = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        Widget item(IconData icon, String label, String sub, String id) =>
            SheetListRow(title: label, subtitle: sub, icon: icon, chevron: false, onTap: () => Navigator.pop(ctx, id));
        return SafeArea(
          minimum: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: MenuSurface(
            // 插件多了可以滚动
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  item(Icons.photo_outlined, '图片', '从相册选照片，让它帮你看', 'gallery'),
                  item(Icons.photo_camera_outlined, '拍照', '拍一张直接问', 'camera'),
                  item(Icons.description_outlined, '文件', '让它帮你读；技能、角色、主题包能直接导入', 'file'),
                  if (rp) ...[
                    const SizedBox(height: 8),
                    item(Icons.edit_note_rounded, '帮我写', '替你想一句接下来说的话', 'help'),
                    item(Icons.fast_forward_rounded, '接着写', '你不说话，让故事自己往下走', 'cont'),
                    item(Icons.theaters_outlined, '旁白', '以旁白身份推动剧情、换场景', 'narr'),
                  ],
                  if (actions.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    for (var i = 0; i < actions.length; i++)
                      item(Icons.bolt_outlined, actions[i].name, actions[i].sub, 'act:$i'),
                  ],
                  if (slotItems.isNotEmpty || hasSlotWidgets) ...[
                    const SizedBox(height: 8),
                    for (var i = 0; i < slotItems.length; i++)
                      SheetListRow(
                        leading: slotItems[i].icon,
                        icon: slotItems[i].icon == null ? Icons.extension_outlined : null,
                        title: slotItems[i].label,
                        subtitle: slotItems[i].sub.isEmpty ? null : slotItems[i].sub,
                        chevron: false,
                        onTap: () => Navigator.pop(ctx, 'slot:$i'),
                      ),
                    if (hasSlotWidgets) SlotHost(slot: SlotId.composerPlus, ctx: plusCtx),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
    if (!mounted || pick == null) return;
    if (pick.startsWith('slot:')) {
      await slotItems[int.parse(pick.substring(5))].onTap(context);
      return;
    }
    if (pick.startsWith('act:')) {
      _runAction(actions[int.parse(pick.substring(4))], chat);
      return;
    }
    switch (pick) {
      case 'gallery':
        _pick(ImageSource.gallery);
      case 'camera':
        _pick(ImageSource.camera);
      case 'file':
        _pickFile();
      case 'cont':
        ref.read(genProvider.notifier).send('（继续）');
      case 'narr':
        _ctl.text = '（旁白）';
        _ctl.selection = TextSelection.collapsed(offset: _ctl.text.length);
        _focus.requestFocus();
      case 'help':
        if (chat == null) return;
        final revision = _draftRevision;
        setState(() => _helping = true);
        try {
          final s = await ref.read(genProvider.notifier).suggestReply(chat);
          if (s != null && s.isNotEmpty && mounted && revision == _draftRevision) {
            _ctl.text = s;
            _ctl.selection = TextSelection.collapsed(offset: s.length);
            _focus.requestFocus();
          }
        } catch (e) {
          if (mounted) showToast(context, e is LlmError ? e.message : '没想出来，再试一次');
        } finally {
          if (mounted && revision == _draftRevision) setState(() => _helping = false);
        }
    }
  }

  bool get _open => _focus.hasFocus || _ctl.text.isNotEmpty || _imgs.isNotEmpty || _files.isNotEmpty || _reading;

  /// 插件指令：把输入框里的字和上一条回复填进去，直接发出。
  void _runAction(SkillAction a, Chat? chat) {
    final input = _ctl.text.trim();
    final last = chat?.messages.where((m) => m.role == 'assistant' && m.content.isNotEmpty).lastOrNull?.content ?? '';
    if (a.needsInput && input.isEmpty) {
      showToast(context, '先在输入框里写好要处理的内容，再点「${a.name}」');
      _focus.requestFocus();
      return;
    }
    if (a.needsLast && last.isEmpty) {
      showToast(context, '还没有可以处理的回复');
      return;
    }
    if (ref.read(genProvider).busy) return;
    HapticFeedback.selectionClick();
    final text = a.fill(input: input, last: last);
    if (a.needsInput) _ctl.clear();
    ref.read(genProvider.notifier).send(text);
  }

  void _send() {
    if (_picking) return;
    if (_mic != _Mic.off) {
      _mic = _Mic.off;
      _session++;
      Asr.instance.stop();
    }
    final text = _ctl.text;
    if (text.trim().isEmpty && _imgs.isEmpty && _files.isEmpty) return;
    ref.read(genProvider.notifier).send(text, images: [..._imgs], files: [..._files]);
    setState(() {
      _imgs.clear();
      _files.clear();
    });
    _ctl.clear();
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final busy = ref.watch(genProvider.select((g) => g.busy));
    final chatId = ref.watch(currentChatProvider);
    final open = _open;

    return StyleBuilder(
      component: StyleComponent.composer,
      builder: (context, style) {
        final fieldStyle = TextStyle(fontSize: Tok.bodySize, color: style?.fg ?? t.label, height: 1.4).merge(style?.font);
        final field = KeyedSubtree(
          key: _fieldKey,
          child: TextField(
            controller: _ctl,
            focusNode: _focus,
            minLines: 1,
            maxLines: 6,
            keyboardType: TextInputType.multiline,
            textInputAction: TextInputAction.newline,
            onTapOutside: (_) => _focus.unfocus(),
            style: fieldStyle,
            decoration: InputDecoration.collapsed(
              hintText: busy
                  ? '正在回复…'
                  : _helping
                  ? '正在帮你想…'
                  : switch (_mic) {
                      _Mic.preparing => '正在准备…',
                      _Mic.on => '在听，说完点一下右边',
                      _Mic.off => widget.hint,
                    },
              hintStyle: TextStyle(color: t.label3, fontSize: fieldStyle.fontSize ?? Tok.bodySize),
            ),
          ),
        );

        final attachment = CircleBtn(
          icon: Icons.attach_file_rounded,
          iconKey: AppIconKey.chatAttach,
          size: 46,
          tooltip: '图片、拍照和更多',
          onTap: _plusMenu,
        );

        final Widget action;
        if (busy) {
          action = CircleBtn(
            key: const ValueKey('stop'),
            icon: Icons.stop_rounded,
            iconKey: AppIconKey.chatStop,
            size: 46,
            filled: true,
            tooltip: '停止',
            onTap: () => ref.read(genProvider.notifier).stop(),
          );
        } else if (_mic != _Mic.off) {
          action = _MicLive(key: const ValueKey('live'), preparing: _mic == _Mic.preparing, onTap: _toggleMic);
        } else if (_hasText) {
          action = CircleBtn(
            key: const ValueKey('send'),
            icon: Icons.arrow_upward_rounded,
            iconKey: AppIconKey.chatSend,
            size: 46,
            filled: true,
            tooltip: '发送',
            onTap: _send,
          );
        } else {
          action = CircleBtn(
            key: const ValueKey('mic'),
            icon: Icons.mic_none_rounded,
            size: 46,
            tooltip: '语音输入',
            onTap: _toggleMic,
          );
        }
        final actionSwitch = AnimatedSwitcher(
          duration: const Duration(milliseconds: 180),
          transitionBuilder: (c, a) => ScaleTransition(
            scale: a,
            child: FadeTransition(opacity: a, child: c),
          ),
          child: action,
        );

        final body = open
            ? Column(
                key: const ValueKey('open'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_imgs.isNotEmpty)
                    SizedBox(
                      height: 72,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                        children: [
                          for (final p in _imgs)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(t.controlCorner),
                                    child: Image.file(File(p), width: 62, height: 62, fit: BoxFit.cover, cacheWidth: 180),
                                  ),
                                  Positioned(
                                    right: 0,
                                    top: 0,
                                    child: Pressable(
                                      onTap: () => setState(() => _imgs.remove(p)),
                                      child: Container(
                                        width: 22,
                                        height: 22,
                                        decoration: BoxDecoration(color: t.label, shape: BoxShape.circle),
                                        child: Icon(Icons.close_rounded, size: 14, color: t.bg),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  if (_files.isNotEmpty)
                    SizedBox(
                      height: max(64, MediaQuery.textScalerOf(context).scale(Tok.actionSize + Tok.captionSize) * 1.5 + 24),
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                        children: [
                          for (final f in _files)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: FileChip(
                                name: f.name,
                                chars: f.text.length,
                                truncated: f.truncated,
                                onRemove: () => setState(() => _files.remove(f)),
                              ),
                            ),
                        ],
                      ),
                    ),
                  if (_reading)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          '正在读文件…',
                          style: TextStyle(fontSize: Tok.captionSize, color: t.label2),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Tok.composerFieldInset, vertical: 8),
                    child: field,
                  ),
                  Row(children: [attachment, const Spacer(), actionSwitch]),
                ],
              )
            : Row(
                key: const ValueKey('closed'),
                children: [
                  attachment,
                  Expanded(
                    child: Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: field),
                  ),
                  actionSwitch,
                ],
              );

        final radius = style?.radius ?? BorderRadius.circular(open ? Tok.composerOpenRadius : Tok.composerClosedRadius);
        final bg = style?.bg ?? t.surface;
        final border = style != null && style.hasBorder ? style.border : finishBorder(t);
        final pad = style?.padding ?? const EdgeInsets.all(Tok.composerInset);
        final shadow = style != null && style.hasShadow ? style.shadow : null;

        Widget pill = AnimatedContainer(
          duration: t.motion ? const Duration(milliseconds: 340) : Duration.zero,
          curve: const Cubic(.3, .7, .4, 1),
          padding: pad,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: radius,
            border: border,
            boxShadow: shadow,
          ),
          child: AnimatedSize(
            duration: t.motion ? const Duration(milliseconds: 300) : Duration.zero,
            curve: const Cubic(.3, .7, .4, 1),
            alignment: Alignment.bottomCenter,
            child: body,
          ),
        );
        pill = applyComponentBlur(child: pill, blur: style?.blur, borderRadius: radius);

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SlotHost(
              slot: SlotId.composerToolbar,
              ctx: {'chatId': chatId, 'input': _ctl.text},
              axis: Axis.horizontal,
              wrap: true,
              spacing: 8,
              runSpacing: 6,
              padding: const EdgeInsets.only(bottom: 8),
            ),
            TextFieldTapRegion(
              child: FinishBox(
                control: FinishControl.composer,
                borderRadius: radius,
                child: pill,
              ),
            ),
          ],
        );
      },
    );
  }
}

enum _Mic { off, preparing, on }

/// 正在听：实心圆 + 跳动的声波；准备中转圈。
class _MicLive extends StatefulWidget {
  const _MicLive({super.key, required this.preparing, required this.onTap});
  final bool preparing;
  final VoidCallback onTap;

  @override
  State<_MicLive> createState() => _MicLiveState();
}

class _MicLiveState extends State<_MicLive> with SingleTickerProviderStateMixin {
  late final _a = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat(reverse: true);

  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Semantics(
      button: true,
      label: '停止语音输入',
      child: Pressable(
        onTap: widget.onTap,
        child: Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(color: t.accent, shape: BoxShape.circle),
          alignment: Alignment.center,
          child: widget.preparing
              ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.2, color: t.onAccent))
              : AnimatedBuilder(
                  animation: _a,
                  builder: (_, child) => Transform.scale(scale: t.motion ? 1 + .12 * _a.value : 1, child: child),
                  child: Icon(Icons.graphic_eq_rounded, color: t.onAccent, size: 24),
                ),
        ),
      ),
    );
  }
}
