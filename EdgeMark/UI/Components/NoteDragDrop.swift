import AppKit
import OSLog
import SwiftUI

/// Pasteboard type carrying a dragged note's id. Private so notes only drop
/// onto EdgeMark folder targets, not arbitrary text/file drop zones.
extension NSPasteboard.PasteboardType {
    static let edgeMarkNote = NSPasteboard.PasteboardType("com.kaifan11.EdgeMark.note")
}

enum NoteDrag {
    /// Pasteboard writer for a dragged note — a single item carrying the note's
    /// id string under the private type. Consumed by `noteDropDestination`.
    static func pasteboardItem(for note: Note) -> NSPasteboardWriting {
        let item = NSPasteboardItem()
        item.setString(note.id.uuidString, forType: .edgeMarkNote)
        return item
    }

    /// Set while an EdgeMark note drag session is in progress. Drop overlays
    /// only claim `hitTest` while this is true, so they stay click-through
    /// the rest of the time but are still found as AppKit drag destinations.
    static var isSessionActive = false

    /// Shared move used by every note drop target.
    static func performMove(from sender: NSDraggingInfo, to folderPath: String, noteStore: NoteStore) -> Bool {
        guard let idString = sender.draggingPasteboard.string(forType: .edgeMarkNote),
              let id = UUID(uuidString: idString),
              let note = noteStore.notes.first(where: { $0.id == id })
        else { return false }

        let draggedID = NoteStore.SelectableID.note(note.id)
        // Move the whole selection when the dragged note is part of one.
        if noteStore.selection.count > 1, noteStore.isSelected(draggedID) {
            noteStore.moveSelection(toFolder: folderPath)
        } else {
            noteStore.moveNote(note, to: folderPath)
        }
        return true
    }

    /// A no-op move (note already in this folder) isn't a valid target.
    static func canAccept(_ sender: NSDraggingInfo, into folderPath: String, noteStore: NoteStore?) -> Bool {
        guard let idString = sender.draggingPasteboard.string(forType: .edgeMarkNote),
              let id = UUID(uuidString: idString),
              let note = noteStore?.notes.first(where: { $0.id == id })
        else { return false }
        return note.folder != folderPath
    }
}

extension View {
    /// Makes a view a drag SOURCE for a note, without any click handling — for
    /// surfaces that don't use `rowClick` (e.g. the read-only peek preview
    /// rows). Press-and-move past threshold starts the same AppKit drag session
    /// that `rowClick(dragItem:)` uses, so it drops onto the same folder targets.
    func noteDragSource(_ note: Note) -> some View {
        overlay {
            NoteDragSourceOverlay(pasteboardItem: { NoteDrag.pasteboardItem(for: note) })
        }
    }

    /// Fixed-path AppKit drop target (back button, standalone controls). Prefer
    /// `noteListDropDestination` for list surfaces that also contain folder rows.
    func noteDropDestination(
        folderPath: String,
        noteStore: NoteStore,
        isTargeted: Binding<Bool>,
    ) -> some View {
        overlay {
            FixedPathDropOverlay(
                folderPath: folderPath,
                noteStore: noteStore,
                isTargeted: isTargeted,
            )
        }
    }

    /// List-surface drop target that resolves the destination from geometry:
    /// hovering a folder row → that folder; otherwise → `currentFolderPath`
    /// (root `""` on home, the open folder inside `NoteListView`).
    ///
    /// A single overlay owns the drag so it can't steal hits from sibling
    /// folder-row overlays. `folderFrames` must be in the marquee top-left space.
    func noteListDropDestination(
        currentFolderPath: String,
        noteStore: NoteStore,
        folderFrames: [String: CGRect],
        listTargeted: Binding<Bool>,
        folderTargeted: Binding<String?>,
    ) -> some View {
        overlay {
            ListDropOverlay(
                currentFolderPath: currentFolderPath,
                noteStore: noteStore,
                folderFrames: folderFrames,
                listTargeted: listTargeted,
                folderTargeted: folderTargeted,
            )
        }
        .overlay {
            ListDropHighlight(isTargeted: listTargeted)
        }
    }
}

/// Visual feedback when the list surface (not a folder row) is the drop target.
private struct ListDropHighlight: View {
    @Binding var isTargeted: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .strokeBorder(Color.accentColor.opacity(isTargeted ? 0.55 : 0), lineWidth: 2)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.accentColor.opacity(isTargeted ? 0.08 : 0)),
            )
            .padding(4)
            .allowsHitTesting(false)
            .animation(.easeInOut(duration: 0.12), value: isTargeted)
    }
}

// MARK: - Fixed-path drop (back button)

private struct FixedPathDropOverlay: NSViewRepresentable {
    let folderPath: String
    let noteStore: NoteStore
    @Binding var isTargeted: Bool

    func makeNSView(context _: Context) -> FixedPathDropView {
        let view = FixedPathDropView()
        view.registerForDraggedTypes([.edgeMarkNote])
        return view
    }

    func updateNSView(_ view: FixedPathDropView, context _: Context) {
        view.folderPath = folderPath
        view.noteStore = noteStore
        view.onTargetChange = { isTargeted = $0 }
    }

    final class FixedPathDropView: NSView {
        var folderPath: String = ""
        weak var noteStore: NoteStore?
        var onTargetChange: ((Bool) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard NoteDrag.isSessionActive else { return nil }
            let local = convert(point, from: superview)
            return bounds.contains(local) ? self : nil
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            updateTarget(sender)
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            updateTarget(sender)
        }

        override func draggingExited(_: NSDraggingInfo?) {
            onTargetChange?(false)
        }

        override func draggingEnded(_: NSDraggingInfo) {
            onTargetChange?(false)
        }

        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
            NoteDrag.canAccept(sender, into: folderPath, noteStore: noteStore)
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            onTargetChange?(false)
            guard let noteStore else { return false }
            return NoteDrag.performMove(from: sender, to: folderPath, noteStore: noteStore)
        }

        private func updateTarget(_ sender: NSDraggingInfo) -> NSDragOperation {
            let ok = NoteDrag.canAccept(sender, into: folderPath, noteStore: noteStore)
            onTargetChange?(ok)
            return ok ? .move : []
        }
    }
}

// MARK: - Geometry-resolving list drop

private struct ListDropOverlay: NSViewRepresentable {
    let currentFolderPath: String
    let noteStore: NoteStore
    var folderFrames: [String: CGRect]
    @Binding var listTargeted: Bool
    @Binding var folderTargeted: String?

    func makeNSView(context _: Context) -> ListDropView {
        let view = ListDropView()
        view.registerForDraggedTypes([.edgeMarkNote])
        return view
    }

    func updateNSView(_ view: ListDropView, context _: Context) {
        view.currentFolderPath = currentFolderPath
        view.noteStore = noteStore
        view.folderFrames = folderFrames
        view.onListTargetChange = { listTargeted = $0 }
        view.onFolderTargetChange = { folderTargeted = $0 }
    }

    final class ListDropView: NSView {
        var currentFolderPath: String = ""
        weak var noteStore: NoteStore?
        var folderFrames: [String: CGRect] = [:]
        var onListTargetChange: ((Bool) -> Void)?
        var onFolderTargetChange: ((String?) -> Void)?

        /// Match SwiftUI / marquee top-left coordinates for frame comparison.
        override var isFlipped: Bool {
            true
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard NoteDrag.isSessionActive else { return nil }
            let local = convert(point, from: superview)
            return bounds.contains(local) ? self : nil
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            updateTarget(sender)
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            updateTarget(sender)
        }

        override func draggingExited(_: NSDraggingInfo?) {
            clearTargets()
        }

        override func draggingEnded(_: NSDraggingInfo) {
            clearTargets()
        }

        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
            let path = resolvedPath(for: sender)
            return NoteDrag.canAccept(sender, into: path, noteStore: noteStore)
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            let path = resolvedPath(for: sender)
            Log.storage.info("[DIAG] list drop performDragOperation → '\(path, privacy: .public)'")
            clearTargets()
            guard let noteStore else { return false }
            return NoteDrag.performMove(from: sender, to: path, noteStore: noteStore)
        }

        private func updateTarget(_ sender: NSDraggingInfo) -> NSDragOperation {
            let path = resolvedPath(for: sender)
            let ok = NoteDrag.canAccept(sender, into: path, noteStore: noteStore)
            if ok, let folder = folderUnderCursor(sender) {
                onListTargetChange?(false)
                onFolderTargetChange?(folder)
            } else if ok {
                onFolderTargetChange?(nil)
                onListTargetChange?(true)
            } else {
                clearTargets()
            }
            Log.storage.info("[DIAG] list drop update path='\(path, privacy: .public)' accept=\(ok)")
            return ok ? .move : []
        }

        private func clearTargets() {
            onListTargetChange?(false)
            onFolderTargetChange?(nil)
        }

        /// Folder row under the cursor, or `currentFolderPath` for empty/note areas.
        private func resolvedPath(for sender: NSDraggingInfo) -> String {
            folderUnderCursor(sender) ?? currentFolderPath
        }

        private func folderUnderCursor(_ sender: NSDraggingInfo) -> String? {
            let local = convert(sender.draggingLocation, from: nil)
            for (path, frame) in folderFrames where frame.contains(local) {
                return path
            }
            return nil
        }
    }
}

// MARK: - Drag source (peek / read-only)

/// Transparent AppKit overlay that starts a note drag on press-and-move, with
/// NO click handling — for read-only surfaces (the peek preview) that have no
/// `RowClickCatcher`. Mirrors that catcher's click-vs-drag threshold tracking.
private struct NoteDragSourceOverlay: NSViewRepresentable {
    let pasteboardItem: () -> NSPasteboardWriting?

    func makeNSView(context _: Context) -> DragSourceView {
        DragSourceView()
    }

    func updateNSView(_ view: DragSourceView, context _: Context) {
        view.pasteboardItem = pasteboardItem
    }

    final class DragSourceView: NSView, NSDraggingSource {
        var pasteboardItem: (() -> NSPasteboardWriting?)?

        /// Only claim left-mouse-down so hover/scroll/right-click pass through.
        override func hitTest(_ point: NSPoint) -> NSView? {
            if let event = NSApp.currentEvent, event.type == .leftMouseDown,
               bounds.contains(convert(point, from: superview))
            {
                return self
            }
            return nil
        }

        override func mouseDown(with event: NSEvent) {
            let start = event.locationInWindow
            let threshold: CGFloat = 4
            while let next = window?.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp],
                until: .distantFuture,
                inMode: .eventTracking,
                dequeue: true,
            ) {
                if next.type == .leftMouseUp {
                    return
                }
                let dx = next.locationInWindow.x - start.x
                let dy = next.locationInWindow.y - start.y
                if (dx * dx + dy * dy).squareRoot() >= threshold {
                    beginDrag(with: next)
                    return
                }
            }
        }

        private func beginDrag(with event: NSEvent) {
            guard let writing = pasteboardItem?() else { return }
            let dragItem = NSDraggingItem(pasteboardWriter: writing)
            let size = NSSize(width: 160, height: 24)
            let image = NSImage(size: size)
            image.lockFocus()
            NSColor.controlAccentColor.withAlphaComponent(0.25).setFill()
            NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: 6, yRadius: 6).fill()
            image.unlockFocus()
            let origin = convert(event.locationInWindow, from: nil)
            dragItem.setDraggingFrame(
                NSRect(x: origin.x - size.width / 2, y: origin.y - size.height / 2,
                       width: size.width, height: size.height),
                contents: image,
            )
            NoteDrag.isSessionActive = true
            beginDraggingSession(with: [dragItem], event: event, source: self)
        }

        func draggingSession(_: NSDraggingSession, sourceOperationMaskFor _: NSDraggingContext) -> NSDragOperation {
            .move
        }

        func draggingSession(_: NSDraggingSession, endedAt _: NSPoint, operation _: NSDragOperation) {
            NoteDrag.isSessionActive = false
        }
    }
}
