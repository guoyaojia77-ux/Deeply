// 便签本：把回答收进插件私有存储，面板里翻看。
var LIMIT = 200;

deeply.commands.handle('save', async function (ctx) {
  var text = String(ctx.messageText || '').trim();
  if (!text) return { toast: '这条没有文字' };
  var notes = (await deeply.storage.get('notes')) || [];
  if (notes.some(function (n) { return n.text === text; })) return { toast: '已经收过了' };
  notes.unshift({ text: text.slice(0, 4000), at: Date.now() });
  await deeply.storage.set('notes', notes.slice(0, LIMIT));
  return { toast: '已收进便签（共 ' + Math.min(notes.length, LIMIT) + ' 条）' };
});
