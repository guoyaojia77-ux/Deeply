// 回答小工具：message.footer 插槽里的两个按钮。
// 「复制成纯文本」优先用 deeply.ui.copy（审查 M4 建议补的剪贴板 API）；
// 没有就退回 deeply.ui.setInput，至少把文字放进输入框。
// 「朗读」只在宿主提供 speech 能力时出现；能力探测用 capabilities.get('speech')。

var speech = null;

function emptyFooter() {
  return { type: 'row', props: { gap: 4 }, children: [] };
}

// 去掉常见 Markdown 记号，保留可读文字
function plainText(markdown) {
  var text = String(markdown == null ? '' : markdown);
  text = text.replace(/```[^\n]*\n?([\s\S]*?)```/g, function (_, code) { return code; });
  text = text.replace(/!\[[^\]]*\]\([^)]*\)/g, '');
  text = text.replace(/\[([^\]]+)\]\([^)]*\)/g, '$1');
  text = text.replace(/^>\s?/gm, '');
  text = text.replace(/^#{1,6}\s+/gm, '');
  text = text.replace(/^[-*+]\s+/gm, '');
  text = text.replace(/^\d+[.)]\s+/gm, '');
  text = text.replace(/\*\*([^*]+)\*\*/g, '$1');
  text = text.replace(/__([^_]+)__/g, '$1');
  text = text.replace(/(^|[^*])\*([^*\n]+)\*/g, '$1$2');
  text = text.replace(/(^|[^_])_([^_\n]+)_/g, '$1$2');
  text = text.replace(/~~([^~]+)~~/g, '$1');
  text = text.replace(/`([^`]+)`/g, '$1');
  text = text.replace(/[ \t]+\n/g, '\n');
  text = text.replace(/\n{3,}/g, '\n\n');
  return text.replace(/^\s+/, '').replace(/\s+$/, '');
}

function footer(ctx) {
  if (!ctx || ctx.role !== 'assistant' || !ctx.text) return emptyFooter();
  var data = { chatId: ctx.chatId, messageId: ctx.messageId, text: ctx.text };
  var children = [{
    type: 'button',
    props: { label: '复制成纯文本', kind: 'plain', data: data },
    on: { tap: 'copy' }
  }];
  if (speech && typeof speech.speak === 'function') {
    children.push({
      type: 'button',
      props: { label: '朗读', kind: 'plain', data: data },
      on: { tap: 'speak' }
    });
  }
  return { type: 'row', props: { gap: 4 }, children: children };
}

async function probeSpeech() {
  try {
    var cap = await deeply.capabilities.get('speech');
    speech = cap && typeof cap.speak === 'function' ? cap : null;
  } catch (err) {
    speech = null;
    console.warn('reply-tools：探测语音能力失败 ' + err.message);
  }
  try {
    deeply.slots.refresh('message.footer');
  } catch (err2) {
    console.warn('reply-tools：刷新页脚失败 ' + err2.message);
  }
}

async function copyText(text) {
  var plain = plainText(text);
  if (!plain) {
    await deeply.ui.toast('这条没有可复制的文字');
    return;
  }
  if (typeof deeply.ui.copy === 'function') {
    try {
      await deeply.ui.copy(plain);
      await deeply.ui.toast('已复制成纯文本');
    } catch (err) {
      await deeply.ui.toast('复制失败：' + err.message);
    }
    return;
  }
  // 宿主还没补剪贴板 API 时的降级：放进输入框，用户自己长按复制
  await deeply.ui.setInput(plain);
  await deeply.ui.toast('复制接口还没上线，已放进输入框');
}

async function readAloud(text) {
  var plain = plainText(text);
  if (!plain || !speech || typeof speech.speak !== 'function') return;
  try {
    if (typeof speech.stop === 'function') await speech.stop();
    await speech.speak(plain);
  } catch (err) {
    await deeply.ui.toast('朗读失败：' + err.message);
  }
}

deeply.slots.contribute('message.footer', footer, { id: 'reply-tools', order: 20 });

deeply.on('app.ready', function () {
  probeSpeech();
});

deeply.on('ui.action', function (event) {
  if (!event || event.slot !== 'message.footer') return;
  var data = event.data || {};
  if (event.actionId === 'copy') {
    copyText(data.text).catch(function (err) {
      deeply.ui.toast('复制失败：' + err.message);
    });
  } else if (event.actionId === 'speak') {
    readAloud(data.text).catch(function (err) {
      deeply.ui.toast('朗读失败：' + err.message);
    });
  }
});

// 插件加载时先探一次；app.ready 再探一次，防止错过
probeSpeech();
