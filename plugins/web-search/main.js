// 联网搜索插件：纯 JS，跑在 Deeply 的插件沙箱里，只用 deeply.* 能力。
// 必应解析思路参考 dirmacs/daedra（MIT），另补了 bing.com/ck/a 跳转链接解码。

var MOBILE_UA = 'Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';
var DESKTOP_UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

function unescapeHtml(s) {
  return s
    .replace(/&#(x?)([0-9a-fA-F]+);/g, function (m, x, n) {
      var code = parseInt(n, x ? 16 : 10);
      return isNaN(code) ? m : String.fromCodePoint(code);
    })
    .replace(/&nbsp;|&ensp;/g, ' ')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&amp;/g, '&');
}

function text(html) {
  return unescapeHtml(html.replace(/<script[\s\S]*?<\/script>|<style[\s\S]*?<\/style>/g, '').replace(/<[^>]+>/g, ''))
    .replace(/\s+/g, ' ')
    .trim();
}

function attr(tag, name) {
  var m = new RegExp('\\b' + name + '\\s*=\\s*"([^"]*)"').exec(tag) || new RegExp('\\b' + name + "\\s*=\\s*'([^']*)'").exec(tag);
  return m ? m[1] : '';
}

function hostOf(url) {
  var m = /^https?:\/\/([^\/?#:]+)/i.exec(url);
  return m ? m[1].toLowerCase() : '';
}

function queryParam(url, key) {
  var q = url.split('#')[0].split('?')[1] || '';
  var parts = q.split('&');
  for (var i = 0; i < parts.length; i++) {
    var kv = parts[i].split('=');
    if (kv[0] === key) {
      try { return decodeURIComponent((kv.slice(1).join('=')).replace(/\+/g, ' ')); } catch (e) { return ''; }
    }
  }
  return '';
}

// base64url → UTF-8 字符串（沙箱里没有 atob）
function b64urlDecode(s) {
  var abc = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
  var bytes = [], buf = 0, bits = 0;
  for (var i = 0; i < s.length; i++) {
    var v = abc.indexOf(s[i] === '+' ? '-' : s[i] === '/' ? '_' : s[i]);
    if (v < 0) continue;
    buf = (buf << 6) | v; bits += 6;
    if (bits >= 8) { bits -= 8; bytes.push((buf >> bits) & 0xff); }
  }
  var out = '', j = 0;
  while (j < bytes.length) {
    var b = bytes[j++], cp;
    if (b < 0x80) cp = b;
    else if (b < 0xe0) cp = ((b & 0x1f) << 6) | (bytes[j++] & 0x3f);
    else if (b < 0xf0) cp = ((b & 0x0f) << 12) | ((bytes[j++] & 0x3f) << 6) | (bytes[j++] & 0x3f);
    else cp = ((b & 0x07) << 18) | ((bytes[j++] & 0x3f) << 12) | ((bytes[j++] & 0x3f) << 6) | (bytes[j++] & 0x3f);
    out += String.fromCodePoint(cp);
  }
  return out;
}

// https://www.bing.com/ck/a?…&u=a1<base64url>&… → 真实网址；不是跳转链接原样返回
function decodeBingUrl(url) {
  var host = hostOf(url);
  if (!/bing\.com$/.test(host) || !/^https?:\/\/[^\/]+\/ck\//.test(url)) return url;
  var u = queryParam(url, 'u');
  if (u.indexOf('a1') !== 0) return '';
  return b64urlDecode(u.slice(2));
}

function blocks(html, startRe) {
  var starts = [], m;
  while ((m = startRe.exec(html)) !== null) starts.push({ index: m.index, tag: m[0] });
  return starts.map(function (s, i) {
    var end = i + 1 < starts.length ? starts[i + 1].index : Math.min(html.length, s.index + 6000);
    return { tag: s.tag, body: html.slice(s.index, end) };
  });
}

// 360 手机版：<div class="… res-list …" data-pcurl="真实网址">，标题 h3.res-title，摘要 p.summary
function parseSo360(html) {
  var hits = [], seen = {};
  blocks(html, /<div\b[^>]*\bres-list\b[^>]*>/g).forEach(function (b) {
    var url = attr(b.tag, 'data-pcurl');
    if (!url) {
      var jump = /href="(https?:\/\/m\.so\.com\/jump\?[^"]+)"/.exec(b.body);
      if (jump) url = queryParam(unescapeHtml(jump[1]), 'u');
    }
    url = unescapeHtml(url);
    var host = hostOf(url);
    if (!/^https?:/.test(url) || host === 'm.so.com' || host === 'www.so.com' || seen[url]) return;
    var t = /<h3[^>]*res-title[^>]*>([\s\S]*?)<\/h3>/.exec(b.body);
    var title = t ? text(t[1]) : '';
    if (!title) return;
    var sm = /<p[^>]*\bsummary\b[^>]*>([\s\S]*?)<\/p>/.exec(b.body) || /<p[^>]*>([\s\S]*?)<\/p>/.exec(b.body);
    var site = /res-site-name'?[^>]*>([\s\S]*?)<\/span>/.exec(b.body);
    seen[url] = true;
    hits.push({ url: url, title: title, snippet: sm ? text(sm[1]) : '', site: site ? text(site[1]) : '' });
  });
  return hits;
}

// 必应：li.b_algo → h2 a（标题、链接）+ 后面第一段 p 或 .b_lineclamp（摘要）
function parseBing(html) {
  var hits = [], seen = {};
  blocks(html, /<li\b[^>]*class="b_algo[^"]*"[^>]*>/g).forEach(function (b) {
    var a = /<h2[^>]*>\s*<a\b([^>]*)>([\s\S]*?)<\/a>/.exec(b.body);
    if (!a) return;
    var url = decodeBingUrl(unescapeHtml(attr(a[1], 'href')));
    var title = text(a[2]);
    if (!/^https?:/.test(url) || !title || seen[url]) return;
    var rest = b.body.slice(a.index + a[0].length);
    var sm = /<p\b[^>]*>([\s\S]*?)<\/p>/.exec(rest) || /class="b_lineclamp\d?[^"]*"[^>]*>([\s\S]*?)<\//.exec(b.body);
    seen[url] = true;
    hits.push({ url: url, title: title, snippet: sm ? text(sm[1]) : '', site: '' });
  });
  return hits;
}

async function get(url, ua) {
  var r = await deeply.http.fetch(url, { headers: { 'User-Agent': ua, 'Accept-Language': 'zh-CN,zh;q=0.9', 'Accept': 'text/html' }, timeout: 8000 });
  return r.status === 200 ? r.text : '';
}

async function search(query, settings) {
  var q = String(query || '').trim();
  if (!q) return [];
  var engines = settings.engine === 'so360' ? ['so360'] : settings.engine === 'bing' ? ['bing'] : ['so360', 'bing'];
  var count = Math.max(1, Math.min(10, Number(settings.count) || 6));
  for (var i = 0; i < engines.length; i++) {
    try {
      var hits = engines[i] === 'so360'
        ? parseSo360(await get('https://m.so.com/s?q=' + encodeURIComponent(q), MOBILE_UA))
        : parseBing(await get('https://cn.bing.com/search?mkt=zh-CN&q=' + encodeURIComponent(q), DESKTOP_UA));
      if (hits.length) return hits.slice(0, count);
    } catch (e) {
      console.warn(engines[i] + ' 搜索失败：' + e.message);
    }
  }
  return [];
}

function contextBlock(query, hits) {
  if (!hits.length) {
    return '<联网搜索>\n刚才用「' + query + '」联网搜索，没有拿到结果（可能是网络问题）。如果问题依赖最新信息，请直接告诉用户这次没搜到，不要编造。\n</联网搜索>';
  }
  var lines = ['<联网搜索>', '以下是刚才用「' + query + '」联网搜索到的结果，按相关度排序：'];
  hits.forEach(function (h, i) {
    lines.push('[' + (i + 1) + '] ' + h.title + '（' + (h.site || hostOf(h.url)) + '）');
    if (h.snippet) lines.push(h.snippet.length > 200 ? h.snippet.slice(0, 200) + '…' : h.snippet);
    lines.push(h.url);
  });
  lines.push('回答时优先依据这些结果，涉及具体事实可以在句末用 [序号] 标出处；结果之间矛盾或明显过时就说明一下；结果里没有的不要编。');
  lines.push('</联网搜索>');
  return lines.join('\n');
}

function sourcesOf(hits) {
  return hits.map(function (h) { return { url: h.url, title: h.title, site: h.site || hostOf(h.url) }; });
}

// 拿什么去搜：用户这句话；太短（「那明天呢」）就带上前一句
function queryOf(text, history) {
  var clean = function (s) { return String(s || '').replace(/\s+/g, ' ').trim(); };
  var q = clean(text);
  if (Array.from(q).length < 8 && history) {
    var users = history.filter(function (m) { return m.role === 'user'; }).map(function (m) { return clean(m.content); }).filter(Boolean);
    var prev = users.length >= 2 ? users[users.length - 2] : '';
    if (prev) q = prev + ' ' + q;
  }
  var chars = Array.from(q);
  return chars.length > 60 ? chars.slice(0, 60).join('') : q;
}

deeply.on('beforeSend', async function (ctx) {
  if (!ctx.toggles.web) return null;
  var settings = await deeply.settings.get();
  if (ctx.nativeWeb && settings.skipNative) return null;
  var query = queryOf(ctx.text, ctx.history);
  if (!query) return null;
  await deeply.ui.progress('正在搜索：' + query);
  var hits = await search(query, settings);
  return { context: contextBlock(query, hits), sources: sourcesOf(hits) };
});

deeply.tools.register({
  name: 'web_search',
  description: '联网搜索最新信息（新闻、价格、天气、近期事件、你不确定的事实）。返回若干条网页标题、摘要和链接。',
  parameters: {
    type: 'object',
    properties: { query: { type: 'string', description: '搜索关键词，简短具体' } },
    required: ['query'],
  },
}, async function (args) {
  var query = String(args && args.query || '').trim();
  await deeply.ui.progress('正在搜索：' + query);
  var hits = await search(query, await deeply.settings.get());
  return { content: contextBlock(query, hits), sources: sourcesOf(hits) };
});

deeply.commands.handle('search', function (ctx) {
  var text = String(ctx.input || '').trim();
  if (!text) return { toast: '先在输入框里写下要搜的内容' };
  return { send: text, once: { web: true } };
});



