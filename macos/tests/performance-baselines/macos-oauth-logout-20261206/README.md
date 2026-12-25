# ChatGPT 退出登录

Mac 用欢迎页的原生 AI 设置和独立的合成连接验证。实际钥匙串中写入唯一测试项，点击退出后读取该项和保存的连接列表。模拟远端撤销挂起时可打开登录入口。先验证远端失败并保留另一项激活连接，再验证激活的目标退出后停用。测试结束移除钥匙串夹具。桥接专项另用合成 OIDC 服务验证发现端点、两次尝试、当前刷新令牌及跨域端点约束。浏览器原型复测保存结果、失败提示和草稿保留。

Windows 原版 `2235abb` 用 WPF 按钮的原生事件执行两案。在成功案中，目标凭据在 discovery 响应前已经清除，暂停请求时可独立激活另一项连接。在失败案中，原来激活的另一项保持可用，远端连续两次返回 503，界面显示本机已清除及远端撤销未确认。两端都对活动与非活动连接使用合成凭据，验证远端等待期间的本机结果和后续连接状态。 [Windows 原版实测](windows-2235abb.json)

在同一台 Mac 上对构建 48（`ab6cca7`）预热一对再交错采七对。两版使用同一个冻结的构建 49 桥接，远端受控回调在性能夹具中立即返回。按钮分发中位差小于 0.001 ms。本机状态比基准晚约 2.03 ms，完成反馈晚约 0.89 ms，均用约 2 ms 的观察步长。可见 AppKit 控件都为 10。净在用堆配对中位差 +19,152 B，各对从 −92,304 至 +24,336 B，包含钥匙串访问、主线程任务和 AppKit 缓存。这组样本测量本机状态和模拟回调，真实发现及撤销服务的响应由网络决定。 [原始样本](native.json)

```sh
dotnet run --project tests/TeXeed.Mac.Tests/chatgpt_oauth_probe/Probe.csproj -c Release
python3 tests/TeXeed.Mac.Tests/chatgpt_oauth_probe/run_native.py \
  --bridge /path/to/TeXeed.Mac.Bridge \
  --baseline-sources /path/to/build-48/TeXeedMac \
  --measure logout --measure-output artifacts/oauth-logout-samples.json
node prototypes/ai-chat-v02/settings-login-browser.test.cjs
```
