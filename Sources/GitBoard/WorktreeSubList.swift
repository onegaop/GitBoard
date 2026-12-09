import AppKit
import SwiftUI

/// Inline expanded worktree drawer beneath a repository row.
/// Highlights the Main Worktree prominently, separates Other Worktrees with a subtle section rail,
/// provides a clean tree guide + status dots, smartly collapses clean worktrees when numerous,
/// and supports opening any individual worktree directly in Sourcetree.
struct WorktreeExpandedSection: View {
    let repo: RepoEntry
    let status: RepoStatus
    let store: BoardStore

    @State private var showCleanLinked = false
    @State private var isCleanToggleHovered = false

    private var sortedLinked: [WorktreeStatus] {
        status.linkedWorktrees.sorted { a, b in
            let pa = worktreePriority(a)
            let pb = worktreePriority(b)
            if pa != pb { return pa < pb }
            return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
        }
    }

    private var noteworthyLinked: [WorktreeStatus] {
        sortedLinked.filter(\.needsAttention)
    }

    private var cleanLinked: [WorktreeStatus] {
        sortedLinked.filter { !$0.needsAttention }
    }

    private var shouldFoldClean: Bool {
        !noteworthyLinked.isEmpty && cleanLinked.count >= 2
    }

    private var visibleLinked: [WorktreeStatus] {
        if shouldFoldClean && !showCleanLinked {
            return noteworthyLinked
        }
        return sortedLinked
    }

    var body: some View {
        VStack(spacing: 0) {
            // 1. Prominent Main Worktree row
            WorktreeCardSubRow(
                wt: status.mainWorktree,
                lastFetchAt: status.lastFetchAt,
                isFirstLinked: false,
                isLastLinked: false,
                showTopBorder: false,
                onOpenSourceTree: { store.openInSourceTree(path: status.mainWorktree.path) },
                onOpenFinder: { store.openInFinder(path: status.mainWorktree.path) },
                onOpenTerminal: { store.openInTerminal(path: status.mainWorktree.path) },
                onCopyBranch: { store.copyText(status.mainWorktree.branch, label: "分支名") },
                onCopyPath: { store.copyText(status.mainWorktree.path, label: "主工作树路径") },
                onCopyPruneCommand: { copyPruneCommand() }
            )

            // 2. Other Worktrees section (separated clearly from Main Worktree)
            if !sortedLinked.isEmpty {
                otherWorktreesDividerHeader

                ForEach(Array(visibleLinked.enumerated()), id: \.element.id) { idx, wt in
                    let isLast = idx == visibleLinked.count - 1 && !shouldFoldClean
                    WorktreeCardSubRow(
                        wt: wt,
                        lastFetchAt: status.lastFetchAt,
                        isFirstLinked: idx == 0,
                        isLastLinked: isLast,
                        showTopBorder: idx > 0,
                        onOpenSourceTree: { store.openInSourceTree(path: wt.path) },
                        onOpenFinder: { store.openInFinder(path: wt.path) },
                        onOpenTerminal: { store.openInTerminal(path: wt.path) },
                        onCopyBranch: { store.copyText(wt.branch, label: "分支名") },
                        onCopyPath: { store.copyText(wt.path, label: "工作树路径") },
                        onCopyPruneCommand: { copyPruneCommand() }
                    )
                }

                if shouldFoldClean {
                    cleanFoldToggleRow
                }
            }
        }
        .background(StudioPalette.surfaceSubRow)
        .overlay(alignment: .top) {
            Rectangle().fill(StudioPalette.hairline).frame(height: 1)
        }
    }

    private var otherWorktreesDividerHeader: some View {
        let abnormalCount = noteworthyLinked.count
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Spacer().frame(width: 36)

            Text("其他工作树 · \(sortedLinked.count)")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(StudioPalette.textSecondary)

            if abnormalCount > 0 {
                Text("· \(abnormalCount) 需关注")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(
                        sortedLinked.contains(where: { $0.hasConflict || $0.isUnreadable })
                            ? StudioPalette.critical
                            : StudioPalette.warning
                    )
            } else {
                Text("· 全部干净")
                    .font(.system(size: 11))
                    .foregroundStyle(StudioPalette.textMuted)
            }

            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.top, 7)
        .padding(.bottom, 4)
        .background(StudioPalette.surfaceSubRow)
        .overlay(alignment: .top) {
            Rectangle().fill(StudioPalette.hairline).frame(height: 1)
        }
    }

    private var cleanFoldToggleRow: some View {
        Button {
            withAnimation(.easeOut(duration: 0.16)) {
                showCleanLinked.toggle()
            }
        } label: {
            HStack(spacing: 8) {
                Spacer().frame(width: 34)

                Circle()
                    .stroke(StudioPalette.textMuted, lineWidth: 1.2)
                    .background(Circle().fill(isCleanToggleHovered ? StudioPalette.surfaceHover : StudioPalette.surfaceSubRow))
                    .frame(width: 6, height: 6)
                    .frame(width: 14)

                Image(systemName: showCleanLinked ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(StudioPalette.textMuted)
                    .frame(width: 10)

                Text(showCleanLinked ? "收起 \(cleanLinked.count) 个干净工作树" : "其余 \(cleanLinked.count) 个干净工作树")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(StudioPalette.textSecondary)

                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 28)
            .background {
                ZStack(alignment: .leading) {
                    isCleanToggleHovered ? StudioPalette.surfaceHover : StudioPalette.surfaceSubRow
                    VStack(spacing: 0) {
                        Rectangle().fill(StudioPalette.border).frame(width: 1)
                        Rectangle().fill(Color.clear).frame(width: 1)
                    }
                    .padding(.leading, 62.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) { isCleanToggleHovered = hovering }
        }
        .overlay(alignment: .top) {
            Rectangle().fill(StudioPalette.hairline).frame(height: 1).padding(.leading, 72).padding(.trailing, 14)
        }
    }

    private func worktreePriority(_ wt: WorktreeStatus) -> Int {
        if wt.hasConflict { return 0 }
        if wt.isUnreadable { return 1 }
        if wt.hasLocalChanges { return 2 }
        if wt.hasRemoteDelta { return 3 }
        return 4
    }

    private func copyPruneCommand() {
        let escaped = repo.path.replacingOccurrences(of: "'", with: "'\\''")
        let cmd = "git -C '\(escaped)' worktree prune"
        store.copyText(cmd, label: "工作树清理命令")
    }
}

// MARK: - Individual Worktree Sub-Row (Main Highlight + Linked Tree Rail + Zero-Jitter Hover Dock)

private struct WorktreeCardSubRow: View {
    let wt: WorktreeStatus
    let lastFetchAt: Date?
    let isFirstLinked: Bool
    let isLastLinked: Bool
    let showTopBorder: Bool
    let onOpenSourceTree: () -> Void
    let onOpenFinder: () -> Void
    let onOpenTerminal: () -> Void
    let onCopyBranch: () -> Void
    let onCopyPath: () -> Void
    let onCopyPruneCommand: () -> Void

    @State private var isHovered = false
    @State private var branchCopied = false

    private var rowBg: Color {
        if wt.isMain {
            return isHovered ? StudioPalette.accentTint : StudioPalette.accentTint.opacity(0.55)
        }
        return isHovered ? StudioPalette.surfaceHover : StudioPalette.surfaceSubRow
    }

    private var statusDotColor: Color {
        if wt.hasConflict || wt.isMissing || wt.isPrunable || wt.scanError != nil {
            return StudioPalette.critical
        }
        if wt.hasLocalChanges {
            return StudioPalette.warning
        }
        if wt.hasRemoteDelta {
            return StudioPalette.accent
        }
        return StudioPalette.textMuted.opacity(0.45)
    }

    private var isUnusable: Bool {
        wt.isMissing || wt.isPrunable
    }

    var body: some View {
        VStack(spacing: 0) {
            if showTopBorder {
                Rectangle()
                    .fill(StudioPalette.hairline)
                    .frame(height: 1)
                    .padding(.leading, 72)
                    .padding(.trailing, 14)
            }

            HStack(spacing: 12) {
                leftAndMiddleContent
                rightAlignedZones
            }
            .padding(.horizontal, 14)
            .padding(.vertical, wt.isMain ? 8.5 : 6.5)
            .background {
                ZStack(alignment: .leading) {
                    rowBg
                    if !wt.isMain {
                        VStack(spacing: 0) {
                            Rectangle()
                                .fill(isFirstLinked ? Color.clear : StudioPalette.border)
                                .frame(width: 1)
                            Rectangle()
                                .fill(isLastLinked ? Color.clear : StudioPalette.border)
                                .frame(width: 1)
                        }
                        .padding(.leading, 62.5)
                    }
                }
            }
            .overlay(alignment: .leading) {
                if wt.isMain {
                    Rectangle()
                        .fill(StudioPalette.accent)
                        .frame(width: 2.5)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                if !isUnusable { onOpenSourceTree() }
            }
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.14)) { isHovered = hovering }
            }
            .contextMenu {
                worktreeContextMenu
            }
        }
    }

    // MARK: - Left Anchor + Identity + Zero-Jitter Hover Dock

    private var leftAndMiddleContent: some View {
        ZStack(alignment: .trailing) {
            HStack(alignment: .center, spacing: 8) {
                Spacer().frame(width: 34)

                leadingAnchor

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(wt.isMain ? "主工作树" : wt.displayName)
                        .font(.system(size: wt.isMain ? 12.5 : 12, weight: wt.isMain ? .semibold : (wt.needsAttention ? .semibold : .medium)))
                        .foregroundStyle(
                            isUnusable
                                ? StudioPalette.textMuted
                                : (wt.isMain || wt.needsAttention ? StudioPalette.textPrimary : StudioPalette.textSecondary)
                        )
                        .lineLimit(1)

                    Button(action: onCopyPath) {
                        Text(PathDisplay.shortened(wt.path))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(StudioPalette.textMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .buttonStyle(.plain)
                    .help(pathTooltip)

                    if !wt.lastCommitRelativeTime.isEmpty {
                        Text("· \(wt.lastCommitRelativeTime)")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(StudioPalette.textMuted.opacity(0.85))
                            .fixedSize()
                            .help(wt.lastCommitSubject.isEmpty ? wt.lastCommitRelativeTime : "最近提交：\(wt.lastCommitSubject)")
                    }

                    if wt.isDetached && !isUnusable {
                        microTag("HEAD 分离", fg: StudioPalette.textSecondary, bg: StudioPalette.surfaceHeader)
                    }

                    if wt.isLocked {
                        microTag("已锁定", fg: StudioPalette.warning, bg: StudioPalette.warningTint)
                    }
                }
                .layoutPriority(0)

                Spacer(minLength: 8)
            }

            if isHovered {
                hoverActionsDock
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var leadingAnchor: some View {
        if wt.isMain {
            Image(systemName: "house.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(StudioPalette.accent)
                .frame(width: 14)
        } else {
            Circle()
                .fill(statusDotColor)
                .frame(width: 6.5, height: 6.5)
                .overlay(Circle().stroke(rowBg, lineWidth: 1.5))
                .frame(width: 14)
        }
    }

    private func microTag(_ title: String, fg: Color, bg: Color) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(fg)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(bg)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(StudioPalette.border, lineWidth: 0.7))
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .fixedSize()
    }

    private var pathTooltip: String {
        if wt.lastCommitSubject.isEmpty {
            return "点击复制完整路径：\(wt.path)"
        }
        return "最近提交：\(wt.lastCommitSubject)\n点击复制完整路径：\(wt.path)"
    }

    private var hoverActionsDock: some View {
        HStack(spacing: 4) {
            if !isUnusable {
                microIconButton("arrow.up.right.square", help: "在 Sourcetree 中打开该工作树", action: onOpenSourceTree)
                microIconButton("terminal", help: "在终端中打开该工作树", action: onOpenTerminal)
                microIconButton("folder", help: "在 Finder 中显示该工作树", action: onOpenFinder)
            } else {
                microIconButton("terminal.fill", help: "复制清理命令 (git worktree prune)", action: onCopyPruneCommand)
            }
            microIconButton("doc.on.doc", help: "复制工作树完整路径", action: onCopyPath)
        }
        .padding(.leading, 20)
        .padding(.vertical, 1)
        .background(
            LinearGradient(
                stops: [
                    .init(color: rowBg.opacity(0), location: 0),
                    .init(color: rowBg.opacity(0.96), location: 0.25),
                    .init(color: rowBg, location: 1)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        )
    }

    private func microIconButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(StudioPalette.textSecondary)
                .frame(width: 22, height: 22)
                .background(StudioPalette.surface)
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(StudioPalette.border, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - Right 3-Zone Alignment (Exact Pixel Match with RepoBoardRow)

    private var rightAlignedZones: some View {
        HStack(spacing: 12) {
            worktreeLocalZone
                .frame(minWidth: 165, alignment: .trailing)

            worktreeRemoteZone
                .frame(width: 66, alignment: .trailing)

            HStack(spacing: 6) {
                branchPillButton
                    .frame(width: 268, alignment: .trailing)

                Button(action: onOpenSourceTree) {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(
                            isUnusable
                                ? StudioPalette.textMuted.opacity(0.3)
                                : (isHovered ? StudioPalette.accent : StudioPalette.textMuted)
                        )
                        .frame(width: 24, height: 24)
                        .background(isHovered && !isUnusable ? StudioPalette.accentTint : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isUnusable)
                .help(isUnusable ? "目录已失联，无法打开" : "在 Sourcetree 中打开该工作树（也可双击该行）")
                .accessibilityLabel("在 Sourcetree 中打开 \(wt.displayName)")
            }
        }
        .layoutPriority(1)
    }

    private var branchPillButton: some View {
        let isHighlighted = wt.isMain && !isUnusable
        let fg: Color = branchCopied
            ? StudioPalette.success
            : (isHighlighted ? StudioPalette.accent : StudioPalette.textSecondary)
        let bg: Color = branchCopied
            ? StudioPalette.success.opacity(0.10)
            : (isHighlighted ? StudioPalette.surface : StudioPalette.surface)
        let border: Color = branchCopied
            ? StudioPalette.success.opacity(0.35)
            : (isHighlighted ? StudioPalette.accentBorder : StudioPalette.border)

        return Button {
            onCopyBranch()
            branchCopied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { branchCopied = false }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: branchCopied ? "checkmark" : "arrow.triangle.branch")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(branchCopied ? StudioPalette.success : (isHighlighted ? StudioPalette.accent : StudioPalette.textMuted))
                Text(wt.branch)
                    .font(.system(size: 11.5, weight: wt.isMain ? .medium : .regular, design: .monospaced))
                    .foregroundStyle(fg)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(bg)
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(border, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("点击复制分支名「\(wt.branch)」")
    }

    @ViewBuilder
    private var worktreeLocalZone: some View {
        if isUnusable {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .semibold))
                Text("目录失联")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(StudioPalette.critical)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(StudioPalette.criticalTint)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .help("该工作树目录已不存在（Git 仍保留记录），可右键复制 git worktree prune 清理命令")
        } else if let err = wt.scanError {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .font(.system(size: 10, weight: .semibold))
                Text("扫描失败")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(StudioPalette.critical)
            .help(err)
        } else if !wt.hasLocalChanges {
            Text("干净")
                .font(.system(size: 11.5))
                .foregroundStyle(StudioPalette.textMuted)
        } else {
            Text(wt.localChangeTokens.joined(separator: " · "))
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(wt.hasConflict ? StudioPalette.critical : StudioPalette.warning)
        }
    }

    @ViewBuilder
    private var worktreeRemoteZone: some View {
        switch wt.remoteState(lastFetchAt: lastFetchAt) {
        case .inSync:
            Text("0 / 0").font(.system(size: 11.5).monospacedDigit()).foregroundStyle(StudioPalette.textMuted)
        case .delta(let ahead, let behind):
            HStack(spacing: 4) {
                if ahead > 0 { Text("↑\(ahead)").foregroundStyle(StudioPalette.accent) }
                if behind > 0 { Text("↓\(behind)").foregroundStyle(StudioPalette.warning) }
            }
            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
        case .noUpstream:
            Text("无上游").font(.system(size: 11.5)).foregroundStyle(StudioPalette.textSecondary)
        case .neverFetched:
            Text("未获取").font(.system(size: 11.5)).foregroundStyle(StudioPalette.textSecondary)
        case .scanFailed, .missing:
            Text("—").font(.system(size: 11.5)).foregroundStyle(StudioPalette.textMuted)
        }
    }

    @ViewBuilder
    private var worktreeContextMenu: some View {
        Button("在 Sourcetree 中打开", action: onOpenSourceTree).disabled(isUnusable)
        Button("在终端中打开", action: onOpenTerminal).disabled(isUnusable)
        Button("在 Finder 中显示", action: onOpenFinder).disabled(isUnusable)
        Divider()
        Button("复制分支名", action: onCopyBranch)
        Button("复制完整路径", action: onCopyPath)
        if isUnusable {
            Divider()
            Button("复制清理命令 (git worktree prune)", action: onCopyPruneCommand)
        }
    }
}
