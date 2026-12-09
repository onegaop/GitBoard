import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let gitBoardItem = UTType(exportedAs: "io.github.onegaop.gitboard.board-item", conformingTo: .data)
}

extension BoardDragPayload {
    @MainActor
    func itemProvider() -> NSItemProvider {
        let provider = NSItemProvider()
        let data = Data(payload.utf8)
        provider.registerDataRepresentation(
            forTypeIdentifier: UTType.gitBoardItem.identifier,
            visibility: .ownProcess
        ) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }
}

private extension DropInfo {
    var isExternalFolderDrop: Bool {
        hasItemsConforming(to: [.fileURL]) && !hasItemsConforming(to: [.gitBoardItem])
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
private func loadDraggedPayload(from info: DropInfo, completion: @escaping @MainActor (BoardDragPayload?) -> Void) {
    guard let provider = info.itemProviders(for: [.gitBoardItem]).first else {
        completion(nil)
        return
    }
    _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.gitBoardItem.identifier) { data, _ in
        let parsed = data.flatMap { String(data: $0, encoding: .utf8) }.flatMap(BoardDragPayload.parse)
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
        if info.isExternalFolderDrop {
            return true
        }
        guard info.hasItemsConforming(to: [.gitBoardItem]) else { return false }
        if case .rootRepos(let ids) = store.activeDrag {
            return targetGroupID == nil && !ids.contains(targetRepoID)
        }
        // A grouped child is not a top-level insertion anchor.
        if case .group = store.draggingItem {
            return targetGroupID == nil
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
        guard validateDrop(info: info) else {
            showEdge(nil)
            return DropProposal(operation: .forbidden)
        }
        updateEdge(for: info)
        if info.isExternalFolderDrop {
            return DropProposal(operation: .copy)
        }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        dropEdge = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let edge = dropEdge ?? (info.location.y < max(rowHeight, 1) * 0.5 ? .before : .after)
        dropEdge = nil

        if info.isExternalFolderDrop {
            store.endDrag()
            return loadDroppedFileURLs(from: info) { urls in
                store.handleDroppedURLs(urls, toGroup: targetGroupID)
            }
        }

        if let payload = store.activeDrag {
            defer { store.endDrag() }
            return applyDrop(payload, edge: edge)
        }

        loadDraggedPayload(from: info) { payload in
            if let payload { _ = applyDrop(payload, edge: edge) }
        }
        return true
    }

    private func applyDrop(_ payload: BoardDragPayload, edge: DropInsertionEdge) -> Bool {
        if case .rootRepos(let ids) = payload {
            guard targetGroupID == nil else { return false }
            return withAnimation(.easeOut(duration: 0.18)) {
                store.reorderRootRepos(ids, relativeTo: .repo(targetRepoID), after: edge == .after)
            }
        }
        guard case .single(let item) = payload, item != .repo(targetRepoID) else { return false }
        if targetGroupID == nil {
            withAnimation(.easeOut(duration: 0.18)) {
                store.reorderRoot(item, relativeTo: .repo(targetRepoID), after: edge == .after)
            }
            return true
        }
        guard case .repo(let id) = item else { return false }
        withAnimation(.easeOut(duration: 0.18)) {
            store.reorderRepo(
                draggedID: id,
                targetRepoID: targetRepoID,
                targetGroupID: targetGroupID,
                insertAfter: edge == .after
            )
        }
        return true
    }

    private func updateEdge(for info: DropInfo) {
        if info.isExternalFolderDrop {
            showEdge(.inside)
            return
        }
        if case .repo(let draggedID) = store.draggingItem, draggedID == targetRepoID {
            showEdge(nil)
            return
        }
        let h = max(rowHeight, 1)
        showEdge(info.location.y < h * 0.5 ? .before : .after)
    }

    private func showEdge(_ next: DropInsertionEdge?) {
        if dropEdge != next { dropEdge = next }
    }
}

// MARK: - Group Card Drop Delegate

struct GroupCardDropDelegate: DropDelegate {
    let groupID: UUID
    let store: BoardStore
    let cardHeight: CGFloat
    let onDropURLs: ([URL]) -> Void
    @Binding var dropEdge: DropInsertionEdge?
    var fixedEdge: DropInsertionEdge? = nil
    var batchHeaderHeight: CGFloat? = nil

    private func batchInsertionEdge(at y: CGFloat) -> DropInsertionEdge? {
        if let fixedEdge { return fixedEdge }
        let height = batchHeaderHeight ?? cardHeight
        // A child row may reject its drop and let it fall through to this enclosing card.
        // Do not treat the expanded body as a group insertion target.
        guard height > 0, (0...height).contains(y) else { return nil }
        return y < height * 0.5 ? .before : .after
    }

    func validateDrop(info: DropInfo) -> Bool {
        if fixedEdge != nil {
            if case .repo = store.draggingItem { return info.hasItemsConforming(to: [.gitBoardItem]) }
            return store.isRootBatchDrag && info.hasItemsConforming(to: [.gitBoardItem])
        }
        if info.isExternalFolderDrop {
            return true
        }
        guard info.hasItemsConforming(to: [.gitBoardItem]) else { return false }
        if store.isRootBatchDrag { return batchInsertionEdge(at: info.location.y) != nil }
        if case .group(let draggedID) = store.draggingItem, draggedID == groupID {
            return false
        }
        return true
    }

    func dropEntered(info: DropInfo) {
        updateEdge(for: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard validateDrop(info: info) else {
            showEdge(nil)
            return DropProposal(operation: .forbidden)
        }
        updateEdge(for: info)
        if info.isExternalFolderDrop {
            return DropProposal(operation: .copy)
        }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        dropEdge = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let edge = fixedEdge ?? dropEdge ?? .inside
        let batchEdge = batchInsertionEdge(at: info.location.y)
        dropEdge = nil

        if info.isExternalFolderDrop {
            store.endDrag()
            return loadDroppedFileURLs(from: info) { urls in
                onDropURLs(urls)
            }
        }

        if let payload = store.activeDrag {
            defer { store.endDrag() }
            return applyDrop(payload, edge: edge, batchEdge: batchEdge)
        }

        loadDraggedPayload(from: info) { payload in
            if let payload { _ = applyDrop(payload, edge: edge, batchEdge: batchEdge) }
        }
        return true
    }

    private func applyDrop(_ payload: BoardDragPayload, edge: DropInsertionEdge, batchEdge: DropInsertionEdge?) -> Bool {
        if case .rootRepos(let ids) = payload {
            guard let batchEdge else { return false }
            return withAnimation(.easeOut(duration: 0.18)) {
                store.reorderRootRepos(ids, relativeTo: .group(groupID), after: batchEdge == .after)
            }
        }
        guard case .single(let item) = payload else { return false }
        switch item {
        case .group(let draggedGroupID):
            guard draggedGroupID != groupID else { return false }
            withAnimation(.easeOut(duration: 0.18)) {
                store.reorderRoot(.group(draggedGroupID), relativeTo: .group(groupID), after: edge == .after)
            }
        case .repo(let draggedRepoID):
            withAnimation(.easeOut(duration: 0.18)) {
                if edge == .inside {
                    store.moveRepo(draggedRepoID, toGroup: groupID)
                } else {
                    store.reorderRoot(.repo(draggedRepoID), relativeTo: .group(groupID), after: edge == .after)
                }
            }
        }
        return true
    }

    private func updateEdge(for info: DropInfo) {
        if info.isExternalFolderDrop {
            showEdge(.inside)
            return
        }
        if let fixedEdge {
            showEdge(fixedEdge)
            return
        }
        if store.isRootBatchDrag {
            showEdge(batchInsertionEdge(at: info.location.y))
            return
        }
        switch store.draggingItem {
        case .group(let draggedID):
            if draggedID == groupID {
                showEdge(nil)
            } else {
                let h = max(cardHeight, 40)
                showEdge(info.location.y < h * 0.5 ? .before : .after)
            }
        case .repo:
            let h = max(cardHeight, 1)
            let margin = min(12, h * 0.25)
            showEdge(info.location.y < margin ? .before
                : info.location.y > h - margin ? .after : .inside)
        case nil:
            showEdge(.inside)
        }
    }

    private func showEdge(_ next: DropInsertionEdge?) {
        if dropEdge != next { dropEdge = next }
    }
}

// MARK: - Root-Level Ungrouped Drop Delegate

struct UngroupedZoneDropDelegate: DropDelegate {
    let store: BoardStore
    let onDropURLs: ([URL]) -> Void
    @Binding var isTargeted: Bool

    func validateDrop(info: DropInfo) -> Bool {
        if info.isExternalFolderDrop { return true }
        guard info.hasItemsConforming(to: [.gitBoardItem]) else { return false }
        if store.isRootBatchDrag { return false }
        if case .group = store.draggingItem { return false }
        return true
    }

    func dropEntered(info: DropInfo) {
        isTargeted = true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        isTargeted = true
        return DropProposal(operation: info.isExternalFolderDrop ? .copy : .move)
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        if info.isExternalFolderDrop {
            store.endDrag()
            return loadDroppedFileURLs(from: info) { urls in
                onDropURLs(urls)
            }
        }

        if let payload = store.activeDrag {
            defer { store.endDrag() }
            return applyDrop(payload)
        }

        loadDraggedPayload(from: info) { payload in
            if let payload { _ = applyDrop(payload) }
        }
        return true
    }

    private func applyDrop(_ payload: BoardDragPayload) -> Bool {
        guard case .single(.repo(let id)) = payload else { return false }
        withAnimation(.easeOut(duration: 0.18)) { store.moveRepo(id, toGroup: nil) }
        return true
    }
}
