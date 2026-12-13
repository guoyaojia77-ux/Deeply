import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ErrorDescription, FlutterError, FlutterErrorDetails;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../characters/card_import.dart';
import '../core/settings.dart';
import '../data/characters.dart';
import '../data/chat_store.dart';
import '../data/models.dart';
import '../diag/diag_log.dart';
import '../ext/skill_pack.dart';
import '../kernel/api.dart';
import '../kernel/builtin/actions.dart';
import '../kernel/builtin/builtins.dart';
import '../kernel/builtin/common.dart';
import '../kernel/builtin/models.dart';
import '../kernel/builtin/prompt.dart';
import '../kernel/events.dart';
import '../kernel/kernel.dart';
import '../llm/model_catalog.dart';
import '../llm/model_source.dart';
import '../llm/providers.dart';
import '../llm/request_usage.dart';
import '../llm/web_search.dart';
import '../plugins/host.dart';
import '../plugins/worker.dart' show PluginError;

export '../kernel/builtin/builtins.dart' show promptClockProvider;
export '../kernel/builtin/memory_pipeline.dart' show wantsRememberNow;

typedef Withdrawal = ({int index, List<Msg> messages});

/// 当前打开的对话；null = 首页。
class CurrentChatNotifier extends Notifier<String?> {
  /// 启动时：有默认对话且还在就直接进；指向的对话已不在就清掉。
  /// 对话列表在 main.dart 构造容器前已经加载完，这里读到的就是完整列表。
  @override
  String? build() {
    final defaultId = ref.read(settingsProvider).defaultChatId;
    if (defaultId == null) return null;
    if (ref.read(chatsProvider.notifier).byId(defaultId) != null) {
      Future.microtask(() {
        if (!ref.mounted || state != defaultId) return;
        _emitOpened(defaultId, null);
      });
      return defaultId;
    }
    Future.microtask(() => _clearStaleDefault(defaultId));
    return null;
  }

  Future<void> _clearStaleDefault(String expectedId) async {
    if (!ref.mounted) return;
    if (ref.read(settingsProvider).defaultChatId != expectedId) return;
    if (ref.read(chatsProvider.notifier).byId(expectedId) != null) return;
    try {
      await ref.read(settingsProvider.notifier).setDefaultChat(null);
    } catch (e, st) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: e,
          stack: st,
          library: 'pocket_tavern',
          context: ErrorDescription('清理失效的默认对话失败'),
        ),
      );
    }
  }

  void _emitOpened(String id, String? previous) {
    if (!ref.read(kernelProvider.exists)) return;
    final chat = ref.read(chatsProvider.notifier).byId(id);
    if (chat == null) return;
    ref.read(kernelProvider).events.emit(Ev.chatOpened, {
      'chatId': id,
      'mode': chat.mode,
      'characterId': chat.characterId,
    });
    final old = ref.read(chatsProvider.notifier).byId(previous);
    if (chat.characterId != old?.characterId) {
      ref.read(kernelProvider).events.emit(Ev.characterSwitched, {'chatId': id, 'characterId': chat.characterId});
    }
  }

  void open(String? id) {
    final previous = state;
    state = id;
    if (id != null && id != previous) {
      _emitOpened(id, previous);
    }
    if (previous != null && previous != id) {
      ref.read(genProvider.notifier).rememberOnLeave(previous);
    }
  }
}

final currentChatProvider = NotifierProvider<CurrentChatNotifier, String?>(CurrentChatNotifier.new);

/// 删除一段对话；若它正好是默认对话则同步清空 `defaultChatId`，并返回可一起恢复的撤销函数。
/// prefs 写失败时不删对话、直接抛错，避免内存状态与持久层不一致。
Future<Future<bool> Function()> deleteChat(ProviderContainer container, Chat chat) async {
  final store = container.read(chatsProvider.notifier);
  final settings = container.read(settingsProvider.notifier);
  final wasDefault = container.read(settingsProvider).defaultChatId == chat.id;
  if (wasDefault) {
    await settings.setDefaultChat(null);
  }
  final on = chat.id == container.read(currentChatProvider);
  final undoChat = store.remove(chat);
  if (on) container.read(currentChatProvider.notifier).open(null);
  return () async {
    if (!undoChat()) return false;
    if (wasDefault && container.read(settingsProvider).defaultChatId == null) {
      await container.read(settingsProvider.notifier).setDefaultChat(chat.id);
    }
    return true;
  };
}

/// 正在生成的状态。宠物（M3）也会听这个：等待 / 思考中 / 打字中 / 空闲。
enum GenPhase { idle, waiting, thinking, typing }

class GenState {
  const GenState({this.chatId, this.phase = GenPhase.idle});
  final String? chatId;
  final GenPhase phase;
  bool get busy => phase != GenPhase.idle;
}

class GenNotifier extends Notifier<GenState> {
  bool _submitting = false;
  CancelToken? _cancel;
  Msg? _activeReply;
  DiagTurn? _diagTurn; // 报错检测：这一轮的计时与看门狗
  String? _activeCharacterId;
  @override
  GenState build() {
    _bindPlugins();
    return const GenState();
  }

  /// 插件要用的对话能力：读历史、替用户发消息、用当前模型另外问一次。
  void _bindPlugins() {
    ref.read(pluginHostProvider.notifier).chat = PluginChatBridge(
      history: () async {
        final chat = _chats.byId(ref.read(currentChatProvider));
        final messages = chat?.messages ?? const <Msg>[];
        return [
          for (final m in messages.skip(messages.length > 40 ? messages.length - 40 : 0))
            if (m.content.isNotEmpty && m.error == null) {'role': m.role, 'content': m.content},
        ];
      },
      send: (text, once) async {
        if (state.busy) throw const PluginError('正在回答，等这条说完再发');
        await send(text, once: once);
      },
      complete: (messages, {model, maxTokens}) async {
        final source = activeModelSource(_kernel, ref);
        final buf = StringBuffer();
        await for (final c in source.chat(
          [for (final m in messages) LlmMessage('${m['role']}', '${m['content']}')],
          model: model ?? resolveModel(ref.read(settingsProvider).model, null),
          effort: null,
          cancel: CancelToken(),
        )) {
          buf.write(c.content);
        }
        return buf.toString();
      },
    );
  }

  ChatsNotifier get _chats => ref.read(chatsProvider.notifier);
  BookNotifier get _book => ref.read(bookProvider.notifier);

  KernelImpl get _kernel => ref.read(kernelProvider);
  BuiltinActions? get _actions => _kernel.caps.get<BuiltinActions>(actionCardsKey);
  ChatMemoryPipeline? get _memory => _kernel.caps.get<ChatMemoryPipeline>(memoryPipelineKey);
  void _emitMessage(String event, Chat chat, Msg message) {
    final events = _kernel.events;
    if (!events.hasListeners(event)) return;
    events.emit(event, {
      'chatId': chat.id,
      if (event == Ev.messageAdded)
        'message': {
          'id': message.id, 'role': message.role, 'text': _safeText(message.content),
          if (message.images.isNotEmpty) 'images': message.images,
          if (message.files.isNotEmpty) 'files': [
            for (final file in message.files) {...file.toJson(), 'text': _safeText(file.text)},
          ],
        }
      else
        'messageId': message.id,
    });
  }

  void _addChat(Chat chat) {
    _chats.add(chat);
    for (final message in chat.messages) {
      _emitMessage(Ev.messageAdded, chat, message);
    }
  }

  /// 发一条消息；在首页时新建一段「问问」。
  /// [once]：这一次临时打开的插件开关（插件 id → 开关 id → 值），比如插件命令「只搜这一次」。
  Future<void> send(
    String text, {
    List<String> images = const [],
    List<Attachment> files = const [],
    Map<String, Map<String, bool>> once = const {},
  }) async {
    text = text.trim();
    if ((text.isEmpty && images.isEmpty && files.isEmpty) || state.busy || _submitting) return;
    final settings = ref.read(settingsProvider);
    var chat = _chats.byId(ref.read(currentChatProvider));
    final startingChat = chat;
    _submitting = true;
    try {
      final actions = _actions;
      final prepared = prepareChatText(ref, text);
      text = prepared is Future<String> ? await prepared : prepared;
      if (!ref.mounted) return;
      final last = chat?.messages.lastOrNull;
      if (chat != null &&
          last?.role == 'assistant' &&
          images.isEmpty &&
          files.isEmpty &&
          actions != null && actions.confirms(text) &&
          await actions.confirmLastCard(chat, last!)) {
        return;
      }
      if (_kernel.events.hasListeners(Ev.sendBefore)) {
        final intercepted = await _beforeSend(chat, text, images, files, once);
        if (intercepted == null || !ref.mounted) return;
        (text, images, files, once) = intercepted;
      }
    } finally {
      _submitting = false;
    }
    if (!ref.mounted || startingChat != null && !identical(_chats.byId(startingChat.id), startingChat)) return;
    files = [
      for (final file in files)
        Attachment(name: _safeText(file.name), text: _safeText(file.text), truncated: file.truncated),
    ];
    if (chat == null) {
      chat = Chat(
        id: newId(),
        model: settings.model,
        think: settings.think,
        title: _titleOf(
          text.isNotEmpty
              ? text
              : files.isNotEmpty
              ? '读「${files.first.name}」'
              : '看图',
        ),
      );
      _addChat(chat);
      ref.read(currentChatProvider.notifier).open(chat.id);
    }
    final user = Msg(id: newId(), role: 'user', content: text, images: [...images], files: [...files]);
    chat.messages.add(user);
    _chats.touch(chat);
    _emitMessage(Ev.messageAdded, chat, user);
    final reply = Msg(id: newId(), role: 'assistant');
    chat.messages.add(reply);
    await _run(chat, reply, once: once);
  }

  Future<(String, List<String>, List<Attachment>, Map<String, Map<String, bool>>)?> _beforeSend(
    Chat? chat, String text, List<String> images, List<Attachment> files, Map<String, Map<String, bool>> once,
  ) async {
    final result = await _kernel.events.intercept(Ev.sendBefore, <String, Object?>{
      'chatId': chat?.id, 'text': text, 'once': once,
      'attachments': [
        for (final image in images) {'type': 'image', 'index': images.indexOf(image)},
        for (final file in files) {'type': 'file', 'name': _safeText(file.name), 'text': _safeText(file.text), 'truncated': file.truncated},
      ],
    });
    if (result.stopped) return null;
    final edited = result.value;
    if (edited['attachments'] case final List attachments) {
      final originalImages = images;
      images = [
        for (final item in attachments)
          if (item is Map && item['type'] == 'image' && item['index'] is int &&
              (item['index'] as int) >= 0 && (item['index'] as int) < originalImages.length)
            originalImages[item['index'] as int],
      ];
      files = [
        for (final item in attachments)
          if (item is Map && item['type'] == 'file')
            Attachment(name: '${item['name'] ?? ''}', text: '${item['text'] ?? ''}', truncated: item['truncated'] == true),
      ];
    }
    if (edited['once'] case final Map values) {
      once = {
        for (final entry in values.entries)
          if (entry.value is Map)
            '${entry.key}': {for (final item in (entry.value as Map).entries) '${item.key}': item.value == true},
      };
    }
    return (_safeText(edited['text'] is String ? edited['text'] as String : text), images, files, once);
  }

  String _safeText(String text) => safeChatText(ref, text);

  Future<String> retryAction(Chat chat, Msg reply, int ordinal) async {
    if (state.busy) return 'failed';
    return await _actions?.retryAction(chat, reply, ordinal) ?? 'failed';
  }

  void _persistActions(Chat chat) {
    if (identical(_chats.byId(chat.id), chat)) {
      _chats.touch(chat, immediate: true);
    } else if (ref.read(currentChatProvider) == chat.id) {
      ref.read(currentChatProvider.notifier).open(null);
    }
  }

  /// 从角色库打开最近更新的故事，没有就新开一段。
  void openRp(Character ch) {
    Chat? latest;
    for (final chat in ref.read(chatsProvider)) {
      if (chat.mode != 'rp' || chat.characterId != ch.id) continue;
      if (latest == null || chat.updated.isAfter(latest.updated)) latest = chat;
    }
    if (latest == null) {
      startRp(ch);
    } else {
      ref.read(currentChatProvider.notifier).open(latest.id);
    }
  }

  /// 开一段新的角色扮演。开场白有几个就放几个版本，左右切换。
  void startRp(Character ch) {
    final s = ref.read(settingsProvider);
    final persona = _book.persona(ref.read(bookProvider).defaultPersona);
    final chat = Chat(
      id: newId(),
      mode: 'rp',
      characterId: ch.id,
      personaId: persona?.id,
      model: s.model,
      think: ThinkLevel.off, // 演故事默认不思考，回得快、文风更自然；可在顶部改
      useGlobalMemory: false,
      title: ch.name,
    );
    final greets = ch.greetings.map((g) => fillMacros(g, ch.name, persona?.name ?? '你')).toList();
    if (greets.isNotEmpty) {
      chat.messages.add(
        Msg(
          id: newId(),
          role: 'assistant',
          versions: [for (final g in greets) MsgVersion(content: g)],
        ),
      );
    }
    _addChat(chat);
    ref.read(currentChatProvider.notifier).open(chat.id);
  }

  Future<void> forgetCharacter(String characterId) async {
    final current = _chats.byId(ref.read(currentChatProvider));
    final defaultChat = _chats.byId(ref.read(settingsProvider).defaultChatId);
    if (_activeCharacterId == characterId) _detachRun();
    if (current?.characterId == characterId) {
      ref.read(currentChatProvider.notifier).open(null);
    }
    await Future.wait([
      if (defaultChat?.characterId == characterId) ref.read(settingsProvider.notifier).setDefaultChat(null),
      _chats.removeForCharacter(characterId),
      _archiveMemoryScopes({MemScope.character(characterId)}),
    ]);
  }

  /// 用技能开一段新的「问问」。技能有开场白就先放上。
  void startSkill(SkillPack p) {
    final s = ref.read(settingsProvider);
    final chat = Chat(id: newId(), model: s.model, think: s.think, title: p.name, skillId: p.id);
    if (p.greeting.trim().isNotEmpty) {
      chat.messages.add(Msg(id: newId(), role: 'assistant', content: p.greeting.trim()));
    }
    _addChat(chat);
    ref.read(currentChatProvider.notifier).open(chat.id);
  }

  /// 打开陪聊：每个伙伴只有一条一直聊下去的对话。
  void openCompanion() {
    final ch = _book.companion;
    final existing = ref.read(chatsProvider).where((c) => c.mode == 'companion' && c.characterId == ch.id);
    if (existing.isNotEmpty) {
      ref.read(currentChatProvider.notifier).open(existing.first.id);
      return;
    }
    final s = ref.read(settingsProvider);
    final chat = Chat(
      id: newId(),
      mode: 'companion',
      characterId: ch.id,
      model: s.model,
      think: ThinkLevel.off, // 聊天要快，默认不思考
      title: ch.name,
    );
    if (ch.firstMes.trim().isNotEmpty) {
      chat.messages.add(Msg(id: newId(), role: 'assistant', content: fillMacros(ch.firstMes, ch.name, '你')));
    }
    _addChat(chat);
    ref.read(currentChatProvider.notifier).open(chat.id);
  }

  /// 重新回答：在最后一条回答上多开一个版本，旧的留着可以切回去。
  Future<void> regenerate(Chat chat) async {
    if (state.busy || _submitting || chat.messages.isEmpty) return;
    final last = chat.messages.last;
    if (last.role != 'assistant') return;
    if (!chat.messages.any((m) => m.role == 'user')) return; // 开场白不重写，左右切换就行
    _submitting = true;
    try {
      final actions = _actions;
      if (actions != null && !await actions.undoForRegenerate(chat, last)) return;
    } finally {
      _submitting = false;
    }
    if (!ref.mounted || !identical(_chats.byId(chat.id), chat)) return;
    if (last.content.isEmpty && last.reasoning.isEmpty && last.versions.every((v) => v.usage.isEmpty)) {
      last.versions
        ..clear()
        ..add(MsgVersion());
      last.cur = 0;
    } else {
      last.newVersion();
    }
    last.error = null;
    last.errorHint = null;
    last.canRecharge = false;
    _chats.touch(chat);
    await _run(chat, last);
  }

  /// 左右切换回答版本。
  void switchVersion(Chat chat, Msg m, int delta) {
    if (state.busy && state.chatId == chat.id) return;
    final n = (m.cur + delta).clamp(0, m.versions.length - 1);
    if (n == m.cur) return;
    final index = chat.messages.indexOf(m);
    if (index < 0) return;
    m.cur = n;
    _emitMessage(Ev.messageAdded, chat, m);
    _chats.touch(chat);
  }

  void stop() => _cancel?.cancel();

  void _detachRun() {
    stop();
    _activeReply?.v.webSearchProgress = null;
    _activeReply = null;
    _activeCharacterId = null;
    _cancel = null;
    state = const GenState();
  }

  Withdrawal? withdraw(Chat chat, Msg message) {
    if (message.role != 'user' || !identical(_chats.byId(chat.id), chat)) return null;
    final index = chat.messages.indexOf(message);
    if (index < 0) return null;
    if (state.chatId == chat.id) _detachRun();
    final removed = chat.messages.sublist(index);
    chat.messages.removeRange(index, chat.messages.length);
    for (final message in removed) {
      _emitMessage(Ev.messageDeleted, chat, message);
    }
    _chats.touch(chat, immediate: true);
    return (index: index, messages: removed);
  }

  bool restoreWithdrawn(Chat chat, Withdrawal withdrawal) {
    if (!identical(_chats.byId(chat.id), chat)) return false;
    if (withdrawal.messages.any(chat.messages.contains)) return false;
    final index = withdrawal.index;
    if (index > chat.messages.length) return false;
    chat.messages.insertAll(index, withdrawal.messages);
    for (final message in withdrawal.messages) {
      _emitMessage(Ev.messageAdded, chat, message);
    }
    _chats.touch(chat, immediate: true);
    return true;
  }

  /// 删掉一条消息（长按菜单）。返回原位置，给撤销用。
  int deleteMsg(Chat chat, Msg m) {
    final i = chat.messages.indexOf(m);
    if (i >= 0) {
      chat.messages.removeAt(i);
      _emitMessage(Ev.messageDeleted, chat, m);
    }
    _chats.touch(chat, immediate: true);
    return i;
  }

  void restoreMsg(Chat chat, int i, Msg m) {
    if (!identical(_chats.byId(chat.id), chat) || i < 0 || chat.messages.contains(m)) return;
    final index = i.clamp(0, chat.messages.length);
    chat.messages.insert(index, m);
    _emitMessage(Ev.messageAdded, chat, m);
    _chats.touch(chat, immediate: true);
  }

  /// 演故事：替你写下一句（以你的身份），返回文字放进输入框，不直接发。
  Future<String?> suggestReply(Chat chat) => suggestReplyWithPrompt(ref, _kernel, chat);

  String _titleOf(String t) {
    final one = t.replaceAll(RegExp(r'\s+'), ' ');
    return one.length > 18 ? '${one.substring(0, 18)}…' : one;
  }

  Future<void> _run(Chat chat, Msg reply, {Map<String, Map<String, bool>> once = const {}}) async {
    final kernel = _kernel;
    final events = kernel.events;
    final plugins = ref.read(pluginHostProvider.notifier);
    final cancel = _cancel = CancelToken();
    _activeReply = reply;
    _activeCharacterId = chat.characterId;
    reply.v.agentCardsManaged = true;
    state = GenState(chatId: chat.id, phase: GenPhase.waiting);
    _chats.touch(chat, save: false);
    final rp = chat.mode == 'rp';
    final diag = _diagTurn = DiagLog.instance?.turn(chat.mode);
    try {
      if (plugins.pendingStartup case final ready?) await ready;
      if (!ref.mounted || _cancel != cancel || cancel.cancelled) return;
      final providerId = selectedProviderId(ref);
      final provider = findLlmProvider(kernel, providerId);
      List<String>? available;
      try {
        available = await provider?.models().timeout(const Duration(seconds: 6));
      } catch (_) {}
      if (!ref.mounted || _cancel != cancel || cancel.cancelled) return;
      final previousModel = chat.model;
      var model = provider is BuiltinLlmProvider ? resolveModel(previousModel, available) :
          available != null && available.isNotEmpty && !available.contains(previousModel) ? available.first : previousModel;
      diag?.model = model;
      if (provider is BuiltinLlmProvider && model != previousModel) {
        chat.model = model;
        ref.read(settingsProvider.notifier).update((s) => s.model == previousModel ? s.copyWith(model: model) : s);
      }
      final end = chat.messages.indexOf(reply);
      if (end < 0) return;
      final contribution = PluginContribution();
      void pluginProgress(String _, String text) {
        if (_cancel != cancel) return;
        reply.v.pluginProgress = text;
        _chats.ping();
      }
      void showPluginSources() {
        if (contribution.sources.isNotEmpty) {
          reply.v.pluginSources = [{'type': 'plugin', 'status': 'completed', 'sources': contribution.sources}];
        }
      }
      final currentDraft = await buildDraft(kernel, ref, chat, end, provider: providerId, model: model,
        effort: chat.think == ThinkLevel.off ? null : chat.think.name,
        tools: provider is BuiltinLlmProvider && provider.source.isDemo ? [] :
            kernel.caps.all<Map<String, dynamic>>(CapKey.tools));
      if (!ref.mounted || _cancel != cancel || cancel.cancelled) return;
      final withImages = await _withImages(chat, end, currentDraft.messages);
      if (!identical(withImages, currentDraft.messages)) {
        currentDraft.messages..clear()..addAll(withImages);
      }
      if (!ref.mounted || _cancel != cancel || cancel.cancelled) return;
      if (provider is BuiltinLlmProvider && (providerId == 'site' || ref.read(deepSeekRouteProvider)) &&
          currentDraft.messages.any((m) => m.images.isNotEmpty) && !model.contains('flash')) {
        model = (available ?? const []).firstWhere((m) => m.contains('flash'), orElse: () => model);
        currentDraft.model = model;
      }
      if (nativeWebAvailable(kernel, ref, providerId) && supportsWebSearch(model)) addToday(kernel, currentDraft);
      final users = chat.messages.take(end).where((m) => m.role == 'user' && m.error == null);
      final userText = users.lastOrNull?.content ?? '';
      plugins.bindLegacyDraft(currentDraft, userText: userText, once: once, into: contribution, onProgress: pluginProgress,
        history: [
          for (final message in chat.messages.take(end).toList().reversed.take(40).toList().reversed)
            if (message.content.isNotEmpty && message.error == null) {'role': message.role, 'content': message.content},
        ],
      );
      final web = kernel.caps.get<WebService>(CapKey.web);
      if (web != null && web is! NativeWeb && ref.read(settingsProvider).webSearch && userText.isNotEmpty) {
        try {
          final hits = await web.search(userText);
          if (hits.isNotEmpty) {
            addToday(kernel, currentDraft);
            plugins.addWebHits(currentDraft, hits, contribution);
          }
        } catch (_) {
          // 联网插件出错时仍可以回答。
        }
      }
      if (!ref.mounted || _cancel != cancel || cancel.cancelled) return;
      plugins.currentModels[currentDraft] = available ?? const [];
      final built = await events.intercept(Ev.requestBuild, currentDraft);
      if (built.stopped) {
        cancel.cancel();
        return;
      }
      if (!ref.mounted || _cancel != cancel || cancel.cancelled) return;
      reply.v.pluginProgress = null;
      showPluginSources();
      var draft = built.value;
      if (events.hasListeners(Ev.requestSend)) {
        final sending = await events.intercept(Ev.requestSend, draft);
        if (sending.stopped) {
          cancel.cancel();
          return;
        }
        if (!ref.mounted || _cancel != cancel || cancel.cancelled) return;
        draft = sending.value;
      }
      draft.nativeWeb = draft.nativeWeb && nativeWebAvailable(kernel, ref, draft.provider);
      await _receive(chat, reply, draft, cancel, contribution, pluginProgress, showPluginSources, userText);
    } on LlmError catch (e) {
      if (_cancel != cancel) return;
      reply.error = e.message;
      reply.errorHint = e.fixHint;
      reply.canRecharge = e.canRecharge;
    } catch (e, st) {
      // 不是模型层认得的错误（多半是 App 自己的毛病）：记进报错检测，界面上如实说是什么类型
      DiagLog.instance?.error('对话发送', e, st);
      if (_cancel == cancel) reply.error = '出了意外（${e.runtimeType}），再试一次；反复出现请到「设置 → 关于 → 报错检测」生成报告发给我们';
    } finally {
      diag?.end(_cancel != cancel ? 'replaced' : cancel.cancelled ? 'cancel' : reply.error ?? 'ok');
      if (ref.mounted && _cancel == cancel) _finishRun(chat, reply, cancel, rp: rp, raw: reply.content);
    }
  }

  Future<void> _receive(
    Chat chat, Msg reply, RequestDraft draft, CancelToken cancel, PluginContribution contribution,
    void Function(String, String) pluginProgress, void Function() showPluginSources, String userText,
  ) async {
    final plugins = ref.read(pluginHostProvider.notifier);
    ModelSource? usedSource;
    final t0 = DateTime.now();
    final rp = chat.mode == 'rp';
    var raw = '';
    DateTime? lastPing;
    var ok = false;
    final version = reply.v;
    final events = _kernel.events;
    var sequence = 0;
    var reasoningTokens = 0;
    try {
      // 插件工具：模型要调用就执行，把结果交回去再接着答，最多 4 轮
      var convo = draft.letMessages(ref);
      var useTools = [...draft.tools];
      var continuations = 0;
      for (var round = 0; ; round++) {
        final acc = ToolCallAccumulator();
        var roundContent = '', roundReasoning = '';
        try {
          draft.tools
            ..clear()
            ..addAll(useTools);
          final provider = findLlmProvider(_kernel, draft.provider);
          if (provider == null) throw const LlmError('模型来源已关闭', fixHint: '请选择可用的模型来源');
          final source = provider is BuiltinLlmProvider ? provider.source :
              PluginModelSource(provider, chatId: chat.id, mode: chat.mode, characterId: chat.characterId);
          usedSource = source;
          final stream = provider is BuiltinLlmProvider
              ? provider.send(source, draft, messages: convo, cancel: cancel)
              : provider.chat(draft, messages: convo, cancel: cancel);
          final tracked = trackUsage(
            stream.map((chunk) {
              reasoningTokens += chunk.reasoningTokens ?? 0;
              return chunk;
            }),
            source: source,
            model: draft.model,
            onUsage: (usage) {
              version.usage.add(usage);
              if (usage.cachedInput case final cached?) {
                chat.promptTokens += usage.input;
                chat.cachedTokens += cached;
              }
            },
          );
          await for (final c in interceptChunks(events, chat.id, tracked, messageId: reply.id, nextSequence: () => sequence++)) {
            if (_cancel != cancel) return;
            _diagTurn?.chunk();
            if (c.webToolEvent case final event?) {
              (reply.v.webSearchProgress ??= WebSearchProgress()).apply(event);
            }
            if (c.serverToolCalls case final calls?) reply.v.serverToolCalls = calls;
            if (c.toolCallDeltas case final deltas?) acc.add(deltas);
            roundContent += c.content;
            roundReasoning += c.reasoning;
            if (c.annotations case final annotations?) reply.v.annotations = annotations;
            if (c.reasoning.isNotEmpty) {
              reply.reasoning += c.reasoning;
              // 模型自己吐出思考过程时才算「在思考」，不靠猜
              if (state.phase == GenPhase.waiting) state = GenState(chatId: chat.id, phase: GenPhase.thinking);
            }
            if (c.content.isNotEmpty) {
              if (reply.content.isEmpty && reply.reasoning.isNotEmpty) {
                reply.thinkMs = DateTime.now().difference(t0).inMilliseconds;
              }
              if (rp) {
                raw += c.content;
                final sp = splitMood(raw);
                reply.content = sp.text;
                if (sp.mood != null && sp.mood != chat.mood) chat.mood = sp.mood;
              } else {
                reply.content += c.content;
              }
              if (state.phase != GenPhase.typing) state = GenState(chatId: chat.id, phase: GenPhase.typing);
            }
            // 刷新界面限流到约 30 帧，长回答也不卡
            final now = DateTime.now();
            if (c.webToolEvent != null || lastPing == null || now.difference(lastPing).inMilliseconds > 33) {
              lastPing = now;
              _chats.ping();
            }
          }
        } on LlmError catch (e) {
          // 中转站或模型不认 tools：去掉插件工具重来一次
          if (round == 0 &&
              useTools.isNotEmpty &&
              e is! ContentFilteredError &&
              reply.content.isEmpty &&
              reply.reasoning.isEmpty &&
              !cancel.cancelled &&
              _cancel == cancel) {
            useTools = [];
            round = -1;
            continue;
          }
          rethrow;
        }
        if (_cancel != cancel) return;
        final calls = acc.calls;
        if (cancel.cancelled) break;
        if (calls.isEmpty || round >= 4) {
          if (calls.isNotEmpty || continuations >= 2 || !events.hasListeners(Ev.turnContinue)) break;
          final results = await events.serial(Ev.turnContinue, {
            'chatId': chat.id, 'round': continuations, 'reply': reply.content,
          });
          if (!ref.mounted || _cancel != cancel || cancel.cancelled) break;
          final requests = results.whereType<Map>().where((request) => request['continue'] == true);
          if (requests.isEmpty) break;
          final append = requests.map((request) => request['append']).whereType<String>().join('\n\n');
          convo = [...convo, LlmMessage('assistant', roundContent, reasoning: roundReasoning),
            LlmMessage('user', append)];
          continuations++;
          round = -1;
          continue;
        }
        convo = [
          ...convo,
          LlmMessage(
            'assistant',
            roundContent,
            toolCalls: [
              for (final call in calls)
                {
                  'id': call.id,
                  'type': 'function',
                  'function': {'name': call.name, 'arguments': call.arguments},
                },
            ],
            reasoning: roundReasoning,
          ),
        ];
        for (final call in calls) {
          reply.v.pluginProgress = '正在用 ${plugins.toolLabel(call.name) ?? call.name}';
          _chats.ping();
          final result = await _runTool(chat.id, plugins, call.name, call.arguments, contribution, pluginProgress);
          if (!ref.mounted || _cancel != cancel) return;
          convo = [...convo, LlmMessage('tool', result, toolCallId: call.id)];
        }
        reply.v.pluginProgress = null;
        showPluginSources();
        _chats.ping();
      }
      if (_cancel != cancel) return;
      if (reply.content.isEmpty && reply.reasoning.isNotEmpty && reply.thinkMs == null) {
        reply.thinkMs = DateTime.now().difference(t0).inMilliseconds;
      }
      if (reply.content.isEmpty && reply.reasoning.isEmpty && !cancel.cancelled) {
        reply.error = '没有收到回答';
        reply.errorHint = '点重试再来一次';
      } else {
        ok = !cancel.cancelled;
      }
      if (ok && events.hasListeners(Ev.replyFinalize)) {
        final finalized = await events.intercept(Ev.replyFinalize, <String, Object?>{
          'chatId': chat.id, 'text': reply.content, 'reasoning': reply.reasoning,
          'mode': chat.mode, 'model': draft.model, 'userText': userText,
        });
        if (!ref.mounted || _cancel != cancel || cancel.cancelled) return;
        if (finalized.value['text'] case final String text) reply.content = text;
        if (finalized.value['reasoning'] case final String reasoning) reply.reasoning = reasoning;
      }
    } on LlmError catch (e) {
      if (_cancel != cancel) return;
      if (e is ContentFilteredError) {
        reply.content = '';
        reply.reasoning = '';
        reply.thinkMs = null;
        reply.v.annotations = null;
      }
      reply.error = e.message;
      reply.errorHint = e.fixHint;
      reply.canRecharge = e.canRecharge;
    } catch (e, st) {
      // 不是模型层认得的错误（多半是 App 自己的毛病）：记进报错检测，界面上如实说是什么类型
      DiagLog.instance?.error('对话发送', e, st);
      if (_cancel == cancel) reply.error = '出了意外（${e.runtimeType}），再试一次；反复出现请到「设置 → 关于 → 报错检测」生成报告发给我们';
    } finally {

      if (ref.mounted && _cancel == cancel) {
        reply.content = _safeText(reply.content);
        reply.reasoning = _safeText(reply.reasoning);
        final source = usedSource;
        if (ok && source != null && !cancel.cancelled && identical(_chats.byId(chat.id), chat)) {
          final actions = _actions;
          final done = actions == null ? null : Completer<void>();
          if (done != null) actions!.onExecuted(reply, done.complete);
          final settled = Completer<void>();
          final turn = CompletedTurn(chat, reply, source, draft.model, _backgroundUsage(chat, version),
            ref.read(currentChatProvider) != chat.id, cancel, settled.future, draft.provider);
          _emitMessage(Ev.messageAdded, chat, reply);
          final payload = <Object, Object?>{
            'chatId': chat.id, 'messageId': reply.id, 'text': reply.content,
            'usage': {
              'input': version.usage.fold<int>(0, (sum, usage) => sum + usage.input),
              'output': version.usage.fold<int>(0, (sum, usage) => sum + (usage.output ?? 0)),
              'cached': version.usage.fold<int>(0, (sum, usage) => sum + (usage.cachedInput ?? 0)),
              'reasoning': reasoningTokens,
            },
            completedTurnKey: turn,
          };
          events.emit(Ev.replyDone, payload);
          try {
            if (done != null) await done.future;
            if (ref.mounted && _cancel == cancel) {
              _finishRun(chat, reply, cancel, rp: rp, raw: _safeText(raw));
            }
          } finally {
            settled.complete();
          }
        } else {
          _finishRun(chat, reply, cancel, rp: rp, raw: _safeText(raw));
        }
      }
    }
  }

  Future<String> _runTool(String chatId, PluginHost plugins, String originalName, String raw, PluginContribution contribution,
    void Function(String, String) progress,
  ) async {
    final events = _kernel.events;
    BuiltinTool? runner(String name) =>
        _kernel.caps.all<BuiltinTool>(CapKey.toolRunners).where((tool) => tool.name == name).firstOrNull;
    if (_memory == null && runner(originalName) == null &&
        !events.hasListeners(Ev.toolsBefore) && !events.hasListeners(Ev.toolsAfter)) {
      return plugins.runTool(originalName, raw, into: contribution, onProgress: progress);
    }
    Object? args;
    try {
      args = raw.trim().isEmpty ? <String, Object?>{} : jsonDecode(raw);
    } catch (_) {
      return '参数不是合法的 JSON';
    }
    var name = originalName;
    final before = await events.intercept<Object?>(Ev.toolsBefore, {'name': name, 'args': args});
    Object? result;
    if (before.stopped) {
      result = before.value is Map && (before.value as Map).containsKey('ok') ? before.value :
          {'ok': true, 'content': before.value is Map && (before.value as Map).containsKey('args') ? '' : before.value};
    } else {
      if (before.value case final Map edited) {
        name = '${edited['name'] ?? name}';
        if (edited.containsKey('args')) args = edited['args'];
      }
      final builtin = runner(name);
      result = builtin != null
          ? await _runBuiltinTool(builtin, args, chatId)
          : await _memory?.tool(name, args, chatId) ??
          await plugins.runToolResult(name, jsonEncode(args), into: contribution, onProgress: progress);
    }
    final after = await events.intercept(Ev.toolsAfter, <String, Object?>{'name': name, 'args': args, 'result': result});
    final updated = after.value['result'];
    final value = updated is Map && updated.containsKey('ok')
        ? updated['content'] ?? updated['error'] ?? '' : updated;
    return value is String ? value : jsonEncode(value);
  }

  /// 内置工具出错时把原话交给模型（它据此改参数或换办法），同时记进诊断日志。
  Future<Object?> _runBuiltinTool(BuiltinTool tool, Object? args, String chatId) async {
    try {
      return await tool.run(args is Map ? args.cast<String, Object?>() : const {}, chatId);
    } catch (e, st) {
      DiagLog.instance?.error('内置工具 ${tool.name}', e, st);
      return {'ok': false, 'error': '$e'};
    }
  }

  void Function(RequestUsage) _backgroundUsage(Chat chat, MsgVersion version) => (usage) {
    if (!ref.mounted ||
        !identical(_chats.byId(chat.id), chat) ||
        !chat.messages.any((message) => message.versions.contains(version))) {
      return;
    }
    version.usage.add(usage);
    _chats.save(chat);
  };

  void _finishRun(Chat chat, Msg reply, CancelToken cancel, {required bool rp, required String raw}) {
    if (rp && reply.error == null && reply.serverToolCalls != null && raw != reply.content) {
      reply.v.rawToolReply = raw;
    }
    reply.v.webSearchProgress = null;
    reply.v.pluginProgress = null;
    if (cancel.cancelled && reply.content.isEmpty && reply.reasoning.isEmpty) {
      // 还没出字就停了：多版本的退回上一版，单版本的直接去掉
      if (reply.versions.length > 1) {
        reply.versions.removeAt(reply.cur);
        reply.cur = reply.versions.length - 1;
      } else {
        chat.messages.remove(reply);
      }
    }
    _cancel = null;
    _activeReply = null;
    _activeCharacterId = null;
    state = const GenState();
    _persistActions(chat);
  }

  /// 把图片接到对应的用户消息上：最近 4 张图才真的发，更早的只留一句「（发过一张图）」，省钱。
  Future<List<LlmMessage>> _withImages(Chat chat, int upto, List<LlmMessage> prompt) async {
    final users = [
      for (final m in chat.messages.take(upto))
        if (m.role == 'user' && m.error == null) m,
    ];
    if (!users.any((m) => m.images.isNotEmpty)) return prompt;
    final slots = [
      for (var i = 0; i < prompt.length; i++)
        if (prompt[i].role == 'user') i,
    ];
    final visibleUsers = users.reversed.take(slots.length).toList().reversed.toList();
    final out = [...prompt];
    var budget = 4;
    for (var k = visibleUsers.length - 1; k >= 0; k--) {
      final u = visibleUsers[k];
      if (u.images.isEmpty) continue;
      final slot = slots[slots.length - visibleUsers.length + k];
      if (budget <= 0) {
        out[slot] = LlmMessage('user', '${out[slot].content}（发过 ${u.images.length} 张图）');
        continue;
      }
      final urls = <String>[];
      for (final p in u.images.take(budget)) {
        try {
          urls.add('data:image/jpeg;base64,${base64Encode(await File(p).readAsBytes())}');
        } catch (_) {}
      }
      budget -= urls.length;
      out[slot] = out[slot].withImages(urls);
    }
    return out;
  }

  Future<bool> compress(Chat chat, {void Function(RequestUsage)? onUsage}) async =>
      await _memory?.organize(chat, onUsage: onUsage) ?? false;

  void rememberOnLeave(String chatId) {
    if (state.chatId != chatId || !state.busy) _memory?.leave(chatId);
  }

  Future<void> _archiveMemoryScopes(Set<String> scopes) async {
    final store = _kernel.caps.get<MemoryStore>(MemCap.store);
    if (store == null) return;
    final records = await store.records(scopes: scopes);
    final ops = <MemoryOp>[for (final record in records) ArchiveOp(target: record.id)];
    for (final scope in scopes.where((scope) => MemScope.kindOf(scope) == 'character')) {
      if (await store.profile(scope) case final Profile profile) {
        ops.add(ProfileOp(scope: scope, text: '', basedOnVersion: profile.version));
      }
    }
    await store.commit(ops, origin: 'user');
  }
}

final genProvider = NotifierProvider<GenNotifier, GenState>(GenNotifier.new);
