# AI 阅读区的鼠标双键拖动

KUMA 上的 Windows 正式版 0.6.23（`f00d9546`）在原生 WPF 窗口中跑了 22 组鼠标输入。横跨正文、宽表、长行间公式和图片，测到两个按键顺序、两个松手顺序、限位反向移动和已有选区。原始测量的索引见 [KUMA 记录](kuma.json)。

Mac 原生探针把鼠标事件送入项目窗口的 AppKit 事件队列。宽表和长公式从同一位置向左、向上分别拖 64 和 40 点，对应横向偏移 64 点和正文纵向偏移 40 点。反向移动后偏移为 38 和 22 点。正文和图片只有纵向移动。探针同时记录了可见内容标杆，并用原生 TextKit 追踪验证先压左键时的交接。两次松键之间额外移动鼠标，视口保持在停手位置。公式和图片先按右键形成的选区保留，既有正文选区与未发送草稿也保留。双键释放不打开菜单或预览。[原生事件](native-events.json)

抓手延用两端相同的 32 点路径和 (16, 18) 热点。浏览器原型在可见表格中用浏览器鼠标输入验证两种按键顺序、表格横向与正文纵向分离、松键和回源资料。KUMA 的抓手由 WPF 指针查询确认。Mac 原生探针在锁定桌面执行，前台物理鼠标的手感仍待实测。

## 同机性能

Apple Silicon、macOS 27.2.1、Swift 6.4.2、相同桥接和 980×700 点窗口。预热后交替测量构建 174 和 175，各七次。七个手势的事件处理合计中位数为 19.37→19.45 ms，计入延迟布局与等待后的整批耗时为 991.39→984.74 ms。净活堆为 3.633→3.649 MB，末尾可见视图和控件均为 64 和 22。新路径只在鼠标按下后建立临时手势状态，抓手复用已有矢量路径，移动直接更新原有滚动区。旧版的原生选区与菜单以及新版在另一个视口位置触发的表格与公式布局均包含在样本中。[逐次数据](native-paired.json)

```sh
python3 tests/TeXeed.Mac.Tests/ai_reader_drag_native/run.py --pairs 7 --before 182fc958 \
  --bridge /path/to/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_reader_autoscroll_native/run.py \
  --fixture tests/performance-baselines/macos-reader-autoscroll-20261205/windows-2235abb-fixture.json \
  --bridge /path/to/TeXeed.Mac.Bridge --output artifacts/ai-reader-autoscroll
```
