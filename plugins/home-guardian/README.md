# 守望主页（`home-guardian`）

纯 JS 插件实现的全屏壁纸 + 大时钟 + 玻璃环头像 + 陪伴天数 + 三快捷入口 + 底部浮动胶囊导航外壳。

## 使用到的宿主能力（均为通用积木）
- `deeply.pages.register`：注册动态页面 `home-guardian.home`
- `deeply.shell.setHome` / `deeply.shell.setNav`：接管首页与底部浮动胶囊导航（主页 / 卡片 / 图片）
- `deeply.data.characters.list` / `deeply.data.chats.stats`：读取角色与认识第几天
- `UiNode` 积木：`page`、`background`、`glass`、`clock`、`avatar`、`row`、`column`、`text`、`button`、`iconButton`、`spacer`
- 标准动作：`open.settings`、`open.memory`、`open.drawer`、`open.chat`、`open.page`
