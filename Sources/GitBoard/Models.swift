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

struct BoardConfig: Codable, Equatable {
    var groups: [RepoGroup] = []
    var ungroupedRepos: [RepoEntry] = []
    var appearance: AppAppearance = .system
    var lastSuccessfulFetchByRepoID: [UUID: Date] = [:]

    init(
        groups: [RepoGroup] = [],
        ungroupedRepos: [RepoEntry] = [],
        appearance: AppAppearance = .system
    ) {
        self.groups = groups
        self.ungroupedRepos = ungroupedRepos
        self.appearance = appearance
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        groups = try c.decodeIfPresent([RepoGroup].self, forKey: .groups) ?? []
        ungroupedRepos = try c.decodeIfPresent([RepoEntry].self, forKey: .ungroupedRepos) ?? []
        appearance = try c.decodeIfPresent(AppAppearance.self, forKey: .appearance) ?? .system
        lastSuccessfulFetchByRepoID = try c.decodeIfPresent([UUID: Date].self, forKey: .lastSuccessfulFetchByRepoID) ?? [:]
    }
}

struct RepoGroup: Identifiable, Codable, Equatable, Hashable {
    var id: UUID = UUID()
    var name: String
    var isExpanded: Bool = true
    var repos: [RepoEntry] = []
}

struct RepoEntry: Identifiable, Codable, Equatable, Hashable {
    var id: UUID = UUID()
    var name: String
    var path: String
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
