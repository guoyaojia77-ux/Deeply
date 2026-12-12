// 彩虹猫主题：只用插件接口，不依赖宿主里任何为它写的代码。
// 每一步都单独执行、单独记结果：哪一步宿主不支持，就把宿主的原话记下来，显示在设置页「彩虹猫体检」里。
// 这是本插件的另一个用途：拿它当「插件到底能不能改整个软件」的实测探针。

var INK = '#22192E';
var NIGHT = '#0F4D8A';
var PAPER = '#F7F4FF';
var RAINBOW = ['#FF3B4E', '#FF9A2E', '#FFE14A', '#4CD964', '#3EA7FF', '#8E5BFF'];

// 像素风的共同参数：直角、2px 实线描边、无模糊、硬投影（右下 2px）。
function pixelBox(bg, fg, extra) {
  var s = { bg: bg, fg: fg, border: { width: 2, color: INK }, radius: 0, blur: 0,
            shadow: { color: INK, x: 2, y: 2, blur: 0 } };
  for (var k in extra || {}) if (Object.prototype.hasOwnProperty.call(extra, k)) s[k] = extra[k];
  return s;
}

var ICONS = {
  'nav.menu': 'assets/icons/menu.png',
  'nav.back': 'assets/icons/back.png',
  'nav.home': 'assets/icons/home.png',
  'nav.settings': 'assets/icons/settings.png',
  'nav.search': 'assets/icons/search.png',
  'chat.new': 'assets/icons/plus.png',
  'chat.plus': 'assets/icons/plus.png',
  'chat.attach': 'assets/icons/plus.png',
  'chat.send': 'assets/icons/send.png',
  'chat.stop': 'assets/icons/stop.png',
  'chat.web': 'assets/icons/web.png',
  'chat.companion': 'assets/icons/chat.png',
  'chat.story': 'assets/icons/story.png',
  'chat.memory': 'assets/icons/memory.png',
  'chat.pet': 'assets/icons/pet.png',
  'chat.image': 'assets/icons/image.png',
  'chat.plugins': 'assets/icons/plugins.png',
  'chat.folder': 'assets/icons/folder.png',
  'chat.folderOpen': 'assets/icons/folder.png',
  'chat.folderAdd': 'assets/icons/folder.png',
  'chat.delete': 'assets/icons/delete.png',
  'chat.edit': 'assets/icons/edit.png'
};

// 夜空背景是深色、卡片是浅色：压在背景上的字（标题、分组名、诗句）单独用浅色。
function tokens(extra) {
  var t = { cardCorner: 0, controlCorner: 0,
            light: { pageLabel: PAPER, pageLabel2: '#CFC6EE' },
            dark: { pageLabel: PAPER, pageLabel2: '#CFC6EE' } };
  for (var k in (extra || {})) t[k] = extra[k];
  return t;
}

var STEPS = [
  ['主题（夜空壁纸、配色、去掉玻璃）', function () {
    return deeply.appearance.applyTheme({
      type: 'theme', id: 'rainbow-cat', name: '彩虹猫', author: 'Deeply', finish: 'plain',
      light: { background: 'assets/wallpaper.png', dim: 0, bg: '#0F4D8A', card: PAPER, fill: '#E9E3FF', fill2: '#D9CFFF', label: INK, label2: '#4A3F66',
               label3: '#7A6F96', accent: RAINBOW[5], userBubble: '#FFE14A', aurora: RAINBOW.slice(0, 3) },
      dark: { background: 'assets/wallpaper.png', dim: 0.15, bg: '#140F2E', card: '#2A2150', fill: '#352A63', fill2: '#41347A', label: PAPER, label2: '#CFC6EE',
              label3: '#9C92C2', accent: RAINBOW[2], userBubble: '#8E5BFF', aurora: RAINBOW.slice(3) }
    });
  }],
  ['直角像素控件（全局圆角归零）', function () {
    return deeply.appearance.setTokens(tokens());
  }],
  ['像素字体', function () {
    return deeply.appearance.loadFont('rainbow-cat-pixel', 'assets/fonts/pixel.ttf').then(function () {
      return deeply.appearance.setTokens(tokens({ fontFamily: 'rainbow-cat-pixel' }));
    });
  }],
  ['图标全部换成像素图标', function () {
    return deeply.appearance.setIcons(ICONS);
  }],
  ['侧边栏：像素星空底纹 + 描边', function () {
    return deeply.appearance.setComponentStyle('drawer',
      pixelBox(NIGHT, PAPER, { bgImage: { path: 'assets/drawer-tile.png', repeat: 'repeat', filter: 'nearest' } }));
  }],
  ['顶栏、输入栏、面板、卡片、按钮', function () {
    return Promise.all([
      deeply.appearance.setComponentStyle('topbar', pixelBox('#0F4D8A', PAPER)),
      deeply.appearance.setComponentStyle('composer', pixelBox(PAPER, INK)),
      deeply.appearance.setComponentStyle('sheet', pixelBox('#EFEAFF', INK)),
      deeply.appearance.setComponentStyle('card', pixelBox(PAPER, INK)),
      deeply.appearance.setComponentStyle('button.primary', pixelBox(RAINBOW[5], PAPER))
    ]);
  }],
  ['聊天气泡', function () {
    return Promise.all([
      deeply.appearance.setComponentStyle('bubble.user', pixelBox('#FFE14A', INK, { padding: [10, 12] })),
      deeply.appearance.setComponentStyle('bubble.assistant', pixelBox(PAPER, INK, { padding: [10, 12] }))
    ]);
  }],
  ['设置页与各类控件（分组、行、开关、滑块、分段、标签、菜单、提示条、对话框、圆按钮）', function () {
    var parts = ['section', 'listRow', 'switch', 'slider', 'segmented', 'chip', 'menu', 'toast', 'dialog', 'iconButton'];
    return Promise.all(parts.map(function (c) {
      var style = c === 'switch' || c === 'slider' || c === 'segmented'
        ? pixelBox(PAPER, INK, { accent: RAINBOW[3] })
        : pixelBox(c === 'toast' ? INK : PAPER, c === 'toast' ? PAPER : INK);
      return deeply.appearance.setComponentStyle(c, style);
    }));
  }],
  ['宠物：彩虹猫', function () {
    return deeply.pets.register('assets/pet').then(function (id) { return deeply.pets.use(id); });
  }],
  ['彩蛋：连点彩虹猫放流星雨', function () {
    if (typeof deeply.on !== 'function') throw new Error('宿主还没有 deeply.on');
    if (!deeply.ui || typeof deeply.ui.effect !== 'function') throw new Error('宿主还没有 deeply.ui.effect（需要 v2.4）');
    return true;
  }]
];

var results = [];

// 连点彩虹猫（1.2 秒内 3 下）→ 60 只小猫从屏幕左下角往右上飞出去。
// 同一轮连点 4 秒内只放一次；放不出来就弹提示说清原因（宿主原话），不吞错。
var fxAt = 0;
function playFlying(e) {
  if (!e || typeof e.petId !== 'string' || e.petId.indexOf('rainbow-cat.') !== 0) return;
  var now = Date.now();
  if (now - fxAt < 4000) return;
  fxAt = now;
  if (!deeply.ui || typeof deeply.ui.effect !== 'function') return;
  deeply.ui.effect({
    image: 'assets/fx/flying.png',
    frames: 2,
    fps: 10,
    filter: 'nearest',
    count: 60,
    size: 72,
    angle: 45,
    from: 'bottomLeft',
    spread: 8,
    speed: 900,
    duration: 3500
  }).then(function (r) {
    // 用户关了动效：如实说一声，不假装放了。
    if (r && r.played === false) deeply.ui.toast('流星雨没放：' + (r.reason || '宿主没说原因'));
  }).catch(function (err) {
    deeply.ui.toast('流星雨没放出来：' + errText(err));
  });
}

deeply.on('pet.petting', playFlying);

function errText(err) {
  if (!err) return '未知错误';
  return String(err.message || err);
}

async function applyAll() {
  results = [];
  for (var i = 0; i < STEPS.length; i++) {
    var name = STEPS[i][0];
    try {
      await STEPS[i][1]();
      results.push({ name: name, ok: true });
    } catch (err) {
      results.push({ name: name, ok: false, error: errText(err) });
    }
  }
  await deeply.storage.set('rainbow-cat-check', { at: Date.now(), results: results });
  deeply.slots.refresh('settings.sections');
  var bad = results.filter(function (r) { return !r.ok; }).length;
  deeply.ui.toast(bad === 0 ? '彩虹猫已就位' : '彩虹猫只上了一半：' + bad + ' 项宿主还不支持，详见设置页「彩虹猫体检」');
}

deeply.slots.contribute('settings.sections', function () {
  var rows = results.map(function (r) {
    return { type: 'listRow', props: { title: (r.ok ? '✓ ' : '✗ ') + r.name, subtitle: r.ok ? '已生效' : r.error } };
  });
  return {
    type: 'card', props: { padding: 16 },
    children: [
      { type: 'text', props: { text: '彩虹猫体检', style: 'title' } },
      { type: 'text', props: { text: '插件逐项尝试改造界面，失败项是宿主还没开放的能力，原话照录。', style: 'caption' } },
      { type: 'list', children: rows },
      { type: 'button', props: { label: '重新套用', kind: 'secondary' }, on: { tap: 'rc-reapply' } }
    ]
  };
}, { id: 'rainbow-cat-check', order: 10 });

deeply.on('ui.action', function (e) {
  if (e && e.actionId === 'rc-reapply') return applyAll();
});

applyAll();
