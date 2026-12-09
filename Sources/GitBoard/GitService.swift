import Foundation

struct CommandResult {
    let exitCode: Int32
    let stdout: String
    let stderr: String
    let timedOut: Bool

    var succeeded: Bool { exitCode == 0 && !timedOut }
}

/// Strictly Read-Only Git Inspection + Explicit Fetch (with per-command timeouts so a stalled repo never blocks the board)
enum GitService {
    private static let gitPath = "/usr/bin/git"

    private static var processEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        let extra = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let existing = env["PATH"], !existing.isEmpty {
            env["PATH"] = "\(existing):\(extra)"
        } else {
            env["PATH"] = extra
        }
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["LC_ALL"] = "en_US.UTF-8"
        return env
    }

    static func run(_ args: [String], in repoPath: String, timeoutSeconds: Double = 8.0) async -> CommandResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: gitPath)
                process.arguments = args
                process.currentDirectoryURL = URL(fileURLWithPath: repoPath)
                process.environment = processEnvironment

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: CommandResult(
                        exitCode: -1,
                        stdout: "",
                        stderr: error.localizedDescription,
                        timedOut: false
                    ))
                    return
                }

                let lock = NSLock()
                var didTimeout = false

                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler {
                    lock.lock()
                    didTimeout = true
                    lock.unlock()
                    if process.isRunning {
                        process.terminate()
                    }
                }
                timer.resume()

                var outData = Data()
                var errData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                process.waitUntilExit()
                timer.cancel()
                group.wait()

                lock.lock()
                let timedOut = didTimeout
                lock.unlock()

                let stdout = String(data: outData, encoding: .utf8) ?? ""
                let stderr = timedOut
                    ? "命令超时（>\(Int(timeoutSeconds))s）"
                    : (String(data: errData, encoding: .utf8) ?? "")

                continuation.resume(returning: CommandResult(
                    exitCode: timedOut ? -2 : process.terminationStatus,
                    stdout: stdout,
                    stderr: stderr,
                    timedOut: timedOut
                ))
            }
        }
    }

    // MARK: - Local Read-Only Repository + Worktree Scan

    static func scanRepository(at rawPath: String) async -> RepoStatus {
        let cleanPath = (rawPath as NSString).standardizingPath
        var status = RepoStatus(path: cleanPath)

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: cleanPath, isDirectory: &isDir), isDir.boolValue else {
            status.isMissing = true
            status.mainWorktree.isMissing = true
            status.mainWorktree.branch = "目录失联"
            status.scanError = "本地目录不存在"
            status.lastCheckedAt = Date()
            return status
        }

        // Verify the repository; fetch timestamps come only from successful explicit Fetch actions.
        async let commonDirTask = run(["rev-parse", "--git-common-dir"], in: cleanPath, timeoutSeconds: 5.0)
        async let worktreeListTask = run(["worktree", "list", "--porcelain", "-z"], in: cleanPath, timeoutSeconds: 6.0)
        async let branchNamesTask = run(["for-each-ref", "--format=%(refname:short)", "refs/heads", "refs/remotes"], in: cleanPath, timeoutSeconds: 5.0)

        let commonDirRes = await commonDirTask
        if commonDirRes.timedOut {
            status.scanError = commonDirRes.stderr
            status.mainWorktree.scanError = commonDirRes.stderr
            return status
        }
        if !commonDirRes.succeeded {
            let err = commonDirRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if err.lowercased().contains("not a git repository") {
                status.isNotGitRepo = true
                status.mainWorktree.branch = "非 Git 仓库"
                status.scanError = "不是有效的 Git 仓库"
            } else {
                status.scanError = err.isEmpty ? "无法读取仓库" : err
                status.mainWorktree.scanError = status.scanError
            }
            status.lastCheckedAt = Date()
            return status
        }

        let wtListRes = await worktreeListTask
        let parsedEntries: [ParsedWorktree]
        if wtListRes.succeeded {
            parsedEntries = parseWorktreePorcelain(wtListRes.stdout)
        } else {
            parsedEntries = []
        }
        guard !parsedEntries.isEmpty else {
            let reason = wtListRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            status.scanError = reason.isEmpty ? "无法读取工作树列表" : reason
            status.mainWorktree.scanError = status.scanError
            return status
        }

        // Scan each worktree concurrently (preserving exact order: main first, then linked)
        var scannedWorktrees: [WorktreeStatus] = []
        await withTaskGroup(of: (Int, WorktreeStatus).self) { group in
            for (idx, wt) in parsedEntries.enumerated() {
                group.addTask {
                    let result = await scanWorktree(wt)
                    return (idx, result)
                }
            }
            var indexed: [(Int, WorktreeStatus)] = []
            for await item in group {
                indexed.append(item)
            }
            scannedWorktrees = indexed.sorted(by: { $0.0 < $1.0 }).map(\.1)
        }

        if let first = scannedWorktrees.first {
            status.mainWorktree = first
            status.linkedWorktrees = Array(scannedWorktrees.dropFirst())
            if let mainErr = first.scanError {
                status.scanError = mainErr
            }
        }
        status.detectedKind = detectProjectKind(at: cleanPath)
        let names = await branchNamesTask
        if names.succeeded { status.searchableBranches = names.stdout.split(separator: "\n").map(String.init) }
        status.lastCheckedAt = Date()
        return status
    }

    private static func detectProjectKind(at path: String) -> RepoProjectKind {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(atPath: path)) ?? []
        let itemSet = Set(items)
        let lowerSet = Set(items.map { $0.lowercased() })

        func exists(_ rel: String) -> Bool {
            fm.fileExists(atPath: (path as NSString).appendingPathComponent(rel))
        }

        // Fastlane / CI dedicated repo
        if itemSet.contains("Fastfile") || (exists("fastlane/Fastfile") && !itemSet.contains("Podfile") && !itemSet.contains("package.json") && !itemSet.contains("build.gradle") && !itemSet.contains("build.gradle.kts")) {
            return .fastlane
        }

        // HarmonyOS
        if itemSet.contains("oh-package.json5") || itemSet.contains("build-profile.json5") || itemSet.contains("AppScope") {
            return .harmonyOS
        }

        // Flutter
        if itemSet.contains("pubspec.yaml") {
            return .flutter
        }

        // Mini Program (WeChat / Alipay / Taro)
        if itemSet.contains("project.config.json") || itemSet.contains("project.private.config.json") || itemSet.contains("app.wxss") {
            return .miniProgram
        }

        // Package.json inspection (React Native vs Mini Program vs Backend vs Web/H5)
        if itemSet.contains("package.json") {
            let pkgPath = (path as NSString).appendingPathComponent("package.json")
            if let data = try? Data(contentsOf: URL(fileURLWithPath: pkgPath)),
               let text = String(data: data.prefix(16384), encoding: .utf8)?.lowercased()
            {
                if text.contains("\"react-native\"") || text.contains("\"expo\"") || (itemSet.contains("ios") && itemSet.contains("android") && text.contains("metro")) {
                    return .reactNative
                }
                if text.contains("\"@tarojs/") || text.contains("\"miniprogram") || text.contains("\"uni-app\"") {
                    return .miniProgram
                }
                let hasWebFramework = text.contains("\"vue\"")
                    || text.contains("\"react\"")
                    || text.contains("\"react-dom\"")
                    || text.contains("\"vite\"")
                    || text.contains("\"next\"")
                    || text.contains("\"nuxt\"")
                    || text.contains("\"webpack\"")
                    || text.contains("\"svelte\"")
                    || text.contains("\"@angular/")
                    || text.contains("\"umi\"")
                if hasWebFramework {
                    return .web
                }
                let hasBackendFramework = text.contains("\"express\"")
                    || text.contains("\"koa\"")
                    || text.contains("\"@nestjs/")
                    || text.contains("\"fastify\"")
                    || text.contains("\"egg\"")
                    || text.contains("\"hono\"")
                    || text.contains("\"midway\"")
                if hasBackendFramework {
                    return .backend
                }
            }
            if lowerSet.contains("index.html") || lowerSet.contains("public") || lowerSet.contains("vite.config.ts") || lowerSet.contains("vite.config.js") {
                return .web
            }
            return .backend
        }

        // iOS / Xcode
        if itemSet.contains("Podfile")
            || items.contains(where: { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") })
        {
            return .ios
        }

        // Android
        if itemSet.contains("build.gradle")
            || itemSet.contains("build.gradle.kts")
            || itemSet.contains("settings.gradle")
            || itemSet.contains("settings.gradle.kts")
            || exists("app/src/main/AndroidManifest.xml")
        {
            return .android
        }

        // Swift Package
        if itemSet.contains("Package.swift") {
            return .swift
        }

        // Backend stacks
        if itemSet.contains("go.mod")
            || itemSet.contains("pom.xml")
            || itemSet.contains("Cargo.toml")
            || itemSet.contains("pyproject.toml")
            || itemSet.contains("requirements.txt")
        {
            return .backend
        }

        // Static web
        if lowerSet.contains("index.html") {
            return .web
        }

        // CLI / Scripts
        if itemSet.contains("Makefile") || itemSet.contains("Dockerfile") {
            return .cliTool
        }

        return .generic
    }

    private struct ParsedWorktree {
        let path: String
        let isMain: Bool
        let isBare: Bool
        let isLocked: Bool
        let isPrunable: Bool
        let branchHint: String?
    }

    private static func parseWorktreePorcelain(_ output: String) -> [ParsedWorktree] {
        var results: [ParsedWorktree] = []
        var currentPath: String? = nil
        var isBare = false
        var isLocked = false
        var isPrunable = false
        var branchHint: String? = nil

        func flush() {
            guard let p = currentPath else { return }
            let std = (p as NSString).standardizingPath
            results.append(ParsedWorktree(
                path: std,
                isMain: results.isEmpty,
                isBare: isBare,
                isLocked: isLocked,
                isPrunable: isPrunable,
                branchHint: branchHint
            ))
            currentPath = nil
            isBare = false
            isLocked = false
            isPrunable = false
            branchHint = nil
        }

        for rawLine in output.split(separator: "\0", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.isEmpty {
                flush()
                continue
            }
            if line.hasPrefix("worktree ") {
                flush()
                currentPath = String(line.dropFirst("worktree ".count))
            } else if line == "bare" {
                isBare = true
            } else if line == "locked" || line.hasPrefix("locked ") {
                isLocked = true
            } else if line == "prunable" || line.hasPrefix("prunable ") {
                isPrunable = true
            } else if line.hasPrefix("branch refs/heads/") {
                branchHint = String(line.dropFirst("branch refs/heads/".count))
            } else if line == "detached" {
                branchHint = "(detached)"
            }
        }
        flush()

        // Git lists the real main worktree first, even when entered from a linked tree.
        return results
    }

    private static func scanWorktree(_ wt: ParsedWorktree) async -> WorktreeStatus {
        var st = WorktreeStatus(
            path: wt.path,
            isMain: wt.isMain,
            branch: wt.branchHint ?? "—",
            isDetached: wt.branchHint == "(detached)",
            isBare: wt.isBare,
            isLocked: wt.isLocked,
            isPrunable: wt.isPrunable
        )

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: wt.path, isDirectory: &isDir), isDir.boolValue else {
            st.isMissing = true
            st.branch = wt.branchHint ?? "目录失联"
            st.scanError = "工作树目录不存在"
            return st
        }

        if wt.isBare {
            st.branch = "(bare)"
            return st
        }

        async let statusTask = run(["--no-optional-locks", "status", "--porcelain=v2", "--branch", "-z"], in: wt.path, timeoutSeconds: 8.0)
        async let logTask: CommandResult? = run(["--no-optional-locks", "log", "-1", "--format=%s\u{1F}%ar"], in: wt.path, timeoutSeconds: 4.0)

        let res = await statusTask
        guard res.succeeded else {
            st.scanError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if st.scanError?.isEmpty ?? true {
                st.scanError = "git status 执行失败"
            }
            return st
        }

        var skipRenameSource = false
        for line in res.stdout.split(separator: "\0", omittingEmptySubsequences: true) {
            if skipRenameSource {
                skipRenameSource = false
                continue
            }
            if line.hasPrefix("2 ") { skipRenameSource = true }
            if line.hasPrefix("# branch.head ") {
                let head = String(line.dropFirst("# branch.head ".count))
                if head == "(detached)" {
                    st.isDetached = true
                    let rev = await run(["rev-parse", "--short", "HEAD"], in: wt.path, timeoutSeconds: 4.0)
                    let short = rev.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                    st.branch = short.isEmpty ? "HEAD (detached)" : "detached@\(short)"
                } else {
                    st.branch = head
                }
            } else if line.hasPrefix("# branch.upstream ") {
                st.upstream = String(line.dropFirst("# branch.upstream ".count))
            } else if line.hasPrefix("# branch.ab ") {
                let parts = line.dropFirst("# branch.ab ".count).split(separator: " ")
                if parts.count == 2,
                   parts[0].hasPrefix("+"), parts[1].hasPrefix("-"),
                   let ahead = Int(parts[0].dropFirst()), let behind = Int(parts[1].dropFirst()),
                   ahead >= 0, behind >= 0 {
                    st.ahead = ahead
                    st.behind = behind
                    st.divergenceKnown = true
                }
            } else if line.hasPrefix("u ") {
                // Unmerged / conflict entry in porcelain v2
                st.conflictCount += 1
            } else if line.hasPrefix("1 ") || line.hasPrefix("2 ") {
                let comps = line.split(separator: " ", maxSplits: 3)
                if comps.count >= 2, comps[1].count == 2 {
                    let xy = Array(comps[1])
                    if xy[0] != "." { st.stagedCount += 1 }
                    if xy[1] != "." { st.unstagedCount += 1 }
                }
            } else if line.hasPrefix("? ") {
                st.untrackedCount += 1
            }
        }

        if let logRes = await logTask, logRes.succeeded {
            let trimmed = logRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmed.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 {
                st.lastCommitSubject = String(parts[0])
                st.lastCommitRelativeTime = String(parts[1])
            }
        }

        return st
    }

    // MARK: - On-Demand Inspector Detail (Local Branches & Remote Tracking Branches)

    static func loadBranchDetails(in repoPath: String) async -> RepoDetailSnapshot {
        var snapshot = RepoDetailSnapshot()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: repoPath, isDirectory: &isDir), isDir.boolValue else {
            snapshot.error = "目录不存在"
            return snapshot
        }

        let sep = "\u{1F}"
        async let localTask = run(
            ["branch", "--format=%(refname:short)\(sep)%(HEAD)\(sep)%(upstream:short)\(sep)%(worktreepath)"],
            in: repoPath,
            timeoutSeconds: 6.0
        )
        async let remoteTask = run(
            ["branch", "-r", "--format=%(refname:short)"],
            in: repoPath,
            timeoutSeconds: 6.0
        )

        let localRes = await localTask
        let remoteRes = await remoteTask

        if localRes.succeeded {
            var locals: [LocalBranchSummary] = []
            for line in localRes.stdout.split(separator: "\n", omittingEmptySubsequences: true) {
                let parts = line.split(separator: "\u{1F}", omittingEmptySubsequences: false)
                guard parts.count >= 4 else { continue }
                let name = String(parts[0])
                let isCurrent = parts[1] == "*"
                let upstream = String(parts[2]).isEmpty ? nil : String(parts[2])
                let wtPathRaw = String(parts[3])
                let wtPath = wtPathRaw.isEmpty ? nil : (wtPathRaw as NSString).standardizingPath
                locals.append(LocalBranchSummary(
                    name: name,
                    isCurrentMain: isCurrent,
                    upstream: upstream,
                    checkedOutWorktreePath: wtPath
                ))
            }
            snapshot.localBranches = locals
        } else {
            snapshot.error = localRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if remoteRes.succeeded {
            snapshot.remoteBranches = remoteRes.stdout
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map(String.init)
                .filter { !$0.hasSuffix("/HEAD") && $0 != "origin" }
        }

        snapshot.loadedAt = Date()
        return snapshot
    }

    // MARK: - Explicit Read-Only Remote Fetch (Never automatic)

    static func fetch(in repoPath: String) async -> CommandResult {
        await run(["fetch", "--all", "--prune"], in: repoPath, timeoutSeconds: 25.0)
    }
}
