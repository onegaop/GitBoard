import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Architectural Palette (WCAG AA Contrast, One Deliberate Cobalt Accent, Semantic Status Only)

enum StudioPalette {
    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> NSColor {
        NSColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
    }

    static let canvas = adaptive(light: rgb(244, 245, 248), dark: rgb(18, 20, 26))
    static let surface = adaptive(light: rgb(255, 255, 255), dark: rgb(26, 29, 37))
    static let surfaceHeader = adaptive(light: rgb(248, 249, 251), dark: rgb(31, 35, 45))
    static let surfaceSubRow = adaptive(light: rgb(250, 251, 253), dark: rgb(22, 25, 32))
    static let surfaceHover = adaptive(light: rgb(243, 246, 252), dark: rgb(35, 40, 52))
    static let surfaceSelected = adaptive(light: rgb(235, 242, 255), dark: rgb(34, 48, 76))
    static let border = adaptive(light: rgb(15, 23, 42, 0.10), dark: rgb(255, 255, 255, 0.09))
    static let hairline = adaptive(light: rgb(15, 23, 42, 0.07), dark: rgb(255, 255, 255, 0.07))

    // WCAG AA legible text hierarchy
    static let textPrimary = adaptive(light: rgb(15, 23, 42), dark: rgb(241, 245, 249))
    static let textSecondary = adaptive(light: rgb(71, 85, 105), dark: rgb(163, 174, 194))
    static let textMuted = adaptive(light: rgb(100, 116, 139), dark: rgb(125, 137, 158))

    // One deliberate cobalt accent
    static let accent = adaptive(light: rgb(37, 99, 235), dark: rgb(96, 165, 250))
    static let accentTint = adaptive(light: rgb(239, 246, 255), dark: rgb(37, 99, 235, 0.18))
    static let accentBorder = adaptive(light: rgb(37, 99, 235, 0.24), dark: rgb(96, 165, 250, 0.30))

    // Semantic status only
    static let critical = adaptive(light: rgb(185, 28, 28), dark: rgb(248, 113, 113))
    static let criticalTint = adaptive(light: rgb(254, 242, 242), dark: rgb(220, 38, 38, 0.18))
    static let warning = adaptive(light: rgb(180, 83, 9), dark: rgb(251, 191, 36))
    static let warningTint = adaptive(light: rgb(255, 251, 235), dark: rgb(217, 119, 6, 0.18))
    static let success = adaptive(light: rgb(21, 128, 61), dark: rgb(74, 222, 128))
}

// MARK: - Main Board View (First-Edition Grouped Card Architecture + Gemini Frontend Design Discipline)

struct BoardView: View {
    @ObservedObject var store: BoardStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showingNewGroupSheet = false
    @State private var newGroupName = ""
    @State private var renamingGroup: RepoGroup? = nil
    @State private var renameGroupText = ""
    @State private var renamingRepo: RepoEntry? = nil
    @State private var renameRepoText = ""
    @State private var isDropTargeted = false
    @State private var showingShortcutsPopover = false
    @FocusState private var searchFocused: Bool

    private var uiAnim: Animation {
        reduceMotion ? .linear(duration: 0.01) : .easeOut(duration: 0.16)
    }

    var body: some View {
        mainWithKeyboard
            .alert("确认获取全部仓库远端？", isPresented: $store.confirmFetchAll) {
                Button("取消", role: .cancel) {}
                Button("获取全部 (\(store.totalRepoCount))") {
                    Task { await store.fetchAll() }
                }
            } message: {
                Text("将并发执行只读获取（git fetch），仅更新远端引用，不修改本地工作区或分支。")
            }
            .sheet(isPresented: $showingNewGroupSheet) {
                NamePromptSheet(
                    title: "新建分组",
                    placeholder: "例如：移动端 / 前端项目",
                    text: $newGroupName,
                    confirmTitle: "创建"
                ) {
                    store.addGroup(name: newGroupName)
                    newGroupName = ""
                    showingNewGroupSheet = false
                } onCancel: {
                    newGroupName = ""
                    showingNewGroupSheet = false
                }
            }
            .sheet(item: $renamingGroup) { group in
                NamePromptSheet(
                    title: "重命名分组",
                    placeholder: "分组名称",
                    text: $renameGroupText,
                    confirmTitle: "保存"
                ) {
                    store.renameGroup(group.id, to: renameGroupText)
                    renamingGroup = nil
                } onCancel: {
                    renamingGroup = nil
                }
            }
            .sheet(item: $renamingRepo) { repo in
                NamePromptSheet(
                    title: "重命名仓库显示名",
                    placeholder: "仓库显示名",
                    text: $renameRepoText,
                    confirmTitle: "保存"
                ) {
                    store.renameRepo(repo.id, to: renameRepoText)
                    renamingRepo = nil
                } onCancel: {
                    renamingRepo = nil
                }
            }
    }

    private var mainWithToolbar: some View {
        VStack(spacing: 0) {
            filterAndSearchBar
            Rectangle().fill(StudioPalette.hairline).frame(height: 1)
            boardScrollContent
            Rectangle().fill(StudioPalette.hairline).frame(height: 1)
            bottomStatusBar
        }
        .background(StudioPalette.canvas)
        .navigationTitle("GitBoard")
        .navigationSubtitle("\(store.totalRepoCount) 个仓库 · \(store.needsAttentionCount) 需处理")
        .inspector(isPresented: $store.showInspector) {
            InspectorView(store: store)
                .inspectorColumnWidth(min: 300, ideal: 345, max: 420)
        }
        .toolbar {
            boardToolbarItems
        }
    }

    @ToolbarContentBuilder
    private var boardToolbarItems: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            ToolbarControlCluster(
                store: store,
                onNewGroup: {
                    newGroupName = ""
                    showingNewGroupSheet = true
                }
            )
        }
    }

    private var mainWithKeyboard: some View {
        mainWithToolbar
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(StudioPalette.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .background(StudioPalette.accent.opacity(0.05))
                        .overlay {
                            VStack(spacing: 8) {
                                Image(systemName: "folder.badge.plus")
                                    .font(.system(size: 28, weight: .semibold))
                                    .foregroundStyle(StudioPalette.accent)
                                Text("松开以添加到多仓看板")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            .padding(20)
                            .background(.regularMaterial)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .padding(12)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers: providers, toGroup: nil)
            }
            .onChange(of: store.focusSearchTrigger) { _, _ in
                searchFocused = true
            }
            .onKeyPress(.upArrow) {
                guard !searchFocused else { return .ignored }
                store.selectRelative(-1)
                return .handled
            }
            .onKeyPress(.downArrow) {
                guard !searchFocused else { return .ignored }
                store.selectRelative(1)
                return .handled
            }
            .onKeyPress(.space) {
                guard !searchFocused else { return .ignored }
                store.toggleInspectorForSelection()
                return .handled
            }
            .onKeyPress(.rightArrow) {
                guard !searchFocused, let id = store.selectedRepoID else { return .ignored }
                store.setWorktreesExpanded(id, expanded: true)
                return .handled
            }
            .onKeyPress(.leftArrow) {
                guard !searchFocused, let id = store.selectedRepoID else { return .ignored }
                store.setWorktreesExpanded(id, expanded: false)
                return .handled
            }
            .onKeyPress(.return) {
                guard !searchFocused, let repo = store.selectedRepo else { return .ignored }
                store.openInSourceTree(path: repo.path)
                return .handled
            }
            .onKeyPress(.escape) {
                if store.hasActiveFilter {
                    store.clearFilters()
                    return .handled
                }
                if searchFocused {
                    searchFocused = false
                    return .handled
                }
                return .ignored
            }
    }

    // MARK: - 1. Connected Segmented Filter Tabs + Clean Search Bar (Zero Capsule-in-Capsule Clutter)

    private var filterAndSearchBar: some View {
        HStack(spacing: 12) {
            // Connected architectural segmented filter control
            HStack(spacing: 2) {
                filterTab(title: "全部", filter: nil, count: store.totalRepoCount, statusColor: StudioPalette.textPrimary)
                filterTab(title: "冲突/失联", filter: .critical, count: store.criticalRepoCount, statusColor: StudioPalette.critical)
                filterTab(title: "本地改动", filter: .localChanges, count: store.localChangesRepoCount, statusColor: StudioPalette.warning)
                filterTab(title: "远端差异", filter: .remoteDelta, count: store.remoteDeltaRepoCount, statusColor: StudioPalette.accent)
                filterTab(title: "干净", filter: .clean, count: store.cleanRepoCount, statusColor: StudioPalette.textMuted)
            }
            .padding(2)
            .background(StudioPalette.canvas)
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(StudioPalette.border, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            // Clean search input
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(searchFocused ? StudioPalette.accent : StudioPalette.textMuted)
                TextField("过滤仓库、分组、路径或分支… (⌘F)", text: $store.searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($searchFocused)
                if !store.searchText.isEmpty {
                    Button {
                        store.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(StudioPalette.textMuted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .frame(minWidth: 200, maxWidth: .infinity)
            .background(StudioPalette.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(searchFocused ? StudioPalette.accent : StudioPalette.border, lineWidth: searchFocused ? 1.4 : 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            if store.hasActiveFilter {
                Button("清除筛选") {
                    store.clearFilters()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if store.groupingMode == .byStatus && store.hasPendingReorder {
                Button("应用最新排序") {
                    store.recomputeOrder()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("后台刷新发现状态变化，为防跳行保留了当前顺序")
            }

            if store.groupingMode == .byGroup && !store.config.groups.isEmpty {
                Button {
                    withAnimation(uiAnim) {
                        store.setAllGroupsExpanded(!store.allGroupsExpanded)
                    }
                } label: {
                    Image(systemName: store.allGroupsExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(store.allGroupsExpanded ? "折叠全部分组" : "展开全部分组")
                .accessibilityLabel(store.allGroupsExpanded ? "折叠全部分组" : "展开全部分组")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(StudioPalette.surfaceHeader)
    }

    private func filterTab(title: String, filter: StatusQuickFilter?, count: Int, statusColor: Color) -> some View {
        let active = store.statusQuickFilter == filter
        let countColor: Color = active ? statusColor : (count > 0 ? statusColor.opacity(0.85) : StudioPalette.textMuted)

        return Button {
            withAnimation(uiAnim) {
                store.statusQuickFilter = filter
            }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? StudioPalette.textPrimary : StudioPalette.textSecondary)
                Text("\(count)")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(countColor)
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(active ? StudioPalette.surface : Color.clear)
                    .shadow(color: active ? Color.black.opacity(0.06) : .clear, radius: 1.5, y: 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 2. Grouped Cards Canvas

    private var boardScrollContent: some View {
        Group {
            if store.allRepos.isEmpty {
                emptyStateView
            } else if store.tableSections.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 26))
                        .foregroundStyle(StudioPalette.textMuted)
                    Text("当前筛选条件下没有匹配的仓库")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(StudioPalette.textPrimary)
                    Button("清除筛选") {
                        store.clearFilters()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(StudioPalette.accent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            if store.groupingMode == .byGroup {
                                groupedCardsContent
                            } else {
                                statusSectionCardsContent
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                    }
                    .onChange(of: store.selectedRepoID) { _, newID in
                        if let newID {
                            withAnimation(uiAnim) {
                                // Reveal off-screen keyboard selection without recentering a visible row.
                                proxy.scrollTo(newID)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var groupedCardsContent: some View {
        let visibleIDs = Set(store.displayedRepos.map(\.id))

        let items = store.config.rootItems
        let groups = Dictionary(uniqueKeysWithValues: store.config.groups.map { ($0.id, $0) })
        let ungrouped = Dictionary(uniqueKeysWithValues: store.config.ungroupedRepos.map { ($0.id, $0) })

        ForEach(Array(items.enumerated()), id: \.element) { index, item in
            switch item {
            case .group(let id):
                if let group = groups[id] {
                    let visibleRepos = group.repos.filter { visibleIDs.contains($0.id) }
                    if !visibleRepos.isEmpty || !store.hasActiveFilter {
                        groupCard(group, visibleRepos: visibleRepos, index: index, count: items.count)
                    }
                }
            case .repo(let id):
                if let repo = ungrouped[id], visibleIDs.contains(id) {
                    DraggableRepoRowWrapper(repoID: id, groupID: nil, store: store, enabled: true) {
                        StandaloneReposCard {
                            repoRowWithWorktrees(repo: repo, groupTag: nil, showDivider: false, allowsBatchSelection: true)
                        }
                    }
                }
            }
        }

        if ungrouped.values.allSatisfy({ !visibleIDs.contains($0.id) }), case .repo = store.draggingItem {
            EmptyUngroupedDropTarget(store: store)
        }
    }

    private func groupCard(_ group: RepoGroup, visibleRepos: [RepoEntry], index: Int, count: Int) -> some View {
        let isExpanded = group.isExpanded || store.hasActiveFilter
        return GroupCardSection(
            groupID: group.id,
            store: store,
            title: group.name,
            iconName: isExpanded ? "folder.fill" : "folder",
            iconTint: StudioPalette.accent,
            repoCount: visibleRepos.count,
            health: store.groupHealth(for: visibleRepos),
            isExpanded: isExpanded,
            canMoveUp: index > 0,
            canMoveDown: index < count - 1,
            allowGroupActions: true,
            onToggle: { withAnimation(uiAnim) { store.toggleGroupExpanded(group.id) } },
            onAddRepo: { store.pickAndAddRepo(toGroup: group.id) },
            onFetchGroup: { Task { await store.fetchGroup(group) } },
            onMoveUp: { store.moveGroup(group.id, offset: -1) },
            onMoveDown: { store.moveGroup(group.id, offset: 1) },
            onRename: { renameGroupText = group.name; renamingGroup = group },
            onDelete: { store.deleteGroup(group.id, moveReposToUngrouped: true) },
            onDropURLs: { urls in store.handleDroppedURLs(urls, toGroup: group.id) }
        ) {
            ForEach(Array(visibleRepos.enumerated()), id: \.element.id) { idx, repo in
                DraggableRepoRowWrapper(repoID: repo.id, groupID: group.id, store: store, enabled: true) {
                    repoRowWithWorktrees(repo: repo, groupTag: nil, showDivider: idx < visibleRepos.count - 1)
                }
            }
        }
    }

    @ViewBuilder
    private var statusSectionCardsContent: some View {
        ForEach(store.tableSections) { section in
            let health = store.groupHealth(for: section.repos)
            let iconName: String = {
                if section.accentColor == .red { return "exclamationmark.triangle.fill" }
                if section.accentColor == .orange { return "pencil.circle.fill" }
                if section.accentColor == .accentColor { return "arrow.up.arrow.down.circle.fill" }
                return "checkmark.circle.fill"
            }()
            let iconTint: Color = {
                if section.accentColor == .red { return StudioPalette.critical }
                if section.accentColor == .orange { return StudioPalette.warning }
                if section.accentColor == .accentColor { return StudioPalette.accent }
                return StudioPalette.textMuted
            }()
            GroupCardSection(
                groupID: nil,
                store: store,
                title: section.title,
                iconName: iconName,
                iconTint: iconTint,
                repoCount: section.repos.count,
                health: health,
                isExpanded: true,
                canMoveUp: false,
                canMoveDown: false,
                allowGroupActions: false,
                onToggle: {},
                onAddRepo: {},
                onFetchGroup: {},
                onMoveUp: {},
                onMoveDown: {},
                onRename: {},
                onDelete: {},
                onDropURLs: { urls in store.handleDroppedURLs(urls, toGroup: nil) }
            ) {
                ForEach(Array(section.repos.enumerated()), id: \.element.id) { idx, repo in
                    repoRowWithWorktrees(repo: repo, groupTag: store.groupName(for: repo), showDivider: idx < section.repos.count - 1)
                }
            }
        }
    }

    @ViewBuilder
    private func repoRowWithWorktrees(
        repo: RepoEntry, groupTag: String?, showDivider: Bool, allowsBatchSelection: Bool = false
    ) -> some View {
        let status = store.statusFor(repo)
        let isExpanded = store.expandedRepoIDs.contains(repo.id)

        VStack(spacing: 0) {
            RepoBoardRow(
                repo: repo,
                status: status,
                groupTag: groupTag,
                isSelected: store.selectedRepoID == repo.id,
                isBatchSelected: allowsBatchSelection && store.selectedStandaloneRepoIDs.contains(repo.id),
                isWorktreesExpanded: isExpanded,
                groups: store.config.groups,
                terminalName: store.activeTerminalDisplayName,
                onSelect: { store.selectRepo(repo.id) },
                onToggleBatchSelection: allowsBatchSelection ? { store.toggleStandaloneRepoSelection(repo.id) } : nil,
                onDoubleClick: { store.openInSourceTree(path: repo.path) },
                onOpenInspector: {
                    if store.selectedRepoID == repo.id && store.showInspector {
                        store.showInspector = false
                    } else {
                        store.selectRepo(repo.id)
                        store.showInspector = true
                    }
                },
                onToggleWorktrees: {
                    store.toggleWorktreesExpanded(repo.id)
                },
                onRefreshLocal: { Task { await store.refreshLocal(repo: repo, preserveOrder: true) } },
                onFetch: { Task { await store.fetch(repo: repo) } },
                onOpenSourceTree: { store.openInSourceTree(path: repo.path) },
                onOpenTerminal: { store.openInTerminal(path: repo.path) },
                onOpenFinder: { store.openInFinder(path: repo.path) },
                onCopyBranch: { store.copyText(status.mainWorktree.branch, label: "分支名") },
                onCopyPath: { store.copyText(repo.path, label: "仓库路径") },
                onMoveToGroup: { gid in store.moveRepo(repo.id, toGroup: gid) },
                onSetIconOverride: { kind in store.setRepoIconOverride(repo.id, kind: kind) },
                onRename: {
                    renameRepoText = repo.name
                    renamingRepo = repo
                },
                onRemove: { store.removeRepo(repo.id) }
            )
            .id(repo.id)

            if isExpanded && !status.isMissing && !status.isNotGitRepo {
                WorktreeExpandedSection(repo: repo, status: status, store: store)
                    .transition(.identity)
            }

            if showDivider {
                Rectangle()
                    .fill(StudioPalette.hairline)
                    .frame(height: 1)
                    .padding(.leading, 68)
                    .padding(.trailing, 16)
            }
        }
    }

    // MARK: - 3. Clean Architectural Footer Bar (No Noisy Shortcut Wall)

    private var bottomStatusBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Text("\(store.totalRepoCount) 个仓库")
                    .fontWeight(.medium)
                    .foregroundStyle(StudioPalette.textSecondary)
                    .fixedSize()
                if store.groupingMode == .byGroup && store.selectedStandaloneRepoIDs.count > 1 {
                    Label("已选 \(store.selectedStandaloneRepoIDs.count)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(StudioPalette.accent)
                        .fixedSize()
                        .help("⌘ 点击增减选中仓库，拖动其中任意一项可一起排序")
                }
                if store.criticalRepoCount > 0 || store.localChangesRepoCount > 0 || store.remoteDeltaRepoCount > 0 {
                    Rectangle().fill(StudioPalette.border).frame(width: 1, height: 11)
                }
                if store.criticalRepoCount > 0 {
                    footerMetric("异常", count: store.criticalRepoCount, icon: "exclamationmark.triangle", accent: StudioPalette.critical)
                        .help("存在冲突、目录失联或读取失败的仓库")
                }
                if store.localChangesRepoCount > 0 {
                    footerMetric("本地改动", count: store.localChangesRepoCount, icon: "pencil", accent: StudioPalette.textSecondary)
                }
                if store.remoteDeltaRepoCount > 0 {
                    footerMetric("远端差异", count: store.remoteDeltaRepoCount, icon: "arrow.up.arrow.down", accent: StudioPalette.textSecondary)
                }
            }
            .font(.system(size: 11.5).monospacedDigit())

            if let msg = store.statusBannerMessage {
                Rectangle().fill(StudioPalette.border).frame(width: 1, height: 12)
                Label(msg, systemImage: store.statusBannerIsError ? "exclamationmark.triangle.fill" : "checkmark.circle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(store.statusBannerIsError ? StudioPalette.critical : StudioPalette.textSecondary)
                    .lineLimit(1)
            }

            Spacer()

            if let refreshed = store.lastLocalRefreshAt {
                HStack(spacing: 4) {
                    Image(systemName: "clock")
                        .font(.system(size: 10.5))
                    Text("上次检查 \(formatHHMMSS(refreshed))")
                        .monospacedDigit()
                }
                .font(.system(size: 11.5))
                .foregroundStyle(StudioPalette.textMuted)
            }

            Rectangle()
                .fill(StudioPalette.border)
                .frame(width: 1, height: 12)

            terminalPickerMenu

            Rectangle()
                .fill(StudioPalette.border)
                .frame(width: 1, height: 12)

            Button {
                showingShortcutsPopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 11))
                    Text("快捷键")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(showingShortcutsPopover ? StudioPalette.accent : StudioPalette.textSecondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(showingShortcutsPopover ? StudioPalette.accentTint : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showingShortcutsPopover, arrowEdge: .top) {
                ShortcutsCheatSheetPopover()
            }
            .help("查看键盘快捷键")
        }
        .padding(.horizontal, 16)
        .frame(height: 28)
        .background(StudioPalette.surfaceHeader)
    }

    private func footerMetric(_ title: String, count: Int, icon: String, accent: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 10, weight: .medium)).foregroundStyle(accent)
            Text(title).foregroundStyle(StudioPalette.textSecondary)
            Text("\(count)").fontWeight(.semibold).foregroundStyle(accent)
        }
        .fixedSize()
        .accessibilityLabel("\(title) \(count) 个仓库")
    }

    private var terminalPickerMenu: some View {
        Menu {
            Button {
                store.setPreferredTerminal(.auto)
            } label: {
                if store.config.preferredTerminal == .auto {
                    Label("自动检测（当前：\(store.activeTerminalDisplayName)）", systemImage: "checkmark")
                } else {
                    Text("自动检测")
                }
            }

            Divider()

            ForEach(store.installedTerminalOptions) { opt in
                Button {
                    store.setPreferredTerminal(opt)
                } label: {
                    if store.config.preferredTerminal == opt {
                        Label(opt.displayName, systemImage: "checkmark")
                    } else {
                        Text(opt.displayName)
                    }
                }
            }

            if let customName = store.customTerminalDisplayName {
                Divider()
                Button {
                    store.setPreferredTerminal(.custom)
                } label: {
                    if store.config.preferredTerminal == .custom {
                        Label(customName, systemImage: "checkmark")
                    } else {
                        Text(customName)
                    }
                }
            }

            Divider()

            Button("选择其他终端应用…") {
                store.pickCustomTerminalApp()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "terminal")
                    .font(.system(size: 10.5))
                Text("终端: \(store.activeTerminalDisplayName)")
                    .font(.system(size: 11.5, weight: .medium))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(StudioPalette.textMuted)
            }
            .foregroundStyle(StudioPalette.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("选择打开仓库目录时使用的默认终端（支持 Rex / iTerm2 / Ghostty / Warp / Terminal / 自定义应用）")
    }

    private func formatHHMMSS(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        return fmt.string(from: date)
    }

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            Image(systemName: "tray.full")
                .font(.system(size: 34))
                .foregroundStyle(StudioPalette.textMuted)
            Text("看板还没有仓库")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(StudioPalette.textPrimary)
            Text("可以从 SourceTree 一键导入现有分组与仓库，或直接把文件夹拖进来。")
                .font(.system(size: 12.5))
                .foregroundStyle(StudioPalette.textSecondary)
            Button("从 SourceTree 导入") {
                store.importFromSourceTree(replaceExisting: true)
            }
            .buttonStyle(.borderedProminent)
            .tint(StudioPalette.accent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func handleDrop(providers: [NSItemProvider], toGroup groupID: UUID?) -> Bool {
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL? = (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) } ?? (item as? URL)
                    if let url {
                        Task { @MainActor in store.handleDroppedURLs([url], toGroup: groupID) }
                    }
                }
            }
        }
        return handled
    }
}

// MARK: - Unified Architectural Toolbar Cluster (Exact 28pt Height, Consistent 7pt Radius, Clear Grouping)

private struct ToolbarControlCluster: View {
    @ObservedObject var store: BoardStore
    let onNewGroup: () -> Void

    @State private var hoverRefresh = false
    @State private var hoverFetch = false
    @State private var hoverAdd = false
    @State private var hoverInspector = false

    var body: some View {
        HStack(spacing: 8) {
            modeSwitchControl
            Rectangle().fill(StudioPalette.border).frame(width: 1, height: 16)
            syncPairControl
            addMenuControl
            inspectorToggleControl
        }
        .fixedSize()
    }

    private var modeSwitchControl: some View {
        HStack(spacing: 2) {
            modeSegment(.byGroup)
            modeSegment(.byStatus)
        }
        .padding(2)
        .frame(height: 28)
        .background(StudioPalette.canvas)
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(StudioPalette.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var syncPairControl: some View {
        HStack(spacing: 0) {
            Button {
                Task { await store.refreshAllLocal(preserveOrder: false) }
            } label: {
                HStack(spacing: 5) {
                    if store.isRefreshingAll {
                        ProgressView().controlSize(.small).scaleEffect(0.65)
                            .frame(width: 12, height: 12)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    Text("刷新本地")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(StudioPalette.textPrimary)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(hoverRefresh ? StudioPalette.surfaceHover : Color.clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(store.isRefreshingAll)
            .onHover { hovering in withAnimation(.easeOut(duration: 0.14)) { hoverRefresh = hovering } }
            .help("刷新全部本地状态（不自动获取远端）(⌘R)")

            Rectangle()
                .fill(StudioPalette.border)
                .frame(width: 1, height: 16)

            Menu {
                Button {
                    if let repo = store.selectedRepo {
                        Task { await store.fetch(repo: repo) }
                    }
                } label: {
                    Label("获取当前选中仓库", systemImage: "arrow.down.to.line")
                }
                .disabled(store.selectedRepo == nil)

                Button {
                    store.confirmFetchAll = true
                } label: {
                    Label("获取全部仓库…", systemImage: "arrow.down.to.line.compact")
                }
                .disabled(store.isFetchingAll || store.allRepos.isEmpty)
            } label: {
                HStack(spacing: 4.5) {
                    if store.isFetchingAll {
                        ProgressView().controlSize(.small).scaleEffect(0.65)
                            .frame(width: 12, height: 12)
                    } else {
                        Image(systemName: "arrow.down.to.line")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(StudioPalette.accent)
                    }
                    Text(store.isFetchingAll ? "获取中" : "获取远端")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(StudioPalette.textPrimary)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(StudioPalette.textMuted)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(hoverFetch ? StudioPalette.surfaceHover : Color.clear)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .onHover { hovering in withAnimation(.easeOut(duration: 0.14)) { hoverFetch = hovering } }
            .help("显式获取远端引用（只读 git fetch，不修改本地分支）")
        }
        .background(StudioPalette.surface)
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(StudioPalette.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var addMenuControl: some View {
        Menu {
            Button {
                store.pickAndAddRepo(toGroup: nil)
            } label: {
                Label("添加本地仓库…", systemImage: "folder.badge.plus")
            }

            Button(action: onNewGroup) {
                Label("新建分组…", systemImage: "rectangle.stack.badge.plus")
            }

            Divider()

            Button {
                store.importFromSourceTree(replaceExisting: false)
            } label: {
                Label("从 SourceTree 增量导入", systemImage: "square.and.arrow.down")
            }

            Button {
                store.importFromSourceTree(replaceExisting: true)
            } label: {
                Label("从 SourceTree 覆盖同步", systemImage: "arrow.triangle.2.circlepath")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(StudioPalette.textPrimary)
                .frame(width: 28, height: 28)
                .background(hoverAdd ? StudioPalette.surfaceHover : StudioPalette.surface)
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(StudioPalette.border, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering in withAnimation(.easeOut(duration: 0.14)) { hoverAdd = hovering } }
        .help("添加本地仓库、新建分组或导入 SourceTree")
        .accessibilityLabel("添加或导入")
    }

    private var inspectorToggleControl: some View {
        Button {
            store.toggleInspectorForSelection()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 12, weight: .medium))
                Text("详情")
                    .font(.system(size: 12, weight: store.showInspector ? .semibold : .medium))
            }
            .foregroundStyle(store.showInspector ? StudioPalette.accent : StudioPalette.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                store.showInspector
                    ? StudioPalette.accentTint
                    : (hoverInspector ? StudioPalette.surfaceHover : StudioPalette.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(store.showInspector ? StudioPalette.accentBorder : StudioPalette.border, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering in withAnimation(.easeOut(duration: 0.14)) { hoverInspector = hovering } }
        .help("显示/隐藏右侧详情面板 (空格)")
    }

    private func modeSegment(_ mode: TableGroupingMode) -> some View {
        let active = store.groupingMode == mode
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                store.groupingMode = mode
            }
        } label: {
            Text(mode.rawValue)
                .font(.system(size: 12, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? StudioPalette.textPrimary : StudioPalette.textSecondary)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(active ? StudioPalette.surface : Color.clear)
                        .shadow(color: active ? Color.black.opacity(0.06) : .clear, radius: 1.5, y: 0.5)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Architectural Group Card Section (Clean Typographic Header, Zero Decorative Count Capsules)

private struct GroupCardSection<Content: View>: View {
    let groupID: UUID?
    let store: BoardStore
    let title: String
    let iconName: String
    let iconTint: Color
    let repoCount: Int
    let health: BoardStore.GroupHealth
    let isExpanded: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let allowGroupActions: Bool
    let onToggle: () -> Void
    let onAddRepo: () -> Void
    let onFetchGroup: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void
    let onDropURLs: ([URL]) -> Void
    @ViewBuilder let content: () -> Content

    @State private var isHeaderHovered = false
    @State private var isDropTarget = false
    @State private var cardHeight: CGFloat = 44
    @State private var headerHeight: CGFloat = 35
    @State private var dropEdge: DropInsertionEdge? = nil

    private var isHighlighted: Bool {
        isDropTarget || dropEdge == .inside
    }

    var body: some View {
        cardContent
            .overlay(alignment: .top) { groupEdgeTarget(.before) }
            .overlay(alignment: .bottom) { groupEdgeTarget(.after) }
            .overlay(alignment: .top) {
                if dropEdge == .before {
                    DropInsertionBar(color: StudioPalette.accent)
                        .offset(y: -4)
                }
            }
            .overlay(alignment: .bottom) {
                if dropEdge == .after {
                    DropInsertionBar(color: StudioPalette.accent)
                        .offset(y: 4)
                }
            }
    }

    private var hasRepoDrag: Bool {
        if case .repo = store.draggingItem { return true }
        return store.isRootBatchDrag
    }

    @ViewBuilder
    private func groupEdgeTarget(_ edge: DropInsertionEdge) -> some View {
        if let groupID, hasRepoDrag {
            Rectangle()
                .fill(.clear)
                .frame(height: min(12, cardHeight * 0.25))
                .contentShape(Rectangle())
                .onDrop(
                    of: [.gitBoardItem],
                    delegate: GroupCardDropDelegate(
                        groupID: groupID,
                        store: store,
                        cardHeight: cardHeight,
                        onDropURLs: onDropURLs,
                        dropEdge: $dropEdge,
                        fixedEdge: edge
                    )
                )
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var cardContent: some View {
        let base = VStack(spacing: 0) {
            draggableHeaderBar
                .background {
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { headerHeight = proxy.size.height }
                            .onChange(of: proxy.size.height) { _, height in headerHeight = height }
                    }
                }
            if isExpanded {
                expandedBody
            }
        }
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { cardHeight = proxy.size.height }
                    .onChange(of: proxy.size.height) { _, h in cardHeight = h }
            }
        )
        .background(isHighlighted ? StudioPalette.accentTint.opacity(0.45) : StudioPalette.surface)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isHighlighted ? StudioPalette.accent : StudioPalette.border, lineWidth: isHighlighted ? 1.6 : 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: Color.black.opacity(0.03), radius: 2, y: 1)

        if let groupID {
            base.onDrop(
                of: [.gitBoardItem, .fileURL],
                delegate: GroupCardDropDelegate(
                    groupID: groupID,
                    store: store,
                    cardHeight: cardHeight,
                    onDropURLs: onDropURLs,
                    dropEdge: $dropEdge,
                    batchHeaderHeight: headerHeight
                )
            )
        } else {
            base.onDrop(of: [.fileURL], isTargeted: $isDropTarget) { providers in
                handleCardDrop(providers)
            }
        }
    }

    @ViewBuilder
    private var draggableHeaderBar: some View {
        if let groupID {
            headerBar
                .onDrag {
                    store.beginDrag(.group(groupID))
                }
        } else {
            headerBar
        }
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 8) {
            if allowGroupActions {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(StudioPalette.textMuted)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 12, height: 14)
            }

            Image(systemName: iconName)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(iconTint)
                .frame(height: 16)

            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(StudioPalette.textPrimary)

                Text("· \(repoCount)")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(StudioPalette.textMuted)
                    .padding(.leading, 7)

                healthSummaryView
                    .padding(.leading, 12)
            }

            Spacer()

            if allowGroupActions {
                headerActions
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9.5)
        .background(isHeaderHovered ? StudioPalette.surfaceHover : StudioPalette.surfaceHeader)
        .contentShape(Rectangle())
        .onTapGesture {
            if allowGroupActions { onToggle() }
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) { isHeaderHovered = hovering }
        }
        .contextMenu {
            if allowGroupActions {
                Button("添加本地仓库到此分组…", action: onAddRepo)
                Button("获取此分组全部远端", action: onFetchGroup)
                Divider()
                if canMoveUp { Button("上移分组", action: onMoveUp) }
                if canMoveDown { Button("下移分组", action: onMoveDown) }
                Button("重命名分组…", action: onRename)
                Button("删除分组（仓库移至顶层）", role: .destructive, action: onDelete)
            }
        }
    }

    private var healthSummaryView: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if health.critical > 0 {
                HStack(alignment: .center, spacing: 3.5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text("\(health.critical) 异常")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                }
                .foregroundStyle(StudioPalette.critical)
            }
            if health.attention > 0 {
                Text("\(health.attention) 需处理")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(health.critical > 0 ? StudioPalette.textSecondary : StudioPalette.warning)
            } else if health.total > 0 && health.unchecked == 0 {
                HStack(alignment: .center, spacing: 3.5) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 11, weight: .medium))
                    Text("全部干净")
                        .font(.system(size: 12))
                }
                .foregroundStyle(StudioPalette.textMuted)
            }
        }
    }

    private var headerActions: some View {
        HStack(spacing: 10) {
            Button(action: onFetchGroup) {
                Label("获取本组", systemImage: "arrow.down.to.line")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(StudioPalette.textSecondary)
            }
            .buttonStyle(.plain)
            .disabled(repoCount == 0)
            .help("获取此分组全部远端引用")

            Button(action: onAddRepo) {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(StudioPalette.textSecondary)
            }
            .buttonStyle(.plain)
            .help("添加本地仓库到此分组")
            .accessibilityLabel("添加本地仓库到此分组")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var expandedBody: some View {
        Rectangle().fill(StudioPalette.hairline).frame(height: 1)
        if repoCount == 0 {
            Text("拖入仓库或本地目录，或点击标题栏的 + 添加")
                .font(.system(size: 12))
                .foregroundStyle(StudioPalette.textMuted)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
        } else {
            content()
        }
    }

    private func handleCardDrop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL? = (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) } ?? (item as? URL)
                    if let url {
                        Task { @MainActor in onDropURLs([url]) }
                    }
                }
            }
        }
        return handled
    }
}

// MARK: - Headerless Root-Level Container for Ungrouped Repositories

private struct StandaloneReposCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) { content() }
            .background(StudioPalette.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(StudioPalette.border, lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: Color.black.opacity(0.03), radius: 2, y: 1)
    }
}

// MARK: - Drag Wrapper for Individual Repo Rows (Smooth Insertion Indicator, Zero Layout Shift)

private struct DraggableRepoRowWrapper<Content: View>: View {
    let repoID: UUID
    let groupID: UUID?
    let store: BoardStore
    let enabled: Bool
    @ViewBuilder let content: () -> Content

    @State private var rowHeight: CGFloat = 56
    @State private var dropEdge: DropInsertionEdge? = nil

    var body: some View {
        if enabled {
            content()
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { rowHeight = proxy.size.height }
                            .onChange(of: proxy.size.height) { _, h in rowHeight = h }
                    }
                )
                .overlay(alignment: .top) {
                    if dropEdge == .before {
                        DropInsertionBar(color: StudioPalette.accent)
                            .offset(y: -1)
                    }
                }
                .overlay(alignment: .bottom) {
                    if dropEdge == .after {
                        DropInsertionBar(color: StudioPalette.accent)
                            .offset(y: 1)
                    }
                }
                .onDrag {
                    store.beginDrag(.repo(repoID))
                }
                .onDrop(
                    of: [.gitBoardItem, .fileURL],
                    delegate: RepoRowDropDelegate(
                        targetRepoID: repoID,
                        targetGroupID: groupID,
                        store: store,
                        rowHeight: rowHeight,
                        dropEdge: $dropEdge
                    )
                )
        } else {
            content()
        }
    }
}

private struct EmptyUngroupedDropTarget: View {
    let store: BoardStore
    @State private var isTargeted = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.down.square")
                .font(.system(size: 12, weight: .medium))
            Text("拖到此处移出分组（顶层显示）")
                .font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(isTargeted ? StudioPalette.accent : StudioPalette.textMuted)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isTargeted ? StudioPalette.accentTint.opacity(0.6) : StudioPalette.surfaceHeader)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isTargeted ? StudioPalette.accent : StudioPalette.border,
                    style: StrokeStyle(lineWidth: isTargeted ? 1.5 : 1, dash: [5, 4])
                )
        )
        .onDrop(
            of: [.gitBoardItem, .fileURL],
            delegate: UngroupedZoneDropDelegate(
                store: store,
                onDropURLs: { urls in store.handleDroppedURLs(urls, toGroup: nil) },
                isTargeted: $isTargeted
            )
        )
    }
}

// MARK: - Calm, Column-Aligned Repo Row (Zero Pill Soup, Crisp 3-Zone Right Alignment, WCAG AA Legibility)

private struct RepoBoardRow: View {
    let repo: RepoEntry
    let status: RepoStatus
    let groupTag: String?
    let isSelected: Bool
    let isBatchSelected: Bool
    let isWorktreesExpanded: Bool
    let groups: [RepoGroup]
    let terminalName: String
    let onSelect: () -> Void
    let onToggleBatchSelection: (() -> Void)?
    let onDoubleClick: () -> Void
    let onOpenInspector: () -> Void
    let onToggleWorktrees: () -> Void
    let onRefreshLocal: () -> Void
    let onFetch: () -> Void
    let onOpenSourceTree: () -> Void
    let onOpenTerminal: () -> Void
    let onOpenFinder: () -> Void
    let onCopyBranch: () -> Void
    let onCopyPath: () -> Void
    let onMoveToGroup: (UUID?) -> Void
    let onSetIconOverride: (RepoProjectKind?) -> Void
    let onRename: () -> Void
    let onRemove: () -> Void

    @State private var isHovered = false
    @State private var isIconHovered = false
    @State private var branchCopied = false
    private let localStatusWidth: CGFloat = 118
    private let remoteStatusWidth: CGFloat = 50
    private let branchWidth: CGFloat = 170

    private var resolvedKind: RepoProjectKind {
        repo.iconOverride ?? status.detectedKind
    }

    private var canExpandWorktrees: Bool {
        !status.isMissing && !status.isNotGitRepo && status.worktreeCount > 0
    }

    private var iconState: (label: String, symbol: String, tint: Color) {
        if status.hasAnyConflict { return ("有冲突", "exclamationmark", StudioPalette.critical) }
        if status.isUnreadable { return ("有目录失联或无法读取", "xmark", StudioPalette.critical) }
        if status.isFetching { return ("正在获取远端", "arrow.down", StudioPalette.accent) }
        if status.isRefreshing || status.isPendingInitialScan {
            return ("正在检查", "clock", StudioPalette.textSecondary)
        }
        if status.isStale { return ("状态已过期", "clock", StudioPalette.warning) }
        if status.hasAnyLocalChanges { return ("有本地改动", "pencil", StudioPalette.warning) }
        if status.hasAnyRemoteDelta { return ("有远端差异", "arrow.up.arrow.down", StudioPalette.accent) }
        return ("干净", "checkmark", StudioPalette.textSecondary)
    }

    private var severityAccent: Color? {
        if status.hasAnyConflict || status.isUnreadable { return StudioPalette.critical }
        if status.hasAnyLocalChanges || status.isStale { return StudioPalette.warning }
        if status.hasAnyRemoteDelta { return StudioPalette.accent }
        return nil
    }

    private var isMainBranch: Bool {
        status.mainWorktree.branch == "main" || status.mainWorktree.branch == "master"
    }

    private var rowBgColor: Color {
        if isSelected || isBatchSelected { return StudioPalette.surfaceSelected }
        if isHovered { return StudioPalette.surfaceHover }
        return StudioPalette.surface
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 12) {
                leftIconBlock
                repoTitleBlock
                branchZone
            }
            HStack(spacing: 8) {
                metadataSubline
                    .frame(maxWidth: .infinity, alignment: .leading)
                quickActionsDock
                statusColumns
            }
            .frame(height: 32)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(rowBgColor)
        .overlay(alignment: .leading) {
            if let accent = severityAccent {
                Rectangle()
                    .fill(accent)
                    .frame(width: 3)
            }
        }
        .contentShape(Rectangle())
        .gesture(TapGesture().modifiers(.command).onEnded { (onToggleBatchSelection ?? onSelect)() })
        .onTapGesture(count: 2) {
            onSelect()
            onDoubleClick()
        }
        .onTapGesture(count: 1, perform: onSelect)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) { isHovered = hovering }
        }
        .contextMenu {
            rowContextMenuItems
        }
    }

    private var leftIconBlock: some View {
        HStack(spacing: 10) {
            Button(action: onToggleWorktrees) {
                Image(systemName: isWorktreesExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(canExpandWorktrees ? (status.worktreeCount > 1 ? StudioPalette.textSecondary : StudioPalette.textMuted.opacity(0.5)) : .clear)
                    .frame(width: 14, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canExpandWorktrees)
            .help(isWorktreesExpanded ? "收起工作树" : "展开查看所有工作树")

            // Project-aware interactive icon (auto-detected stack + one-click Inspector toggle)
            Button(action: onOpenInspector) {
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(status.isMissing || status.isNotGitRepo ? StudioPalette.criticalTint : StudioPalette.accentTint)
                        .frame(width: 32, height: 32)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(
                                    status.isMissing || status.isNotGitRepo
                                        ? StudioPalette.critical.opacity(0.28)
                                        : (isIconHovered ? StudioPalette.accent : StudioPalette.accentBorder),
                                    lineWidth: isIconHovered ? 1.3 : 1
                                )
                        )
                        .overlay {
                            Image(systemName: resolvedKind.symbolName)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(StudioPalette.accent)
                        }

                    Image(systemName: iconState.symbol)
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(iconState.tint)
                        .frame(width: 14, height: 14)
                        .background(Circle().fill(rowBgColor))
                        .overlay(Circle().strokeBorder(iconState.tint.opacity(0.55), lineWidth: 1))
                        .offset(x: 3, y: 3)
                }
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.12)) { isIconHovered = hovering }
            }
            .help("\(resolvedKind.displayName) · \(iconState.label) · 点击查看详情")
            .accessibilityLabel("\(resolvedKind.displayName)，\(iconState.label)，点击查看详情")
        }
    }

    private var repoTitleBlock: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
        if isBatchSelected {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(StudioPalette.accent)
                .accessibilityLabel("已选")
        }

        Text(repo.name)
            .font(.system(size: 13.5, weight: status.needsAttention ? .semibold : .medium))
            .foregroundStyle(status.isMissing ? StudioPalette.textMuted : StudioPalette.textPrimary)
            .lineLimit(1)

        if let groupTag {
            Text(groupTag)
                .font(.system(size: 11.5))
                .foregroundStyle(StudioPalette.textMuted)
                .lineLimit(1)
        }

        // Quiet interactive worktree link (no loud red capsule competing with right status zone!)
        if status.worktreeCount > 1 {
            Button(action: onToggleWorktrees) {
                HStack(alignment: .center, spacing: 3) {
                    Image(systemName: "square.stack")
                        .font(.system(size: 10, weight: .medium))
                    Text("\(status.worktreeCount) 工作树")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                }
                .foregroundStyle(status.hasOtherWorktreeAnomalies ? StudioPalette.textSecondary : StudioPalette.textMuted)
            }
            .buttonStyle(.plain)
            .help("共 \(status.worktreeCount) 个工作树，点击原地展开")
        }

        if status.isStale {
            Text("已过期")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(StudioPalette.warning)
                .help(status.staleReason ?? "上次扫描失败，当前保留旧结果")
        }
    }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var metadataSubline: some View {
        let main = status.mainWorktree
        let subject = status.isMissing || status.isNotGitRepo || main.lastCommitSubject.isEmpty
            ? PathDisplay.shortened(repo.path) : main.lastCommitSubject
        let age = main.lastCommitRelativeTime.isEmpty || status.isMissing || status.isNotGitRepo
            ? nil : main.lastCommitRelativeTime
        let metadata = [
            subject,
            age,
            "检查 \(shortTime(status.lastCheckedAt))",
            status.lastFetchAt.map { "获取 \(shortTime($0))" } ?? "未获取"
        ].compactMap { $0 }.joined(separator: " · ")
        return Text(metadata)
            .font(.system(size: 11.5))
            .foregroundStyle(StudioPalette.textMuted)
            .lineLimit(1)
            .help(metadata)
    }

    private var quickActionsDock: some View {
        HStack(spacing: 4) {
            microButton("arrow.clockwise", help: "刷新本地状态", action: onRefreshLocal)
                .disabled(status.isRefreshing)
            microButton("arrow.down.to.line", help: "获取远端引用 (git fetch)", action: onFetch)
                .disabled(status.isMissing || status.isNotGitRepo || status.isFetching)
            microButton("sidebar.right", help: "查看右侧详情 (空格)", action: onOpenInspector)
            microButton("terminal", help: "在 \(terminalName) 中打开", action: onOpenTerminal)
                .disabled(status.isMissing)
            microButton("folder", help: "在 Finder 中显示", action: onOpenFinder)
                .disabled(status.isMissing)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var statusColumns: some View {
        HStack(spacing: 7) {
            localStatusZone.frame(width: localStatusWidth, alignment: .trailing)
            remoteSyncZone.frame(width: remoteStatusWidth, alignment: .trailing)
        }
    }

    private var branchZone: some View {
        HStack(spacing: 6) {
            branchPillButton.frame(width: branchWidth, alignment: .trailing)

            Button(action: onOpenSourceTree) {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isHovered ? StudioPalette.accent : StudioPalette.textMuted)
                    .frame(width: 24, height: 24)
                    .background(isHovered ? StudioPalette.accentTint : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(status.isMissing)
            .help("在 Sourcetree 中打开（也可双击整行）")
            .accessibilityLabel("在 Sourcetree 中打开 \(repo.name)")
        }
    }

    @ViewBuilder
    private var localStatusZone: some View {
        if status.isMissing {
            semanticTag("目录失联", icon: "exclamationmark.triangle.fill", fg: StudioPalette.critical, bg: StudioPalette.criticalTint)
        } else if status.isNotGitRepo || (status.scanError != nil && status.lastCheckedAt == nil) {
            semanticTag("扫描失败", icon: "exclamationmark.octagon.fill", fg: StudioPalette.critical, bg: StudioPalette.criticalTint)
        } else if status.isPendingInitialScan {
            Text("待检查")
                .font(.system(size: 12))
                .foregroundStyle(StudioPalette.textMuted)
        } else {
            let main = status.mainWorktree
            let hasOtherConflict = status.otherWorktreeConflictCount > 0
            let hasOtherLost = status.otherWorktreeUnreadableCount > 0
            let hasOtherDirty = status.otherWorktreeChangedCount > 0

            if !main.hasLocalChanges && !hasOtherConflict && !hasOtherLost && !hasOtherDirty {
                Text("干净")
                    .font(.system(size: 12))
                    .foregroundStyle(StudioPalette.textMuted)
            } else {
                VStack(alignment: .trailing, spacing: 3) {
                    if main.conflictCount > 0 || hasOtherConflict || hasOtherLost {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) {
                                if main.conflictCount > 0 || hasOtherConflict {
                                    localWarning("冲突 \(main.conflictCount + status.otherWorktreeConflictCount)", icon: "exclamationmark.octagon")
                                        .help("主工作树冲突 \(main.conflictCount) · 其他工作树冲突 \(status.otherWorktreeConflictCount)")
                                }
                                if hasOtherLost {
                                    localWarning("工作树失联 \(status.otherWorktreeUnreadableCount)", icon: "exclamationmark.triangle")
                                        .help("\(status.otherWorktreeUnreadableCount) 个其他工作树无法读取")
                                }
                            }
                            localWarning("工作树异常", icon: "exclamationmark.triangle")
                                .help("冲突 \(main.conflictCount + status.otherWorktreeConflictCount) · 其他工作树失联 \(status.otherWorktreeUnreadableCount)")
                        }
                    }
                    let localSummary = [
                        main.stagedCount > 0 ? "已暂存 \(main.stagedCount)" : nil,
                        main.unstagedCount > 0 ? "未暂存 \(main.unstagedCount)" : nil,
                        main.untrackedCount > 0 ? "未跟踪 \(main.untrackedCount)" : nil,
                        hasOtherDirty ? "附属改动 \(status.otherWorktreeChangedCount)" : nil
                    ].compactMap { $0 }.joined(separator: " · ")
                    if !localSummary.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            plainStatusToken(localSummary, color: StudioPalette.textSecondary)
                                .fixedSize()
                            plainStatusToken("有本地改动", color: StudioPalette.textSecondary)
                        }
                        .help(localSummary)
                    }
                }
            }
        }
    }

    private func localWarning(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(StudioPalette.critical)
            .fixedSize()
    }

    @ViewBuilder
    private var remoteSyncZone: some View {
        switch status.mainRemoteState {
        case .inSync:
            if status.otherWorktreeRemoteDeltaCount > 0 {
                Text("附属差异")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(StudioPalette.accent)
            } else {
                Text("0 / 0")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(StudioPalette.textMuted)
                    .help("基于本地上游引用：领先 0 / 落后 0")
            }
        case .delta(let ahead, let behind):
            HStack(spacing: 5) {
                if ahead > 0 {
                    Text("↑\(ahead)").foregroundStyle(StudioPalette.accent)
                }
                if behind > 0 {
                    Text("↓\(behind)").foregroundStyle(StudioPalette.warning)
                }
            }
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
        case .noUpstream:
            Text("无上游")
                .font(.system(size: 12))
                .foregroundStyle(StudioPalette.textSecondary)
        case .neverFetched:
            Text("未获取")
                .font(.system(size: 12))
                .foregroundStyle(StudioPalette.textSecondary)
        case .scanFailed, .missing:
            Text("—")
                .font(.system(size: 12))
                .foregroundStyle(StudioPalette.textMuted)
        }
    }

    private var branchPillButton: some View {
        let iconColor: Color = branchCopied ? StudioPalette.success : (isMainBranch ? StudioPalette.textMuted : StudioPalette.accent)
        let textColor: Color = branchCopied ? StudioPalette.success : (isMainBranch ? StudioPalette.textSecondary : StudioPalette.accent)
        let bgColor: Color = branchCopied ? StudioPalette.success.opacity(0.10) : (isMainBranch ? StudioPalette.surfaceHeader : StudioPalette.accentTint)
        let borderColor: Color = branchCopied ? StudioPalette.success.opacity(0.35) : (isMainBranch ? StudioPalette.border : StudioPalette.accentBorder)

        return Button {
            onCopyBranch()
            branchCopied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { branchCopied = false }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: branchCopied ? "checkmark" : "arrow.triangle.branch")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(iconColor)
                Text(status.mainWorktree.branch)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(textColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 9)
            .frame(height: 25)
            .background(bgColor)
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(borderColor, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("点击复制分支名「\(status.mainWorktree.branch)」")
    }

    private func semanticTag(_ text: String, icon: String, fg: Color, bg: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(fg)
        .padding(.horizontal, 7)
        .frame(height: 22)
        .background(bg)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .fixedSize()
    }

    private func plainStatusToken(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .foregroundStyle(color)
            .fixedSize()
    }

    private func microButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(StudioPalette.textSecondary)
                .frame(width: 26, height: 26)
                .background(StudioPalette.surface)
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(StudioPalette.border, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private func shortTime(_ date: Date?) -> String {
        guard let date else { return "—" }
        let fmt = DateFormatter()
        fmt.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "MM-dd HH:mm"
        return fmt.string(from: date)
    }

    @ViewBuilder
    private var rowContextMenuItems: some View {
        Button("在 Sourcetree 中打开", action: onOpenSourceTree).disabled(status.isMissing)
        Button("查看右侧详情 (空格)", action: onOpenInspector)
        Button(isWorktreesExpanded ? "收起工作树" : "展开工作树", action: onToggleWorktrees).disabled(!canExpandWorktrees)
        Divider()
        Button("刷新本地状态", action: onRefreshLocal)
        Button("获取远端引用", action: onFetch).disabled(status.isMissing || status.isNotGitRepo)
        Divider()
        Button("在 \(terminalName) 中打开", action: onOpenTerminal).disabled(status.isMissing)
        Button("在 Finder 中显示", action: onOpenFinder).disabled(status.isMissing)
        Button("复制分支名", action: onCopyBranch).disabled(status.isMissing || status.isNotGitRepo)
        Button("复制完整路径", action: onCopyPath)
        Divider()
        Menu("移动到分组") {
            Button("移出分组（顶层）") { onMoveToGroup(nil) }
            if !groups.isEmpty { Divider() }
            ForEach(groups) { g in
                Button(g.name) { onMoveToGroup(g.id) }
            }
        }
        Menu("图标类型") {
            Button {
                onSetIconOverride(nil)
            } label: {
                if repo.iconOverride == nil {
                    Label("自动识别（\(status.detectedKind.displayName)）", systemImage: "checkmark")
                } else {
                    Text("自动识别（\(status.detectedKind.displayName)）")
                }
            }
            Divider()
            ForEach(RepoProjectKind.allCases) { kind in
                Button {
                    onSetIconOverride(kind)
                } label: {
                    if repo.iconOverride == kind {
                        Label(kind.displayName, systemImage: "checkmark")
                    } else {
                        Label(kind.displayName, systemImage: kind.symbolName)
                    }
                }
            }
        }
        Button("重命名显示名…", action: onRename)
        Button("从看板移除", role: .destructive, action: onRemove)
    }
}

// MARK: - Keyboard Shortcuts Popover (Clean Keycaps, Zero Footer Clutter)

private struct ShortcutsCheatSheetPopover: View {
    private let items: [(keys: String, label: String)] = [
        ("↑ / ↓", "上下切换选中仓库"),
        ("⌘ + 点击", "多选顶层独立仓库"),
        ("空格", "显示 / 隐藏右侧详情面板"),
        ("→ / ←", "展开 / 收起当前仓库工作树"),
        ("回车 / 双击", "在 Sourcetree 中打开"),
        ("⌘F", "聚焦搜索框（支持搜分支/路径）"),
        ("⌘R", "刷新全部本地状态"),
        ("⌘⇧F", "获取当前选中仓库远端"),
        ("Esc", "清除筛选或退出搜索"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("键盘快捷键")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(StudioPalette.textPrimary)

            VStack(spacing: 7) {
                ForEach(items, id: \.keys) { item in
                    HStack(spacing: 12) {
                        Text(item.label)
                            .font(.system(size: 12))
                            .foregroundStyle(StudioPalette.textSecondary)
                        Spacer(minLength: 12)
                        Text(item.keys)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(StudioPalette.textPrimary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(StudioPalette.canvas)
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .stroke(StudioPalette.border, lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 270)
    }
}

// MARK: - Simple Prompt Sheet

struct NamePromptSheet: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    let confirmTitle: String
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.headline)
            TextField(placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        onConfirm()
                    }
                }
            HStack {
                Spacer()
                Button("取消", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(confirmTitle, action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}
