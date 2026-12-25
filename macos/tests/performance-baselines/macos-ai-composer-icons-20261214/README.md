# AI 主编辑框的五个图标按钮

Windows 0.6.42 1e06b5a5，KUMA，WPF 200%，Ristretto 与 GitHub Light Default。以正式发布的两个 DLL 加载 AiPanel，隔离窗口将业务回调换成点击计数。相对于 24×24 按钮左上角，以下为 Geometry.GetRenderBounds(Pen) 加实际偏移，单位 DIP。Mac 0.6.42 build 324 取 AppKit 4 倍采样、覆盖超过一半的像素边界，单位为点。图形由矢量路径绘制。理论曲线边界和采样像素边界存在小数差。

|按钮|KUMA 的 x, y, 宽, 高|Mac 深色采样|
|---|---|---|
|添加|4.2, 4.2, 15.6, 15.6|4.25, 4.25, 15.5, 15.5|
|引导|4, 5.4343, 16, 13.3657|4, 5.25, 16, 13.5|
|排队|4, 6.0571, 16, 11.6514|4, 6, 16, 12|
|发送|5.8857, 5, 12.2286, 14|6, 5, 12, 14|
|停止|7.5, 7.5, 9, 9|7.5, 7.5, 9, 9|

添加保持原坐标。引导、排队、发送分别按 14.4/12、14.4/14、12.4/14 缩放中心线，再以 1.6 点描边。停止方块圆角半径 1.5。输入动作使用深浅两套前景色 #C3B7B8 和 #656D76。发送和停止的圆底为 #C9798C 和 #0969DA，内部为 #2C2525 和 #FFFFFF。旧版本发送与停止使用透明镂空，故 [icons.json](icons.json) 中相应前景采样为空。

Windows 和 Mac 正常、悬停、按压、禁用的不透明度为 1、0.8、0.6、0.4。发送和停止的禁用绘制在探针里单独触发，正常业务隐藏禁用按钮。空格按下、重复、松开、回车按下、回车重复的累计点击数为 0、0、1、2、3。Windows 键盘实测使用深色，Mac 两种主题均验证。浏览器另测添加菜单打开和移焦取消。重试按钮继续拦截空格。

## 性能

同机同夹具，优化编译，基准 ed7bfcee。预热一对，随后交替七对独立进程。原生净堆取 malloc 在用量变化，原型取 CDP JS 堆，两者都不代表累计分配。表内为 [原生样本](paired.json) 的中位数，耗时包含 36 ms 等待和第二次布局。首开后计时从 850 点宽开始，加宽阶段重复设置 850，实际收窄至 380。另在非计时轮验证 540 和 260 点等宽度。

|阶段|323 同步 / 等待后 ms|324 同步 / 等待后 ms|同步 / 等待后配对差 ms|净堆配对差 B|
|---|---|---|---|---|
|打开|72.150 / 109.762|64.803 / 101.477|−8.157 / −9.028|−310832|
|宽栏|0.008 / 39.055|0.007 / 40.759|−0.002 / +0.948|−96|
|收窄|1.014 / 41.186|0.994 / 41.514|+0.023 / −0.655|+9232|

底栏和分栏分别保持 14 和 21 个可见控件。[历史样本](../macos-ai-composer-full-rail-20261206/footer-native-paired.json) 中 build 111 对应等待后中位数为 108.73、39.44、43.04 ms，分栏当时有 27 个可见控件。旧版本轮次和测试环境有变化，仅用同机配对判断本次影响。

[再测十一对](recheck.json)收窄阶段净堆多 27408 B，范围 −7024 至 +65424 B。新控件安装时创建路径和悬停跟踪区，改宽时复用。取消系统模板图像后，十八对中每一对从打开到收窄的三个阶段净堆差之和均降低，减少 245008 至 338368 B。首次收窄包含 AppKit 重绘缓存，未独立分离各项分配。[多次改宽和搜索](viewport-layout.json)可见视图 60 降至 56，控件仍为 22，净堆配对差 +5424 B，含延迟耗时差 −3.72 ms。[键盘遍历](keyboard-order.json)可见控件 23，净堆差 −13472 B，派发耗时差 +0.61 ms。

[Chromium 测量](browser.json)依次悬停、按下和释放五个按钮，每步等待两帧。总耗时配对差 −7.13 ms，任务耗时 +1.64 ms，回收前堆差 +12 B，回收后持平。可见图标保持四个。[另一次对照](opacity.json)只从候选原型移去两条启用态透明度规则，再与完整候选比较。加入悬停与按下的透明度反馈后，任务耗时增加 4.69 ms，回收后堆不变。反馈使用 CSS，不增加脚本逐帧重绘。

## 复测

从仓库根目录运行。浏览器使用 Playwright，非默认安装位置可设 TEXEED_PLAYWRIGHT_PATH。

```sh
d=tests/TeXeed.Mac.Tests/ai_composer_footer_native
python3 "$d/run.py" --baseline ed7bfcee --samples 7 --output artifacts/icons
python3 "$d/run.py" --baseline ed7bfcee --keyboard-order
python3 "$d/run.py" --baseline ed7bfcee --viewport-layout
node prototypes/ai-chat-v02/composer-icons-browser.test.cjs
node prototypes/ai-chat-v02/composer-attachment-options-browser.test.cjs
mkdir -p artifacts/icons-old
git archive ed7bfcee:prototypes/ai-chat-v02 | tar -x -C artifacts/icons-old
node tests/performance-baselines/macos-ai-composer-icons-20261214/bench.cjs artifacts/icons-old
```
