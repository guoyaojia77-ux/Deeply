import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import 'app_icon.dart';
import 'settings.dart';
import 'tokens.dart';

String _hex(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

const _starPath = 'M44 33c2 11 5 15 16 17-11 2-14 6-16 17-2-11-5-15-16-17 11-2 14-6 16-17z';
const _bodyPath =
    'M60 9C83 8 96 28 95 50 94 75 74 92 50 93 41 93 33 91 27 88 21 92 13 96 4 97 9 90 15 85 20 82 14 78 8 71 5 62 13 66 20 72 26 78 33 81 41 82 49 82 66 81 76 68 76 51 76 38 69 29 60 27 53 26 49 21 50 16 52 11 56 9 60 9Z';

String _mark(Color whale, Color star, double line, Color eye) =>
    '''
<svg viewBox="0 0 100 100" xmlns="http://www.w3.org/2000/svg">
 <defs><mask id="m" maskUnits="userSpaceOnUse" x="0" y="0" width="100" height="100">
  <rect width="100" height="100" fill="#fff"/>
  <path d="$_starPath" fill="#000" stroke="#000" stroke-width="5.5" stroke-linejoin="round"/></mask></defs>
 <path d="M61 12L44.5 50M45.3 50L32.8 79" fill="none" stroke="${_hex(whale)}" stroke-opacity="$line" stroke-width="2.1" stroke-linecap="round" mask="url(#m)"/>
 <path fill="${_hex(whale)}" d="$_bodyPath"/>
 <path fill="${_hex(star)}" d="$_starPath"/>
 <circle cx="84" cy="30" r="3.2" fill="${_hex(eye)}"/>
</svg>''';

/// App 标志（鲸 + 星 + 鲸背细线），无底板，放首页、侧边栏用。
/// 颜色跟着当前桌面图标版本走（设置 › 外观 › App 图标）；白鲸、墨鲸这类版本换成在背景上看得见的一套。
class AppLogo extends ConsumerWidget {
  const AppLogo({super.key, this.size = 60});
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Tok.of(context);
    final style = appIconOf(ref.watch(settingsProvider.select((s) => s.appIcon)));
    final (whale, star) = Theme.of(context).brightness == Brightness.dark ? style.dark : style.light;
    return SvgPicture.string(_mark(whale, star, .85, t.bg), width: size, height: size);
  }
}

/// 带底板的桌面图标缩略图（外观工作室里选图标用），和桌面上看到的一样。
class AppIconTile extends StatelessWidget {
  const AppIconTile({super.key, required this.style, this.size = 52});
  final AppIconStyle style;
  final double size;

  @override
  Widget build(BuildContext context) {
    final bg = style.bg;
    final eye = bg.length == 1 ? bg.first : Color.lerp(bg.first, bg.last, .3)!;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * .28),
        color: bg.length == 1 ? bg.first : null,
        gradient: bg.length > 1
            ? LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: bg)
            : null,
        border: Border.all(color: Tok.black.withValues(alpha: .06), width: .5),
      ),
      alignment: Alignment.center,
      child: SvgPicture.string(_mark(style.whale, style.star, style.line, eye), width: size * .62, height: size * .62),
    );
  }
}
