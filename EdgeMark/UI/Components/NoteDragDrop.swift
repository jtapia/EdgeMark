import AppKit
import SwiftUI
import UniformTypeIdentifiers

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
