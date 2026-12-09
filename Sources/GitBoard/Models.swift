import Foundation
import SwiftUI

// MARK: - Sidebar Scope & Persistence Models

enum SidebarScope: Hashable {
    case all
    case needsAttention
    case group(UUID)
    case ungrouped
    case repo(UUID)
}

enum AppAppearance: String, Codable, CaseIterable, Identifiable {
    case system = "跟随系统"
    case light = "浅色"
    case dark = "深色"

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum TerminalAppOption: String, Codable, CaseIterable, Identifiable, Hashable {
    case auto = "auto"
    case rex = "com.superlogical.rex"
    case iterm = "com.googlecode.iterm2"
    case ghostty = "com.mitchellh.ghostty"
    case warp = "dev.warp.Warp-Stable"
    case kitty = "net.kovidgoyal.kitty"
    case wezterm = "com.github.wez.wezterm"
    case alacritty = "org.alacritty"
    case terminal = "com.apple.Terminal"
    case custom = "custom"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "自动检测"
        case .rex: return "Rex"
        case .iterm: return "iTerm2"
        case .ghostty: return "Ghostty"
        case .warp: return "Warp"
        case .kitty: return "Kitty"
        case .wezterm: return "WezTerm"
        case .alacritty: return "Alacritty"
        case .terminal: return "终端 (Terminal)"
        case .custom: return "自定义终端"
        }
    }

    var shortName: String {
        switch self {
        case .terminal: return "Terminal"
        default: return displayName
        }
    }

    /// Priority order when `.auto` is selected.
    static let knownOrdered: [TerminalAppOption] = [
        .rex, .iterm, .ghostty, .warp, .kitty, .wezterm, .alacritty, .terminal
    ]
}

enum BoardDragItem: Hashable, Codable {
    case repo(UUID)
    case group(UUID)

    var payload: String {
        switch self {
        case .repo(let id): return "gitboard-repo:\(id.uuidString)"
        case .group(let id): return "gitboard-group:\(id.uuidString)"
        }
    }

    static func parse(_ string: String) -> BoardDragItem? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("gitboard-repo:"),
           let id = UUID(uuidString: String(trimmed.dropFirst("gitboard-repo:".count)))
        {
            return .repo(id)
        }
        if trimmed.hasPrefix("gitboard-group:"),
           let id = UUID(uuidString: String(trimmed.dropFirst("gitboard-group:".count)))
        {
            return .group(id)
        }
        return nil
    }
}

/// Drag session data stays separate from the individual items persisted in rootOrder.
enum BoardDragPayload: Equatable {
    case single(BoardDragItem)
    case rootRepos(Set<UUID>)

    var payload: String {
        switch self {
        case .single(let item): return item.payload
        case .rootRepos(let ids):
            return "gitboard-root-repos:" + ids.map(\.uuidString).sorted().joined(separator: ",")
        }
    }

    static func parse(_ string: String) -> Self? {
        if let item = BoardDragItem.parse(string) { return .single(item) }
        let prefix = "gitboard-root-repos:"
        guard string.hasPrefix(prefix) else { return nil }
        let parts = string.dropFirst(prefix.count).split(separator: ",", omittingEmptySubsequences: false)
        let ids = Set(parts.compactMap { UUID(uuidString: String($0)) })
        guard ids.count > 1, ids.count == parts.count else { return nil }
        return .rootRepos(ids)
    }
}

struct BoardConfig: Codable, Equatable {
    // Separate membership from the board's mixed top-level display order.
    var rootOrder: [BoardDragItem] = []
    var groups: [RepoGroup] = []
    var ungroupedRepos: [RepoEntry] = []
    var appearance: AppAppearance = .system
    var preferredTerminal: TerminalAppOption = .auto
    var customTerminalAppPath: String? = nil
    var lastSuccessfulFetchByRepoID: [UUID: Date] = [:]

    init(
        groups: [RepoGroup] = [],
        ungroupedRepos: [RepoEntry] = [],
        appearance: AppAppearance = .system,
        preferredTerminal: TerminalAppOption = .auto,
        customTerminalAppPath: String? = nil
    ) {
        self.groups = groups
        self.ungroupedRepos = ungroupedRepos
        self.appearance = appearance
        self.preferredTerminal = preferredTerminal
        self.customTerminalAppPath = customTerminalAppPath
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rootOrder = try c.decodeIfPresent([BoardDragItem].self, forKey: .rootOrder) ?? []
        groups = try c.decodeIfPresent([RepoGroup].self, forKey: .groups) ?? []
        ungroupedRepos = try c.decodeIfPresent([RepoEntry].self, forKey: .ungroupedRepos) ?? []
        appearance = try c.decodeIfPresent(AppAppearance.self, forKey: .appearance) ?? .system
        preferredTerminal = try c.decodeIfPresent(TerminalAppOption.self, forKey: .preferredTerminal) ?? .auto
        customTerminalAppPath = try c.decodeIfPresent(String.self, forKey: .customTerminalAppPath)
        lastSuccessfulFetchByRepoID = try c.decodeIfPresent([UUID: Date].self, forKey: .lastSuccessfulFetchByRepoID) ?? [:]
    }
}

extension BoardConfig {
    var rootItems: [BoardDragItem] {
        let all: [BoardDragItem] = groups.map { .group($0.id) }
            + ungroupedRepos.map { .repo($0.id) }
        let valid = Set(all)
        var seen: Set<BoardDragItem> = []
        return (rootOrder + all).filter { valid.contains($0) && seen.insert($0).inserted }
    }

    @discardableResult
    mutating func reorderRoot(_ item: BoardDragItem, relativeTo anchor: BoardDragItem, after: Bool) -> Bool {
        var order = rootItems
        guard item != anchor, order.contains(anchor) else { return false }
        if let old = order.firstIndex(of: item) {
            order.remove(at: old)
        } else if case .repo(let id) = item,
                  let g = groups.firstIndex(where: { $0.repos.contains(where: { $0.id == id }) }),
                  let r = groups[g].repos.firstIndex(where: { $0.id == id }) {
            let repo = groups[g].repos.remove(at: r)
            ungroupedRepos.append(repo)
        } else {
            return false
        }
        guard let index = order.firstIndex(of: anchor) else { return false }
        order.insert(item, at: index + (after ? 1 : 0))
        applyRootOrder(order)
        return true
    }

    @discardableResult
    mutating func reorderRootRepos(_ ids: Set<UUID>, relativeTo anchor: BoardDragItem, after: Bool) -> Bool {
        let current = rootItems
        let items = Set(ids.map(BoardDragItem.repo))
        guard items.count > 1, !items.contains(anchor), items.isSubset(of: Set(current)) else { return false }
        // Preserve their order on the board, independent of the order in which they were picked.
        let moving = current.filter { items.contains($0) }
        var next = current.filter { !items.contains($0) }
        guard let index = next.firstIndex(of: anchor) else { return false }
        next.insert(contentsOf: moving, at: index + (after ? 1 : 0))
        guard next != current else { return false }
        applyRootOrder(next)
        return true
    }

    private mutating func applyRootOrder(_ order: [BoardDragItem]) {
        rootOrder = order
        // Keep the same relative order in the sidebar and older readers of the configuration.
        let groupByID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        let repoByID = Dictionary(uniqueKeysWithValues: ungroupedRepos.map { ($0.id, $0) })
        groups = order.compactMap { if case .group(let id) = $0 { return groupByID[id] }; return nil }
        ungroupedRepos = order.compactMap { if case .repo(let id) = $0 { return repoByID[id] }; return nil }
    }
}

struct RepoGroup: Identifiable, Codable, Equatable, Hashable {
    var id: UUID = UUID()
    var name: String
    var isExpanded: Bool = true
    var repos: [RepoEntry] = []
}

enum RepoProjectKind: String, Codable, CaseIterable, Identifiable, Hashable {
    case ios
    case android
    case harmonyOS
    case reactNative
    case flutter
    case miniProgram
    case web
    case backend
    case fastlane
    case swift
    case cliTool
    case generic

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ios: return "iOS"
        case .android: return "Android"
        case .harmonyOS: return "HarmonyOS"
        case .reactNative: return "React Native"
        case .flutter: return "Flutter"
        case .miniProgram: return "小程序"
        case .web: return "Web / H5"
        case .backend: return "服务端"
        case .fastlane: return "Fastlane / CI"
        case .swift: return "Swift"
        case .cliTool: return "工具 / 脚本"
        case .generic: return "通用代码"
        }
    }

    var symbolName: String {
        switch self {
        case .ios: return "iphone"
        case .android: return "cpu"
        case .harmonyOS: return "hexagon"
        case .reactNative: return "atom"
        case .flutter: return "sparkles"
        case .miniProgram: return "app.dashed"
        case .web: return "globe"
        case .backend: return "server.rack"
        case .fastlane: return "bolt.fill"
        case .swift: return "swift"
        case .cliTool: return "terminal"
        case .generic: return "chevron.left.forwardslash.chevron.right"
        }
    }
}

struct RepoEntry: Identifiable, Codable, Equatable, Hashable {
    var id: UUID = UUID()
    var name: String
    var path: String
    var iconOverride: RepoProjectKind? = nil
}

// MARK: - Strict Read-Only Git Status & Worktree Models

enum RemoteSyncState: Equatable {
    case inSync
    case delta(ahead: Int, behind: Int)
    case noUpstream
    case neverFetched
    case scanFailed
    case missing
}

struct WorktreeStatus: Identifiable, Equatable, Hashable {
    var id: String { path }
    var path: String
    var isMain: Bool
    var branch: String = "—"
    var isDetached: Bool = false
    var isBare: Bool = false
    var isLocked: Bool = false
    var isPrunable: Bool = false
    var upstream: String? = nil
    var ahead: Int = 0
    var behind: Int = 0
    var divergenceKnown = false
    var stagedCount: Int = 0
    var unstagedCount: Int = 0
    var untrackedCount: Int = 0
    var conflictCount: Int = 0
    var lastCommitSubject: String = ""
    var lastCommitRelativeTime: String = ""
    var isMissing: Bool = false
    var scanError: String? = nil

    var displayName: String {
        if isMain { return "主工作树" }
        return (path as NSString).lastPathComponent
    }

    var hasConflict: Bool { conflictCount > 0 }

    var isUnreadable: Bool {
        isMissing || isPrunable || scanError != nil
    }

    var hasLocalChanges: Bool {
        conflictCount > 0 || stagedCount > 0 || unstagedCount > 0 || untrackedCount > 0
    }

    var hasRemoteDelta: Bool {
        upstream != nil && divergenceKnown && (ahead > 0 || behind > 0)
    }

    var needsAttention: Bool {
        hasConflict || isUnreadable || hasLocalChanges || hasRemoteDelta
    }

    func remoteState(lastFetchAt: Date?) -> RemoteSyncState {
        if isMissing || isPrunable { return .missing }
        if scanError != nil { return .scanFailed }
        guard upstream != nil else { return .noUpstream }
        guard divergenceKnown else { return .neverFetched }
        if ahead > 0 || behind > 0 {
            return .delta(ahead: ahead, behind: behind)
        }
        if lastFetchAt == nil {
            return .neverFetched
        }
        return .inSync
    }

    var localChangeTokens: [String] {
        var parts: [String] = []
        if conflictCount > 0 { parts.append("冲突 \(conflictCount)") }
        if stagedCount > 0 { parts.append("已暂存 \(stagedCount)") }
        if unstagedCount > 0 { parts.append("未暂存 \(unstagedCount)") }
        if untrackedCount > 0 { parts.append("未跟踪 \(untrackedCount)") }
        return parts
    }
}

struct LocalBranchSummary: Identifiable, Equatable, Hashable {
    var id: String { name }
    let name: String
    let isCurrentMain: Bool
    let upstream: String?
    let checkedOutWorktreePath: String?

    var isCheckedOut: Bool {
        checkedOutWorktreePath != nil && !(checkedOutWorktreePath?.isEmpty ?? true)
    }
}

struct RepoDetailSnapshot: Equatable {
    var localBranches: [LocalBranchSummary] = []
    var remoteBranches: [String] = []
    var loadedAt: Date = Date()
    var error: String? = nil
}

struct RepoStatus: Equatable {
    var mainWorktree: WorktreeStatus
    var linkedWorktrees: [WorktreeStatus] = []
    var searchableBranches: [String] = []
    var detectedKind: RepoProjectKind = .generic
    var lastCheckedAt: Date? = nil
    var lastFetchAt: Date? = nil
    var isMissing: Bool = false
    var isNotGitRepo: Bool = false
    var scanError: String? = nil
    var isStale: Bool = false
    var staleReason: String? = nil
    var isRefreshing: Bool = false
    var isFetching: Bool = false

    init(path: String = "") {
        self.mainWorktree = WorktreeStatus(path: path, isMain: true)
    }

    var allWorktrees: [WorktreeStatus] {
        [mainWorktree] + linkedWorktrees
    }

    var worktreeCount: Int {
        if isMissing || isNotGitRepo { return 0 }
        return allWorktrees.count
    }

    var hasAnyConflict: Bool {
        allWorktrees.contains { $0.hasConflict }
    }

    var otherWorktreeConflictCount: Int {
        linkedWorktrees.reduce(0) { $0 + $1.conflictCount }
    }

    var otherWorktreeChangedCount: Int {
        linkedWorktrees.filter { $0.hasLocalChanges }.count
    }

    var otherWorktreeUnreadableCount: Int {
        linkedWorktrees.filter { $0.isUnreadable }.count
    }

    var otherWorktreeRemoteDeltaCount: Int {
        linkedWorktrees.filter { $0.hasRemoteDelta }.count
    }

    var hasOtherWorktreeAnomalies: Bool {
        otherWorktreeConflictCount > 0
            || otherWorktreeChangedCount > 0
            || otherWorktreeUnreadableCount > 0
            || otherWorktreeRemoteDeltaCount > 0
    }

    var isUnreadable: Bool {
        isMissing
            || isNotGitRepo
            || scanError != nil
            || allWorktrees.contains { $0.isUnreadable }
    }

    var hasAnyLocalChanges: Bool {
        allWorktrees.contains { $0.hasLocalChanges }
    }

    var hasAnyRemoteDelta: Bool {
        allWorktrees.contains { $0.hasRemoteDelta }
    }

    var needsAttention: Bool {
        hasAnyConflict || isUnreadable || isStale || hasAnyLocalChanges || hasAnyRemoteDelta
    }

    var mainRemoteState: RemoteSyncState {
        if isMissing { return .missing }
        if isNotGitRepo || isStale || scanError != nil { return .scanFailed }
        return mainWorktree.remoteState(lastFetchAt: lastFetchAt)
    }

    var isPendingInitialScan: Bool { lastCheckedAt == nil && !isUnreadable && !isStale }

    var isConfirmedClean: Bool { !isPendingInitialScan && !needsAttention }

    /// Spec §2 default sort priority:
    /// 0: 冲突 -> 1: 无法读取/过期失败 -> 2: 有本地改动 -> 3: 有远端差异 -> 4: 干净
    var sortPriority: Int {
        if hasAnyConflict { return 0 }
        if isUnreadable || isStale { return 1 }
        if hasAnyLocalChanges { return 2 }
        if hasAnyRemoteDelta { return 3 }
        return isPendingInitialScan ? 5 : 4
    }
}

// MARK: - Path Formatting Utility

enum PathDisplay {
    static func shortened(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let normalized: String
        if path == home || path.hasPrefix(home + "/") {
            normalized = "~" + path.dropFirst(home.count)
        } else {
            normalized = path
        }
        let comps = normalized.split(separator: "/", omittingEmptySubsequences: false)
        if comps.count <= 4 {
            return normalized
        }
        let head = comps.prefix(2).joined(separator: "/")
        let tail = comps.suffix(2).joined(separator: "/")
        return "\(head)/…/\(tail)"
    }
}
