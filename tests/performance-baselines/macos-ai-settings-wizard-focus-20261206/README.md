# AI 设置向导的键盘焦点

Windows 原版 `2235abb` 的 `AiSettingsPanel.Connections.cs` 在打开新建向导或回上一步时调用「ChatGPT OAuth」的 `Focus()`，返回连接列表后调用新建按钮的 `Focus()`，选择类型后调用名称框的 `Focus()`。独立 WPF 测试窗口进入向导后未观察到 OAuth 按钮获得焦点。项目内设置标签另通过实际鼠标事件和空格键核查。 [独立窗口复测](https://github.com/winston-wen/TeXeed/actions/runs/47609820009/job/145956687143)

Mac 从欢迎页或项目的「AI → AI 设置」打开新建连接向导，焦点落在「ChatGPT OAuth」。按空格进入连接名称，填写后点「上一步」，同一类型恢复焦点，再按空格继续编辑未保存的名称。从类型页返回连接列表时，焦点交还新建按钮，配置后台刷新仍保留这次焦点。原型使用同样的向导动作。实测前后连接配置字节一致，未发起登录。

AppKit 测试使用离屏窗口和同一合成连接，从实际 AI 菜单打开设置。空格的按下与松开经真实 `NSWindow` 键盘分发。构建 102 的向导能打开，键盘焦点留在原处，空格未进编辑表单。候选的两入口、分屏草稿及欢迎页切项目后的草稿复测通过。Chromium 另实测了两入口的按键、上一步和返回。

构建 102 `6b55965` 与候选各预热一次，项目和欢迎页分别交错七对。首次布局以打开向导为起点，复校增加 40 ms 等待。项目首次布局和复校的配对中位差为 +0.040 ms 和 +0.713 ms，欢迎页为 +0.123 ms 和 −0.065 ms。原生可见控件每对均为五个，进程净在用堆配对中位差为 +12,128 B 和 +14,432 B。两版都出现约 400 KB 的净堆波动，项目逐对差 −434,496 至 +414,464 B，欢迎页为 −3,968 至 +424,016 B。向导进入后允许原列表按钮释放，配置刷新仅恢复原本已在新建按钮上的焦点。 [原生样本](native.json)

Chromium 使用同一页面与窗口尺寸，测量打开向导至首次布局及两帧后。七对复校时间的中位差为 −0.1 ms，V8 净在用堆为 +36 B，可见按钮数均为三个。 [浏览器样本](browser.json)

```sh
python3 tests/TeXeed.Mac.Tests/ai_settings_tab_lifecycle_native/run.py \
  --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge \
  --baseline 6b55965 --modes wizard-focus welcome-wizard-focus --pairs 7
node prototypes/ai-chat-v02/settings-login-browser.test.cjs
```
