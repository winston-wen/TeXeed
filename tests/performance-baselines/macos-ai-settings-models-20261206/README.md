# AI 设置的模型目录

从欢迎页打开 AI 设置并编辑当前激活的连接。模型选择框自动显示服务返回的可用项。切换激活连接时同样加载新目录，保持各连接已保存的模型和推理强度。Windows 原版 `2235abb` 在设置载入或激活连接时读取目录。它自带的 WPF 测试从模型框选择网关第二项，验证取消编辑以及跨连接切换后保留默认值。 [原版测试](../../TeXeed.AppTests/AiSettingsLoginTests.cs)

Mac 使用两个本机 Magpie 回环服务。基准 `6cb14d2` 在打开设置和切换连接时已各请求一次目录，但模型框没有候选项。手动刷新又发一次相同请求后，两个选项才出现。候选沿用会话共享的同一请求，直接将目录交给设置里的模型框。

在候选的 AppKit 实测中，冷开 A 和切换到 B 各显示两项，无需刷新。B 响应挂起时输入临时模型及强度，目录返回后保留这些输入，取消后重开恢复磁盘值。挂起 A 再切 B，B 的打开和选项显示能先完成，迟到的 A 结果不影响 B。回到 A 保持保存的模型与强度。实际点击刷新只额外发一个请求。两条连接前后的已保存默认值相同，设置一直在欢迎页。Chromium 用生产设置区和共享目录代码验证 A→B→A，原型已有自动填充行为。

相同的 890 × 680 pt AppKit 夹具、两个本机回环目录、同一 Runtime。预热一对后，交错采七对。分别计冷开设置并编辑 A、激活并编辑 B，记录编辑器出现、回环返回、模型项出现及 70 ms 后布局稳定时的净在用堆与可见控件。基准的选择框一直为空，因此保留其可见项时间为空值。Mac 测量通过实际开关按钮和应用表单完成。 [原始样本](native.json)

冷开后编辑器出现和回环返回的配对中位差分别为 +0.43 ms 和 +1.58 ms。候选的两项模型在 262.40 ms 中位时刻进入模型框，随后 70 ms 观察窗的稳定时间配对中位差为 +11.28 ms。沿用原来的设置视图创建时机后，冷开净在用堆配对中位差为 −31,808 B，范围 −59,696 至 +157,296 B。直接将视图改成延迟创建的初稿会把分配移入冷开计时区间，当时配对中位差为 +886,224 B。两版均始终可见 16 个控件、每条连接仅发一次目录请求。 [原始冷开样本](cold.json)

切换测试从冷开后固定 650 ms 开始，并独立观测活动连接配置的实际落盘。落盘配对中位差为 −1.78 ms。落盘至编辑器出现的配对中位差为 +33.33 ms，逐对为 −28.21 至 +44.83 ms。候选在切换后的 334.14 ms 中位时刻显示 B 的两条模型项。候选包含把目录交给模型框的后续步骤，该步骤距服务返回的中位时间为 59.33 ms。两版稳定时刻的配对中位差为 +94.20 ms。切换净在用堆配对中位差 +28,352 B，范围 −47,632 至 +39,664 B，包含模型列表和推理强度更新以及 AppKit 在用堆波动。七对全部维持一个模型请求、16 个可见控件。 [切换分段样本](native.json)

```sh
python3 tests/TeXeed.Mac.Tests/ai_settings_models_native/run.py /path/to/TeXeed.Mac.Bridge \
  --sources /path/to/baseline/src/TeXeed.Mac/Sources/TeXeedMac \
  --output artifacts/settings-models/baseline --historical
python3 tests/TeXeed.Mac.Tests/ai_settings_models_native/run.py /path/to/TeXeed.Mac.Bridge \
  --baseline-binary artifacts/settings-models/baseline/build/SettingsModelsProbe \
  --measure-output artifacts/settings-models/native.json
node tests/TeXeed.Mac.Tests/ai_settings_models_native/browser.cjs
```
