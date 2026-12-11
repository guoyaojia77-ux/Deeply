在每条回答下面放两个小按钮：「复制成纯文本」把 Markdown 去掉记号后复制（优先用 `deeply.ui.copy`，宿主还没有这个 API 时退回 `setInput` 并把文字放进输入框），「朗读」只在 `deeply.capabilities.get('speech')` 拿到可用的语音能力时出现，没有就自动隐藏；插件只声明 `slots` 和 `ui` 权限，不读对话历史、不联网。
