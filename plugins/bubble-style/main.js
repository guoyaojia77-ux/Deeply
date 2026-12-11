// 气泡样式：用 appearance.setComponentStyle 改用户/助手气泡，三套预设。
// 只改 bubble.user / bubble.assistant，不动其他界面；「跟随主题」用空样式恢复。

var STORE_KEY = 'bubble-style-preset';
var PRESETS = {
  dawn: {
    label: '清晨',
    user: { bg: '#EAF2FF', fg: '#17233A', radius: 20, padding: 12 },
    assistant: { bg: '#FFFFFF', fg: '#23252A', radius: 20, padding: 12 }
  },
  night: {
    label: '夜航',
    user: { bg: '#23324D', fg: '#EAF1FF', radius: 18, padding: 12 },
    assistant: { bg: '#1B1D24', fg: '#E8E8EC', radius: 18, padding: 12 }
  },
  paper: {
    label: '纸页',
    user: { bg: '#F1E7D2', fg: '#3B3226', radius: 8, padding: 14 },
    assistant: { bg: '#FFFBF0', fg: '#3B3226', radius: 8, padding: 14 }
  }
};

var current = '';

function isPreset(id) {
  return Object.prototype.hasOwnProperty.call(PRESETS, id);
}

function panel() {
  var chips = [];
  for (var id in PRESETS) {
    if (!Object.prototype.hasOwnProperty.call(PRESETS, id)) continue;
    chips.push({
      type: 'chip',
      props: { label: PRESETS[id].label, selected: current === id, data: { preset: id } },
      on: { tap: 'bs-preset' }
    });
  }
  return {
    type: 'card',
    props: { padding: 16 },
    children: [
      { type: 'text', props: { text: '气泡样式', style: 'title' } },
      { type: 'text', props: { text: '只改用户和助手气泡；其他界面跟随主题。', style: 'caption' } },
      { type: 'row', props: { gap: 8 }, children: chips },
      { type: 'button', props: { label: '跟随主题', kind: 'plain' }, on: { tap: 'bs-reset' } }
    ]
  };
}

async function apply(id, save) {
  if (!isPreset(id)) id = 'dawn';
  current = id;
  var preset = PRESETS[id];
  await deeply.appearance.setComponentStyle('bubble.user', preset.user);
  await deeply.appearance.setComponentStyle('bubble.assistant', preset.assistant);
  if (save !== false) {
    try {
      await deeply.storage.set(STORE_KEY, id);
    } catch (err) {
      console.warn('bubble-style：保存失败 ' + err.message);
    }
  }
  deeply.slots.refresh('settings.sections');
}

async function reset() {
  current = '';
  await deeply.appearance.setComponentStyle('bubble.user', {});
  await deeply.appearance.setComponentStyle('bubble.assistant', {});
  try {
    // 存一个标记，重启后仍然保持「跟随主题」，而不是又套回默认预设
    await deeply.storage.set(STORE_KEY, 'theme');
  } catch (err) {
    console.warn('bubble-style：保存失败 ' + err.message);
  }
  deeply.slots.refresh('settings.sections');
}

async function boot() {
  var saved;
  try {
    saved = await deeply.storage.get(STORE_KEY);
  } catch (err) {
    console.warn('bubble-style：读取失败 ' + err.message);
  }
  if (saved === null || saved === undefined) {
    await apply('dawn', false);
  } else if (typeof saved === 'string' && isPreset(saved)) {
    await apply(saved, false);
  } else {
    await reset();
  }
  // 说明：saved === 'theme' 时走 reset()，重启后仍是跟随主题
  deeply.slots.refresh('settings.sections');
}

deeply.slots.contribute('settings.sections', panel, { id: 'bubble-style', order: 30 });

deeply.on('ui.action', function (event) {
  if (!event || event.slot !== 'settings.sections') return;
  var data = event.data || {};
  if (event.actionId === 'bs-preset' && data.preset) {
    apply(String(data.preset), true).catch(function (err) {
      console.error('bubble-style：应用失败 ' + err.message);
    });
  } else if (event.actionId === 'bs-reset') {
    reset().catch(function (err) {
      console.error('bubble-style：恢复失败 ' + err.message);
    });
  }
});

boot().catch(function (err) {
  console.error('bubble-style：启动失败 ' + err.message);
});
