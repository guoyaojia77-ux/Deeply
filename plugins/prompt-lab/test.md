# 验收：prompt-lab

## 前置

- 宿主已实现 v2 `request.build`、`slots.contribute('settings.sections')`、`ui.action`、`slots.refresh`，并能看请求草稿（测试钩子或日志）。
- 插件已导入并启用，`request.write`、`prompt`、`slots`、`storage` 权限已同意。
- 如果宿主还没补 `settings.set`，本插件用 `storage` 保存，属于预期。

## 手动步骤

1. 打开「设置」，滚到末尾。
2. 看到「提示词实验室」卡片：开关（默认开）、温度滑杆（默认 0.8）、风格下拉（默认平衡）、恢复默认。
3. 把温度拖到 1.3，选「简短」，发一句「解释一下什么是 RAG」。
4. 打开测试钩子/日志，看这一轮的 `RequestDraft`。
5. 关掉「启用实验片段」，再发一句。
6. 点「恢复默认」。
7. 杀掉 App 重开，回到设置页。

## 期待

- 设置页出现一张卡片，不画通栏分割线，样式跟 `Tok`；滑杆可拖、开关可点、下拉能展开四个选项。
- 第 3 步的 `RequestDraft`：
  - `params.temperature === 1.3`；
  - `segments` 里有一项 `{id:'prompt-lab.style', owner:'prompt-lab', builtin:false, text:'回答尽量短：…'}`；
  - 没有改动任何 `builtin:true` 片段的 `text`（它们本来也没有 text）。
- 第 5 步的 `RequestDraft` 里没有 `prompt-lab.style`，也没有把温度改成 1.3（保留宿主/用户原来的值）。
- 点「恢复默认」后：开关开、温度 0.8、风格平衡；下一轮请求里片段文本回到「先给结论…」。
- 重开 App：设置页仍是上次的值；发消息时请求仍带对应温度和片段。
- 拖动滑杆时不会因为整段刷新而跳回旧位置；松手后值保留。
- 关掉插件：`settings.sections` 卡片消失，请求里不再有 `prompt-lab.style`。

## 自动/边界

- `temperature` 输入 0、2、-1、99、`NaN`：分别钳到 0、2、0、2、0.8，不崩。
- `style` 存了未知值：回退 `balanced`。
- `storage` 读取失败/为空：用默认值，不崩；日志有中文警告。
- `request.build` 被调用多次（工具循环/续写）：不会重复插入同 id 片段；只保留一条。
- 后台摘要/记忆提取的请求：当前也会带上片段和温度（契约没有 `request.purpose`）。这是已知限制，测试只要求「不崩、不丢摘要」；契约补了 `purpose` 后再收窄。
- 节点被宿主拒绝（比如 `slider` 字段名不对）：设置页显示错误占位或空，不白屏；日志能定位。
