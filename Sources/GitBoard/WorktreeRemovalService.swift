import Darwin
import Foundation

enum WorktreeRemovalService {
    enum State: Equatable, Sendable {
        case eligible
        case staleRecordEligible
        case staleRecoveryRequired
        case staleCleanupFailed
        case primary
        case detached
        case detachedHistoryUnverified
        case detachedRemoteUnverified
        case dirty(tracked: Int, untracked: Int, ignored: Int)
        case noTrackingRemote
        case unavailable
        case locked
        case unpublished
        case remoteUnverified
        case gitRefused

        var label: String {
            switch self {
            case .eligible: "可删除"
            case .staleRecordEligible: "可移除失联记录"
            case .staleRecoveryRequired: "登记未自动恢复，已保留恢复备份"
            case .staleCleanupFailed: "失联登记已移除，但元数据清理未完成"
            case .primary: "主工作树不可删除"
            case .detached: "游离 HEAD（目录存在），不可删除"
            case .detachedHistoryUnverified: "游离 HEAD，无法核验本地历史"
            case .detachedRemoteUnverified: "游离 HEAD，无法确认全部提交已推送"
            case let .dirty(tracked, untracked, ignored):
                [(tracked, "项改动"), (untracked, "项未跟踪"), (ignored, "项被忽略")]
                    .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " · ")
            case .noTrackingRemote: "未配置可核验的唯一远端"
            case .unavailable: "工作树失联或已变化"
            case .locked: "工作树已锁定"
            case .unpublished: "分支未推送或有未推送提交"
            case .remoteUnverified: "无法确认分支已推送"
            case .gitRefused: "Git 拒绝删除"
            }
        }
    }

    private struct RegisteredTree: Equatable {
        var path = ""
        var commit = ""
        var branch = ""
        var locked = false
        var prunable = false
        var detached = false
    }

    private struct Record: Equatable {
        let commonDir: String
        let path: String
        let device: dev_t
        let inode: ino_t
    }

    private struct DetachedHistory: Equatable {
        let headLog: Data
        let previousHead: Data?
        let commits: Set<String>
    }

    private struct ConfiguredRemote: Equatable {
        let name: String
        let url: String
    }

    private enum Publication: Equatable {
        case branch(ConfiguredRemote, ref: String)
        case detached(DetachedHistory, [ConfiguredRemote])
    }

    private struct VerifiedTarget: Equatable {
        let tree: RegisteredTree
        let publication: Publication
        let primaryPath: String
        let staleRecord: Record?

        var readPath: String { staleRecord == nil ? tree.path : primaryPath }
        var permission: State { staleRecord == nil ? .eligible : .staleRecordEligible }
    }

    private struct GitResult {
        let code: Int32
        let output: Data
        var text: String { String(decoding: output, as: UTF8.self) }
        var succeeded: Bool { code == 0 }
    }

    private enum Refusal: Error {
        case state(State)
    }

    // Serializes proof-and-remove sequences so two views cannot remove concurrently.
    private static let lock = NSLock()

    static func inspect(repo: String, worktree: String) -> State {
        do {
            let target = try verifyLocal(repo: repo, worktree: worktree)
            return try verifyPublished(target)
        } catch Refusal.state(let state) {
            return state
        } catch {
            return .unavailable
        }
    }

    static func remove(repo: String, worktree: String) -> State {
        remove(repo: repo, worktree: worktree, staleOnly: false)
    }

    static func removeStaleRecord(repo: String, worktree: String) -> State {
        remove(repo: repo, worktree: worktree, staleOnly: true)
    }

    private static func remove(repo: String, worktree: String, staleOnly: Bool) -> State {
        lock.lock()
        defer { lock.unlock() }
        do {
            let checked = try verifyLocal(repo: repo, worktree: worktree)
            guard (checked.staleRecord != nil) == staleOnly else { return .unavailable }
            let published = try verifyPublished(checked)
            guard published == checked.permission else { return published }
            // Refuse if the path, HEAD, branch or upstream changed while checking the remote.
            let current = try verifyLocal(repo: repo, worktree: worktree)
            guard checked == current else { return .unavailable }
            if let record = current.staleRecord {
                return removeVerifiedStaleRecord(record, target: current)
            }
            let result = try git(current.primaryPath, ["worktree", "remove", "--", current.tree.path], timeout: 20)
            return result.succeeded ? .eligible : .gitRefused
        } catch Refusal.state(let state) {
            return state
        } catch {
            return .unavailable
        }
    }

    private static func verifyLocal(repo: String, worktree: String) throws -> VerifiedTarget {
        let list = try git(repo, ["worktree", "list", "--porcelain", "-z"])
        guard list.succeeded else { throw Refusal.state(.unavailable) }
        let trees = parseWorktrees(list.output)
        let path = standardized(worktree)
        guard let index = trees.firstIndex(where: { standardized($0.path) == path }) else {
            throw Refusal.state(.unavailable)
        }
        guard index > 0 else { throw Refusal.state(.primary) }
        let tree = trees[index]
        guard !tree.locked else { throw Refusal.state(.locked) }
        guard !tree.path.isEmpty, validObjectID(tree.commit) else { throw Refusal.state(.unavailable) }
        if tree.prunable || !FileManager.default.fileExists(atPath: tree.path) {
            guard tree.prunable, parentProvesPathAbsent(tree.path) else { throw Refusal.state(.unavailable) }
            let primary = trees[0].path
            let record = try verifyStaleRecord(tree, primaryPath: primary)
            if tree.detached {
                let history = try readDetachedHistory(recordPath: record.path, commit: tree.commit)
                let remotes = try git(primary, ["remote"])
                guard remotes.succeeded else { throw Refusal.state(.detachedRemoteUnverified) }
                let configured = remotes.text.split(separator: "\n").compactMap {
                    try? configuredRemote(String($0), at: primary)
                }
                guard !configured.isEmpty else { throw Refusal.state(.detachedRemoteUnverified) }
                return VerifiedTarget(tree: tree, publication: .detached(history, configured),
                                      primaryPath: primary, staleRecord: record)
            }
            guard tree.branch.hasPrefix("refs/heads/") else { throw Refusal.state(.unavailable) }
            return try verifyTracking(tree, primaryPath: primary, record: record)
        }
        guard !tree.detached, tree.branch.hasPrefix("refs/heads/") else {
            throw Refusal.state(.detached)
        }
        let top = try git(tree.path, ["rev-parse", "--show-toplevel"])
        guard top.succeeded, standardized(top.text.trimmingCharacters(in: .newlines)) == path else {
            throw Refusal.state(.unavailable)
        }
        let treeCommon = try git(tree.path, ["rev-parse", "--path-format=absolute", "--git-common-dir"])
        let repoCommon = try git(repo, ["rev-parse", "--path-format=absolute", "--git-common-dir"])
        guard treeCommon.succeeded, repoCommon.succeeded, !treeCommon.output.isEmpty,
              standardized(treeCommon.text.trimmingCharacters(in: .newlines))
                == standardized(repoCommon.text.trimmingCharacters(in: .newlines))
        else { throw Refusal.state(.unavailable) }
        let head = try git(tree.path, ["symbolic-ref", "--quiet", "HEAD"])
        let commit = try git(tree.path, ["rev-parse", "--verify", "HEAD"])
        guard head.succeeded, commit.succeeded, head.text.trimmingCharacters(in: .newlines) == tree.branch,
              commit.text.trimmingCharacters(in: .newlines) == tree.commit
        else { throw Refusal.state(.unavailable) }
        let status = try git(tree.path, ["status", "--porcelain=v1", "-z", "--ignored=matching", "--untracked-files=all", "--ignore-submodules=none"])
        guard status.succeeded else { throw Refusal.state(.unavailable) }
        if !status.output.isEmpty {
            var tracked = 0, untracked = 0, ignored = 0
            var records = status.output.split(separator: 0).makeIterator()
            while let record = records.next() {
                let code = Array(record.prefix(2))
                guard code.count == 2, record.count > 3, record.dropFirst(2).first == 32 else {
                    throw Refusal.state(.unavailable)
                }
                if code == [33, 33] { ignored += 1 }
                else if code == [63, 63] { untracked += 1 }
                else {
                    tracked += 1
                    // In porcelain -z a rename/copy has a second, NUL-delimited source path.
                    if code.contains(82) || code.contains(67) { _ = records.next() }
                }
            }
            throw Refusal.state(.dirty(tracked: tracked, untracked: untracked, ignored: ignored))
        }

        return try verifyTracking(tree, primaryPath: trees[0].path, record: nil)
    }

    private static func verifyTracking(_ tree: RegisteredTree, primaryPath: String, record: Record?) throws -> VerifiedTarget {
        let readPath = record == nil ? tree.path : primaryPath
        let tracking = try git(readPath, ["for-each-ref", "--format=%(upstream:remotename)%00%(upstream:remoteref)", "--", tree.branch])
        guard tracking.succeeded else { throw Refusal.state(.remoteUnverified) }
        let parts = tracking.text.trimmingCharacters(in: .newlines).split(separator: "\0", omittingEmptySubsequences: false)
        guard parts.count == 2 else { throw Refusal.state(.remoteUnverified) }
        let remote: String
        if parts[0].isEmpty && parts[1].isEmpty {
            // No configured upstream is not proof that this branch was never pushed.
            // Only probe the identical branch name on a single configured remote, never guess.
            let remotes = try git(readPath, ["remote"])
            guard remotes.succeeded else { throw Refusal.state(.remoteUnverified) }
            let names = remotes.text.split(separator: "\n")
            guard names.count == 1 else { throw Refusal.state(.noTrackingRemote) }
            remote = String(names[0])
        } else {
            guard !parts[0].isEmpty, !parts[1].isEmpty else { throw Refusal.state(.remoteUnverified) }
            remote = String(parts[0])
        }
        let configured = try configuredRemote(remote, at: readPath)
        return VerifiedTarget(tree: tree, publication: .branch(configured, ref: tree.branch),
                              primaryPath: primaryPath, staleRecord: record)
    }

    private static func configuredRemote(_ name: String, at path: String) throws -> ConfiguredRemote {
        guard !name.isEmpty, name != ".", !name.hasPrefix("-") else {
            throw Refusal.state(.remoteUnverified)
        }
        // ls-remote interprets a missing remote name as a URL or a local path.
        let result = try git(path, ["remote", "get-url", name])
        let url = result.text.trimmingCharacters(in: .newlines)
        guard result.succeeded, !url.isEmpty else { throw Refusal.state(.remoteUnverified) }
        return ConfiguredRemote(name: name, url: url)
    }

    private static func verifyPublished(_ target: VerifiedTarget) throws -> State {
        guard case let .branch(remote, ref) = target.publication else {
            if case let .detached(history, remotes) = target.publication {
                return try verifyDetachedPublished(target, history: history, remotes: remotes)
            }
            return .unavailable
        }
        let result = try git(target.readPath, ["ls-remote", "--exit-code", "--refs", "--", remote.name, ref], timeout: 12)
        if result.code == 2 { return .unpublished }
        guard result.succeeded else { return .remoteUnverified }
        let lines = result.text.split(separator: "\n")
        guard lines.count == 1 else { return .remoteUnverified }
        let remoteLine = lines[0].split(separator: "\t", omittingEmptySubsequences: false)
        guard remoteLine.count == 2, remoteLine[1] == ref, validObjectID(String(remoteLine[0])) else {
            return .remoteUnverified
        }
        let remoteCommit = String(remoteLine[0])
        if remoteCommit == target.tree.commit { return target.permission }
        // Never fetch implicitly. If the live head is not locally present we cannot prove reachability.
        let ancestry = try git(target.readPath, ["merge-base", "--is-ancestor", target.tree.commit, remoteCommit])
        if ancestry.succeeded { return target.permission }
        return ancestry.code == 1 ? .unpublished : .remoteUnverified
    }

    private static func verifyDetachedPublished(_ target: VerifiedTarget, history: DetachedHistory,
                                                remotes: [ConfiguredRemote]) throws -> State {
        // Shortlist local tips containing HEAD to avoid an ancestry command per advertised branch.
        // They are only candidates: an identical object must also be advertised by a live remote now.
        let local = try git(target.readPath, ["for-each-ref", "--contains=" + target.tree.commit,
                                             "--format=%(objectname)", "refs/remotes", "refs/heads"])
        guard local.succeeded else { return .detachedRemoteUnverified }
        let localTips = Set(local.text.split(separator: "\n").map(String.init)).union(history.commits)
        var tried: Set<String> = []
        for remote in remotes {
            // Pass the verified configured URL so disappearance or reassignment of its name cannot
            // silently turn that name into an unrelated local path while probing publication.
            guard let live = try? git(target.readPath, ["ls-remote", "--exit-code", "--refs", "--heads", "--",
                                                        remote.url], timeout: 12), live.succeeded else { continue }
            for line in live.text.split(separator: "\n") {
                let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard fields.count == 2, fields[1].hasPrefix("refs/heads/") else { continue }
                let tip = String(fields[0])
                guard validObjectID(tip), localTips.contains(tip), tried.insert(tip).inserted else { continue }
                if history.commits == [tip] { return .staleRecordEligible }
                // All commits reachable from the single live tip, including both sides of reflog moves.
                let check = try git(target.readPath, ["rev-list", "-n", "1"] + history.commits.sorted() + ["--not", tip, "--"])
                if check.succeeded, check.output.isEmpty { return .staleRecordEligible }
            }
        }
        return .detachedRemoteUnverified
    }

    private static func readDetachedHistory(recordPath: String, commit: String) throws -> DetachedHistory {
        let failure = Refusal.state(.detachedHistoryUnverified)
        // HEAD must still be a detached object ID; this exact on-disk check can also run after quarantine.
        guard let head = boundedRecordFile(recordPath + "/HEAD", maxBytes: 256),
              String(decoding: head, as: UTF8.self).trimmingCharacters(in: .newlines) == commit,
              statAt(recordPath + "/logs", mode: S_IFDIR) != nil,
              let log = boundedRecordFile(recordPath + "/logs/HEAD", maxBytes: 262144),
              log.last == 10 else { throw failure }
        var commits: Set<String> = [commit]
        var last: String?
        for entry in log.split(separator: 10) {
            let fields = entry.split(separator: 32, maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3 else { throw failure }
            let old = String(decoding: fields[0], as: UTF8.self)
            let new = String(decoding: fields[1], as: UTF8.self)
            guard validObjectID(old), validObjectID(new), old.count == commit.count, new.count == commit.count,
                  new.contains(where: { $0 != "0" }) else { throw failure }
            if old.contains(where: { $0 != "0" }) { commits.insert(old) }
            commits.insert(new)
            last = new
            guard commits.count <= 128 else { throw failure }
        }
        guard last == commit else { throw failure }

        let previousPath = recordPath + "/ORIG_HEAD"
        var metadata = stat()
        let previous: Data?
        if lstat(previousPath, &metadata) == 0 {
            guard let data = boundedRecordFile(previousPath, maxBytes: 256) else { throw failure }
            let id = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
            guard validObjectID(id), id.count == commit.count, id.contains(where: { $0 != "0" }) else { throw failure }
            commits.insert(id)
            previous = data
        } else {
            guard errno == ENOENT else { throw failure }
            previous = nil
        }
        // Worktree-private refs could still anchor commits not listed in the HEAD reflog.
        // Treat any entries there as unknown and leave such registrations alone.
        for folder in ["/refs", "/logs/refs"] {
            let directory = recordPath + folder
            if lstat(directory, &metadata) == 0 {
                guard metadata.st_mode & S_IFMT == S_IFDIR,
                      let contents = try? FileManager.default.contentsOfDirectory(atPath: directory),
                      contents.isEmpty else { throw failure }
            } else if errno != ENOENT {
                throw failure
            }
        }
        return DetachedHistory(headLog: log, previousHead: previous, commits: commits)
    }

    private static func boundedRecordFile(_ path: String, maxBytes: Int) -> Data? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
              (1...off_t(maxBytes)).contains(metadata.st_size),
              let data = try? file.read(upToCount: maxBytes + 1), data.count == Int(metadata.st_size) else { return nil }
        return data
    }

    /// A missing mount, inaccessible directory or dangling symlink is not evidence of deletion.
    private static func parentProvesPathAbsent(_ path: String) -> Bool {
        guard path.hasPrefix("/"), !path.hasSuffix("/") else { return false }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let parent = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        guard !name.isEmpty, name != ".", name != "..", parent.path != "/",
              physicalPath(parent.path) == parent.path,
              !["/Volumes", "/Network", "/net", "/automount"].contains(where: {
                  parent.path == $0 || parent.path.hasPrefix($0 + "/")
              }),
              let volume = try? parent.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsInternalKey]),
              volume.volumeIsLocal == true, volume.volumeIsInternal == true else { return false }
        let directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return false }
        defer { close(directory) }
        var metadata = stat()
        return fstatat(directory, name, &metadata, AT_SYMLINK_NOFOLLOW) == -1 && errno == ENOENT
    }

    private static func physicalPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(validatingUTF8: resolved)
    }

    private static func statAt(_ path: String, mode: mode_t) -> stat? {
        var metadata = stat()
        guard lstat(path, &metadata) == 0, metadata.st_mode & S_IFMT == mode else { return nil }
        return metadata
    }

    private static func verifyStaleRecord(_ tree: RegisteredTree, primaryPath: String) throws -> Record {
        let commonDirResult = try git(primaryPath, ["rev-parse", "--path-format=absolute", "--git-common-dir"])
        guard commonDirResult.succeeded, commonDirResult.text.hasPrefix("/"),
              let commonDir = physicalPath(commonDirResult.text.trimmingCharacters(in: .newlines)) else {
            throw Refusal.state(.unavailable)
        }
        let adminRoot = URL(fileURLWithPath: commonDir, isDirectory: true).appendingPathComponent("worktrees")
        guard statAt(adminRoot.path, mode: S_IFDIR) != nil else { throw Refusal.state(.unavailable) }
        let expected = URL(fileURLWithPath: tree.path, isDirectory: true).appendingPathComponent(".git")
        let entries = try FileManager.default.contentsOfDirectory(at: adminRoot, includingPropertiesForKeys: nil)
        let matches: [Record] = entries.compactMap { entry in
            let link = entry.appendingPathComponent("gitdir")
            guard let identity = statAt(entry.path, mode: S_IFDIR),
                  let file = statAt(link.path, mode: S_IFREG), (1...65536).contains(file.st_size),
                  let value = try? String(contentsOf: link, encoding: .utf8) else { return nil }
            let target = value.hasSuffix("\n") ? String(value.dropLast()) : value
            let linkTarget = URL(fileURLWithPath: target, relativeTo: entry.appendingPathComponent("", isDirectory: true))
                .standardizedFileURL.path
            guard linkTarget == expected.standardizedFileURL.path else { return nil }
            return Record(commonDir: commonDir, path: entry.path, device: identity.st_dev, inode: identity.st_ino)
        }
        guard matches.count == 1, let record = matches.first,
              statAt(record.path + "/index", mode: S_IFREG) != nil else { throw Refusal.state(.unavailable) }
        // Preserve metadata needed to resume interrupted operations, even when no folder is present.
        for marker in ["locked", "index.lock", "MERGE_HEAD", "REBASE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD",
                       "BISECT_START", "rebase-merge", "rebase-apply", "sequencer"] {
            var metadata = stat()
            guard lstat(record.path + "/" + marker, &metadata) == -1, errno == ENOENT else {
                throw Refusal.state(.unavailable)
            }
        }
        let context = ["--git-dir=" + record.path, "--work-tree=" + primaryPath]
        let head = try git(primaryPath, context + ["symbolic-ref", "--quiet", "HEAD"])
        let commit = try git(primaryPath, context + ["rev-parse", "--verify", "HEAD"])
        let common = try git(primaryPath, context + ["rev-parse", "--path-format=absolute", "--git-common-dir"])
        let headMatches = tree.detached
            ? head.code == 1 && head.output.isEmpty && tree.branch.isEmpty
            : head.succeeded && head.text.trimmingCharacters(in: .newlines) == tree.branch
        guard headMatches, commit.succeeded, commit.text.trimmingCharacters(in: .newlines) == tree.commit,
              common.succeeded, physicalPath(common.text.trimmingCharacters(in: .newlines)) == commonDir else {
            throw Refusal.state(.unavailable)
        }
        let index = try git(primaryPath, context + ["diff", "--cached", "--name-only", "-z", "--no-ext-diff",
                                                       "--ignore-submodules=none", tree.commit, "--"])
        guard index.succeeded else { throw Refusal.state(.unavailable) }
        let staged = index.output.split(separator: 0).count
        if staged > 0 { throw Refusal.state(.dirty(tracked: staged, untracked: 0, ignored: 0)) }
        return record
    }

    private static func removeVerifiedStaleRecord(_ record: Record, target: VerifiedTarget) -> State {
        let worktree = target.tree.path
        let checkpoint = URL(fileURLWithPath: record.commonDir, isDirectory: true)
            .appendingPathComponent("gitboard-stale-" + UUID().uuidString, isDirectory: true)
        let saved = checkpoint.appendingPathComponent(URL(fileURLWithPath: record.path).lastPathComponent)
        guard mkdir(checkpoint.path, 0o700) == 0 else { return .gitRefused }
        // Remove the empty checkpoint on success or after restoring a revived registration.
        var keepCheckpoint = false
        defer { if !keepCheckpoint { _ = rmdir(checkpoint.path) } }
        guard parentProvesPathAbsent(worktree),
              let before = statAt(record.path, mode: S_IFDIR),
              before.st_dev == record.device, before.st_ino == record.inode else { return .unavailable }
        // Unlike git worktree remove, this cannot delete a directory that has just reappeared.
        // Moving precisely one registration out of worktrees is sufficient to remove it from Git's list.
        guard renamex_np(record.path, saved.path, UInt32(RENAME_EXCL)) == 0 else { return .gitRefused }
        if let after = statAt(saved.path, mode: S_IFDIR),
           after.st_dev == record.device, after.st_ino == record.inode,
           detachedHistoryUnchanged(target, at: saved.path), parentProvesPathAbsent(worktree) {
            // The exact verified metadata is now isolated in a fresh private directory.
            // Since the registered checkout is still absent, remove only that metadata.
            do {
                try FileManager.default.removeItem(at: saved)
                return rmdir(checkpoint.path) == 0 ? .staleRecordEligible : .staleCleanupFailed
            } catch {
                // Never restore a partially removed registration.
                keepCheckpoint = true
                return .staleCleanupFailed
            }
        }
        if renamex_np(saved.path, record.path, UInt32(RENAME_EXCL)) == 0 { return .unavailable }
        keepCheckpoint = true
        return .staleRecoveryRequired
    }

    private static func detachedHistoryUnchanged(_ target: VerifiedTarget, at path: String) -> Bool {
        guard case let .detached(history, _) = target.publication else { return true }
        return (try? readDetachedHistory(recordPath: path, commit: target.tree.commit)) == history
    }

    private static func parseWorktrees(_ data: Data) -> [RegisteredTree] {
        var trees: [RegisteredTree] = []
        var tree = RegisteredTree()
        for field in String(decoding: data, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: false) {
            if field.isEmpty {
                if !tree.path.isEmpty { trees.append(tree) }
                tree = RegisteredTree()
            } else if field.hasPrefix("worktree ") {
                tree.path = String(field.dropFirst(9))
            } else if field.hasPrefix("HEAD ") {
                tree.commit = String(field.dropFirst(5))
            } else if field.hasPrefix("branch ") {
                tree.branch = String(field.dropFirst(7))
            } else if field == "detached" {
                tree.detached = true
            } else if field == "locked" || field.hasPrefix("locked ") {
                tree.locked = true
            } else if field == "prunable" || field.hasPrefix("prunable ") {
                tree.prunable = true
            }
        }
        return trees
    }

    private static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func validObjectID(_ value: String) -> Bool {
        (value.count == 40 || value.count == 64) && value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    private static func git(_ path: String, _ args: [String], timeout: Double = 6) throws -> GitResult {
        // A temporary file avoids pipe backpressure if an ignored/untracked tree is large.
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("gitboard-git-\(UUID())")
        guard FileManager.default.createFile(atPath: output.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw Refusal.state(.unavailable)
        }
        defer { try? FileManager.default.removeItem(at: output) }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        let process = Process()
        let finished = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["--no-optional-locks", "-C", path] + args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_NAMESPACE",
                    "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_CONFIG_PARAMETERS",
                    "GIT_CONFIG_COUNT", "GIT_ASKPASS", "SSH_ASKPASS"] { environment.removeValue(forKey: key) }
        environment["GIT_NO_REPLACE_OBJECTS"] = "1"
        environment["GIT_NO_LAZY_FETCH"] = "1"
        environment["GIT_GRAFT_FILE"] = "/dev/null"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GCM_INTERACTIVE"] = "never"
        process.environment = environment
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        guard finished.wait(timeout: .now() + timeout) == .success else {
            if process.isRunning { process.terminate() }
            // Never present a timed-out mutation as successful.
            throw Refusal.state(args.first == "ls-remote" ? .remoteUnverified : .unavailable)
        }
        return GitResult(code: process.terminationStatus, output: try Data(contentsOf: output))
    }
}
