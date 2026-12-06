# Antigravity 连接向导

基准为 `a6620d65`。AppKit 比较同一个欢迎页从连接列表进入类型页的首次布局、40 ms 后布局、净在用堆及可见控件。旧版没有 agy；候选继续检查无效路径、重试、显式激活与失败时保留活动连接。新建和只检测不修改活动连接；测试使用不接触 Google 账号的本地 ACP 夹具。Chromium 用同一窗口宽高对比原型的类型页及 Magpie 编辑页，单独测量 agy 编辑页。两组均预热一对、交错记录七对。

- [AppKit 原始样本](appkit.json)
- [Chromium 原始样本](browser.json)
- [ACP 流、沙盒、会话、取消和草稿回归](../../TeXeed.Mac.Tests/ai_agy_bridge.py)

在 macOS 上从现有终端运行；原生沙盒测试需要允许创建子进程的 Seatbelt 沙盒，不可在禁止嵌套沙盒的进程中运行。

```sh
bridge="$PWD/artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
python3 tests/TeXeed.Mac.Tests/ai_settings_tab_lifecycle_native/run.py \
  --bridge "$bridge" --baseline a6620d65 --modes welcome-agy --pairs 7
python3 tests/TeXeed.Mac.Tests/ai_agy_bridge.py --bridge "$bridge"
node prototypes/ai-chat-v02/connection-wizard-perf.cjs a6620d65
```

浏览器测试使用 Playwright，可用 `TEXEED_PLAYWRIGHT_PATH` 和 `TEXEED_BROWSER_PATH` 指向已安装的 Playwright 和 Chromium。
