/// Rates per million tokens, for the exact model at the official endpoint.
typedef TokenPrice = ({
  double input,
  double cachedInput,
  double output,
  String currency,
});
typedef KeyPlatform = ({
  String name,
  String baseUrl,
  String cheapModel,
  bool usage,
  String rechargeUrl,
  Map<String, TokenPrice> price,
});

// DeepSeek's published peak rates. The API source applies the off-peak discount.
const TokenPrice _flash = (
  input: 2.0,
  cachedInput: .04,
  output: 8.0,
  currency: 'CNY',
);
const TokenPrice _gptMini = (
  input: .15,
  cachedInput: .075,
  output: .60,
  currency: 'USD',
);

const TokenPrice _haiku = (
  input: 1.0,
  cachedInput: .10,
  output: 5.0,
  currency: 'USD',
);

const keyPlatforms = <String, KeyPlatform>{
  'deepseek': (
    name: 'DeepSeek',
    baseUrl: 'https://api.deepseek.com/v1',
    cheapModel: 'deepseek-flash',
    usage: true,
    rechargeUrl: 'https://platform.deepseek.com/top_up',
    price: {
      'deepseek-flash': _flash,
      'deepseek-v4-flash': _flash,
      'deepseek-v4-flash-vision-exp': _flash,
      'deepseek-v4-pro': (
        input: 9.0,
        cachedInput: .30,
        output: 27.0,
        currency: 'CNY',
      ),
    },
  ),
  'openai': (
    name: 'OpenAI',
    baseUrl: 'https://api.openai.com/v1',
    cheapModel: 'gpt-4o-mini',
    usage: true,
    rechargeUrl:
        'https://platform.openai.com/settings/organization/billing/overview',
    price: {'gpt-4o-mini': _gptMini, 'gpt-4o-mini-2024-07-18': _gptMini},
  ),
  'anthropic': (
    name: 'Anthropic',
    baseUrl: 'https://api.anthropic.com/v1',
    cheapModel: 'claude-haiku-4-5',
    usage: true,
    rechargeUrl: 'https://console.anthropic.com/settings/billing',
    price: {'claude-haiku-4-5': _haiku, 'claude-haiku-4-5-20251001': _haiku},
  ),
  'gemini': (
    name: 'Gemini',
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
    cheapModel: 'gemini-3.1-flash-lite',
    usage: true,
    rechargeUrl: 'https://aistudio.google.com/',
    price: {
      'gemini-3.1-flash-lite': (
        input: .25,
        cachedInput: .025,
        output: 1.50,
        currency: 'USD',
      ),
    },
  ),
  'openrouter': (
    name: 'OpenRouter',
    baseUrl: 'https://openrouter.ai/api/v1',
    cheapModel: 'openai/gpt-4o-mini',
    usage: false,
    rechargeUrl: 'https://openrouter.ai/settings/credits',
    price: {},
  ),
  'moonshot': (
    name: 'Moonshot',
    baseUrl: 'https://api.moonshot.cn/v1',
    cheapModel: 'moonshot-v1-8k',
    usage: false,
    rechargeUrl: 'https://platform.kimi.com/',
    price: {},
  ),
  'zhipu': (
    name: '智谱',
    baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
    cheapModel: 'glm-4-flash',
    usage: false,
    rechargeUrl: 'https://open.bigmodel.cn/usercenter/',
    price: {},
  ),
  'qwen': (
    name: '通义',
    baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    cheapModel: 'qwen-turbo',
    usage: false,
    rechargeUrl: 'https://bailian.console.aliyun.com/',
    price: {},
  ),
  'siliconflow': (
    name: 'SiliconFlow',
    baseUrl: 'https://api.siliconflow.cn/v1',
    cheapModel: 'Qwen/Qwen3-8B',
    usage: false,
    rechargeUrl: 'https://cloud.siliconflow.cn/expensebill',
    price: {},
  ),
};

const ambiguousKeyPlatforms = [
  'deepseek',
  'openai',
  'moonshot',
  'siliconflow',
  'qwen',
  'zhipu',
];
