# macOS AI 请求提示词

普通会话的所有 Responses 型连接使用与 Windows 同一份正文排版、标题、公式引用和练习控件提示词。仅当宿主发布项目写入能力时使用 Windows 现有的项目工作、项目辨认与精确编辑说明，不把 Windows 的 PowerShell 和命令权限条款发给 Mac。项目只读路径另明确限制。AGY 以 ACP 发送同一份 Markdown、标题和公式引用要求，仍是仅文字讨论，不附 Responses 表单控件、自动校对承诺、附件或项目工具。

## 实际请求验证

- 安装版构建 105 的签名桥运行同一个本地 Responses 请求捕获，缺失断言的十条，包含一级标题、无外壳标题、强调、数字、跨轮公式引用和表单。候选的 Responses 与 Magpie 本地实际请求包含每条，且当前无项目宿主时不发布项目工具。测试入口是 Mac tests `ai_prompt_bridge.py`。
- 实际环回工具分别通过「完全访问」「执行前询问」「只读」的协议和内容验证。源草稿 CAS、原文本备份、真实写入、保存、编译结果、项目外及符号链接拒绝均通过原有测试。
- 假 ACP 进程执行原生命令协议。直接验证 `session/prompt` 内容，保留已有引用、上游快照、草稿、队列、中止与重试。进程没有外部项目路径权限，即使提示中有显式引文。
- Git LF 源的 Windows 普通工作区和完整答复提示词逐字符等同，原特殊请求的旧 override 语义未更改。未安装或操作 Windows 原版，也未发实际联网模型请求。
- 浏览器原型自己从本地 `prompts.json` 读提示词，已有相同排版规则。`node prototypes/ai-chat-v02/preview.test.cjs` 通过，未改原型语义或持久化。

ChatGPT OAuth 服务入口固定。为了测试经实际 ChatGPT profile 发送，隔离的第二桥唯一额外修改是把固定资源地址改为测试进程收到的本机回环地址；不修改生产桥、不读取真实登录、不联网。`ai_prompt_bridge.py CHATGPT-LOOPBACK-BRIDGE --profile chatgpt` 在测试进程中提供受控地址和假令牌。完整产品补丁不含该端点替换。

隔离 ChatGPT profile 真实走该配置、Bearer 假令牌及原生桥的 HTTP 发送，回环捕获通过。未测试真实账号或比较不同模型的实际生成。
