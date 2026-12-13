var usageMap = {};
function fmt(n){ var s = String(n == null ? 0 : n).replace(/\B(?=(\d{3})+(?!\d))/g, ','); return s; }
function trim(){ var keys = Object.keys(usageMap); if (keys.length > 500) { for (var i = 0; i < keys.length - 500; i++) delete usageMap[keys[i]]; } }
deeply.storage.get('usage').then(function (v) { usageMap = Object.assign(v || {}, usageMap); deeply.slots.refresh('message.footer'); });
deeply.on('reply.done', function (p) {
  if (!p || !p.messageId || !p.usage) return;
  var u = p.usage;
  usageMap[p.messageId] = {input: u.input || 0, cached: u.cached || 0, output: u.output || 0};
  trim();
  deeply.storage.set('usage', usageMap);
  deeply.slots.refresh('message.footer');
});
deeply.slots.contribute('message.footer', function (ctx) {
  if (ctx.role !== 'assistant') return null;
  var u = usageMap[ctx.messageId];
  if (!u) return null;
  var rate = u.input > 0 ? Math.round(u.cached / u.input * 100) : 0;
  return {type: 'row', props: {gap: 6}, children: [
    {type: 'text', props: {text: '↑ ' + fmt(u.input) + '   缓存 ' + fmt(u.cached) + ' (' + rate + '%)   ↓ ' + fmt(u.output), style: 'caption'}}
  ]};
}, {id: 'token-usage'});