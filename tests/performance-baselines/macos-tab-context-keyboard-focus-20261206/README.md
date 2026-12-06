# 标签菜单打开时的键盘焦点

Windows 原版右栏显示 `paper.tex`，右键点后台的 `chapter.tex`。按下时右栏获得逻辑焦点，左右栏各自显示的文件保持原样。松手打开菜单时，如果键盘焦点一直停在左栏的源码编辑器，关闭命令回到左栏。此前键盘在右源码、AI 设置名称框或独立 PDF 时，关闭命令留在被点栏。测试记录了实际同一键盘元素和四项菜单。外点传到了主窗口，但隔离窗口的菜单使用 WPF 备用关闭路径收起。没有外点的一轮收起后用 Ctrl+F4 关闭了左栏的 `main.tex`。 [四种 Windows 起点](https://github.com/winston-wen/TeXeed/actions/runs/47616260052/job/145976954054) · [原方向键盘关闭](https://github.com/winston-wen/TeXeed/actions/runs/47610593854/job/145959125679)

Mac 使用两篇实际编译的 TeX 文稿，两端关闭实时预览以检查未保存草稿。左栏键盘在源码编辑器时，右键或 Control 点按右栏或独立预览栏的后台标签，核对按下、菜单开始跟踪及菜单收起后的实际焦点。另让设置按钮取得键盘焦点，检查菜单继续作用于所点栏并且不抢键盘。夹具通过 AppKit 备用路径取消菜单，再发出 ⌘W，核对实际关闭的标签与源码草稿，并执行一次菜单的「关闭右侧标签」验证菜单范围。预热一对后，七对功能检查全部通过。计时排除发生外部应用焦点变化的一对。 [配对样本](appkit.json)

```sh
python3 tests/TeXeed.Mac.Tests/tab_drag_native/run_focus.py \
  --app /绝对路径/TeXeed.app --previous a6620d6 --previous-context-keeps-grid \
  --tab-context-focus --rounds 7
```
