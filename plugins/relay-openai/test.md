# 验收：relay-openai

## 前置

- 宿主已实现 v2：`api: 2` 清单、`llm.provide`/`network:*` 权限、`deeply.llm.registerProvider`、`${secret:key}` 替换。
- 准备一个 OpenAI 兼容的假中转（主控可用本地 HttpServer）：
  - `POST /v1/chat/completions`，请求头 `Authorization: Bearer test-key`；
  - 请求体含 `"model": "gpt-4o-mini"`、`"stream": true`、`messages`；
  - 返回 SSE：`data: {"choices":[{"delta":{"content":"你"}}]}` … `data: [DONE]`。
  - 另提供 `GET /v1/models` 返回 `{"data":[{"id":"gpt-4o-mini"}]}`（如果宿主会拉模型）。

## 手动步骤

1. 把 `plugins/relay-openai` 打成 zip（`plugin.json` 在根目录），在「扩展 › 插件」导入。
2. 导入页应显示：联网访问任意网站、提供模型来源、弹提示；同意后启用。
3. 打开插件设置，填：
   - 地址：`http://127.0.0.1:<端口>/v1`（或 https 假站）；
   - 钥匙：`test-key`；
   - 模型：`gpt-4o-mini,deepseek-chat`；
   - 名称：`我的中转`；
   保存。
4. 回到对话页，打开模型弹层。
5. 选「我的中转 / gpt-4o-mini」，发「你好」。
6. 改一次钥匙为 `test-key-2`，再发一条；改模型列表去掉 `deepseek-chat`，重开模型弹层。

## 期待

- 模型弹层出现「我的中转」，下面有 `gpt-4o-mini`、`deepseek-chat` 两个模型。
- 发消息后宿主向假中转发 `POST /v1/chat/completions`，`Authorization` 是 `Bearer test-key`；回答逐字流出，和内置来源表现一致。
- 改钥匙后再发，请求头变成 `Bearer test-key-2`，不需要重装插件。
- 改模型列表后再打开弹层，`deepseek-chat` 消失；已选中的模型如果被删，宿主回退到可用模型，不崩。
- 插件日志里只有「已注册…」和错误，**不出现** `test-key`、`test-key-2` 或 `${secret:key}` 被替换后的值。
- 把地址清空保存：不再注册新来源；已注册的旧来源在插件停用/重启后消失，不报错。
- 停用插件：模型弹层里的「我的中转」消失；启用后回来。
- 把 `plugin.json` 的 `network:*` 改成 `network:api.example.com`，再填 `127.0.0.1`：请求应被宿主以 `PermissionDenied` 拒绝，日志有中文错误，不崩。

## 自动/边界

- 重装同 id：设置保留；旧 provider 被新注册替换，不出现两个「我的中转」。
- `baseUrl` 末尾带 `/`、不带 `https://` 都应被规整；非法地址（空、纯空格）不注册。
- `models` 为空时回退到 `gpt-4o-mini`。
- 连续快速保存设置：不产生重复 provider；日志最多 200 行。
