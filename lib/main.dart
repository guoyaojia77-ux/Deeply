import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'auth/auth_store.dart';
import 'chat/chat_controller.dart';
import 'auth/entry_screen.dart';
import 'core/appearance.dart';
import 'core/config.dart';
import 'core/light_motion.dart';
import 'core/settings.dart';
import 'core/shield_vault.dart';
import 'core/tokens.dart';
import 'core/wallpaper_color.dart';
import 'data/characters.dart';
import 'data/chat_store.dart';
import 'diag/diag_log.dart';
import 'ext/incoming.dart';
import 'ext/skill_pack.dart';
import 'ext/theme_pack.dart';
import 'llm/providers.dart';
import 'kernel/api.dart';
import 'kernel/icons.dart';
import 'kernel/kernel.dart';
import 'kernel/message_render.dart';
import 'kernel/shell.dart';
import 'kernel/slots.dart';
import 'pets/pet_pack.dart';
import 'plugins/host.dart';
import 'plugins/default_plugins.dart';
import 'plugins/plugin_ui.dart';
import 'plugins/store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 报错检测的记录本最先装：后面启动过程里出的异常也要记得到
  await DiagLog.install();
  final pluginsFuture = PluginStore.openDefault();
  final (prefs, file, key, cfile, pets, themes, skills, _, session) = await (
    SharedPreferences.getInstance(),
    ChatFile.open(),
    readKeyProfiles(),
    CharacterFile.open(),
    PetStore.open(),
    ThemeStore.open(),
    SkillStore.open(),
    ShieldVault.init(),
    readStoredSession(),
  ).wait;
  final plugins = await pluginsFuture;
  final (chats, book) = await (file.load(), cfile.load()).wait;
  final slots = SlotRegistry();
  final styles = StyleSheet();
  final icons = IconRegistry();
  final container = ProviderContainer(
    overrides: [
        slotsProvider.overrideWithValue(slots),
        stylesProvider.overrideWithValue(styles),
        iconsProvider.overrideWithValue(icons),
        shellChatActiveProvider.overrideWith((ref) => ref.watch(currentChatProvider) != null),
        kernelPluginsProvider.overrideWith((ref) => ref.watch(kernelProvider)),
        renderersProvider.overrideWith((ref) {
          final caps = ref.watch(kernelProvider).caps;
          void changed() => ref.invalidateSelf();
          caps.changes.addListener(changed);
          ref.onDispose(() => caps.changes.removeListener(changed));
          return caps.all<MessageRenderer>(CapKey.renderMessage);
        }),
        prefsProvider.overrideWithValue(prefs),
        chatFileProvider.overrideWithValue(file),
        initialChatsProvider.overrideWithValue(chats),
        initialKeyProfilesProvider.overrideWithValue(key),
        initialSessionProvider.overrideWithValue(session),
        characterFileProvider.overrideWithValue(cfile),
        initialBookProvider.overrideWithValue(book),
        petStoreProvider.overrideWithValue(pets),
        themeStoreProvider.overrideWithValue(themes),
        skillStoreProvider.overrideWithValue(skills),
        pluginStoreProvider.overrideWithValue(plugins),
    ],
  );
  final kernel = container.read(kernelProvider);
  final host = container.read(pluginHostProvider.notifier);
  container.read(genProvider);
  await host.ready;
  await installDefaultPlugins(container);
  host.navigationContext = () => _navigator.currentState?.overlay?.context;
  container.listen(chatsProvider, (previous, next) {
    if (previous == null || previous.length == next.length && previous.toSet().containsAll(next)) return;
    final before = previous.map((chat) => chat.id).toSet();
    final after = next.map((chat) => chat.id).toSet();
    for (final id in before.difference(after)) {
      kernel.events.emit(Ev.chatDeleted, {'chatId': id});
    }
    for (final id in after.difference(before)) {
      kernel.events.emit(Ev.chatCreated, {'chatId': id});
    }
  });
  container.listen(settingsProvider, (previous, next) {
    if (previous == null) return;
    if (!kernel.events.hasListeners(Ev.settingsChanged)) return;
    final old = _settingsPayload(previous);
    for (final entry in _settingsPayload(next).entries) {
      if (old[entry.key] != entry.value) {
        kernel.events.emit(Ev.settingsChanged, {'key': entry.key, 'value': entry.key == 'appearance' ? next.appearance.toJson() : entry.value});
      }
    }
  });
  runApp(UncontrolledProviderScope(container: container, child: const PocketTavern()));
  WidgetsBinding.instance.addPostFrameCallback((_) {
    kernel.events.emit(Ev.appReady, {'version': kAppVersion});
  });
}

final _navigator = GlobalKey<NavigatorState>();

Map<String, Object?> _settingsPayload(AppSettings s) => {
  'themeMode': s.themeMode.name, 'fontSize': s.fontSize, 'model': s.model, 'think': s.think.name,
  'webSearch': s.webSearch, 'memoryOn': s.memoryOn, 'knowledgeOn': s.knowledgeOn, 'globalMemory': s.globalMemory,
  'aiDirectActions': s.aiDirectActions, 'motion': s.motion, 'aurora': s.aurora, 'lastSlogan': s.lastSlogan,
  'palette': s.palette.name, 'finish': s.finish.name, 'petOn': s.petOn, 'petId': s.petId,
  'petLeft': s.petLeft, 'petY': s.petY, 'petPerch': s.petPerch, 'petX': s.petX,
  'petHiddenUntil': s.petHiddenUntil, 'onboarded': s.onboarded, 'themeId': s.themeId,
  'appearance': s.appearance, 'petSize': s.petSize.name, 'petQuiet': s.petQuiet,
  'promoSeen': s.promoSeen, 'guestMode': s.guestMode,
};

class PocketTavern extends ConsumerWidget {
  const PocketTavern({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 先初始化站点地址，入口页直接登录时也能用已保存的服务器。
    ref.watch(endpointProvider);
    final s = ref.watch(settingsProvider);
    final packs = ref.watch(themesProvider);
    final name = s.appearance.wallpaper;
    final wallpaper = name.isEmpty ? null : ref.watch(themeStoreProvider).wallpaperFile(name).path;
    Tok tokens(bool dark) {
      final base = Tok.forSettings(s, packs, dark: dark, wallpaper: wallpaper);
      final path = base.bgImage;
      if (path == null || !s.appearance.followWallpaper) return base;
      final color = ref.watch(wallpaperColorProvider(path)).value;
      return Tok.forSettings(s, packs, dark: dark, wallpaper: wallpaper, wallpaperAccent: color);
    }

    final caps = ref.watch(kernelProvider).caps;
    final light = tokens(false);
    final dark = tokens(true);
    final loggedIn = ref.watch(authProvider) != null || s.guestMode || ref.watch(apiKeyProvider) != null;
    return ListenableBuilder(listenable: caps.changes, builder: (context, _) {
      final partial = caps.get<Map<String, Object?>>(CapKey.appearanceTokens);
      return MaterialApp(
      navigatorKey: _navigator,
      title: 'Deeply',
      debugShowCheckedModeBanner: false,
      // 系统菜单（粘贴、全选、复制等）跟着用中文
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      themeMode: s.themeMode,
      themeAnimationDuration: Duration.zero,
      theme: _pluginTheme(light, s.fontSize, partial),
      darkTheme: _pluginTheme(dark, s.fontSize, partial),
      builder: (context, child) {
        final actual = Tok.of(context);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) ref.read(pluginHostProvider.notifier).themeChanged(actual, s);
        });
        return LightMotion(enabled: s.motion && s.appearance.light != LightFeel.off, child: child!);
      },
      // 进哪一页的决定顺序（沿用旧版语义）：
      //   1. 已登录站点账户 → 直接进聊天（走站点额度）
      //   2. 选过「仅用我的 Key」或本机已有钥匙 → 直接进聊天
      //   3. 都没选过 → 先看入口页，让用户二选一
      // 拿钥匙引导可以从设置打开。
      home: PluginUiBridge(
        child: IncomingImports(
          child: loggedIn ? const AppShellHost() : const EntryScreen(),
        ),
      ),
      );
    });
  }
}


ThemeData _pluginTheme(Tok base, double fontSize, Map<String, Object?>? partial) {
  if (partial == null || partial.isEmpty) return buildTheme(base, fontSize);
  final mode = partial[base.dark ? 'dark' : 'light'];
  final values = <String, Object?>{...partial, if (mode is Map) ...mode.cast<String, Object?>()};
  Color color(String key, Color fallback) {
    final raw = values[key];
    if (raw is int && raw >= 0 && raw <= 0xffffffff) return Color(raw);
    if (raw is! String || !RegExp(r'^#(?:[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$').hasMatch(raw)) return fallback;
    final hex = raw.substring(1);
    return Color(int.parse(hex.length == 6 ? 'ff$hex' : hex, radix: 16));
  }

  double? corner(String key) {
    final value = values[key];
    return value is num && value.isFinite ? value.toDouble().clamp(0, 64) : null;
  }
  final body = values['bodySize'];
  final size = body is num && body.isFinite ? body.toDouble().clamp(8.0, 48.0) : null;
  final themed = buildTheme(Tok(
    bodySizeOverride: size,
    cardCornerOverride: corner('cardCorner'),
    pageLabelOverride: values.containsKey('pageLabel') ? color('pageLabel', base.pageLabel) : base.pageLabelOverride,
    pageLabel2Override: values.containsKey('pageLabel2') ? color('pageLabel2', base.pageLabel2) : base.pageLabel2Override,
    controlCornerOverride: corner('controlCorner'),
    bg: color('bg', base.bg), card: color('card', base.card), label: color('label', base.label),
    label2: color('label2', base.label2), label3: color('label3', base.label3), fill: color('fill', base.fill),
    fill2: color('fill2', base.fill2), sep: color('sep', base.sep), accent: color('accent', base.accent),
    onAccent: color('onAccent', base.onAccent), seal: color('seal', base.seal),
    userBubble: color('userBubble', base.userBubble), shadow: color('shadow', base.shadow),
    dark: base.dark, finish: base.finish, palette: base.palette, motion: base.motion, ambientRich: base.ambientRich,
    auroraColors: base.auroraColors, bgImage: base.bgImage, bgDim: base.bgDim, washColors: base.washColors,
    appearance: base.appearance,
  ), fontSize);
  final family = values['fontFamily'] is String ? values['fontFamily'] as String : null;
  var out = themed;
  if (size != null) {
    out = out.copyWith(textTheme: out.textTheme.copyWith(
      bodyLarge: out.textTheme.bodyLarge?.copyWith(fontSize: size),
      titleMedium: out.textTheme.titleMedium?.copyWith(fontSize: size),
    ));
  }
  if (family != null) {
    out = out.copyWith(
      textTheme: out.textTheme.apply(fontFamily: family),
      primaryTextTheme: out.primaryTextTheme.apply(fontFamily: family),
    );
  }
  return out;
}
