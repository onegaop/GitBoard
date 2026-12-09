import SwiftUI

struct InspectorView: View {
    @ObservedObject var store: BoardStore
    @State private var showFullMainPath = false
    @State private var expandedWorktreeFullPaths: Set<String> = []
    @State private var showCleanWorktrees = false
    @State private var showLocalBranches = false
    @State private var showRemoteBranches = false

    var body: some View {
        Group {
            if let repo = store.selectedRepo {
                content(repo)
                    .id(repo.id)
            } else {
                ContentUnavailableView("未选择仓库", systemImage: "sidebar.right",
                                       description: Text("在看板中选择一个仓库"))
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .onChange(of: store.selectedRepoID) { _, _ in
            showFullMainPath = false
            expandedWorktreeFullPaths.removeAll()
            showCleanWorktrees = false
            showLocalBranches = false
            showRemoteBranches = false
        }
    }

    private func content(_ repo: RepoEntry) -> some View {
        let status = store.statusFor(repo)
        let detail = store.details[repo.id]
        let treeListUnavailable = status.isUnreadable && status.lastCheckedAt == nil
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                repositoryHeader(repo, status: status)
                    .padding(.bottom, 18)

                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 6) {
                        Image(systemName: "house.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(StudioPalette.accent)
                        Text("主工作树")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(StudioPalette.accent)
                        Spacer(minLength: 0)
                        if !status.mainWorktree.lastCommitRelativeTime.isEmpty {
                            Text(status.mainWorktree.lastCommitRelativeTime)
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(StudioPalette.textMuted)
                        }
                    }
                    if status.isPendingInitialScan {
                        supporting("待检查")
                    } else if treeListUnavailable {
                        supporting(status.isMissing ? "目录失联，无法读取工作树" : "无法读取工作树")
                    } else {
                        worktreeFields(status.mainWorktree, fetched: status.lastFetchAt,
                                       stale: status.isStale || status.isMissing || status.scanError != nil)
                    }
                }
                .padding(11)
                .background(StudioPalette.accentTint.opacity(0.6))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(StudioPalette.accentBorder, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.vertical, 12)

                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("其他工作树", count: status.isPendingInitialScan || treeListUnavailable ? nil : status.linkedWorktrees.count)
                    if status.isPendingInitialScan || treeListUnavailable {
                        supporting(status.isPendingInitialScan ? "待检查" : "工作树列表不可用")
                    } else if status.linkedWorktrees.isEmpty {
                        supporting("无其他工作树")
                    } else {
                        otherTrees(repo: repo, status: status)
                    }
                }
                .padding(.vertical, 13)

                Divider()
                DisclosureGroup(isExpanded: $showLocalBranches) {
                    localBranches(detail, isLoading: store.loadingDetailRepoIDs.contains(repo.id))
                        .padding(.top, 9)
                } label: {
                    sectionTitle("本地分支", count: detail?.localBranches.count)
                }
                .padding(.vertical, 10)

                Divider()
                DisclosureGroup(isExpanded: $showRemoteBranches) {
                    remoteBranches(detail)
                        .padding(.top, 9)
                } label: {
                    sectionTitle("远端跟踪分支", count: detail?.remoteBranches.count)
                }
                .padding(.vertical, 10)
            }
            .padding(.horizontal, 17)
            .padding(.top, 19)
            .padding(.bottom, 12)
        }
    }

    private func repositoryHeader(_ repo: RepoEntry, status: RepoStatus) -> some View {
        let kind = repo.iconOverride ?? status.detectedKind
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: status.isMissing || status.isNotGitRepo ? "exclamationmark.triangle.fill" : kind.symbolName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(status.isMissing || status.isNotGitRepo ? StudioPalette.critical : StudioPalette.accent)
                    .frame(width: 28, height: 28)
                    .background(status.isMissing || status.isNotGitRepo ? StudioPalette.criticalTint : StudioPalette.accentTint)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(repo.name)
                        .font(.system(size: 17, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityAddTraits(.isHeader)
                    let subtitle = [store.groupName(for: repo), kind.displayName].compactMap { $0 }.joined(separator: " · ")
                    if !subtitle.isEmpty { supporting(subtitle) }
                }
                Spacer(minLength: 0)
                Menu {
                    Button("刷新本地状态") { Task { await store.refreshLocal(repo: repo, preserveOrder: true) } }
                        .disabled(status.isRefreshing)
                    Button(status.isFetching ? "获取中" : "获取远端") { Task { await store.fetch(repo: repo) } }
                        .disabled(status.isFetching || status.isMissing || status.isNotGitRepo)
                    Divider()
                    Button("在 Sourcetree 中打开") { store.openInSourceTree(path: repo.path) }.disabled(status.isMissing)
                    Button("在 \(store.activeTerminalDisplayName) 中打开") { store.openInTerminal(path: repo.path) }.disabled(status.isMissing)
                    Button("在 Finder 中显示") { store.openInFinder(path: repo.path) }.disabled(status.isMissing)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 13))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("仓库操作")
                .help("刷新本地、获取远端或在其他应用打开")
            }

            pathRow(fullPath: repo.path, expanded: showFullMainPath) {
                showFullMainPath.toggle()
            }

            VStack(alignment: .leading, spacing: 5) {
                field("最后检查") {
                    Text(status.lastCheckedAt.map { formatTime($0) } ?? "尚未检查")
                        .monospacedDigit()
                }
                field("成功获取") {
                    Text(status.lastFetchAt.map { formatTime($0) } ?? "时间未知")
                        .monospacedDigit()
                }
            }

            if status.isRefreshing || status.isFetching {
                Label(status.isFetching ? "正在获取远端引用" : "正在刷新本地状态", systemImage: "clock")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            if status.isStale {
                warning("结果已过期 · \(status.staleReason ?? "保留上次成功检查")")
            } else if let error = status.scanError {
                warning(error)
            }
        }
    }

    private func otherTrees(repo: RepoEntry, status: RepoStatus) -> some View {
        let noteworthy = status.linkedWorktrees.filter(\.needsAttention)
        let quiet = status.linkedWorktrees.filter { !$0.needsAttention }
        return WorktreeRemovalList(repoPath: repo.path, worktrees: status.linkedWorktrees,
                                   onRemoved: { Task { await store.refreshLocal(repo: repo, preserveOrder: true) } },
                                   onError: { store.showBanner($0, isError: true) }) { removal in
            VStack(alignment: .leading, spacing: 10) {
                removal.toolbar
                ForEach(noteworthy) { wt in
                    worktree(wt, fetched: status.lastFetchAt, stale: status.isStale,
                             removalControls: removal.row(wt))
                }
                if !quiet.isEmpty {
                    DisclosureGroup(isExpanded: $showCleanWorktrees) {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(quiet) { wt in
                                worktree(wt, fetched: status.lastFetchAt, stale: status.isStale,
                                         removalControls: removal.row(wt))
                            }
                        }
                        .padding(.top, 8)
                    } label: {
                        supporting(noteworthy.isEmpty ? "查看工作树" : "其余无已知异常（\(quiet.count)）")
                    }
                }
            }
        }
    }

    private func worktree(_ wt: WorktreeStatus, fetched: Date?, stale: Bool,
                          removalControls: AnyView? = nil) -> some View {
        let isUnusable = wt.isMissing || wt.isPrunable
        let dotColor: Color = (wt.hasConflict || isUnusable || wt.scanError != nil)
            ? StudioPalette.critical
            : (wt.hasLocalChanges ? StudioPalette.warning : (wt.hasRemoteDelta ? StudioPalette.accent : StudioPalette.textMuted.opacity(0.45)))

        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 6) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                Text(wt.displayName)
                    .font(.system(size: 12, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                if wt.isDetached && !isUnusable { supporting("HEAD 分离") }
                if wt.isLocked { supporting("已锁定") }
                if !wt.isDetached && !isUnusable && !stale && wt.scanError == nil {
                    if wt.upstream == nil {
                        supporting("未设置上游")
                    } else if wt.divergenceKnown && wt.ahead > 0 {
                        supporting("有待推送提交")
                    }
                }
                if !wt.lastCommitRelativeTime.isEmpty {
                    Text("· \(wt.lastCommitRelativeTime)")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 1)
                Menu {
                    Button("在 Sourcetree 中打开") { store.openInSourceTree(path: wt.path) }.disabled(isUnusable)
                    Button("在 \(store.activeTerminalDisplayName) 中打开") { store.openInTerminal(path: wt.path) }.disabled(isUnusable)
                    Button("在 Finder 中显示") { store.openInFinder(path: wt.path) }.disabled(isUnusable)
                } label: { Image(systemName: "ellipsis").font(.system(size: 11)) }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("工作树打开方式")
            }
            pathRow(fullPath: wt.path, expanded: expandedWorktreeFullPaths.contains(wt.path)) {
                if expandedWorktreeFullPaths.contains(wt.path) { expandedWorktreeFullPaths.remove(wt.path) }
                else { expandedWorktreeFullPaths.insert(wt.path) }
            }
            worktreeFields(wt, fetched: fetched, stale: stale)
            if let removalControls {
                removalControls.font(.system(size: 11, weight: .medium))
            }
        }
        .padding(.leading, 6)
    }

    private func worktreeFields(_ wt: WorktreeStatus, fetched: Date?, stale: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            field("分支") {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(wt.branch)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    if !wt.isMissing && wt.branch != "—" {
                        copy(wt.branch, label: "分支名")
                    }
                }
            }
            field(stale ? "上次本地" : "本地改动") {
                if wt.isMissing || wt.isPrunable {
                    warning("目录失联")
                } else if let error = wt.scanError {
                    warning("扫描失败").help(error)
                } else if wt.isBare {
                    supporting("无工作目录")
                } else if wt.localChangeTokens.isEmpty {
                    supporting("干净")
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(wt.localChangeTokens.enumerated()), id: \.offset) { i, token in
                            Text(token).monospacedDigit().foregroundStyle(wt.hasConflict && i == 0 ? Color.red : .primary)
                        }
                    }
                }
            }
            field("领先 / 落后") {
                if stale {
                    supporting("已过期，未核验")
                } else {
                    divergence(wt.remoteState(lastFetchAt: fetched))
                }
            }
            if let upstream = wt.upstream {
                field("上游") {
                    Text(upstream).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder private func divergence(_ state: RemoteSyncState) -> some View {
        switch state {
        case .inSync:
            Text("0 / 0").monospacedDigit().foregroundStyle(.secondary).help("与本地上游引用比较")
        case let .delta(ahead, behind):
            Text("↑\(ahead)  ↓\(behind)").monospacedDigit().fontWeight(.medium)
                .accessibilityLabel("领先 \(ahead)，落后 \(behind)")
                .help("与本地上游引用比较")
        case .noUpstream: supporting("无上游")
        case .neverFetched: supporting("未核验").help("无可验证的远端获取时间或无法比较本地上游引用")
        case .scanFailed: supporting("不可核验").help("工作树扫描失败")
        case .missing: supporting("不可核验").help("工作树目录失联")
        }
    }

    @ViewBuilder private func localBranches(_ detail: RepoDetailSnapshot?, isLoading: Bool) -> some View {
        if isLoading && detail == nil {
            Label("正在读取分支列表", systemImage: "clock").font(.system(size: 12)).foregroundStyle(.secondary)
        } else if let branches = detail?.localBranches, !branches.isEmpty {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(branches) { br in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(br.name)
                                .font(.system(size: 12, weight: br.isCheckedOut ? .medium : .regular))
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                            let check = br.isCurrentMain ? "主工作树" : br.isCheckedOut ? "已检出" : "未检出"
                            supporting(br.upstream.map { "\(check) · 上游 \($0)" } ?? check)
                        }
                        Spacer(minLength: 0)
                        copy(br.name, label: "分支名")
                    }
                }
            }
        } else {
            supporting(detail?.error ?? (detail == nil ? "尚未读取本地分支" : "无本地分支"))
        }
    }

    @ViewBuilder private func remoteBranches(_ detail: RepoDetailSnapshot?) -> some View {
        if let remotes = detail?.remoteBranches, !remotes.isEmpty {
            LazyVStack(alignment: .leading, spacing: 7) {
                ForEach(remotes, id: \.self) { remote in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(remote).font(.system(size: 12))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        Spacer(minLength: 0)
                        copy(remote, label: "远端分支名")
                    }
                }
            }
        } else {
            supporting(detail?.error ?? (detail == nil ? "尚未读取远端跟踪分支" : "无远端跟踪分支"))
        }
    }

    private func sectionTitle(_ title: String, count: Int? = nil) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 12, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
            if let count { supporting("\(count)").monospacedDigit() }
        }
    }

    private func field<Value: View>(_ name: String, @ViewBuilder value: () -> Value) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text(name)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 74, alignment: .leading)
            value().font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func pathRow(fullPath: String, expanded: Bool, toggle: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Button(action: toggle) {
                Text(expanded ? fullPath : PathDisplay.shortened(fullPath))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.plain)
            .help(expanded ? "收起完整路径" : "显示完整路径：\(fullPath)")
            Spacer(minLength: 0)
            copy(fullPath, label: "完整路径")
        }
    }

    private func copy(_ value: String, label: String) -> some View {
        Button {
            store.copyText(value, label: label)
        } label: {
            Image(systemName: "doc.on.doc").font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .accessibilityLabel("复制\(label)")
        .help("复制\(label)")
    }

    private func supporting(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.system(size: 12))
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func formatTime(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return date.formatted(.dateTime.hour().minute()) }
        return date.formatted(.dateTime.month().day().hour().minute())
    }
}
