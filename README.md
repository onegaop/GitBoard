# GitBoard

> 原生 macOS 多仓库 & 多工作树（Git Worktree）只读总览看板，**专为搭配 [Sourcetree](https://www.sourcetreeapp.com/) 使用而设计**。
>
> A lightweight, native macOS (SwiftUI + AppKit) read-only multi-repository & multi-worktree Git dashboard, **built to pair seamlessly with Sourcetree**.

---

## 为什么做 GitBoard？（搭配 Sourcetree 的最佳实践）

在同时维护十几个 Git 仓库、且大量使用 `git worktree`（例如多分支并行开发或 AI Agent 工作树）时，传统 Git 客户端的仓库列表很难一眼看清：

- 哪个仓库有冲突、未暂存、未跟踪改动？
- 主工作树干净，但**其他工作树**里是不是藏着未提交改动或失联目录？
- 本地分支和远端上游的领先 / 落后状态有多新？

**GitBoard 只做「总览与定位」，不做重型 Git 客户端；单仓的 diff、暂存、提交、合并交给 Sourcetree 完成：**

- **一键直达 Sourcetree**：双击任意仓库行、单个工作树行，或点击行尾 `↗` 按钮，直接用 Sourcetree 打开对应仓库或工作树。
- **一键导入 Sourcetree 分组**：支持从本机 Sourcetree 书签增量导入或覆盖同步已有分组与仓库，开箱即用。
- **严格只读、零副作用**：只读本地扫描（`git --no-optional-locks status` / `git worktree list`），不自动 Fetch，绝不执行 `checkout`、`pull`、`push`、`reset` 等写操作；远端同步仅在用户主动点击「获取远端」时执行只读 `git fetch`。

---

## 核心特性

- **原生轻量**：纯 Swift + SwiftUI + AppKit 编译为 macOS 原生二进制，零 Electron、低内存、启动即扫。
- **多工作树（Worktree）深度感知**：
  - 仓库总览行直接聚合提示「他树冲突 / 他树失联 / 他树改动 / 他树差异」，不会因为主工作树干净而误报整仓干净。
  - 点击展开后，**主工作树**以蓝色强调条和专属样式置顶区分，下方以树形引导线和状态色点清晰展示所有**其他工作树**。
  - 支持直接用 Sourcetree / 终端 / Finder 打开任意单个工作树；多工作树场景自动折叠多余的「干净工作树」；对目录失联的可清理工作树提供只读清理命令复制（`git worktree prune`）。
- **分组看板 & 自由拖拽排序**：
  - 支持「按分组」与「按状态」双视图切换。
  - 支持自由拖拽调整**分组顺序**、**组内仓库顺序**、**跨组移动**以及**拖出至顶层（未分组）**，并支持从 Finder 直接拖入本地目录添加仓库。
- **诚实的状态表达**：
  - 本地状态（冲突 / 已暂存 / 未暂存 / 未跟踪 / 干净）与远端差异（`↑ahead ↓behind` / 无上游 / 未获取 / 扫描失败 / 目录失联）分列展示。
  - 单仓超时或扫描失败不阻塞整板，保留上次成功结果并标明过期原因。
- **可折叠右侧详情面板（Inspector）**：
  - 按 `空格` 快速呼出，清晰区分「主工作树」「其他工作树」「本地分支（区分已检出与未检出）」「远端跟踪分支」，支持路径展开与一键复制。
- **完整键盘操作**：
  - `↑ / ↓` 选择仓库 · `空格` 开关右侧详情 · `→ / ←` 展开/收起工作树 · `回车 / 双击` 在 Sourcetree 中打开 · `⌘F` 搜索（支持搜仓库名、分组、路径和全部分支） · `⌘R` 刷新本地 · `⌘⇧F` 获取当前仓库远端。
- **自适应浅色 / 深色模式**：跟随系统外观，也支持在菜单栏手动切换。

---

## 环境要求

- macOS 14.0 (Sonoma) 或更高版本
- Swift 5.9+（Xcode 或 Xcode Command Line Tools）
- 推荐搭配安装 [Sourcetree](https://www.sourcetreeapp.com/)（未安装时仍可使用看板查看状态、在终端 / Finder 中打开）

---

## 本地构建与安装

```bash
git clone https://github.com/onegaop/GitBoard.git
cd GitBoard
./scripts/bundle_app.sh
```

构建脚本会自动完成：
1. 编译 Release 原生二进制（`swift build -c release`）
2. 按 Apple HIG 规范生成 `AppIcon.icns`
3. 打包并安装到 `/Applications/GitBoard.app`（ad-hoc 签名）

安装完成后直接从 Spotlight / Launchpad 启动 `GitBoard`，或命令行运行：

```bash
open -a GitBoard
```

---

## 配置文件位置

看板分组、排序与最近成功获取时间保存在本机：

```text
~/Library/Application Support/GitBoard/board.json
```

---

## 开源协议

[MIT License](./LICENSE)
