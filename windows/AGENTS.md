# Windows 开发

- Windows 应用和测试分别在本目录的 `src/` 和 `tests/`，解决方案和兼容脚本入口在仓库根目录。构建、验收及发布命令从仓库根目录运行。
- Windows 专用的会话存储、界面和布局实现保留在本目录。共用代码由项目引用 `../shared/`，内置提示词见 `../prompts/`。编辑 Windows 原型使用根目录的 `prototypes/ai-chat-v02`。
