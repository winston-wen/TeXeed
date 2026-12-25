# 双端开发与发布

## 一个任务一个 PR

两台机器各自从最新的 `origin/main` 开始。下例在现有仓库旁创建 Mac 任务工作树，原工作区保持原状。

```sh
git status --short --branch
git fetch origin
git worktree add -b task/mac/tab-order ../texeed-mac-tab-order origin/main --no-track
cd ../texeed-mac-tab-order
```

按任务选择 `task/win/`、`task/mac/`、`task/shared/` 或 `task/prompts/`。改动验证并提交后，执行 `git push -u origin HEAD`。用 GitHub 或已登录的 GitHub CLI 开 PR。复核 PR 的目标、提交和变更范围后，给本任务开自动合并。

```sh
gh pr create --base main --fill
gh pr diff
gh pr merge --auto --merge --match-head-commit "$(git rev-parse HEAD)"
gh pr checks --watch
```

检查通过后核实 PR 已合并。若主线先合入了另一项任务，在自己的任务分支执行 `git fetch origin` 和 `git merge origin/main`。处理冲突、复测、普通推送，重新核对自动合并状态。远端已合并分支由 GitHub 清理。本地只清理已合并且没有遗留工作的任务分支和工作树。

## 必须通过的检查

`TeXeed CI` 检查 PR 与目标分支的试合并结果，按实际路径决定运行范围。重命名同时检查新旧路径。主线要求 `TeXeed required` 通过，选中的任意分组失败、取消或意外跳过都会阻止合并。手动运行检查双端。

| 改动 | 检查 |
| --- | --- |
| 仅 `windows/`、根目录 `scripts/`、`prototypes/`、`TeXeed.slnx` | Windows |
| 仅 `macos/` | macOS |
| 两端混改、`shared/`、`prompts/`、其他或无法归类 | Windows 和 macOS |

Windows 使用[开发指南](development.md)中的六组回归、编译后提示词指纹和发布包校验。macOS 使用 Apple Silicon 和 Xcode 27（Swift 6.4），从仓库根运行以下命令。先构建 Swift、Bridge 和 NativeAOT，验证签名、库加载、提示词指纹、本地模拟请求和 AppKit 交互，再生成 ZIP 和 SHA-256。

```sh
bash macos/scripts/ci-macos.sh
bash macos/scripts/package-macos.sh
```

CI 不安装程序。真机字体、TeX 环境、用户手势、性能和系统入口按对应平台规则另行验收。

## 独立发布

PR 和手动检查只生成 Actions 制品。需要发布时，先确认合入提交、版本、测试和本机验收，再从该提交创建并推送对应平台的新标签。标签触发对应平台的完整复建和验证。保留旧版 `v*` 标签，`feature/*` 不触发发布。

- `windows-vX.Y.Z` 发布 Windows x64 ZIP 和 SHA-256。带预发布后缀的版本标为预发布。
- `macos-vX.Y.Z` 生成临时签名、未公证的验证包和 SHA-256，标为预发布。[Mac 本机发布](../macos/docs/macos.md)负责正式签名、安装和程序坞入口。

只有标签发布任务有仓库内容写权限。更新发布规则时核对标签所指的提交和产物中的版本，重试前先检查已存在的 Release。
