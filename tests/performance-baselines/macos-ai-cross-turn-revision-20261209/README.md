# 跨轮原位整理

Windows 0.6.29 在 KUMA 的正式主窗口试用两轮。打开第二轮后，第一轮继续按整理稿排版，源码编辑器只有一个。左键切回第一轮正文后，光标落在所点位置。Ctrl+Z、Esc 后的 Ctrl+S 和右键取消各作用于所属轮次。普通发送及切换会话标签后，原有整理状态都可继续。 [Windows 读数和日志位置](kuma.json)

Mac 使用 880×900 点的 AppKit 窗口和实际桥接器，分别测试获焦输入、真实左键、Esc、独立撤销和落盘。暂停第 1 轮的提交请求时，第 2 轮仍可取得焦点。提交返回后，第 2 轮继续持有焦点。两轮分别保存用户稿，再逐轮打开并编辑，其中第 1 轮的取消仅丢弃这一轮的本次草稿。读取磁盘后核对两轮原答与用户修订、第二轮未提交草稿和主输入框草稿。另以无权限写入模拟故障，核对第一轮的提示、仍可编辑的第二轮和恢复写入后的草稿。

Apple M6、macOS 27.2.1，同一构建 241 桥接器，两版先预热一对，交错采七对。开始于打开第 2 轮的命令，止于源码获焦及其后 350 ms 的布局观察。中位耗时由 897.71 ms 变为 617.16 ms，配对差中位数 −285.91 ms。两版均显示一个源码控件。净在用堆由 306,880 B 变为 637,872 B，配对差中位数 +334,688 B。第二轮获焦后，新版仍保留第一轮的编辑面板、排版稿和撤销记录。 [AppKit 样本](native.json)

Chromium 使用 880×900 视口，预热两对，交错采七对。由整理菜单点击捕获到第二帧，中位耗时 8.40 → 10.70 ms，配对差中位数 +1.60 ms。CDP 堆分配抽样中位数 248,384 → 228,836 B。可见整理容器 1 → 2，两版都只有一个源码编辑框。专项用真实按键、鼠标及整页重绘检查两轮撤销、分别保存及取消后重开。 [浏览器样本](browser.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_revision_viewport_native/run.py --bridge "$bridge" --recovery cross
python3 tests/TeXeed.Mac.Tests/ai_revision_viewport_native/run.py --bridge "$bridge" --recovery switch
node prototypes/ai-chat-v02/turn-revision-browser.test.cjs --cross-turn
```
