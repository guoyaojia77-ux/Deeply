// 睡前模式：主控验收用的「从没讨论过的插件」，只用 v2 公开 API，不改宿主。
// 一次碰五个面：＋菜单开关、对话横幅、请求改写（片段+参数）、气泡外观、定稿回答。

var KEY = 'bedtime-on';
var on = false;

var SOFT_USER = { bg: '#2B2F45', fg: '#E8E6F0', radius: 22 };
var SOFT_BOT = { bg: '#1E2133', fg: '#D8D4E6', radius: 22 };

async function applyLook() {
  await deeply.appearance.setComponentStyle('bubble.user', on ? SOFT_USER : {});
  await deeply.appearance.setComponentStyle('bubble.assistant', on ? SOFT_BOT : {});
}

async function setOn(value) {
  on = !!value;
  await deeply.storage.set(KEY, on);
  await applyLook();
  await deeply.slots.refresh('chat.banner');
  await deeply.slots.refresh('composer.plus');
}

deeply.slots.contribute('composer.plus', function () {
  return {
    type: 'list',
    children: [
      { type: 'row', props: { label: on ? '关掉睡前模式' : '睡前模式', subtitle: '回答变短变轻，气泡调暗' }, on: { tap: 'bt-toggle' } }
    ]
  };
}, { id: 'bedtime-menu', order: 50 });

deeply.slots.contribute('chat.banner', function () {
  if (!on) return null;
  return {
    type: 'row',
    children: [
      { type: 'icon', props: { name: 'bedtime' } },
      { type: 'text', props: { text: '睡前模式：回答会短一点、轻一点', style: 'caption' } },
      { type: 'button', props: { label: '关掉', kind: 'plain' }, on: { tap: 'bt-toggle' } }
    ]
  };
}, { id: 'bedtime-banner' });

deeply.on('ui.action', function (event) {
  if (event && event.actionId === 'bt-toggle') return setOn(!on);
});

deeply.on('request.build', function (draft) {
  if (!on) return undefined;
  draft.segments.push({ id: 'bedtime.tone', owner: 'bedtime', text: '现在是睡前时间。回答控制在三句话以内，语气放轻，不抛出新话题。' });
  draft.params.max_tokens = 300;
  draft.params.temperature = 0.6;
  return draft;
});

deeply.on('reply.finalize', function (payload) {
  if (!on || !payload || typeof payload.text !== 'string') return undefined;
  if (payload.text.indexOf('🌙') >= 0) return undefined;
  payload.text = payload.text.replace(/\s+$/, '') + ' 🌙';
  return payload;
});

deeply.storage.get(KEY).then(function (saved) {
  on = saved === true;
  return applyLook();
}).then(function () {
  return deeply.slots.refresh('chat.banner');
}).catch(function (err) {
  console.error('bedtime：启动失败 ' + err.message);
});
