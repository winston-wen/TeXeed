# 批注时的原文

「原文已更新」只有在匹配到唯一历史版本时才打开整轮编辑历史。旧锚点的片段哈希同时匹配多版时，只显示已保存的引文。普通文字保持字面内容；行内和行间公式使用矢量绘制，不补写编号；图片只显示原有替代文字。此过程不改存档中的锚点、草稿、图片和编辑历史。

[KUMA 原生观察](kuma.json) 来自 TeXeed Windows 0.6.20 的四条实际「原文已更新」入口。夹具保持原版和第二稿的所选片段完全一致，只对无关片段作修改；第三稿改变所选四种片段。实际用例再缩至 352 × 235 DIP，确认左上角不移动。客户区几何以整窗左上角为原点；文字和公式几何以客户区左上角为原点。

[Mac 回归](../../TeXeed.Mac.Tests/ai_captured_excerpt_native/run.py) 把同一份夹具装入临时项目，通过生产桥接读取真实的修改历史和引用。共同源代码负责将旧锚点投影成字面文字及公式片段，不另起进程解析 Markdown。AppKit 客户区直接容纳原有只读阅读表面，只有文档内的横向 5 点偏移。焦点测试用独立的前景夹具，不开启用户项目或使用真实模型。普通历史窗仍可切换版本及读取对应版本的图片。

```bash
scripts/build-macos.sh
python3 tests/TeXeed.Mac.Tests/ai_captured_excerpt_native/run.py \
  --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge \
  --output artifacts/macos/legacy-quote --baseline 9d565bb9 --pairs 7
node prototypes/ai-chat-v02/captured-excerpt-browser.test.cjs
```

原型用独立可调整大小的非模态阅读窗显示旧引文；明确记录了历史版本的引用继续使用整轮编辑历史。

[AppKit 功能读数及七对采样](native.json)：两端均真实排版公式，基准还等待旧界面实际挂载的图片，再观察延迟布局。四窗打开及两次改宽作为一组。配对样本包括外框控件的开销。实际桌面迭代中验证了 Tab、Shift+Tab、Esc、前三个窗逆序关回上一预览、最后关回主编辑框，以及单独关闭后回来源链接。最终包复验时 macOS 会话已锁定；最终包的布局、矢量几何及关闭动作的范围由后台独立夹具验证，最终构建的 ⌘W 未完成实际桌面验证。
