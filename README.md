<p align="center"><img src="assets/mark.png" width="104" alt="GitBoard"></p>
<h1 align="center">GitBoard</h1>
<p align="center">A native macOS dashboard for Git repositories and worktrees, built with Rust and GPUI Kit.</p>

GitBoard 把多个仓库和工作树放在同一个看板里。即使主工作树是干净的，也能看见其他工作树里的冲突、未提交改动和上游差异。双击某一行，即可在常用 Git 客户端中打开对应目录。

> **版本说明**　Rust 版在本仓库的 `main` 分支维护。历史发布 [v1.0.0](https://github.com/onegaop/GitBoard/releases/tag/v1.0.0) 是 SwiftUI 版。请按下方步骤从源码构建新版。

## 在 Mac 上运行

已在 Apple Silicon Mac 上验证。需要 Xcode 命令行工具和 rustup。项目使用 [GPUI Kit 1.0](https://github.com/longbridge/gpui-kit)，通过 `rust-toolchain.toml` 指定 Rust 1.100.1。首次运行 Cargo 时，rustup 会按需下载对应工具链。

```sh
git clone https://github.com/onegaop/GitBoard.git
cd GitBoard
./scripts/bundle.sh
open "artifacts/GitBoard.app"
```

脚本默认生成调试包，使用本机 ad hoc 签名。运行 `./scripts/bundle.sh release` 可生成优化包。应用运行时调用系统 Git，无需 Node.js 或 Electron。

## 使用看板

- **整理仓库**　从 Finder 拖入目录或按 ⌘O 添加。设置里可导入 SourceTree 书签。拖动手柄排序，按 ⌘ 或 ⇧ 多选。拖到分组标题中间可移入该组，拖到边缘可调整前后顺序。排序时请先清除筛选并切回分组视图。
- **快速操作**　用 ⌘K 搜索命令，或右键点击仓库和工作树，复制路径、打开目录或刷新状态。远端获取仍需确认。
- **定位改动**　搜索仓库、别名、路径、分组或分支。展开工作树查看暂存、未暂存、未跟踪和冲突数量。在详情中查看本地分支、远端跟踪分支和最近提交。
- **打开目录**　可选 SourceTree、Fork、Tower、GitHub Desktop、Finder 或终端。支持自定义终端应用。
- **复制给 AI**　仓库和分组旁的机器人按钮可将工作树概况复制到剪贴板。内容包含本地路径和分支名，分享前请核对。
- **获取远端**　刷新本地只读取已有引用。可单独获取某个仓库、某个分组中可见的仓库或全部仓库。自动模式只在应用运行时每 15 分钟获取一次。获取不会合并分支。

| 快捷键 | 操作 |
| --- | --- |
| ⌘K / ⌘, | 打开命令面板 / 设置 |
| ⌘F / Esc | 搜索 / 关闭浮层或清除筛选 |
| ↑ ↓ / ← → | 选择 / 收展工作树 |
| 空格、回车或 ⌥⌘I | 切换详情 |
| ⌘C | 复制选中行的分支名 |
| ⌘R / ⌘⇧F | 刷新本地 / 获取选中仓库的远端引用 |

## 数据与工作树安全

从看板移除仓库只改变布局。**删除附属工作树会移除磁盘目录及其中的 Git 忽略项。** 确认前请核对清单。应用会再次检查工作树，不删除本地分支。失联登记仅在能确认启动数据卷上的目录不存在时清理。已保留的游离或失联提交可通过 `git for-each-ref refs/gitboard/recovery/` 查看。

首次使用建议先退出旧应用。若新配置尚不存在，GitBoard 会只读导入旧 SwiftUI 和 Electron 版的配置，包括已保存的自动获取偏好。首次修改后，布局与偏好独立保存在 `~/Library/Application Support/GitBoard Rust/board.json`。

- `cargo run --locked --bin gitboard -- --check-import` 只检查配置并输出汇总，不打开窗口或操作仓库。
- `cargo run --locked --bin gitboard -- --external` 只在独立扩展屏开窗，不请求前台焦点。

[功能与回归清单](docs/feature-parity.md) · [MIT 许可证](LICENSE)
