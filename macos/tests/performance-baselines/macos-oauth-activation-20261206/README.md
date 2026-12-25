# ChatGPT 连接激活

从欢迎页打开 AI 设置，保持合成 Magpie 连接活跃，编辑另一个本机已授权的 ChatGPT 连接，退出登录后回到列表。再次点 ChatGPT 行的激活开关会显示「该连接尚未配置完成或已被删除。」。开关保留原状态，当前连接 ID、两条连接的默认模型和推理强度及配置文件字节保持原样。关闭并重开设置后重复检查。连续派发被拒的激活和有效的停用时，最后的有效操作生效。已存非空授权且令牌过期时仍可激活。另有一项用钥匙串失效模拟旧版残留的活跃配置，确认用户仍可把它停用。

Windows `2235abb` 的列表开关调用 `AiCredentials.SetActiveProfile`。ChatGPT 的 `IsReady` 检查本机访问令牌是否非空，退出登录清空令牌并保留连接。激活不通过时，开关回到旧的绑定值，修改不会写入凭据文件。这里的 Windows 行为来自原版列表、凭据与退出源码。

原生探针使用 AppKit 欢迎页按钮、连接行的 `NSSwitch` 动作、隔离的真实桥接存储和唯一测试钥匙串项目。退出登录的远端结果由合成回调提供，无需使用真实账号。两版使用构建 88 的同一份 Runtime。各场景预热一对并交错采七对，计时从请求原生开关动作至状态文字出现并完成布局。净在用堆由 `malloc_zone_statistics` 读取。原型探针装载实际设置区 HTML、CSS 和连接设置脚本，浏览器合成退出并用实际开关操作验证配置不变。

- 已退出场景的基准 `1cb8069` 七次均写入 ChatGPT 为活跃，候选七次均拒绝且配置字节相同。可见反馈中位数从 92.15 ms 到 3.16 ms，配对中位差 −89.06 ms，包含跳过原来错误的存盘及列表重建。净在用堆配对中位差 −326,592 B，逐对为 −400,464 至 −280,752 B。两版均为 13 个可见控件。 [原始样本](signed-out.json)
- 已授权场景独立启动进程测量，避免被拒场景首先改变基准的活跃配置。即时分发配对中位差 −0.001 ms，完成配对中位差 +0.29 ms，范围 −8.92 至 +6.17 ms。净在用堆中位差 +46,192 B，范围 −55,776 至 +86,736 B，包含一次本机钥匙串读取、短暂 JSON 解码及正常列表重建。进程堆读数含 AppKit 和 Security 缓存，新增检查不持有凭据或视图，两个版本仍为 13 个可见控件。 [原始样本](authorized.json)
- 设置区 Chromium 七对均保留原活跃连接，7 个可见控件不变。命令处理和强制布局的配对中位差为 0.0 ms，32 ms 观察窗的完成配对中位差为 0.0 ms，CDP 采样分配配对中位差 −500 B。此夹具独立加载设置区，整页原型的启动开销不在这组成对结果内。 [原始样本](browser.json)

```sh
python3 tests/TeXeed.Mac.Tests/chatgpt_oauth_probe/run_native.py \
  --bridge /path/to/TeXeed.Mac.Bridge \
  --baseline-sources /path/to/build-88/TeXeedMac \
  --measure activate-signed-out --measure-output artifacts/oauth-activate-signed-out.json

python3 tests/TeXeed.Mac.Tests/chatgpt_oauth_probe/run_native.py \
  --bridge /path/to/TeXeed.Mac.Bridge \
  --baseline-sources /path/to/build-88/TeXeedMac \
  --measure activate-authorized --measure-output artifacts/oauth-activate-authorized.json

node tests/TeXeed.Mac.Tests/chatgpt_oauth_probe/activation_browser.cjs \
  /path/to/build-88/prototypes/ai-chat-v02 prototypes/ai-chat-v02 artifacts/oauth-activate-browser.json
```
