// 提示词实验室：request.build 里加片段、改温度；settings.sections 里放调节面板。
// 面板状态写在插件私有存储里（v2 还没有 settings.set，见审查 M7）。

var STORE_KEY = 'prompt-lab-state';
var SEGMENT_ID = 'prompt-lab.style';
var OWNER = 'prompt-lab';
var STYLES = {
  balanced: '先给结论，再补充必要的原因或步骤；不确定的地方直说，不编造。',
  concise: '回答尽量短：先给结论，再补一两句必要理由；不重复问题，不写客套话。',
  detailed: '回答分点展开：先给结论，再按 1/2/3 说明依据、例外和例子。',
  story: '叙述多用具体的动作、感官和对话，少用概括；保持角色口吻，不替用户做决定。'
};

var state = { enabled: true, temperature: 0.8, style: 'balanced' };
var saveTimer = null;

function clamp(value, min, max) {
  var n = Number(value);
  if (isNaN(n)) n = min;
  return Math.max(min, Math.min(max, n));
}

function copyState() {
  var out = {};
  for (var key in state) {
    if (Object.prototype.hasOwnProperty.call(state, key)) out[key] = state[key];
  }
  return out;
}

function panel() {
  var options = [
    { value: 'balanced', label: '平衡' },
    { value: 'concise', label: '简短' },
    { value: 'detailed', label: '详细' },
    { value: 'story', label: '故事感' }
  ];
  return {
    type: 'card',
    props: { padding: 16 },
    children: [
      { type: 'text', props: { text: '提示词实验室', style: 'title' } },
      { type: 'text', props: { text: '会加到发给模型的内容里；后台整理暂时也会带上（契约待补 request.purpose）。', style: 'caption' } },
      { type: 'switch', props: { value: state.enabled, label: '启用实验片段' }, on: { change: 'pl-toggle' } },
      { type: 'text', props: { text: '温度：' + state.temperature.toFixed(1), style: 'mono' } },
      { type: 'slider', props: { value: state.temperature, min: 0, max: 2, step: 0.1 }, on: { change: 'pl-temp' } },
      { type: 'select', props: { value: state.style, options: options }, on: { change: 'pl-style' } },
      { type: 'button', props: { label: '恢复默认', kind: 'plain' }, on: { tap: 'pl-reset' } }
    ]
  };
}

function persist() {
  if (saveTimer) clearTimeout(saveTimer);
  saveTimer = setTimeout(function () {
    deeply.storage.set(STORE_KEY, copyState()).catch(function (err) {
      console.error('prompt-lab：保存失败 ' + err.message);
    });
  }, 300);
}

async function load() {
  try {
    var saved = await deeply.storage.get(STORE_KEY);
    if (saved && typeof saved === 'object') {
      state.enabled = saved.enabled !== false;
      state.temperature = clamp(saved.temperature == null ? 0.8 : saved.temperature, 0, 2);
      state.style = STYLES[saved.style] ? saved.style : 'balanced';
    }
  } catch (err) {
    console.warn('prompt-lab：读取设置失败 ' + err.message);
  }
  deeply.slots.refresh('settings.sections');
}

function removeOwnSegment(draft) {
  if (!draft || !draft.segments) return draft;
  var kept = [];
  for (var i = 0; i < draft.segments.length; i++) {
    var segment = draft.segments[i];
    if (segment && segment.id === SEGMENT_ID && segment.owner === OWNER) continue;
    kept.push(segment);
  }
  draft.segments = kept;
  return draft;
}

function applyToDraft(draft) {
  if (!draft) return draft;
  if (!state.enabled) return removeOwnSegment(draft);
  if (!draft.segments) draft.segments = [];
  var text = STYLES[state.style] || STYLES.balanced;
  var found = false;
  for (var i = 0; i < draft.segments.length; i++) {
    var segment = draft.segments[i];
    if (!segment) continue;
    if (segment.id === SEGMENT_ID && segment.owner === OWNER) {
      segment.text = text;
      segment.builtin = false;
      found = true;
      break;
    }
  }
  if (!found) {
    draft.segments.push({ id: SEGMENT_ID, owner: OWNER, builtin: false, text: text });
  }
  if (!draft.params) draft.params = {};
  draft.params.temperature = state.temperature;
  return draft;
}

deeply.on('request.build', function (draft) {
  return applyToDraft(draft);
}, { priority: 20 });

deeply.slots.contribute('settings.sections', panel, { id: 'prompt-lab', order: 20 });

deeply.on('ui.action', function (event) {
  if (!event || event.slot !== 'settings.sections') return;
  var data = event.data || {};
  if (event.actionId === 'pl-toggle') {
    state.enabled = data.value !== false;
  } else if (event.actionId === 'pl-temp') {
    state.temperature = clamp(data.value, 0, 2);
    // 拖动时只更新自己的值，不整段刷新，避免滑块跳回
    persist();
    return;
  } else if (event.actionId === 'pl-style') {
    var style = String(data.value || '');
    state.style = STYLES[style] ? style : 'balanced';
  } else if (event.actionId === 'pl-reset') {
    state = { enabled: true, temperature: 0.8, style: 'balanced' };
  } else {
    return;
  }
  persist();
  deeply.slots.refresh('settings.sections');
});

load().catch(function (err) {
  console.error('prompt-lab：启动失败 ' + err.message);
});
