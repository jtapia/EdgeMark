import AppKit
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

    /// Makes a folder row an AppKit drop target for dragged notes. On drop,
    /// moves the note (or the whole active selection, if the dragged note is
    /// part of one) into `folderPath`. Name collisions are handled by the
    /// already-attached `.moveConflictAlerts`. `isTargeted` drives the highlight.
    func noteDropDestination(
        folderPath: String,
        noteStore: NoteStore,
        isTargeted: Binding<Bool>,
    ) -> some View {
        overlay {
            NoteDropOverlay(
                folderPath: folderPath,
                noteStore: noteStore,
                isTargeted: isTargeted,
            )
        }
    }
}

/// Transparent AppKit view registered for the private note drag type. Pairs
/// with `RowClickCatcher`'s drag session (both AppKit, so the pasteboard type
/// matches cleanly — a SwiftUI `.dropDestination` would not receive it).
private struct NoteDropOverlay: NSViewRepresentable {
    let folderPath: String
    let noteStore: NoteStore
    @Binding var isTargeted: Bool

    func makeNSView(context _: Context) -> NoteDropView {
        let view = NoteDropView()
        view.registerForDraggedTypes([.edgeMarkNote])
        return view
    }

    func updateNSView(_ view: NoteDropView, context _: Context) {
        view.folderPath = folderPath
        view.noteStore = noteStore
        view.onTargetChange = { isTargeted = $0 }
    }

    final class NoteDropView: NSView {
        var folderPath: String = ""
        weak var noteStore: NoteStore?
        var onTargetChange: ((Bool) -> Void)?

        /// Transparent to clicks/hover — only participates in dragging. Without
        /// this the drop view would swallow the row's click/context-menu events.
        override func hitTest(_: NSPoint) -> NSView? {
            nil
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard canAccept(sender) else { return [] }
            onTargetChange?(true)
            return .move
        }

        override func draggingExited(_: NSDraggingInfo?) {
            onTargetChange?(false)
        }

        override func draggingEnded(_: NSDraggingInfo) {
            onTargetChange?(false)
        }

        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
            canAccept(sender)
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            onTargetChange?(false)
            guard let noteStore,
                  let idString = sender.draggingPasteboard.string(forType: .edgeMarkNote),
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

        private func canAccept(_ sender: NSDraggingInfo) -> Bool {
            guard let idString = sender.draggingPasteboard.string(forType: .edgeMarkNote),
                  let id = UUID(uuidString: idString),
                  let note = noteStore?.notes.first(where: { $0.id == id })
            else { return false }
            // A no-op move (note already in this folder) isn't a valid target.
            return note.folder != folderPath
        }
    }
}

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
            beginDraggingSession(with: [dragItem], event: event, source: self)
        }

        func draggingSession(_: NSDraggingSession, sourceOperationMaskFor _: NSDraggingContext) -> NSDragOperation {
            .move
        }
    }
}
