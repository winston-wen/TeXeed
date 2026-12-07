# AI 会话改稿审批

在 KUMA 的正式版 WPF 0.6.20（`2235abb6`）上，使用隔离桌面、原生焦点和键鼠消息、独立合成项目及回环 SSE。没有向外部模型发请求。[KUMA 功能记录](kuma-functional.json)包含普通练习和判题、原轮确认作答后续答、早期练习手动整理、拒绝和同意 AI 润色、以及重开核对。Mac 的相同回环链路检查保留早期作答与判题、后续的路线选择和草稿，并恢复 `ai → user → ai` 三版历史。使用 [Mac 功能夹具](../../TeXeed.Mac.Tests/ai_practice_bridge.py)复测。

[KUMA 审批记录](kuma-approval.json)收录客户区树、键盘变化、父窗激活及预览真实字面。折叠、展开、填写意见、意见溢出依次为 687 × 148 / 238 / 371.5 / 451.5 DIP。Mac 深浅主题的[客户区对照](appkit-verification.json)中，同名容器、说明、展开控件、预览容器、按钮和意见区的矩形一致；后两种状态的外层客户区高度在 AppKit 取整为 371 / 451 pt。二者首次按父窗居中；本夹具展开和缩回不改变左上角。

KUMA 原轮及连带轮均确认：空意见保留键盘焦点；多行意见发送后保持原文；同一任务再次提交拟稿仍须审批；关窗等于拒绝。本轮读写后重开的 [AppKit 回环入口](../../TeXeed.Mac.Tests/ai_related_revision_native/run.py)使用独立项目和本机模拟服务，覆盖意见往返、关闭、拒绝、并行权限／版本变化、先保存手稿和历史回源。设置 `TEXEED_APPROVAL_LIGHT=1` 可复测亮色；设置 `TEXEED_APPROVAL_CAPTURE_DIR` 可记录客户区实际截图。AppKit 探针不会占用用户前台，因此不能据此断言两系统普通桌面的系统外框及全部激活时序。KUMA 的隔离桌面未验证滚轮命中或手拖窗口边缘。

两端预览拉丁字面用 Cascadia Code Regular 2407.024；Mac 包内的文件与 KUMA 相同，SHA-256 见记录。测试机已有的 Microsoft YaHei UI 中文后备 TTC 与 KUMA 的 SHA-256 一致，该字体不分发。
