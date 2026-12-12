// 可覆盖图标表（契约 v2.2）：内置控件与 UiNode 统一从这里取图标，插件停用自动撤销。
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'slots.dart';

/// 内置语义图标键。插件可通过 `deeply.appearance.setIcons({ [key]: '图标名或包内路径' })` 覆盖。
abstract final class AppIconKey {
  static const navMenu = 'nav.menu';
  static const navBack = 'nav.back';
  static const navHome = 'nav.home';
  static const navSettings = 'nav.settings';
  static const navSearch = 'nav.search';

  static const chatNew = 'chat.new';
  static const chatSend = 'chat.send';
  static const chatStop = 'chat.stop';
  static const chatPlus = 'chat.plus';
  /// 输入栏左侧「图片、拍照和更多」。
  static const chatAttach = 'chat.attach';
  static const chatWeb = 'chat.web';
  static const chatCompanion = 'chat.companion';
  static const chatStory = 'chat.story';
  static const chatMemory = 'chat.memory';
  static const chatPet = 'chat.pet';
  static const chatImage = 'chat.image';
  static const chatPlugins = 'chat.plugins';
  static const chatFolder = 'chat.folder';
  static const chatFolderOpen = 'chat.folderOpen';
  static const chatFolderAdd = 'chat.folderAdd';
  static const chatDelete = 'chat.delete';
  static const chatEdit = 'chat.edit';
}

/// 语义图标键的默认 Material 图标。
const defaultAppIcons = <String, IconData>{
  AppIconKey.navMenu: Icons.notes_rounded,
  AppIconKey.navBack: Icons.arrow_back_rounded,
  AppIconKey.navHome: Icons.home_outlined,
  AppIconKey.navSettings: Icons.settings_outlined,
  AppIconKey.navSearch: Icons.search_rounded,
  AppIconKey.chatNew: Icons.add_rounded,
  AppIconKey.chatSend: Icons.arrow_upward_rounded,
  AppIconKey.chatStop: Icons.stop_rounded,
  AppIconKey.chatPlus: Icons.add_rounded,
  AppIconKey.chatAttach: Icons.attach_file_rounded,
  AppIconKey.chatWeb: Icons.language_rounded,
  AppIconKey.chatCompanion: Icons.chat_bubble_outline_rounded,
  AppIconKey.chatStory: Icons.auto_stories_outlined,
  AppIconKey.chatMemory: Icons.bookmark_border_rounded,
  AppIconKey.chatPet: Icons.pets_outlined,
  AppIconKey.chatImage: Icons.image_outlined,
  AppIconKey.chatPlugins: Icons.extension_outlined,
  AppIconKey.chatFolder: Icons.folder_outlined,
  AppIconKey.chatFolderOpen: Icons.folder_open_outlined,
  AppIconKey.chatFolderAdd: Icons.create_new_folder_outlined,
  AppIconKey.chatDelete: Icons.delete_outline_rounded,
  AppIconKey.chatEdit: Icons.edit_outlined,
};

/// 常用 Material 图标名表（供插件与图标覆盖共用）。
const appIconNames = <String, IconData>{
  'language': Icons.language_rounded,
  'search': Icons.search_rounded,
  'translate': Icons.translate_rounded,
  'bolt': Icons.bolt_outlined,
  'star': Icons.star_outline_rounded,
  'image': Icons.image_outlined,
  'mic': Icons.mic_none_rounded,
  'book': Icons.menu_book_outlined,
  'code': Icons.code_rounded,
  'calculate': Icons.calculate_outlined,
  'cloud': Icons.cloud_outlined,
  'palette': Icons.palette_outlined,
  'tune': Icons.tune_rounded,
  'timer': Icons.timer_outlined,
  'favorite': Icons.favorite_border_rounded,
  'extension': Icons.extension_outlined,
  'add': Icons.add_rounded,
  'remove': Icons.remove_rounded,
  'close': Icons.close_rounded,
  'check': Icons.check_rounded,
  'edit': Icons.edit_outlined,
  'delete': Icons.delete_outline_rounded,
  'refresh': Icons.refresh_rounded,
  'copy': Icons.content_copy_rounded,
  'paste': Icons.content_paste_rounded,
  'share': Icons.share_outlined,
  'download': Icons.download_outlined,
  'upload': Icons.upload_outlined,
  'send': Icons.send_rounded,
  'undo': Icons.undo_rounded,
  'redo': Icons.redo_rounded,
  'more': Icons.more_horiz_rounded,
  'menu': Icons.menu_rounded,
  'notes': Icons.notes_rounded,
  'drag': Icons.drag_handle_rounded,
  'back': Icons.arrow_back_rounded,
  'forward': Icons.arrow_forward_rounded,
  'expand': Icons.expand_more_rounded,
  'collapse': Icons.expand_less_rounded,
  'open': Icons.open_in_new_rounded,
  'link': Icons.link_rounded,
  'settings': Icons.settings_outlined,
  'chat': Icons.chat_bubble_outline_rounded,
  'message': Icons.message_outlined,
  'forum': Icons.forum_outlined,
  'note': Icons.sticky_note_2_outlined,
  'file': Icons.description_outlined,
  'folder': Icons.folder_outlined,
  'bookmark': Icons.bookmark_border_rounded,
  'tag': Icons.label_outline_rounded,
  'pin': Icons.push_pin_outlined,
  'history': Icons.history_rounded,
  'list': Icons.format_list_bulleted_rounded,
  'grid': Icons.grid_view_rounded,
  'filter': Icons.filter_list_rounded,
  'sort': Icons.sort_rounded,
  'quote': Icons.format_quote_rounded,
  'sparkle': Icons.auto_awesome_outlined,
  'magic': Icons.auto_fix_high_outlined,
  'brain': Icons.psychology_outlined,
  'robot': Icons.smart_toy_outlined,
  'camera': Icons.photo_camera_outlined,
  'photo': Icons.photo_outlined,
  'video': Icons.videocam_outlined,
  'audio': Icons.graphic_eq_rounded,
  'volume': Icons.volume_up_outlined,
  'mute': Icons.volume_off_outlined,
  'play': Icons.play_arrow_rounded,
  'pause': Icons.pause_rounded,
  'stop': Icons.stop_rounded,
  'music': Icons.music_note_outlined,
  'headphones': Icons.headphones_outlined,
  'brush': Icons.brush_outlined,
  'layers': Icons.layers_outlined,
  'crop': Icons.crop_rounded,
  'terminal': Icons.terminal_rounded,
  'bug': Icons.bug_report_outlined,
  'build': Icons.build_outlined,
  'science': Icons.science_outlined,
  'info': Icons.info_outline_rounded,
  'help': Icons.help_outline_rounded,
  'warning': Icons.warning_amber_rounded,
  'error': Icons.error_outline_rounded,
  'success': Icons.check_circle_outline_rounded,
  'lock': Icons.lock_outline_rounded,
  'unlock': Icons.lock_open_rounded,
  'shield': Icons.shield_outlined,
  'key': Icons.key_outlined,
  'eye': Icons.visibility_outlined,
  'eyeOff': Icons.visibility_off_outlined,
  'bell': Icons.notifications_none_rounded,
  'clock': Icons.schedule_rounded,
  'calendar': Icons.calendar_today_outlined,
  'location': Icons.location_on_outlined,
  'home': Icons.home_outlined,
  'person': Icons.person_outline_rounded,
  'group': Icons.group_outlined,
  'pet': Icons.pets_outlined,
  'sun': Icons.light_mode_outlined,
  'moon': Icons.dark_mode_outlined,
  'globe': Icons.public_rounded,
  'wifi': Icons.wifi_rounded,
  'heart': Icons.favorite_rounded,
  'thumbUp': Icons.thumb_up_outlined,
  'thumbDown': Icons.thumb_down_outlined,
  'flag': Icons.flag_outlined,
  'gift': Icons.card_giftcard_outlined,
  'fire': Icons.local_fire_department_outlined,
  'chart': Icons.bar_chart_rounded,
  'table': Icons.table_chart_outlined,
  'database': Icons.storage_rounded,
  'save': Icons.save_outlined,
  'stories': Icons.auto_stories_outlined,
  'card': Icons.style_outlined,
};

typedef IconOverride = ({String owner, String value, String? baseDir});

/// 运行时可覆盖图标表。支持多个插件叠加，停用 / 卸载时按 Disposer 自动撤销。
class IconRegistry {
  final _layers = <({String owner, Map<String, String> icons, String? baseDir})>[];
  final _changes = Pinger();

  Listenable get changes => _changes;

  /// 设置一个插件的图标覆盖表；空 map = 撤销该插件的全部覆盖。
  Disposer setIcons(Map<String, String> icons, {required String owner, String? baseDir}) {
    final cleaned = <String, String>{};
    for (final entry in icons.entries) {
      final k = entry.key.trim();
      final v = entry.value.trim();
      if (k.isNotEmpty && v.isNotEmpty) cleaned[k] = v;
    }
    if (cleaned.isEmpty) return () {};
    final layer = (owner: owner, icons: Map<String, String>.unmodifiable(cleaned), baseDir: baseDir);
    _layers.add(layer);
    _changes.ping();
    return () {
      if (_layers.remove(layer)) _changes.ping();
    };
  }

  /// 按后注册优先解析图标覆盖；没有覆盖返回 null。
  IconOverride? resolve(String key) {
    for (var i = _layers.length - 1; i >= 0; i--) {
      final layer = _layers[i];
      final value = layer.icons[key];
      if (value != null) {
        return (owner: layer.owner, value: value, baseDir: layer.baseDir);
      }
    }
    return null;
  }

  /// 当前生效的全部图标覆盖快照（供 `deeply.appearance.getIcons()`）。
  Map<String, String> snapshot() {
    final out = <String, String>{};
    for (final layer in _layers) {
      out.addAll(layer.icons);
    }
    return out;
  }
}

final iconsProvider = Provider<IconRegistry>((ref) => IconRegistry());

IconRegistry? maybeIconRegistry(BuildContext context) {
  try {
    return ProviderScope.containerOf(context, listen: false).read(iconsProvider);
  } catch (_) {
    return null;
  }
}

/// 解析图标名到 Material IconData（先查语义默认表，再查通用名称表）。
IconData? resolveBuiltinIconData(String name) => defaultAppIcons[name] ?? appIconNames[name];

String? _safeIconPath(String p) {
  p = p.trim().replaceAll('\\', '/');
  if (p.isEmpty || p.startsWith('/') || p.contains(':')) return null;
  final parts = p.split('/').where((s) => s.isNotEmpty && s != '.').toList();
  if (parts.isEmpty || parts.any((s) => s == '..')) return null;
  return parts.join('/');
}

/// 把一个图标名或相对路径画成 Widget（支持 Material 图标与插件包内 svg/png）。
Widget buildIconWidget(
  String icon, {
  String? baseDir,
  IconData? fallback,
  double? size,
  Color? color,
}) {
  if (resolveBuiltinIconData(icon) case final data?) {
    return Icon(data, size: size, color: color);
  }
  if (baseDir != null && baseDir.isNotEmpty) {
    final rel = _safeIconPath(icon);
    if (rel != null) {
      final f = File('$baseDir/$rel');
      if (f.existsSync()) {
        if (rel.toLowerCase().endsWith('.svg')) {
          return SvgPicture.file(
            f,
            width: size,
            height: size,
            colorFilter: color == null ? null : ColorFilter.mode(color, BlendMode.srcIn),
          );
        }
        return Image.file(
          f,
          width: size,
          height: size,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => Icon(fallback ?? Icons.extension_outlined, size: size, color: color),
        );
      }
    }
  }
  return Icon(fallback ?? Icons.extension_outlined, size: size, color: color);
}

/// 可被插件覆盖的应用图标。优先读 [iconsProvider]，无覆盖则退回内置默认图标。
class AppIcon extends StatelessWidget {
  const AppIcon(
    this.iconKey, {
    super.key,
    this.fallback,
    this.baseDir,
    this.size,
    this.color,
  });

  final String iconKey;
  final IconData? fallback;
  final String? baseDir;
  final double? size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final registry = maybeIconRegistry(context);
    if (registry == null) {
      return buildIconWidget(
        iconKey,
        baseDir: baseDir,
        fallback: fallback ?? defaultAppIcons[iconKey],
        size: size,
        color: color,
      );
    }
    return ListenableBuilder(
      listenable: registry.changes,
      builder: (context, _) {
        final override = registry.resolve(iconKey);
        if (override != null) {
          return buildIconWidget(
            override.value,
            baseDir: override.baseDir ?? baseDir,
            fallback: fallback ?? defaultAppIcons[iconKey],
            size: size,
            color: color,
          );
        }
        return buildIconWidget(
          iconKey,
          baseDir: baseDir,
          fallback: fallback ?? defaultAppIcons[iconKey],
          size: size,
          color: color,
        );
      },
    );
  }
}
