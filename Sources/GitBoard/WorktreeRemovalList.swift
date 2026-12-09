import SwiftUI

struct WorktreeRemovalControls {
    let toolbar: AnyView
    let row: (WorktreeStatus) -> AnyView
}

/// Shared inline controls. Only the final destructive confirmation opens an alert.
struct WorktreeRemovalList<Content: View>: View {
    let repoPath: String
    let worktrees: [WorktreeStatus]
    let onRemoved: () -> Void
    let onError: (String) -> Void
    @ViewBuilder let content: (WorktreeRemovalControls) -> Content

    @State private var states: [String: WorktreeRemovalService.State] = [:]
    @State private var removed: [String: RemovalKind] = [:]
    @State private var confirmation: Confirmation?
    @State private var confirming = false
    @State private var deletingPath: String?
    @State private var revision = 0

    private enum RemovalKind: Sendable {
        case directory
        case staleRecord

        var eligibleState: WorktreeRemovalService.State {
            switch self {
            case .directory: .eligible
            case .staleRecord: .staleRecordEligible
            }
        }

        var actionLabel: String { "删除…" }
        var confirmLabel: String { "删除工作树" }
        var completedLabel: String { "已删除" }
        var title: String { "删除这个工作树？" }

        var scope: String {
            switch self {
            case .directory: "只移除本地工作树目录，保留分支。"
            case .staleRecord: "该工作树的目录已经不存在。删除会永久移除这一个工作树，保留分支。"
            }
        }
    }

    private struct Confirmation {
        let target: WorktreeStatus
        let kind: RemovalKind
    }

    private struct Scan: Equatable {
        var path: String
        var worktrees: [WorktreeStatus]
        var revision: Int
    }

    var body: some View {
        let scan = Scan(path: repoPath, worktrees: worktrees.map { wt in
            var stable = wt
            stable.lastCommitRelativeTime = ""
            stable.lastCommitSubject = ""
            return stable
        }, revision: revision)
        content(WorktreeRemovalControls(toolbar: AnyView(toolbar), row: { AnyView(controls(for: $0)) }))
            .task(id: scan) { await inspect() }
            .alert(confirmation?.kind.title ?? "", isPresented: $confirming, presenting: confirmation) { request in
                Button(request.kind.confirmLabel, role: .destructive) { delete(request) }
                Button("取消", role: .cancel) { }
            } message: { request in
                Text("\(request.target.displayName)\n\(PathDisplay.shortened(request.target.path))\n\n\(request.kind.scope) 删除前会再次核验。")
            }
    }

    private var toolbar: some View {
        Button {
            states.removeAll()
            revision += 1
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .help("重新核验各工作树能否删除，不执行 Fetch")
        .accessibilityLabel("重新核验删除条件")
        .disabled(deletingPath != nil)
        .controlSize(.small)
        .fixedSize()
    }

    @ViewBuilder
    private func controls(for wt: WorktreeStatus) -> some View {
        if let kind = removed[wt.path] {
            Label(kind.completedLabel, systemImage: "checkmark")
                .foregroundStyle(.secondary)
        } else if deletingPath == wt.path {
            Label("删除中…", systemImage: "clock")
                .foregroundStyle(StudioPalette.textMuted)
        } else if states[wt.path] == .eligible {
            removalButton(wt, kind: .directory)
        } else if states[wt.path] == .staleRecordEligible {
            removalButton(wt, kind: .staleRecord)
        } else if let state = states[wt.path] {
            Label(state.label, systemImage: "lock")
                .foregroundStyle(state == .unpublished ? StudioPalette.critical : StudioPalette.textSecondary)
                .help("不可删除：\(state.label)")
                .accessibilityLabel("不可删除：\(state.label)")
        } else {
            Label("核验中…", systemImage: "clock")
                .foregroundStyle(StudioPalette.textMuted)
        }
    }

    private func removalButton(_ worktree: WorktreeStatus, kind: RemovalKind) -> some View {
        Button {
            guard deletingPath == nil, states[worktree.path] == kind.eligibleState,
                  removed[worktree.path] == nil else { return }
            confirmation = Confirmation(target: worktree, kind: kind)
            confirming = true
        } label: {
            Label(kind.actionLabel, systemImage: "trash")
                .foregroundStyle(StudioPalette.critical)
        }
        .buttonStyle(.plain)
        .help(kind.scope)
        .accessibilityLabel("\(kind.confirmLabel) \(worktree.displayName)")
        .disabled(deletingPath != nil)
    }

    private func inspect() async {
        let paths = worktrees.map(\.path)
        let repo = repoPath
        let registered = Set(paths)
        removed = removed.filter { registered.contains($0.key) }
        states.removeAll()
        await withTaskGroup(of: (String, WorktreeRemovalService.State).self) { group in
            var pending = paths.makeIterator()
            for _ in 0..<min(3, paths.count) {
                guard let path = pending.next() else { break }
                group.addTask { (path, WorktreeRemovalService.inspect(repo: repo, worktree: path)) }
            }
            for await (path, state) in group {
                if Task.isCancelled { group.cancelAll(); return }
                if removed[path] == nil { states[path] = state }
                if let next = pending.next() {
                    group.addTask { (next, WorktreeRemovalService.inspect(repo: repo, worktree: next)) }
                }
            }
        }
    }

    private func delete(_ request: Confirmation) {
        let path = request.target.path
        let kind = request.kind
        guard deletingPath == nil, states[path] == kind.eligibleState, removed[path] == nil else { return }
        deletingPath = path
        let repo = repoPath
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                switch kind {
                case .directory: WorktreeRemovalService.remove(repo: repo, worktree: path)
                case .staleRecord: WorktreeRemovalService.removeStaleRecord(repo: repo, worktree: path)
                }
            }.value
            deletingPath = nil
            states[path] = result
            if result == kind.eligibleState {
                removed[path] = kind
                onRemoved()
            } else {
                onError("\(request.target.displayName)：\(result.label)")
            }
        }
    }
}
