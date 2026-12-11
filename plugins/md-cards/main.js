// 卡片代码块：把 ```card 的文本画成一张原生卡片。
// 语法：
//   # 标题
//   正文（markdown）
//   - 要点一
//   - 要点二

var CARD_LANG = 'card';

function trim(text) {
  return String(text == null ? '' : text).replace(/^\s+/, '').replace(/\s+$/, '');
}

function parseCard(source) {
  var lines = String(source == null ? '' : source).replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n');
  var title = '';
  var body = [];
  var items = [];
  var i = 0;
  while (i < lines.length && !trim(lines[i])) i++;
  if (i < lines.length) {
    var heading = /^#\s+(.+)$/.exec(trim(lines[i]));
    if (heading) {
      title = trim(heading[1]);
      i++;
    }
  }
  for (; i < lines.length; i++) {
    var raw = lines[i];
    var line = trim(raw);
    if (!line) {
      body.push('');
      continue;
    }
    var bullet = /^[-*+]\s+(.+)$/.exec(line);
    if (bullet) {
      items.push(trim(bullet[1]));
      continue;
    }
    body.push(raw.replace(/\s+$/, ''));
  }
  // 连续空行压成一行，尾部空行去掉
  var compact = [];
  for (var j = 0; j < body.length; j++) {
    if (body[j] === '' && compact.length > 0 && compact[compact.length - 1] === '') continue;
    compact.push(body[j]);
  }
  while (compact.length > 0 && compact[compact.length - 1] === '') compact.pop();
  return { title: title, body: compact.join('\n'), items: items };
}

function buildCard(parsed) {
  var children = [];
  if (parsed.title) {
    children.push({ type: 'text', props: { text: parsed.title, style: 'title' } });
  }
  if (parsed.body) {
    children.push({ type: 'markdown', props: { text: parsed.body } });
  }
  if (parsed.items.length > 0) {
    var rows = [];
    for (var i = 0; i < parsed.items.length; i++) {
      rows.push({
        type: 'listRow',
        id: 'item-' + i,
        props: { title: parsed.items[i], leading: 'check' }
      });
    }
    children.push({ type: 'column', props: { gap: 6 }, children: rows });
  }
  if (children.length === 0) {
    children.push({ type: 'text', props: { text: '（空卡片）', style: 'caption' } });
  }
  return { type: 'card', props: { padding: 16 }, children: children };
}

deeply.render.register({ lang: CARD_LANG, order: 10 }, function (ctx) {
  return buildCard(parseCard(ctx && ctx.text));
});
