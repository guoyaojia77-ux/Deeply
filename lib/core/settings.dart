import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'appearance.dart';

/// 启动时在 main() 里注入。
final prefsProvider = Provider<SharedPreferences>((ref) => throw UnimplementedError());

const defaultModel = 'deepseek-flash';

/// 思考等级，对应 DeepSeek 的 thinking 开关 + reasoning_effort（官方默认是「高」）。
enum ThinkLevel { off, low, high, max }

extension ThinkLevelText on ThinkLevel {
  String get title =>
      const {ThinkLevel.off: '关', ThinkLevel.low: '低', ThinkLevel.high: '高', ThinkLevel.max: '最高'}[this]!;
}

/// 配色。默认使用钛白，仍可选择其他内置配色。
enum Palette { titanium, ink, celadon, sakura, dusk, tangerine }

extension PaletteText on Palette {
  String get title => const {
    Palette.titanium: '钛白',
    Palette.ink: '松烟',
    Palette.celadon: '青瓷',
    Palette.sakura: '落樱',
    Palette.dusk: '暮山',
    Palette.tangerine: '琥珀',
  }[this]!;
}

/// 质感：只作用在输入框、胶囊、浮层这类控件上，不铺满整页。
enum Finish { plain, glass, acrylic }

extension FinishText on Finish {
  String get title => const {Finish.plain: '纯净', Finish.glass: '玻璃', Finish.acrylic: '亚克力'}[this]!;
}

enum PetSize {
  small('小', .8),
  standard('标准', 1),
  large('大', 1.2);

  const PetSize(this.title, this.scale);
  final String title;
  final double scale;
}

const _unset = Object();

@immutable
class AppSettings {
  const AppSettings({
    this.themeMode = ThemeMode.system,
    this.fontSize = 16,
    this.model = defaultModel,
    this.think = ThinkLevel.high,
    this.webSearch = false,
    this.memoryOn = true,
    this.knowledgeOn = true,
    this.globalMemory = false,
    this.aiDirectActions = true,
    this.motion = true,
    this.aurora = false,
    this.lastSlogan = -1,
    this.palette = Palette.titanium,
    this.finish = Finish.plain,
    this.petOn = true,
    this.petId = 'sisi',
    this.petLeft = false,
    this.petY = .58,
    this.petPerch = true,
    this.petX = .9,
    this.petHiddenUntil = 0,
    this.onboarded = false,
    this.themeId = '',
    this.appearance = const Appearance(),
    this.petSize = PetSize.standard,
    this.petQuiet = false,
    this.appIcon = 'a',
    this.promoSeen = false,
    this.guestMode = false,
    this.defaultChatId,
  });

  final ThemeMode themeMode;
  final double fontSize;
  final String model; // 新对话默认用的模型（沿用最近一次的选择）
  final ThinkLevel think; // 新对话默认的思考等级
  final bool webSearch;
  /// 记忆：开时在后台把聊过的内容整理成记忆（要额外调模型），回答时带上；关时都不做。
  final bool memoryOn;
  /// 知识库：开时回答前查已关联的知识库并带上资料；关时所有对话都不查。
  final bool knowledgeOn;
  final bool globalMemory;
  final bool aiDirectActions;
  final bool motion; // App 自己的动效开关，不跟系统走
  final bool aurora;
  final int lastSlogan;
  final Palette palette;
  final Finish finish;
  final bool petOn; // 显示宠物
  final String petId; // 问问里陪着的宠物：sisi 或形象包 id
  final bool petLeft; // 贴在左边还是右边
  final double petY; // 竖直位置（占屏幕高度的比例）
  final bool petPerch; // 趴在输入框上沿（否则贴在屏幕左右边）
  final double petX; // 趴在输入框上时的水平位置（0 左 ~ 1 右）
  final int petHiddenUntil; // 「藏起来 1 小时」到期时间
  final bool onboarded; // 看过拿钥匙引导
  final Appearance appearance;
  final PetSize petSize;
  final bool petQuiet;
  final String appIcon; // 桌面图标版本 a–g，首页标志跟着它的配色
  final String themeId; // 选用的主题包 id；空 = 用上面的内置配色

  /// 限时活动弹窗看过没有。看过就不再弹，避免每次启动都打断。
  final bool promoSeen;

  /// 访客模式：跳过登录门禁，直接用本机填的 DeepSeek 官方钥匙。
  ///
  /// 旧版语义：入口页选「仅使用 DeepSeek API」置 true，选「登录 Deeply 账户」置 false。
  /// 新版的登录门禁要按它判断，否则选了访客还是被拦去登录。
  final bool guestMode;

  /// 下次打开 App 时直接进入的默认对话 id；null = 照旧进空白新对话。
  final String? defaultChatId;

  AppSettings copyWith({
    ThemeMode? themeMode,
    double? fontSize,
    String? model,
    ThinkLevel? think,
    bool? webSearch,
    bool? memoryOn,
    bool? knowledgeOn,
    bool? globalMemory,
    bool? aiDirectActions,
    bool? motion,
    bool? aurora,
    int? lastSlogan,
    Palette? palette,
    Finish? finish,
    bool? petOn,
    String? petId,
    bool? petLeft,
    double? petY,
    bool? petPerch,
    double? petX,
    int? petHiddenUntil,
    bool? onboarded,
    String? themeId,
    Appearance? appearance,
    PetSize? petSize,
    bool? petQuiet,
    String? appIcon,
    bool? promoSeen,
    bool? guestMode,
    Object? defaultChatId = _unset,
  }) => AppSettings(
    themeMode: themeMode ?? this.themeMode,
    fontSize: fontSize ?? this.fontSize,
    model: model ?? this.model,
    think: think ?? this.think,
    webSearch: webSearch ?? this.webSearch,
    memoryOn: memoryOn ?? this.memoryOn,
    knowledgeOn: knowledgeOn ?? this.knowledgeOn,
    globalMemory: globalMemory ?? this.globalMemory,
    aiDirectActions: aiDirectActions ?? this.aiDirectActions,
    motion: motion ?? this.motion,
    aurora: aurora ?? this.aurora,
    lastSlogan: lastSlogan ?? this.lastSlogan,
    palette: palette ?? this.palette,
    finish: finish ?? this.finish,
    petOn: petOn ?? this.petOn,
    petId: petId ?? this.petId,
    petLeft: petLeft ?? this.petLeft,
    petY: petY ?? this.petY,
    petPerch: petPerch ?? this.petPerch,
    petX: petX ?? this.petX,
    petHiddenUntil: petHiddenUntil ?? this.petHiddenUntil,
    onboarded: onboarded ?? this.onboarded,
    themeId: themeId ?? this.themeId,
    appearance: appearance ?? this.appearance,
    petSize: petSize ?? this.petSize,
    petQuiet: petQuiet ?? this.petQuiet,
    appIcon: appIcon ?? this.appIcon,
    promoSeen: promoSeen ?? this.promoSeen,
    guestMode: guestMode ?? this.guestMode,
    defaultChatId: identical(defaultChatId, _unset) ? this.defaultChatId : defaultChatId as String?,
  );
}

class SettingsNotifier extends Notifier<AppSettings> {
  late SharedPreferences _p;

  @override
  AppSettings build() {
    _p = ref.watch(prefsProvider);
    T pick<T extends Enum>(List<T> values, String key, T fallback) =>
        values.firstWhere((v) => v.name == _p.getString(key), orElse: () => fallback);
    // 旧版存的是档位（fast/deep），换算成真实模型名
    final model = _p.getString('model') ?? (_p.getString('tier') == 'deep' ? 'deepseek-reasoner' : defaultModel);
    return AppSettings(
      themeMode: pick(ThemeMode.values, 'themeMode', ThemeMode.system),
      fontSize: _p.getDouble('fontSize') ?? 16,
      model: model,
      think: pick(ThinkLevel.values, 'think', ThinkLevel.high),
      webSearch: _p.getBool('webSearch') ?? false,
      memoryOn: _p.getBool('memoryOn') ?? true,
      knowledgeOn: _p.getBool('knowledgeOn') ?? true,
      globalMemory: _p.getBool('globalMemory') ?? false,
      aiDirectActions: _p.getBool('aiDirectActions') ?? true,
      motion: _p.getBool('motion') ?? true,
      aurora: _p.getBool('aurora') ?? false,
      lastSlogan: _p.getInt('lastSlogan') ?? -1,
      palette: pick(Palette.values, 'palette', Palette.titanium),
      finish: pick(Finish.values, 'finish', Finish.plain),
      petOn: _p.getBool('petOn') ?? true,
      petId: switch (_p.getString('petId')) {
        // 默认宠物是思思；以前内置的小动物（狐以外）已删掉，选过的也换成思思
        null || 'tuanzi' || 'mianhua' || 'doudou' || 'jiujiu' || 'momo' => 'sisi',
        final id => id,
      },
      petLeft: _p.getBool('petLeft') ?? false,
      petY: _p.getDouble('petY') ?? .58,
      petPerch: _p.getBool('petPerch') ?? true,
      petX: _p.getDouble('petX') ?? .9,
      petHiddenUntil: _p.getInt('petHiddenUntil') ?? 0,
      // 老用户（已经用过）不再弹引导
      onboarded: _p.getBool('onboarded') ?? _p.containsKey('model'),
      appearance: Appearance.decode(_p.getString('appearance')),
      petSize: pick(PetSize.values, 'petSize', PetSize.standard),
      petQuiet: _p.getBool('petQuiet') ?? false,
      appIcon: _p.getString('appIcon') ?? 'a',
      themeId: _p.getString('themeId') ?? '',
      promoSeen: _p.getBool('promoSeen') ?? false,
      guestMode: _p.getBool('guestMode') ?? false,
      defaultChatId: switch (_p.getString('defaultChatId')) {
        final id? when id.isNotEmpty => id,
        _ => null,
      },
    );
  }

  void update(AppSettings Function(AppSettings) f) {
    final s = f(state);
    state = s;
    _p
      ..setString('themeMode', s.themeMode.name)
      ..setDouble('fontSize', s.fontSize)
      ..setString('model', s.model)
      ..setString('think', s.think.name)
      ..setBool('webSearch', s.webSearch)
      ..setBool('memoryOn', s.memoryOn)
      ..setBool('knowledgeOn', s.knowledgeOn)
      ..setBool('globalMemory', s.globalMemory)
      ..setBool('aiDirectActions', s.aiDirectActions)
      ..setBool('motion', s.motion)
      ..setBool('aurora', s.aurora)
      ..setInt('lastSlogan', s.lastSlogan)
      ..setString('palette', s.palette.name)
      ..setString('finish', s.finish.name)
      ..setBool('petOn', s.petOn)
      ..setString('petId', s.petId)
      ..setBool('petLeft', s.petLeft)
      ..setDouble('petY', s.petY)
      ..setBool('petPerch', s.petPerch)
      ..setDouble('petX', s.petX)
      ..setInt('petHiddenUntil', s.petHiddenUntil)
      ..setBool('onboarded', s.onboarded)
      ..setString('themeId', s.themeId)
      ..setString('appearance', jsonEncode(s.appearance.toJson()))
      ..setString('petSize', s.petSize.name)
      ..setBool('petQuiet', s.petQuiet)
      ..setString('appIcon', s.appIcon)
      ..setBool('promoSeen', s.promoSeen)
      ..setBool('guestMode', s.guestMode);
    if (s.defaultChatId == null) {
      _p.remove('defaultChatId');
    } else {
      _p.setString('defaultChatId', s.defaultChatId!);
    }
  }

  /// 设置或清空默认对话：先确认写入 prefs 成功，失败直接抛错，不吞错也不让内存状态说谎。
  Future<void> setDefaultChat(String? id) async {
    final next = id != null && id.isNotEmpty ? id : null;
    final saved = next == null ? await _p.remove('defaultChatId') : await _p.setString('defaultChatId', next);
    if (!saved) throw const FormatException('设置没存好，再试一次');
    if (!ref.mounted) return;
    state = state.copyWith(defaultChatId: next);
  }

  void editAppearance(Appearance Function(Appearance) edit) {
    final next = edit(state.appearance);
    state = state.copyWith(appearance: next);
    _p.setString('appearance', jsonEncode(next.toJson()));
  }

  void setWebSearch(bool enabled) => update((s) => s.copyWith(webSearch: enabled));
}

final settingsProvider = NotifierProvider<SettingsNotifier, AppSettings>(SettingsNotifier.new);

final petHiddenProvider = Provider<bool>((ref) {
  final until = ref.watch(settingsProvider.select((s) => s.petHiddenUntil));
  final remaining = until - DateTime.now().millisecondsSinceEpoch;
  if (remaining <= 0) return false;
  final timer = Timer(Duration(milliseconds: remaining), ref.invalidateSelf);
  ref.onDispose(timer.cancel);
  return true;
});
