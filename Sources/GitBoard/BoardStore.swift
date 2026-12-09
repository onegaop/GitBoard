import AppKit
import Foundation
import os
import SwiftUI
import UniformTypeIdentifiers

enum TableGroupingMode: String, CaseIterable, Identifiable {
    case byStatus = "按状态"
    case byGroup = "按分组"
    var id: String { rawValue }
}

enum StatusQuickFilter: String, CaseIterable, Identifiable {
    case critical = "冲突/失联"
    case localChanges = "本地改动"
    case remoteDelta = "远端差异"
    case clean = "干净"
    var id: String { rawValue }
}

@MainActor
final class BoardStore: ObservableObject {
    @Published var config: BoardConfig = BoardConfig()
    @Published var statuses: [UUID: RepoStatus] = [:]
    @Published var details: [UUID: RepoDetailSnapshot] = [:]
    @Published var loadingDetailRepoIDs: Set<UUID> = []

    @Published var sidebarScope: SidebarScope = .all
    @Published var groupingMode: TableGroupingMode = .byGroup
    @Published var statusQuickFilter: StatusQuickFilter? = nil
    @Published var selectedRepoID: UUID? = nil
    @Published private(set) var selectedStandaloneRepoIDs: Set<UUID> = []
    @Published var expandedRepoIDs: Set<UUID> = []
    @Published var showInspector: Bool = false
    @Published var searchText: String = ""

    @Published var isRefreshingAll: Bool = false
    @Published var isFetchingAll: Bool = false
    @Published var confirmFetchAll: Bool = false
    @Published var lastLocalRefreshAt: Date? = nil
    @Published var hasPendingReorder: Bool = false

    @Published var focusSearchTrigger: Int = 0
    @Published var statusBannerMessage: String? = nil
    @Published var statusBannerIsError: Bool = false
    @Published private(set) var activeDrag: BoardDragPayload?
    private var dragStartedAt: DispatchTime?
    private let dragLog = Logger(subsystem: "io.github.onegaop.gitboard", category: "drag")

    var draggingItem: BoardDragItem? {
        guard case .single(let item) = activeDrag else { return nil }
        return item
    }

    var isRootBatchDrag: Bool {
        if case .rootRepos = activeDrag { return true }
        return false
    }

    func beginDrag(_ item: BoardDragItem) -> NSItemProvider {
        var payload = BoardDragPayload.single(item)
        if case .repo(let id) = item, selectedStandaloneRepoIDs.contains(id) {
            // Never pull hidden rows into a drag after changing the search or scope.
            let standalone = Set(config.ungroupedRepos.map(\.id))
            let visibleSelected = selectedStandaloneRepoIDs.intersection(standalone)
                .intersection(displayedRepos.map(\.id))
            if visibleSelected.count > 1, visibleSelected.contains(id) {
                payload = .rootRepos(visibleSelected)
            }
        }
        dragStartedAt = .now()
        activeDrag = payload
        return payload.itemProvider()
    }

    func endDrag() {
        activeDrag = nil
        dragStartedAt = nil
    }

    /// Preserves display order while user is navigating/inspecting so background updates never cause row jumping
    private var stableOrderIDs: [UUID] = []
    private var stableStatusBuckets: [UUID: Int] = [:]
    private var bannerTask: Task<Void, Never>?

    private var configFileURL: URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/GitBoard", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("board.json")
    }

    init() {
        load()
        recomputeOrder()
    }

    // MARK: - Derived Collections & Counts

    var allRepos: [RepoEntry] {
        config.groups.flatMap(\.repos) + config.ungroupedRepos
    }

    var totalRepoCount: Int { allRepos.count }

    var needsAttentionCount: Int {
        allRepos.filter { statusFor($0).needsAttention }.count
    }

    var conflictRepoCount: Int {
        allRepos.filter { statusFor($0).hasAnyConflict }.count
    }

    var criticalRepoCount: Int {
        scopedReposBeforeQuickFilter.filter {
            let s = statusFor($0)
            return s.hasAnyConflict || s.isUnreadable || s.isStale
        }.count
    }

    var localChangesRepoCount: Int {
        scopedReposBeforeQuickFilter.filter { statusFor($0).hasAnyLocalChanges }.count
    }

    var remoteDeltaRepoCount: Int {
        scopedReposBeforeQuickFilter.filter { statusFor($0).hasAnyRemoteDelta }.count
    }

    var cleanRepoCount: Int {
        scopedReposBeforeQuickFilter.filter { statusFor($0).isConfirmedClean }.count
    }

    var selectedRepo: RepoEntry? {
        guard let id = selectedRepoID else { return nil }
        return allRepos.first(where: { $0.id == id })
    }

    var hasActiveFilter: Bool {
        sidebarScope != .all
            || statusQuickFilter != nil
            || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func statusFor(_ repo: RepoEntry) -> RepoStatus {
        statuses[repo.id] ?? RepoStatus(path: repo.path)
    }

    func groupName(for repo: RepoEntry) -> String? {
        config.groups.first(where: { g in g.repos.contains(where: { $0.id == repo.id }) })?.name
    }

    struct GroupHealth {
        var critical = 0
        var attention = 0
        var clean = 0
        var unchecked = 0
        var total = 0

        var subtitle: String {
            var parts: [String] = []
            if attention > 0 { parts.append("\(attention) 需处理") }
            if unchecked > 0 { parts.append("\(unchecked) 待检查") }
            if clean > 0 { parts.append(clean == total ? "全部干净" : "\(clean) 干净") }
            parts.append("共 \(total)")
            return parts.joined(separator: " · ")
        }

        var accent: Color? { critical > 0 ? .red : (attention > 0 ? .orange : nil) }
    }

    func groupHealth(for repos: [RepoEntry]) -> GroupHealth {
        var health = GroupHealth()
        for repo in repos {
            let status = statusFor(repo)
            health.total += 1
            if status.hasAnyConflict || status.isUnreadable || status.isStale { health.critical += 1 }
            if status.needsAttention { health.attention += 1 }
            if status.isConfirmedClean { health.clean += 1 }
            if status.isPendingInitialScan { health.unchecked += 1 }
        }
        return health
    }

    private var scopedReposBeforeQuickFilter: [RepoEntry] {
        switch sidebarScope {
        case .all:
            return allRepos
        case .needsAttention:
            return allRepos.filter { statusFor($0).needsAttention }
        case .group(let gid):
            return config.groups.first(where: { $0.id == gid })?.repos ?? []
        case .ungrouped:
            return config.ungroupedRepos
        case .repo(let id):
            return allRepos.filter { $0.id == id }
        }
    }

    var displayedRepos: [RepoEntry] {
        var list = scopedReposBeforeQuickFilter

        if let qf = statusQuickFilter {
            list = list.filter { repo in
                let st = statusFor(repo)
                switch qf {
                case .critical: return st.hasAnyConflict || st.isUnreadable || st.isStale
                case .localChanges: return st.hasAnyLocalChanges
                case .remoteDelta: return st.hasAnyRemoteDelta
                case .clean: return st.isConfirmedClean
                }
            }
        }

        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered: [RepoEntry]
        if q.isEmpty {
            filtered = list
        } else {
            filtered = list.filter { repo in
                if repo.name.lowercased().contains(q) { return true }
                if repo.path.lowercased().contains(q) { return true }
                let st = statusFor(repo)
                if st.allWorktrees.contains(where: { $0.branch.lowercased().contains(q) || $0.path.lowercased().contains(q) }) {
                    return true
                }
                if st.searchableBranches.contains(where: { $0.lowercased().contains(q) }) { return true }
                if let gn = groupName(for: repo)?.lowercased(), gn.contains(q) {
                    return true
                }
                return false
            }
        }

        let orderIndex = Dictionary(uniqueKeysWithValues: stableOrderIDs.enumerated().map { ($1, $0) })
        return filtered.sorted { a, b in
            let ia = orderIndex[a.id] ?? Int.max
            let ib = orderIndex[b.id] ?? Int.max
            if ia != ib { return ia < ib }
            return compareBySpec(a, b)
        }
    }

    struct TableSection: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let accentColor: Color?
        let repos: [RepoEntry]
    }

    var tableSections: [TableSection] {
        let visible = displayedRepos
        guard !visible.isEmpty else { return [] }

        switch groupingMode {
        case .byGroup:
            if case .repo = sidebarScope {
                return [TableSection(id: "ungrouped", title: "", subtitle: "", accentColor: nil, repos: visible)]
            }
            // When already inside a single group, show one clean section
            if case .group(let gid) = sidebarScope,
               let g = config.groups.first(where: { $0.id == gid })
            {
                let health = groupHealth(for: visible)
                return [TableSection(
                    id: g.id.uuidString,
                    title: g.name,
                    subtitle: health.subtitle,
                    accentColor: health.accent,
                    repos: visible
                )]
            }

            var sections: [TableSection] = []
            let visibleIDs = Set(visible.map(\.id))

            for g in config.groups {
                let matching = g.repos.filter { visibleIDs.contains($0.id) }
                guard !matching.isEmpty else { continue }
                let health = groupHealth(for: matching)
                sections.append(TableSection(
                    id: g.id.uuidString,
                    title: g.name,
                    subtitle: health.subtitle,
                    accentColor: health.accent,
                    repos: matching
                ))
            }

            let ungrouped = config.ungroupedRepos.filter { visibleIDs.contains($0.id) }
            if !ungrouped.isEmpty {
                let health = groupHealth(for: ungrouped)
                sections.append(TableSection(
                    id: "ungrouped",
                    title: "",
                    subtitle: health.subtitle,
                    accentColor: health.accent,
                    repos: ungrouped
                ))
            }
            return sections

        case .byStatus:
            let titles = ["冲突", "失联 / 无法读取", "有本地改动", "有远端差异", "状态干净", "待检查"]
            let tones: [Color?] = [.red, .red, .orange, .accentColor, nil, nil]
            return titles.indices.compactMap { bucket in
                let repos = visible.filter { (stableStatusBuckets[$0.id] ?? statusFor($0).sortPriority) == bucket }
                guard !repos.isEmpty else { return nil }
                let drifted = repos.contains { statusFor($0).sortPriority != bucket }
                let title = drifted ? "原排序：\(titles[bucket])" : titles[bucket]
                let subtitle = drifted ? "\(repos.count) 个 · 待应用最新排序" : "\(repos.count) 个仓库"
                return TableSection(id: "st-\(bucket)", title: title, subtitle: subtitle,
                                    accentColor: drifted ? nil : tones[bucket], repos: repos)
            }
        }
    }

    private func compareBySpec(_ a: RepoEntry, _ b: RepoEntry) -> Bool {
        let pa = statusFor(a).sortPriority
        let pb = statusFor(b).sortPriority
        if pa != pb { return pa < pb }
        return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
    }

    func recomputeOrder() {
        let repos = allRepos
        stableOrderIDs = repos.sorted(by: compareBySpec).map(\.id)
        stableStatusBuckets = Dictionary(uniqueKeysWithValues: repos.map { ($0.id, statusFor($0).sortPriority) })
        hasPendingReorder = false
    }

    func clearFilters() {
        sidebarScope = .all
        statusQuickFilter = nil
        searchText = ""
        recomputeOrder()
    }

    func showBanner(_ message: String, isError: Bool = false) {
        bannerTask?.cancel()
        statusBannerMessage = message
        statusBannerIsError = isError
        bannerTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled {
                statusBannerMessage = nil
            }
        }
    }

    // MARK: - Selection, Worktree Expansion & Keyboard Navigation

    func selectRepo(_ repoID: UUID?) {
        if !selectedStandaloneRepoIDs.isEmpty { selectedStandaloneRepoIDs.removeAll() }
        selectedRepoID = repoID
        if let repoID, let repo = allRepos.first(where: { $0.id == repoID }) {
            Task { await loadDetailsIfNeeded(for: repo, force: false) }
        }
    }

    func toggleStandaloneRepoSelection(_ id: UUID) {
        let standalone = Set(config.ungroupedRepos.map(\.id))
        guard standalone.contains(id) else { return }
        if selectedStandaloneRepoIDs.isEmpty, let current = selectedRepoID, standalone.contains(current),
           displayedRepos.contains(where: { $0.id == current }) {
            selectedStandaloneRepoIDs.insert(current)
        }
        if selectedStandaloneRepoIDs.remove(id) == nil {
            selectedStandaloneRepoIDs.insert(id)
        }
        if let selectedRepoID, selectedStandaloneRepoIDs.contains(selectedRepoID) { return }
        // An unselected row must not stay highlighted as the inspector's active repository.
        let remaining = selectedStandaloneRepoIDs
        let primary = config.rootItems.compactMap { item -> UUID? in
            guard case .repo(let repoID) = item, remaining.contains(repoID) else { return nil }
            return repoID
        }.first
        selectedRepoID = primary
        if let primary, let repo = config.ungroupedRepos.first(where: { $0.id == primary }) {
            Task { await loadDetailsIfNeeded(for: repo, force: false) }
        }
    }

    func selectRelative(_ delta: Int) {
        let list = tableSections.flatMap(\.repos)
        guard !list.isEmpty else { return }
        guard let currentID = selectedRepoID,
              let idx = list.firstIndex(where: { $0.id == currentID })
        else {
            selectRepo(delta >= 0 ? list.first?.id : list.last?.id)
            return
        }
        let nextIdx = max(0, min(list.count - 1, idx + delta))
        selectRepo(list[nextIdx].id)
    }

    func toggleWorktreesExpanded(_ repoID: UUID) {
        if expandedRepoIDs.contains(repoID) {
            expandedRepoIDs.remove(repoID)
        } else {
            expandedRepoIDs.insert(repoID)
        }
    }

    func setWorktreesExpanded(_ repoID: UUID, expanded: Bool) {
        if expanded {
            expandedRepoIDs.insert(repoID)
        } else {
            expandedRepoIDs.remove(repoID)
        }
    }

    func toggleInspectorForSelection() {
        if selectedRepoID == nil, let first = displayedRepos.first {
            selectRepo(first.id)
            showInspector = true
            return
        }
        showInspector.toggle()
        if showInspector, let repo = selectedRepo {
            Task { await loadDetailsIfNeeded(for: repo, force: false) }
        }
    }

    func setAppearance(_ appearance: AppAppearance) {
        config.appearance = appearance
        save()
    }

    var installedTerminalOptions: [TerminalAppOption] {
        TerminalAppOption.knownOrdered.filter { opt in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: opt.rawValue) != nil
        }
    }

    var customTerminalDisplayName: String? {
        guard let path = config.customTerminalAppPath, !path.isEmpty else { return nil }
        return ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    var activeTerminalDisplayName: String {
        switch config.preferredTerminal {
        case .auto:
            if let first = installedTerminalOptions.first {
                return first.shortName
            }
            return "Terminal"
        case .custom:
            return customTerminalDisplayName ?? "Terminal"
        default:
            return config.preferredTerminal.shortName
        }
    }

    func setPreferredTerminal(_ option: TerminalAppOption) {
        config.preferredTerminal = option
        save()
        showBanner("默认终端已切换为 \(activeTerminalDisplayName)")
    }

    func pickCustomTerminalApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "设为默认终端"
        panel.message = "选择要用于打开仓库目录的终端应用（.app）"
        if panel.runModal() == .OK, let url = panel.url {
            config.customTerminalAppPath = url.path
            config.preferredTerminal = .custom
            save()
            showBanner("默认终端已设为 \(activeTerminalDisplayName)")
        }
    }

    // MARK: - Persistence & SourceTree Import

    func load() {
        if let data = try? Data(contentsOf: configFileURL),
           let decoded = try? JSONDecoder().decode(BoardConfig.self, from: data)
        {
            config = decoded
            return
        }

        if FileManager.default.fileExists(atPath: SourceTreeImporter.defaultPlistURL.path),
           let imported = try? SourceTreeImporter.importFromDefaultLocation(),
           (!imported.groups.isEmpty || !imported.ungroupedRepos.isEmpty)
        {
            config = imported
            save()
        }
    }

    func save() {
        if !config.rootOrder.isEmpty {
            let order = config.rootItems
            if order != config.rootOrder { config.rootOrder = order }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(config) {
            try? data.write(to: configFileURL, options: .atomic)
        }
    }

    func importFromSourceTree(replaceExisting: Bool) {
        do {
            let imported = try SourceTreeImporter.importFromDefaultLocation()
            if replaceExisting {
                config.groups = imported.groups
                config.ungroupedRepos = imported.ungroupedRepos
                config.rootOrder = []
                selectedStandaloneRepoIDs.removeAll()
            } else {
                var existingPaths = Set(allRepos.map(\.path))
                for group in imported.groups {
                    let newRepos = group.repos.filter { !existingPaths.contains($0.path) }
                    for r in newRepos { existingPaths.insert(r.path) }
                    if let idx = config.groups.firstIndex(where: { $0.name == group.name }) {
                        config.groups[idx].repos.append(contentsOf: newRepos)
                    } else if !newRepos.isEmpty {
                        var g = group
                        g.repos = newRepos
                        config.groups.append(g)
                    }
                }
                for repo in imported.ungroupedRepos where !existingPaths.contains(repo.path) {
                    existingPaths.insert(repo.path)
                    config.ungroupedRepos.append(repo)
                }
            }
            save()
            recomputeOrder()
            showBanner("已从 SourceTree 导入 \(imported.groups.count) 个分组，共 \(imported.groups.flatMap(\.repos).count + imported.ungroupedRepos.count) 个仓库")
            Task { await refreshAllLocal(preserveOrder: false) }
        } catch {
            showBanner("导入 SourceTree 失败：\(error.localizedDescription)", isError: true)
        }
    }

    // MARK: - Group & Repo Management

    var allGroupsExpanded: Bool {
        config.groups.allSatisfy(\.isExpanded)
    }

    func toggleGroupExpanded(_ groupID: UUID) {
        guard let idx = config.groups.firstIndex(where: { $0.id == groupID }) else { return }
        config.groups[idx].isExpanded.toggle()
        save()
    }

    func setAllGroupsExpanded(_ expanded: Bool) {
        for idx in config.groups.indices {
            config.groups[idx].isExpanded = expanded
        }
        save()
    }

    func moveGroup(_ groupID: UUID, offset: Int) {
        let order = config.rootItems
        guard let index = order.firstIndex(of: .group(groupID)),
              order.indices.contains(index + offset) else { return }
        reorderRoot(.group(groupID), relativeTo: order[index + offset], after: offset > 0)
    }

    func reorderRoot(_ item: BoardDragItem, relativeTo anchor: BoardDragItem, after: Bool) {
        applyRootReorder { $0.reorderRoot(item, relativeTo: anchor, after: after) }
    }

    @discardableResult
    func reorderRootRepos(_ ids: Set<UUID>, relativeTo anchor: BoardDragItem, after: Bool) -> Bool {
        applyRootReorder { $0.reorderRootRepos(ids, relativeTo: anchor, after: after) }
    }

    @discardableResult
    private func applyRootReorder(_ reorder: (inout BoardConfig) -> Bool) -> Bool {
        let entered = DispatchTime.now()
        var next = config
        guard reorder(&next), next != config else { return false }
        config = next
        save()
        let handledMS = (DispatchTime.now().uptimeNanoseconds - entered.uptimeNanoseconds) / 1_000_000
        if let dragStartedAt {
            let gestureMS = (entered.uptimeNanoseconds - dragStartedAt.uptimeNanoseconds) / 1_000_000
            dragLog.info("Root reorder: gesture \(gestureMS, privacy: .public) ms, apply and save \(handledMS, privacy: .public) ms")
        }
        return true
    }

    func reorderRepo(draggedID: UUID, targetRepoID: UUID, targetGroupID: UUID?, insertAfter: Bool) {
        guard draggedID != targetRepoID else { return }
        if targetGroupID == nil {
            reorderRoot(.repo(draggedID), relativeTo: .repo(targetRepoID), after: insertAfter)
            return
        }

        var found: RepoEntry?
        for gIdx in config.groups.indices {
            if let rIdx = config.groups[gIdx].repos.firstIndex(where: { $0.id == draggedID }) {
                found = config.groups[gIdx].repos.remove(at: rIdx)
                break
            }
        }
        if found == nil, let rIdx = config.ungroupedRepos.firstIndex(where: { $0.id == draggedID }) {
            found = config.ungroupedRepos.remove(at: rIdx)
        }
        guard let repo = found else { return }

        if let targetGroupID, let gIdx = config.groups.firstIndex(where: { $0.id == targetGroupID }) {
            selectedStandaloneRepoIDs.remove(draggedID)
            if let tIdx = config.groups[gIdx].repos.firstIndex(where: { $0.id == targetRepoID }) {
                let insertIdx = max(0, min(config.groups[gIdx].repos.count, insertAfter ? tIdx + 1 : tIdx))
                config.groups[gIdx].repos.insert(repo, at: insertIdx)
            } else {
                config.groups[gIdx].repos.append(repo)
            }
        } else {
            if let tIdx = config.ungroupedRepos.firstIndex(where: { $0.id == targetRepoID }) {
                let insertIdx = max(0, min(config.ungroupedRepos.count, insertAfter ? tIdx + 1 : tIdx))
                config.ungroupedRepos.insert(repo, at: insertIdx)
            } else {
                config.ungroupedRepos.append(repo)
            }
        }
        save()
    }

    func fetchGroup(_ group: RepoGroup) async {
        let repos = group.repos
        guard !repos.isEmpty else { return }
        for r in repos {
            var cur = statusFor(r)
            cur.isFetching = true
            statuses[r.id] = cur
        }
        var failCount = 0
        await withTaskGroup(of: (RepoEntry, CommandResult, RepoStatus).self) { taskGroup in
            for repo in repos {
                taskGroup.addTask {
                    let res = await GitService.fetch(in: repo.path)
                    let st = await GitService.scanRepository(at: repo.path)
                    return (repo, res, st)
                }
            }
            for await (repo, res, fresh) in taskGroup {
                if res.succeeded {
                    var ok = fresh
                    ok.isFetching = false
                    let completed = Date()
                    config.lastSuccessfulFetchByRepoID[repo.id] = completed
                    ok.lastFetchAt = completed
                    applyScanResult(ok, for: repo)
                } else {
                    failCount += 1
                    var prev = statuses[repo.id] ?? fresh
                    prev.isFetching = false
                    prev.isStale = true
                    let err = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    prev.staleReason = "获取远端失败：\(err.isEmpty ? "请检查网络或鉴权" : err)"
                    statuses[repo.id] = prev
                }
            }
        }
        if let sel = selectedRepo {
            await loadDetailsIfNeeded(for: sel, force: true)
        }
        checkPendingReorder()
        save()
        if failCount == 0 {
            showBanner("分组「\(group.name)」远端获取完成（\(repos.count) 个仓库）")
        } else {
            showBanner("分组「\(group.name)」远端获取完成，\(failCount) 个失败", isError: true)
        }
    }

    func addGroup(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        config.groups.append(RepoGroup(name: trimmed, isExpanded: true, repos: []))
        save()
    }

    func renameGroup(_ groupID: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = config.groups.firstIndex(where: { $0.id == groupID }) else { return }
        config.groups[idx].name = trimmed
        save()
    }

    func deleteGroup(_ groupID: UUID, moveReposToUngrouped: Bool = true) {
        guard let idx = config.groups.firstIndex(where: { $0.id == groupID }) else { return }
        let removed = config.groups.remove(at: idx)
        if case .group(let activeID) = sidebarScope, activeID == groupID {
            sidebarScope = .all
        }
        if moveReposToUngrouped {
            config.ungroupedRepos.append(contentsOf: removed.repos)
        }
        save()
        recomputeOrder()
    }

    func addRepo(path: String, customName: String? = nil, toGroup groupID: UUID? = nil) {
        let cleanPath = (path as NSString).standardizingPath
        let name = (customName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? (cleanPath as NSString).lastPathComponent

        if allRepos.contains(where: { $0.path == cleanPath }) {
            showBanner("仓库「\(name)」已在看板中")
            return
        }

        let entry = RepoEntry(name: name, path: cleanPath)
        if let groupID, let idx = config.groups.firstIndex(where: { $0.id == groupID }) {
            config.groups[idx].repos.append(entry)
        } else {
            config.ungroupedRepos.append(entry)
        }
        save()
        recomputeOrder()
        Task { await refreshLocal(repo: entry, preserveOrder: false) }
    }

    func renameRepo(_ repoID: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        for gIdx in config.groups.indices {
            if let rIdx = config.groups[gIdx].repos.firstIndex(where: { $0.id == repoID }) {
                config.groups[gIdx].repos[rIdx].name = trimmed
                save()
                return
            }
        }
        if let rIdx = config.ungroupedRepos.firstIndex(where: { $0.id == repoID }) {
            config.ungroupedRepos[rIdx].name = trimmed
            save()
        }
    }

    func setRepoIconOverride(_ repoID: UUID, kind: RepoProjectKind?) {
        for gIdx in config.groups.indices {
            if let rIdx = config.groups[gIdx].repos.firstIndex(where: { $0.id == repoID }) {
                config.groups[gIdx].repos[rIdx].iconOverride = kind
                save()
                return
            }
        }
        if let rIdx = config.ungroupedRepos.firstIndex(where: { $0.id == repoID }) {
            config.ungroupedRepos[rIdx].iconOverride = kind
            save()
        }
    }

    func moveRepo(_ repoID: UUID, toGroup targetGroupID: UUID?) {
        var found: RepoEntry?
        for gIdx in config.groups.indices {
            if let rIdx = config.groups[gIdx].repos.firstIndex(where: { $0.id == repoID }) {
                found = config.groups[gIdx].repos.remove(at: rIdx)
                break
            }
        }
        if found == nil, let rIdx = config.ungroupedRepos.firstIndex(where: { $0.id == repoID }) {
            found = config.ungroupedRepos.remove(at: rIdx)
        }
        guard let repo = found else { return }

        if let targetGroupID, let idx = config.groups.firstIndex(where: { $0.id == targetGroupID }) {
            selectedStandaloneRepoIDs.remove(repoID)
            config.groups[idx].repos.append(repo)
        } else {
            config.ungroupedRepos.append(repo)
        }
        save()
    }

    func removeRepo(_ repoID: UUID) {
        if case .repo(let selectedID) = sidebarScope, selectedID == repoID { sidebarScope = .all }
        config.lastSuccessfulFetchByRepoID.removeValue(forKey: repoID)
        for gIdx in config.groups.indices {
            config.groups[gIdx].repos.removeAll { $0.id == repoID }
        }
        config.ungroupedRepos.removeAll { $0.id == repoID }
        statuses.removeValue(forKey: repoID)
        details.removeValue(forKey: repoID)
        expandedRepoIDs.remove(repoID)
        selectedStandaloneRepoIDs.remove(repoID)
        if selectedRepoID == repoID { selectedRepoID = nil }
        save()
        recomputeOrder()
    }

    func pickAndAddRepo(toGroup groupID: UUID? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "添加到看板"
        panel.message = "选择一个或多个本地 Git 仓库目录"
        if panel.runModal() == .OK {
            for url in panel.urls {
                addRepo(path: url.path, toGroup: groupID)
            }
        }
    }

    func handleDroppedURLs(_ urls: [URL], toGroup groupID: UUID? = nil) {
        var added = 0
        for url in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                let before = allRepos.count
                addRepo(path: url.path, toGroup: groupID)
                if allRepos.count > before { added += 1 }
            }
        }
        if added > 0 {
            showBanner("已添加 \(added) 个仓库")
        }
    }

    // MARK: - Local Read-Only Refresh (Never runs Fetch, never blocks keyboard)

    func refreshLocal(repo: RepoEntry, preserveOrder: Bool = true) async {
        var current = statusFor(repo)
        current.isRefreshing = true
        statuses[repo.id] = current

        let fresh = await GitService.scanRepository(at: repo.path)
        applyScanResult(fresh, for: repo)

        if selectedRepoID == repo.id {
            await loadDetailsIfNeeded(for: repo, force: true)
        }

        if preserveOrder {
            checkPendingReorder()
        } else {
            recomputeOrder()
        }
    }

    func refreshAllLocal(preserveOrder: Bool) async {
        guard !isRefreshingAll else { return }
        isRefreshingAll = true
        defer {
            isRefreshingAll = false
            lastLocalRefreshAt = Date()
        }

        let repos = allRepos
        for r in repos {
            var cur = statusFor(r)
            cur.isRefreshing = true
            statuses[r.id] = cur
        }

        await withTaskGroup(of: (RepoEntry, RepoStatus).self) { group in
            var iterator = repos.makeIterator()
            let maxConcurrency = 6
            for _ in 0..<maxConcurrency {
                if let repo = iterator.next() {
                    group.addTask {
                        let st = await GitService.scanRepository(at: repo.path)
                        return (repo, st)
                    }
                }
            }
            while let (repo, fresh) = await group.next() {
                applyScanResult(fresh, for: repo)
                if let nextRepo = iterator.next() {
                    group.addTask {
                        let st = await GitService.scanRepository(at: nextRepo.path)
                        return (nextRepo, st)
                    }
                }
            }
        }

        if let sel = selectedRepo {
            await loadDetailsIfNeeded(for: sel, force: true)
        }

        if preserveOrder && selectedRepoID != nil {
            checkPendingReorder()
        } else {
            recomputeOrder()
        }

        // Auto-select top-priority repository on initial load so Inspector immediately shows useful state
        if selectedRepoID == nil, let first = displayedRepos.first {
            selectRepo(first.id)
        }
    }

    private func applyScanResult(_ fresh: RepoStatus, for repo: RepoEntry) {
        let previous = statuses[repo.id]
        // Spec §4: If scan timed out / failed AND we already had a valid previous snapshot, preserve previous result & mark stale!
        if let err = fresh.scanError,
           !fresh.isMissing,
           !fresh.isNotGitRepo,
           let prev = previous,
           prev.lastCheckedAt != nil,
           !prev.isMissing,
           !prev.isNotGitRepo
        {
            var preserved = prev
            preserved.isRefreshing = false
            preserved.lastFetchAt = config.lastSuccessfulFetchByRepoID[repo.id]
            if fresh.lastFetchAt != nil { preserved.isFetching = false }
            preserved.isStale = true
            preserved.staleReason = err
            statuses[repo.id] = preserved
            return
        }

        var updated = fresh
        updated.isRefreshing = false
        updated.lastFetchAt = config.lastSuccessfulFetchByRepoID[repo.id]
        updated.isFetching = fresh.lastFetchAt == nil && (previous?.isFetching ?? false)
        statuses[repo.id] = updated
    }

    private func checkPendingReorder() {
        let idealOrder = allRepos.sorted(by: compareBySpec).map(\.id)
        hasPendingReorder = idealOrder != stableOrderIDs || allRepos.contains { stableStatusBuckets[$0.id] != statusFor($0).sortPriority }
    }

    func loadDetailsIfNeeded(for repo: RepoEntry, force: Bool) async {
        if !force, details[repo.id] != nil { return }
        guard !loadingDetailRepoIDs.contains(repo.id) else { return }
        loadingDetailRepoIDs.insert(repo.id)
        defer { loadingDetailRepoIDs.remove(repo.id) }

        let snapshot = await GitService.loadBranchDetails(in: repo.path)
        details[repo.id] = snapshot
    }

    // MARK: - Explicit Fetch (Strictly user-initiated, separated from local refresh)

    func fetch(repo: RepoEntry) async {
        guard !isFetchingAll, !statusFor(repo).isFetching else { return }
        var cur = statusFor(repo)
        cur.isFetching = true
        statuses[repo.id] = cur

        let res = await GitService.fetch(in: repo.path)
        var fresh = await GitService.scanRepository(at: repo.path)
        fresh.isFetching = false
        if res.succeeded {
            let completed = Date()
            config.lastSuccessfulFetchByRepoID[repo.id] = completed
            fresh.lastFetchAt = completed
            save()
            applyScanResult(fresh, for: repo)
            showBanner("「\(repo.name)」远端获取完成")
        } else {
            var prev = statuses[repo.id] ?? fresh
            prev.isFetching = false
            prev.isStale = true
            let err = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            prev.staleReason = "获取远端失败：\(err.isEmpty ? "请检查网络或鉴权" : err)"
            statuses[repo.id] = prev
            showBanner("「\(repo.name)」获取远端失败：\(err.isEmpty ? "请检查网络或鉴权" : err)", isError: true)
        }

        if selectedRepoID == repo.id {
            await loadDetailsIfNeeded(for: repo, force: true)
        }
        checkPendingReorder()
    }

    func fetchAll() async {
        guard !isFetchingAll, !allRepos.contains(where: { statusFor($0).isFetching }) else { return }
        isFetchingAll = true
        defer { isFetchingAll = false }

        let repos = allRepos
        for r in repos {
            var cur = statusFor(r)
            cur.isFetching = true
            statuses[r.id] = cur
        }

        var failCount = 0
        await withTaskGroup(of: (RepoEntry, CommandResult, RepoStatus).self) { group in
            var iterator = repos.makeIterator()
            let maxConcurrency = 4
            for _ in 0..<maxConcurrency {
                if let repo = iterator.next() {
                    group.addTask {
                        let r = await GitService.fetch(in: repo.path)
                        let st = await GitService.scanRepository(at: repo.path)
                        return (repo, r, st)
                    }
                }
            }
            while let (repo, res, fresh) = await group.next() {
                if res.succeeded {
                    var ok = fresh
                    ok.isFetching = false
                    let completed = Date()
                    config.lastSuccessfulFetchByRepoID[repo.id] = completed
                    ok.lastFetchAt = completed
                    applyScanResult(ok, for: repo)
                } else {
                    failCount += 1
                    var prev = statuses[repo.id] ?? fresh
                    prev.isFetching = false
                    prev.isStale = true
                    let err = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    prev.staleReason = "获取远端失败：\(err.isEmpty ? "请检查网络或鉴权" : err)"
                    statuses[repo.id] = prev
                }
                if let nextRepo = iterator.next() {
                    group.addTask {
                        let r = await GitService.fetch(in: nextRepo.path)
                        let st = await GitService.scanRepository(at: nextRepo.path)
                        return (nextRepo, r, st)
                    }
                }
            }
        }

        if let sel = selectedRepo {
            await loadDetailsIfNeeded(for: sel, force: true)
        }
        checkPendingReorder()

        save()
        if failCount == 0 {
            showBanner("全部远端获取完成（\(repos.count) 个仓库）")
        } else {
            showBanner("全部远端获取完成，\(failCount) 个失败（已保留原状态并标注失败原因）", isError: true)
        }
    }

    // MARK: - External Read-Only Open & Clipboard Helpers

    func copyText(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showBanner("已复制\(label)：\(text)")
    }

    func openInSourceTree(path: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-a", "Sourcetree", path]
        try? proc.run()
    }

    func openInFinder(path: String) {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
    }

    func openInTerminal(path: String) {
        let dirURL = URL(fileURLWithPath: path)
        let cfg = NSWorkspace.OpenConfiguration()

        func launch(appURL: URL) {
            NSWorkspace.shared.open([dirURL], withApplicationAt: appURL, configuration: cfg) { _, error in
                if let error {
                    Task { @MainActor in
                        self.showBanner("打开终端失败：\(error.localizedDescription)", isError: true)
                    }
                }
            }
        }

        switch config.preferredTerminal {
        case .custom:
            if let customPath = config.customTerminalAppPath,
               FileManager.default.fileExists(atPath: customPath)
            {
                launch(appURL: URL(fileURLWithPath: customPath))
                return
            }
            showBanner("未找到自定义终端，已回退到系统终端", isError: true)
        case .auto:
            for opt in TerminalAppOption.knownOrdered {
                if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: opt.rawValue) {
                    launch(appURL: appURL)
                    return
                }
            }
        default:
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: config.preferredTerminal.rawValue) {
                launch(appURL: appURL)
                return
            }
            showBanner("未找到「\(config.preferredTerminal.displayName)」，已回退到系统终端", isError: true)
        }

        if let fallback = NSWorkspace.shared.urlForApplication(withBundleIdentifier: TerminalAppOption.terminal.rawValue) {
            launch(appURL: fallback)
            return
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-a", "Terminal", path]
        try? proc.run()
    }
}
