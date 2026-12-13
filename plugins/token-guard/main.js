var stats = {};
var THRESHOLD = 60000;
var WARN = 50;

function fmt(n) {
  n = n || 0;
  if (n >= 1000000) return (n / 1000000).toFixed(2) + 'M';
  if (n >= 1000) return (n / 1000).toFixed(1) + 'k';
  return String(n);
}

function totalOf(s) { return (s.input || 0) + (s.output || 0); }

function avg(a) {
  if (!a || !a.length) return 0;
  var t = 0, i;
  for (i = 0; i < a.length; i++) t += a[i];
  return Math.round(t / a.length);
}

function save() { deeply.storage.set('stats', stats); }

// 只留最近 200 个对话的统计，免得删掉的对话越积越多
function trim() {
  var ids = Object.keys(stats);
  for (var i = 0; i < ids.length - 200; i++) delete stats[ids[i]];
}

function redraw() {
  deeply.slots.refresh('chat.banner');
  deeply.slots.refresh('home.cards');
}

deeply.storage.get('stats').then(function (v) {
  stats = Object.assign(v || {}, stats);
  redraw();
});

deeply.on('reply.done', function (p) {
  var id = p.chatId || 'default';
  var u = p.usage || {};
  var s = stats[id] || { input: 0, cached: 0, output: 0, reasoning: 0, rounds: 0, tipped: false, hist: [] };
  var inp = u.input || 0;
  var ca = u.cached || 0;
  var rate = inp > 0 ? Math.round(ca / inp * 100) : 0;
  // 上一轮的命中率：新对话第一轮本来就没有缓存，只有「从高掉到低」才说明前缀断了
  var prev = s.hist && s.hist.length ? s.hist[s.hist.length - 1] : null;
  s.input += inp;
  s.cached += ca;
  s.output += u.output || 0;
  s.reasoning += u.reasoning || 0;
  s.rounds += 1;
  s.hist = s.hist || [];
  s.hist.push(rate);
  if (s.hist.length > 20) s.hist.shift();
  s.lastRate = rate;
  s.lastIn = inp;
  s.lastCached = ca;
  s.lastOut = u.output || 0;
  delete stats[id]; // 挪到最后，trim 只删最久没聊的
  stats[id] = s;
  trim();
  save();
  redraw();
  if (!s.tipped && totalOf(s) >= THRESHOLD) {
    s.tipped = true;
    save();
    deeply.ui.toast('本对话已累计 ' + fmt(totalOf(s)) + ' token，建议开新对话或压缩上下文');
  } else if (inp > 5000 && rate < WARN && prev !== null && prev >= WARN) {
    deeply.ui.toast('本轮缓存命中从 ' + prev + '% 掉到 ' + rate + '%，前缀可能被改动：看看记忆、知识库、联网或模型是不是刚变过');
  }
});

deeply.slots.contribute('chat.banner', function (ctx) {
  var id = ctx && ctx.chatId;
  if (!id) return null;
  var s = stats[id];
  if (!s || !s.rounds) return null;
  var total = totalOf(s);
  var hit = s.input > 0 ? Math.round(s.cached / s.input * 100) : 0;
  return {
    type: 'column', props: { gap: 4 }, children: [
      { type: 'row', props: { gap: 6 }, children: [
        { type: 'chip', props: { label: '本对话 ' + fmt(total) + ' token' } },
        { type: 'text', props: { text: '本轮命中 ' + s.lastRate + '%（缓存 ' + fmt(s.lastCached) + ' / 输入 ' + fmt(s.lastIn) + '）· 近20轮均值 ' + avg(s.hist) + '%', style: 'caption' } }
      ]},
      { type: 'row', props: { gap: 6 }, children: [
        { type: 'text', props: { text: '累计 输入 ' + fmt(s.input) + '（命中 ' + hit + '%）· 输出 ' + fmt(s.output) + ' · ' + s.rounds + ' 轮', style: 'caption' } },
        { type: 'button', props: { label: '重置', kind: 'plain', data: { chatId: id } }, on: { tap: 'reset' } }
      ]}
    ]
  };
}, { id: 'token-banner' });

deeply.slots.contribute('home.cards', function (ctx) {
  var ids = Object.keys(stats);
  if (!ids.length) return null;
  var t = { input: 0, cached: 0, output: 0, rounds: 0 };
  var all = [];
  var i, j;
  for (i = 0; i < ids.length; i++) {
    var s = stats[ids[i]];
    t.input += s.input || 0;
    t.cached += s.cached || 0;
    t.output += s.output || 0;
    t.rounds += s.rounds || 0;
    for (j = 0; j < (s.hist || []).length; j++) all.push(s.hist[j]);
  }
  var hit = t.input > 0 ? Math.round(t.cached / t.input * 100) : 0;
  return {
    type: 'column', props: { gap: 4 }, children: [
      { type: 'text', props: { text: 'Token 管家', style: 'title' } },
      { type: 'text', props: { text: '共 ' + fmt(t.input + t.output) + ' token · 输入 ' + fmt(t.input) + '（命中 ' + hit + '%）· 输出 ' + fmt(t.output) + ' · ' + t.rounds + ' 轮 · 近20轮均值 ' + avg(all) + '%', style: 'caption' } },
      { type: 'row', props: { gap: 6 }, children: [
        { type: 'button', props: { label: '清空统计', kind: 'plain' }, on: { tap: 'clearAll' } }
      ]}
    ]
  };
}, { id: 'token-home' });

deeply.on('ui.action', function (e) {
  if (e.actionId === 'reset') {
    var id = e.data && e.data.chatId;
    if (id) delete stats[id];
    save();
    redraw();
    deeply.ui.toast('已重置本对话统计');
    return;
  }
  if (e.actionId === 'clearAll') {
    stats = {};
    save();
    redraw();
    deeply.ui.toast('已清空全部统计');
  }
});