// 关键词记忆：用 storage 实现一个简单的记忆服务，替换内置记忆。
// 只记用户自己说的话里带触发词的短句；不记钥匙、密码、验证码等敏感内容。

var STORE_KEY = 'keyword-memory-items';
var LIMIT = 300;
var MAX_PER_TURN = 3;
var DEFAULT_KEYWORDS = ['我叫', '我是', '我喜欢', '我不喜欢', '记住', '别忘', '生日', '住在', '工作', '养了', '讨厌', '想要', '计划', '习惯'];

var items = [];
var keywords = DEFAULT_KEYWORDS.slice(0);
var registered = false;

function nowId() {
  return Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 8);
}

function clean(text) {
  return String(text == null ? '' : text).replace(/\s+/g, ' ').replace(/^\s+/, '').replace(/\s+$/, '');
}

function isSensitive(text) {
  return /密码|密钥|口令|验证码|身份证|护照号|银行卡|卡号|详细住址|api[ _-]?key|password|secret|access[ _-]?token|sk-[A-Za-z0-9]/i.test(text);
}

function splitSentences(text) {
  var parts = String(text == null ? '' : text).replace(/\r\n/g, '\n').split(/[。！？!?\n；;]+/);
  var out = [];
  for (var i = 0; i < parts.length; i++) {
    var sentence = clean(parts[i]);
    if (sentence.length >= 4 && sentence.length <= 120) out.push(sentence);
  }
  return out;
}

function hasKeyword(sentence) {
  for (var i = 0; i < keywords.length; i++) {
    if (keywords[i] && sentence.indexOf(keywords[i]) >= 0) return true;
  }
  return false;
}

function applyKeywords(settings) {
  var raw = settings && typeof settings.keywords === 'string' ? settings.keywords : '';
  var list = raw.split(/[,，、\s]+/);
  var cleaned = [];
  for (var i = 0; i < list.length; i++) {
    var word = clean(list[i]);
    if (word && cleaned.indexOf(word) < 0) cleaned.push(word);
  }
  if (cleaned.length > 0) keywords = cleaned;
}

function toPublic(item) {
  return {
    id: item.id,
    text: item.text,
    scope: item.scope || 'global',
    characterId: item.characterId || null
  };
}

function exists(text) {
  for (var i = 0; i < items.length; i++) {
    if (items[i].text === text) return true;
  }
  return false;
}

async function load() {
  var saved = await deeply.storage.get(STORE_KEY);
  if (Array.isArray(saved)) {
    items = saved.filter(function (item) {
      return item && typeof item.text === 'string' && item.text;
    }).slice(-LIMIT);
  }
  try {
    applyKeywords(await deeply.settings.get());
  } catch (err) {
    console.warn('keyword-memory：读设置失败，用默认触发词 ' + err.message);
  }
}

async function save() {
  await deeply.storage.set(STORE_KEY, items.slice(-LIMIT));
}

function candidates(turn) {
  var found = [];
  var sentences = splitSentences(turn.userText);
  for (var i = 0; i < sentences.length && found.length < MAX_PER_TURN; i++) {
    var sentence = sentences[i];
    if (!hasKeyword(sentence) || isSensitive(sentence) || exists(sentence)) continue;
    var duplicate = false;
    for (var j = 0; j < found.length; j++) {
      if (found[j].text === sentence) duplicate = true;
    }
    if (duplicate) continue;
    found.push({
      id: nowId(),
      text: sentence,
      scope: 'global',
      characterId: null,
      at: Date.now()
    });
  }
  return found;
}

deeply.on('memory.extract', function (turn) {
  return Object.assign({}, turn, {candidates: (turn.candidates || []).concat(candidates(turn))});
});

async function extract(turn) {
  var found = (turn.candidates || []).filter(function (item) {
    return item && typeof item.text === 'string' && !isSensitive(item.text) && !exists(item.text);
  }).map(function (item) {
    return {id: item.id || nowId(), text: item.text, scope: item.scope || 'global',
      characterId: item.characterId || null, at: item.at || Date.now()};
  });
  if (found.length === 0) return;
  items = items.concat(found).slice(-LIMIT);
  await save();
  console.log('keyword-memory：记住 ' + found.length + ' 条');
}

function grams(text) {
  var out = [];
  for (var i = 0; i + 2 <= text.length; i++) out.push(text.slice(i, i + 2));
  return out;
}

function scoreOf(item, query, queryGrams) {
  var score = 0;
  for (var i = 0; i < keywords.length; i++) {
    var word = keywords[i];
    if (word && query.indexOf(word) >= 0 && item.text.indexOf(word) >= 0) score += 3;
  }
  for (var j = 0; j < queryGrams.length; j++) {
    if (item.text.indexOf(queryGrams[j]) >= 0) score += 1;
  }
  return score;
}

async function recall(ctx) {
  var query = clean(ctx && ctx.userText);
  if (!query) return items.slice(-5).map(toPublic);
  var queryGrams = grams(query);
  var scored = [];
  for (var i = 0; i < items.length; i++) {
    var score = scoreOf(items[i], query, queryGrams);
    if (score > 0) scored.push({ item: items[i], score: score });
  }
  scored.sort(function (a, b) {
    return b.score - a.score || (b.item.at || 0) - (a.item.at || 0);
  });
  if (scored.length === 0) return items.slice(-5).map(toPublic);
  return scored.slice(0, 8).map(function (entry) { return toPublic(entry.item); });
}

async function list(options) {
  var out = items;
  if (options && options.characterId) {
    out = items.filter(function (item) {
      return !item.characterId || item.characterId === options.characterId;
    });
  }
  if (options && options.scope) out = out.filter(function (item) { return item.scope === options.scope; });
  return out.map(toPublic);
}

async function remove(id) {
  var next = [];
  for (var i = 0; i < items.length; i++) {
    if (items[i].id !== id) next.push(items[i]);
  }
  if (next.length === items.length) return;
  items = next;
  await save();
}

function register() {
  if (registered) return;
  registered = true;
  try {
    deeply.capabilities.provide('memory', {
      recall: recall,
      extract: extract,
      list: list,
      remove: remove
    });
    console.log('keyword-memory：已提供 memory 能力（' + items.length + ' 条）');
  } catch (err) {
    registered = false;
    console.error('keyword-memory：提供 memory 能力失败 ' + err.message);
  }
}

deeply.on('settings.changed', function () {
  load().catch(function (err) { console.warn('keyword-memory：重载失败 ' + err.message); });
});

deeply.on('app.ready', function () {
  load().catch(function (err) { console.warn('keyword-memory：重载失败 ' + err.message); });
});

// 先注册能力，再异步读存储：避免第一轮对话时能力还没挂上
register();

load().catch(function (err) {
  console.warn('keyword-memory：读取存储失败 ' + err.message);
});
