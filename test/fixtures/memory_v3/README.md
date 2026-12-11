# memory_v3 fixtures

12B 交付的整理器解析 fixtures。解析器（12A `builtin.memory.consolidate`）按
`docs/记忆接口v1.md` §4 实现，本目录的 `expect` 就是按 §4 填的**期望结果**。

## 文件

| 文件 | 用途 |
|---|---|
| `consolidate_*.json` | 模型真实风格的原始输出 → 期望解析结果。一个文件一个用例。 |
| `consolidate_live_*.json` | 12B 用新提示词对 `replay_companion.json` 前 60 轮实测的原始输出，格式同上。 |
| `replay_companion.json` / `replay_rp.json` | 300 轮长对话回放语料，各埋 20 个事实，附 `questions`。 |

## consolidate 用例格式

```json
{
  "name": "clean_normal",
  "request": {
    "mode": "companion",
    "scopes": ["user", "character:c1", "chat:ch1"],
    "related": [
      {"id": "r_1", "scope": "user", "kind": "fact"},
      {"id": "r_2", "scope": "character:c1", "kind": "event"}
    ],
    "profiles": {"user": 3, "character:c1": 2}
  },
  "raw": "{\"episode\":\"……\",\"ops\":[…]}",
  "expect": {
    "episode": true,
    "applied": [0, 1],
    "rejected": [{"index": 2, "reason": "scope_denied"}]
  }
}
```

- `request.mode`：`ask` / `companion` / `rp`，决定作用域规则（rp 不写 user）。
- `request.scopes`：本次允许的作用域。模型输出别的 scope 一律拒。
- `request.related`：宿主通过 recall 给的旧卡。**不止 id，还带 scope / kind**，因为
  `merge` 要求同作用域、`update` 后的 scope 也不能变，解析器只靠 id 判断不了。
- `request.profiles`：scope → 当前版本号；`profile.basedOnVersion` 必须相等。
- `raw`：模型原样输出（可能带围栏、前言、尾逗号）。
- `expect.episode`：`episode` 字段是否解析成功且非空。**false = 整段整理失败**，
  按 §4「episode 缺失或空 = 整理失败」，此时 `applied` / `rejected` 都是空数组，
  因为宿主不会提交任何一条操作。
- `expect.applied`：被接受的操作在 `raw` 解析出的 `ops` 数组里的**下标（0 起）**。
  接受 = 通过结构、kind、scope、target、版本、长度、隐私六道校验。
- `expect.rejected[].index`：同上，0 起。
- `expect.rejected[].reason`：固定词表，见下。

新 id 是宿主生成的，fixture 无法预知，所以 `applied` 用下标而不是记录 id。

## 拒绝原因词表

| reason | 含义 |
|---|---|
| `scope_denied` | scope 不在 `request.scopes` 里，或 rp 结果写了 `user` |
| `kind_invalid` | kind 不在 `fact / preference / event / relation / setting` |
| `target_unknown` | `target` / `targets` 引用了 `request.related` 里没有的 id |
| `merge_scope` | `merge` 的 targets 跨作用域 |
| `profile_version` | `profile.basedOnVersion` 与 `request.profiles` 里的版本不等 |
| `text_too_long` | 单条 `text` 超过 400 字 |
| `privacy` | 真正的手机号 / 18 位身份证 / 16–19 位银行卡 / 已知钥匙形状 |
| `op_invalid` | op 不在五种里，或必需字段缺失 / 类型不对 |

解析器内部可以用别的字符串，但**至少这八种语义要能对上**；主控跑 fixtures 时
按语义比对，不要求字面一致。

## 解析容错的边界（fixtures 已覆盖）

- 允许：三反引号 json 围栏、前后有解释文字、尾逗号、字符串里的正常中文、未知多余字段、
  缺 `msgs`、`update` 只给部分字段、`ops` 为空数组。
- 不允许（整段失败）：缺 `episode`、`episode` 为空串、JSON 截断、整段里找不到一个完整的 JSON 对象（外面包了一层数组时，按 §4 取第一个完整对象，见 consolidate_30）。
- 隐私只拦号码本身：**「密码」「电话」这类字眼不导致整条拒绝**，「3 个孩子」
  「2026 年结婚」行首数字必须原样保留。

## replay 语料格式

```json
{
  "name": "replay_companion",
  "character": {"id": "c1", "name": "林夏", "mode": "companion"},
  "rounds": [{"n": 1, "u": "用户的话", "a": "角色的话"}],
  "questions": [
    {"round": 2, "fact": "用户叫阿岚，不喜欢被叫宝贝", "q": "他让我怎么称呼他？",
     "keywords": ["阿岚"]}
  ]
}
```

- `rounds` 300 条，`n` 从 1 到 300；`u` 是用户，`a` 是角色。
- `questions` 20 条 = 20 个埋点；`round` 是埋点所在轮次，`keywords` 用来判分
  （命中任意一个即算答出，判分时看回答里有没有这些词，不要求逐字）。
- 前 100 轮埋 15 个（任务要求 ≥12）；`consolidate_live_*` 只覆盖前 60 轮，
  其中埋了 13 个。
