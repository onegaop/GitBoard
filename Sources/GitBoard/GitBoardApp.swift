import AppKit
import SwiftUI

@main
struct GitBoardApp: App {
    @StateObject private var store = BoardStore()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: url)
        {
            NSApplication.shared.applicationIconImage = icon
        }
    }

    var body: some Scene {
        WindowGroup("GitBoard") {
            BoardView(store: store)
                .frame(minWidth: 680, minHeight: 460)
                .preferredColorScheme(store.config.appearance.colorScheme)
                .task {
                    // Initial local read-only scan only (Spec §4: 首版不自动 Fetch)
                    await store.refreshAllLocal(preserveOrder: false)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    // Background local refresh preserves current row order so user selection never jumps
                    Task { await store.refreshAllLocal(preserveOrder: true) }
                }
        }
        .defaultSize(width: 1280, height: 740)
        .commands {
            CommandGroup(after: .newItem) {
                Button("添加本地仓库…") {
                    store.pickAndAddRepo(toGroup: nil)
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("从 SourceTree 导入") {
                    store.importFromSourceTree(replaceExisting: false)
                }
            }

            CommandGroup(after: .toolbar) {
                Button("搜索仓库") { store.focusSearchTrigger += 1 }
                    .keyboardShortcut("f", modifiers: .command)

                Button("刷新本地") {
                    Task { await store.refreshAllLocal(preserveOrder: false) }
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("获取当前选中仓库远端") {
                    if let repo = store.selectedRepo {
                        Task { await store.fetch(repo: repo) }
                    }
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(store.selectedRepo == nil)

                Button("获取全部仓库远端") {
                    store.confirmFetchAll = true
                }
                .disabled(store.isFetchingAll || store.allRepos.isEmpty)

                Divider()

                Button("清除筛选") {
                    store.clearFilters()
                }
                .disabled(!store.hasActiveFilter)

                Button("应用最新排序") {
                    store.recomputeOrder()
                }
                .disabled(!store.hasPendingReorder)

                Button("显示/隐藏详情检查器") {
                    store.toggleInspectorForSelection()
                }
                .keyboardShortcut("i", modifiers: [.command, .option])

                Divider()

                Menu("默认终端") {
                    Button {
                        store.setPreferredTerminal(.auto)
                    } label: {
                        if store.config.preferredTerminal == .auto {
                            Label("自动检测", systemImage: "checkmark")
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
                }

                Menu("外观") {
                    ForEach(AppAppearance.allCases) { item in
                        Button {
                            store.setAppearance(item)
                        } label: {
                            if store.config.appearance == item {
                                Label(item.rawValue, systemImage: "checkmark")
                            } else {
                                Text(item.rawValue)
                            }
                        }
                    }
                }
            }
        }
    }
}
