import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum BoardDragItem: Equatable {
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

enum DropInsertionEdge: Equatable {
    case before
    case after
    case inside
}

/// Crisp Apple-Finder-style insertion bar rendered as an overlay (zero layout shift).
struct DropInsertionBar: View {
    let color: Color

    var body: some View {
        HStack(spacing: 0) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Rectangle()
                .fill(color)
                .frame(height: 2)
        }
        .padding(.horizontal, 6)
        .allowsHitTesting(false)
    }
}

@MainActor
private func loadDroppedFileURLs(from info: DropInfo, completion: @escaping @MainActor ([URL]) -> Void) -> Bool {
    let providers = info.itemProviders(for: [.fileURL])
    guard !providers.isEmpty else { return false }
    for provider in providers {
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL? = (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) } ?? (item as? URL)
            if let url {
                Task { @MainActor in completion([url]) }
            }
        }
    }
    return true
}

@MainActor
private func loadDraggedPayload(from info: DropInfo, completion: @escaping @MainActor (BoardDragItem?) -> Void) {
    guard let provider = info.itemProviders(for: [.plainText]).first else {
        completion(nil)
        return
    }
    _ = provider.loadObject(ofClass: NSString.self) { obj, _ in
        let parsed = (obj as? String).flatMap(BoardDragItem.parse)
        Task { @MainActor in completion(parsed) }
    }
}

// MARK: - Repo Row Drop Delegate

struct RepoRowDropDelegate: DropDelegate {
    let targetRepoID: UUID
    let targetGroupID: UUID?
    let store: BoardStore
    let rowHeight: CGFloat
    @Binding var dropEdge: DropInsertionEdge?

    func validateDrop(info: DropInfo) -> Bool {
        if info.hasItemsConforming(to: [.fileURL]) {
            return true
        }
        guard info.hasItemsConforming(to: [.plainText]) else { return false }
        // Let group drags bubble up cleanly to the parent GroupCardSection!
        if case .group = store.draggingItem {
            return false
        }
        if case .repo(let draggedID) = store.draggingItem, draggedID == targetRepoID {
            return false
        }
        return true
    }

    func dropEntered(info: DropInfo) {
        updateEdge(for: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        updateEdge(for: info)
        if info.hasItemsConforming(to: [.fileURL]) {
            return DropProposal(operation: .copy)
        }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        dropEdge = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let edge = dropEdge ?? (info.location.y < max(rowHeight, 44) * 0.5 ? .before : .after)
        dropEdge = nil

        if info.hasItemsConforming(to: [.fileURL]) {
            store.draggingItem = nil
            return loadDroppedFileURLs(from: info) { urls in
                store.handleDroppedURLs(urls, toGroup: targetGroupID)
            }
        }

        if case .repo(let draggedID) = store.draggingItem {
            store.draggingItem = nil
            guard draggedID != targetRepoID else { return false }
            withAnimation(.easeOut(duration: 0.18)) {
                store.reorderRepo(
                    draggedID: draggedID,
                    targetRepoID: targetRepoID,
                    targetGroupID: targetGroupID,
                    insertAfter: edge == .after
                )
            }
            return true
        }

        // Fallback if draggingItem was cleared externally
        loadDraggedPayload(from: info) { item in
            store.draggingItem = nil
            if case .repo(let draggedID) = item, draggedID != targetRepoID {
                withAnimation(.easeOut(duration: 0.18)) {
                    store.reorderRepo(
                        draggedID: draggedID,
                        targetRepoID: targetRepoID,
                        targetGroupID: targetGroupID,
                        insertAfter: edge == .after
                    )
                }
            }
        }
        return true
    }

    private func updateEdge(for info: DropInfo) {
        if info.hasItemsConforming(to: [.fileURL]) {
            dropEdge = .inside
            return
        }
        if case .repo(let draggedID) = store.draggingItem, draggedID == targetRepoID {
            dropEdge = nil
            return
        }
        let h = max(rowHeight, 44)
        dropEdge = info.location.y < h * 0.5 ? .before : .after
    }
}

// MARK: - Group Card Drop Delegate

struct GroupCardDropDelegate: DropDelegate {
    let groupID: UUID
    let store: BoardStore
    let cardHeight: CGFloat
    let onDropURLs: ([URL]) -> Void
    @Binding var dropEdge: DropInsertionEdge?

    func validateDrop(info: DropInfo) -> Bool {
        if info.hasItemsConforming(to: [.fileURL]) {
            return true
        }
        guard info.hasItemsConforming(to: [.plainText]) else { return false }
        if case .group(let draggedID) = store.draggingItem, draggedID == groupID {
            return false
        }
        return true
    }

    func dropEntered(info: DropInfo) {
        updateEdge(for: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        updateEdge(for: info)
        if info.hasItemsConforming(to: [.fileURL]) {
            return DropProposal(operation: .copy)
        }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        dropEdge = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let edge = dropEdge ?? .inside
        dropEdge = nil

        if info.hasItemsConforming(to: [.fileURL]) {
            store.draggingItem = nil
            return loadDroppedFileURLs(from: info) { urls in
                onDropURLs(urls)
            }
        }

        if let dragged = store.draggingItem {
            store.draggingItem = nil
            applyDrop(dragged, edge: edge)
            return true
        }

        loadDraggedPayload(from: info) { parsed in
            store.draggingItem = nil
            if let parsed {
                applyDrop(parsed, edge: edge)
            }
        }
        return true
    }

    private func applyDrop(_ item: BoardDragItem, edge: DropInsertionEdge) {
        switch item {
        case .group(let draggedGroupID):
            guard draggedGroupID != groupID else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                store.reorderGroup(draggedID: draggedGroupID, targetID: groupID, insertAfter: edge == .after)
            }
        case .repo(let draggedRepoID):
            withAnimation(.easeOut(duration: 0.18)) {
                store.moveRepo(draggedRepoID, toGroup: groupID)
            }
        }
    }

    private func updateEdge(for info: DropInfo) {
        if info.hasItemsConforming(to: [.fileURL]) {
            dropEdge = .inside
            return
        }
        switch store.draggingItem {
        case .group(let draggedID):
            if draggedID == groupID {
                dropEdge = nil
            } else {
                let h = max(cardHeight, 40)
                dropEdge = info.location.y < h * 0.5 ? .before : .after
            }
        case .repo:
            dropEdge = .inside
        case nil:
            dropEdge = .inside
        }
    }
}

// MARK: - Root-Level Ungrouped Drop Delegate

struct UngroupedZoneDropDelegate: DropDelegate {
    let store: BoardStore
    let onDropURLs: ([URL]) -> Void
    @Binding var isTargeted: Bool

    func validateDrop(info: DropInfo) -> Bool {
        if info.hasItemsConforming(to: [.fileURL]) { return true }
        guard info.hasItemsConforming(to: [.plainText]) else { return false }
        if case .group = store.draggingItem { return false }
        return true
    }

    func dropEntered(info: DropInfo) {
        isTargeted = true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        isTargeted = true
        return DropProposal(operation: info.hasItemsConforming(to: [.fileURL]) ? .copy : .move)
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        if info.hasItemsConforming(to: [.fileURL]) {
            store.draggingItem = nil
            return loadDroppedFileURLs(from: info) { urls in
                onDropURLs(urls)
            }
        }

        if case .repo(let draggedRepoID) = store.draggingItem {
            store.draggingItem = nil
            withAnimation(.easeOut(duration: 0.18)) {
                store.moveRepo(draggedRepoID, toGroup: nil)
            }
            return true
        }

        loadDraggedPayload(from: info) { parsed in
            store.draggingItem = nil
            if case .repo(let draggedRepoID) = parsed {
                withAnimation(.easeOut(duration: 0.18)) {
                    store.moveRepo(draggedRepoID, toGroup: nil)
                }
            }
        }
        return true
    }
}
