// 中转站接入：把一个 OpenAI 兼容中转站注册成模型来源。
// 只用契约 API：deeply.settings / deeply.llm.registerProvider / deeply.on。
// 钥匙走 ${secret:key}，由宿主在发请求时替换，不进入插件 JS。

var DEFAULT_NAME = '我的中转';
var DEFAULT_MODEL = 'gpt-4o-mini';
var lastSignature = '';

function normalizeBase(raw) {
  var url = String(raw || '').trim();
  if (!url) return '';
  if (!/^https?:\/\//i.test(url)) url = 'https://' + url;
  while (url.length > 0 && url.charAt(url.length - 1) === '/') url = url.slice(0, -1);
  return url;
}

function splitModels(raw) {
  var out = [];
  var parts = String(raw || '').split(/[,，\s]+/);
  for (var i = 0; i < parts.length; i++) {
    var name = parts[i].trim();
    if (name && out.indexOf(name) < 0) out.push(name);
  }
  return out.length > 0 ? out : [DEFAULT_MODEL];
}

async function register() {
  var settings = await deeply.settings.get();
  var baseUrl = normalizeBase(settings.baseUrl);
  if (!baseUrl) {
    lastSignature = '';
    deeply.llm.unregisterProvider('relay-openai');
    return;
  }
  var models = splitModels(settings.models);
  var name = String(settings.name || DEFAULT_NAME).trim() || DEFAULT_NAME;
  var signature = baseUrl + '|' + name + '|' + models.join(',');
  if (signature === lastSignature) return;
  lastSignature = signature;

  deeply.llm.registerProvider({
    id: 'relay-openai',
    name: name,
    format: 'openai',
    baseUrl: baseUrl,
    headers: { Authorization: 'Bearer ${secret:key}' },
    models: models
  });
  console.log('relay-openai：已注册「' + name + '」，' + models.length + ' 个模型');
}

function reload() {
  // 改钥匙时签名可能没变，也要重新注册一次，让宿主重新解析 ${secret:key}
  lastSignature = '';
  register().catch(function (err) {
    console.error('relay-openai：注册失败 ' + err.message);
  });
}

deeply.on('settings.changed', function (event) {
  if (!event) return;
  if (event.key === 'baseUrl' || event.key === 'key' || event.key === 'models' || event.key === 'name') reload();
});

deeply.on('app.ready', function () {
  reload();
});

register().catch(function (err) {
  console.error('relay-openai：注册失败 ' + err.message);
});
