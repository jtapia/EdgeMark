import Cocoa
import SwiftUI

struct NoteListView: View {
    @Environment(NoteStore.self) var noteStore
    @Environment(AppSettings.self) var appSettings
    @Environment(L10n.self) var l10n

    @State private var noteRename = NoteRenameCoordinator()
    @State private var folderRename = FolderRenameCoordinator()
    @FocusState private var isFolderFieldFocused: Bool
    @FocusState private var isNoteRenameFocused: Bool
    @FocusState private var isFolderRenameFocused: Bool

    // Folder delete confirmation
    @State private var deletingFolderName: String?
    @State private var showDeleteFolderConfirm = false
    /// Folder currently under a dragged note (drop-target highlight).
    @State private var dropTargetFolder: String?
    /// Whether a dragged note is hovering the back button (move-out target).
    @State private var backButtonTargeted = false
    /// True while a dragged note hovers the list surface (move-into-current-folder).
    @State private var listDropTargeted = false
    /// Y position of the folder-reorder insertion line (nil when inactive).
    @State private var reorderInsertY: CGFloat?
    /// Row frames in the marquee coordinate space — used so list-level drops
    /// defer to folder-row drop targets.
    @State private var rowFrames: [NoteStore.SelectableID: CGRect] = [:]

    /// Destination when dragging a note onto the back button: the current
    /// folder's parent ("" = root).
    private var parentFolderPath: String {
        noteStore.selectedFolder?.parentPath ?? ""
    }

    private let iconWidth: CGFloat = 22

    private var folderLabel: String {
        noteStore.selectedFolder?.displayName ?? ""
    }

    private var folderPath: String {
        guard let name = noteStore.selectedFolder?.name else { return "/" }
        return "/\(name)/"
    }

    private var sortedNotes: [Note] {
        noteStore.sortedNotes(noteStore.filteredNotes, by: appSettings.sortBy, ascending: appSettings.sortAscending)
    }

    private var childFolders: [Folder] {
        _ = noteStore.folderOrderEpoch
        guard let parent = noteStore.selectedFolder?.name else { return [] }
        return noteStore.sortedFolders(
            noteStore.childFolders(of: parent),
            by: appSettings.sortBy,
            ascending: appSettings.sortAscending,
        )
    }

    /// Folder-row frames for list-level drop hit-testing (path → rect).
    private var folderDropFrames: [String: CGRect] {
        var frames: [String: CGRect] = [:]
        for (id, rect) in rowFrames {
            if case let .folder(path) = id {
                frames[path] = rect
            }
        }
        return frames
    }

    /// Path of the folder currently being viewed — list-surface drops land here.
    private var currentFolderPath: String {
        noteStore.selectedFolder?.name ?? ""
    }

    /// Flat row order used for ⇧-click range selection (folders first, then notes).
    private var visibleOrder: [NoteStore.SelectableID] {
        childFolders.map { .folder($0.name) } + sortedNotes.map { .note($0.id) }
    }

    private var isEmpty: Bool {
        noteStore.filteredNotes.isEmpty && childFolders.isEmpty && !folderRename.isCreating
    }

    var body: some View {
        PageLayout(onSwipeBack: { navigateBack() }) {
            HStack {
                HeaderIconButton(
                    systemName: "chevron.left",
                    help: l10n["common.back"],
                ) {
                    navigateBack()
                }
                .background {
                    // Highlight while a dragged note hovers, signalling "drop
                    // here to move out to the parent folder".
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.accentColor.opacity(backButtonTargeted ? 0.35 : 0))
                }
                .noteDropDestination(
                    folderPath: parentFolderPath,
                    noteStore: noteStore,
                    isTargeted: $backButtonTargeted,
                )
                .help(backButtonTargeted ? l10n["dnd.moveOut"] : l10n["common.back"])

                Spacer()

                PinButton()

                HeaderIconButton(
                    systemName: "magnifyingglass",
                    help: l10n["common.search"],
                ) {
                    noteStore.searchReturnFolder = noteStore.selectedFolder
                    noteStore.pendingSearchOnHome = true
                    noteStore.navigateToHome()
                }

                HeaderIconButton(
                    systemName: "folder.badge.plus",
                    help: l10n["common.newFolder"],
                ) {
                    startCreatingFolder()
                }

                HeaderIconButton(
                    systemName: "square.and.pencil",
                    help: l10n["common.newNote"],
                ) {
                    createNote()
                }
            }
            .overlay {
                HStack(spacing: 4) {
                    Text(folderLabel)
                        .font(.headline)
                        .lineLimit(1)
                        .layoutPriority(1)

                    Text(folderPath)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.leading, 40)
                .padding(.trailing, 75)
                .help(folderPath)
            }
        } content: {
            VStack(spacing: 0) {
                ZStack {
                    emptyState
                        .opacity(isEmpty ? 1 : 0)

                    GeometryReader { geo in
                        ScrollViewReader { proxy in
                            ScrollView {
                                VStack(spacing: 0) {
                                    ForEach(childFolders) { folder in
                                        folderRowWithContextMenu(folder: folder)
                                            .id(NoteStore.SelectableID.folder(folder.name))
                                    }

                                    if folderRename.isCreating {
                                        inlineFolderEditor
                                    }

                                    if !childFolders.isEmpty, !sortedNotes.isEmpty {
                                        Divider()
                                            .padding(.horizontal, 16)
                                            .padding(.vertical, 4)
                                    }

                                    ForEach(sortedNotes) { note in
                                        noteRowWithContextMenu(note: note)
                                            .id(NoteStore.SelectableID.note(note.id))
                                    }
                                }
                                .padding(.vertical, 10)
                                .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .top)
                                // Empty-area click clears selection; drag draws a marquee that
                                // selects every row intersecting the rectangle. Row clicks are
                                // claimed by `.rowClick` first, so this only sees empty-area input.
                                .marqueeSelection(
                                    baseline: { noteStore.selection },
                                    apply: { noteStore.selection = $0 },
                                    onClick: { noteStore.clearSelection() },
                                )
                                // Finder-style right-click on empty space: create
                                // a folder / note inside the current folder. A
                                // background catcher so row-level menus (which sit
                                // above) win on rows; this only fires on gaps.
                                .nsContextMenuBackground {
                                    NoteListMenus.emptyAreaMenu(
                                        l10n: l10n,
                                        onNewFolder: { startCreatingFolder() },
                                        onNewNote: { createNote() },
                                    )
                                }
                                .onPreferenceChange(RowFramesKey.self) { rowFrames = $0 }
                                // Single list overlay resolves child-folder vs current folder.
                                .noteListDropDestination(
                                    currentFolderPath: currentFolderPath,
                                    noteStore: noteStore,
                                    folderFrames: folderDropFrames,
                                    listTargeted: $listDropTargeted,
                                    folderTargeted: $dropTargetFolder,
                                    reorderInsertY: $reorderInsertY,
                                )
                                .animation(nil, value: noteStore.folderOrderEpoch)
                            }
                            .onChange(of: noteStore.activeSelectionID) { _, id in
                                guard let id else { return }
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    proxy.scrollTo(id, anchor: .center)
                                }
                            }
                        }
                    }
                    .opacity(isEmpty ? 0 : 1)
                }

                Divider()
                    .padding(.horizontal, 12)

                ContentFooterBar()
            }
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(.escape) {
                if !noteStore.selection.isEmpty {
                    noteStore.clearSelection()
                    return .handled
                }
                return .ignored
            }
        }
        .alert(
            l10n["alert.deleteFolder.title"],
            isPresented: $showDeleteFolderConfirm,
            presenting: deletingFolderName,
        ) { folderName in
            Button(l10n["common.cancel"], role: .cancel) {}
            Button(l10n["common.delete"], role: .destructive) {
                noteStore.trashFolder(folderName)
            }
        } message: { folderName in
            let displayName = (folderName as NSString).lastPathComponent
            let prefix = folderName + "/"
            let count = noteStore.notes.count(where: { $0.folder == folderName || $0.folder.hasPrefix(prefix) })
            if count > 0 {
                Text(l10n.t("alert.deleteFolder.withNotes", displayName, "\(count)"))
            } else {
                Text(l10n.t("alert.deleteFolder.empty", displayName))
            }
        }
        .onChange(of: noteStore.pendingNewFolder) { _, pending in
            guard pending else { return }
            noteStore.pendingNewFolder = false
            startCreatingFolder()
        }
        .onChange(of: noteStore.pendingRenameNote) { _, note in
            guard let note else { return }
            noteStore.pendingRenameNote = nil
            noteRename.beginCreate(note: note)
            DispatchQueue.main.async { isNoteRenameFocused = true }
        }
        .onChange(of: noteStore.pendingRenameFolder) { _, path in
            guard let path, childFolders.contains(where: { $0.name == path }) else { return }
            noteStore.pendingRenameFolder = nil
            startRenamingFolder(path)
        }
        .moveConflictAlerts(noteStore: noteStore, l10n: l10n)
    }

    // MARK: - Folder Row with Context Menu

    @ViewBuilder
    private func folderRowWithContextMenu(folder: Folder) -> some View {
        if folderRename.renamingFolderName == folder.name {
            inlineFolderRenameEditor(folderName: folder.name)
        } else {
            let id = NoteStore.SelectableID.folder(folder.name)
            FolderRowView(
                name: folder.displayName,
                count: folder.noteCount,
                date: appSettings.folderDate(for: folder),
                iconWidth: iconWidth,
                color: folder.color,
                isSelected: noteStore.isSelected(id),
                dropTargeted: dropTargetFolder == folder.name,
            )
            // Drop targeting is owned by the list-level `noteListDropDestination`.
            .rowClick(
                onSingle: { mods in
                    noteStore.handleSelectionClick(
                        on: id,
                        isShift: mods.contains(.shift),
                        isCommand: mods.contains(.command),
                        visibleOrder: visibleOrder,
                    )
                },
                onDouble: { noteStore.navigateToSubfolder(folder) },
                dragItem: { NoteDrag.pasteboardItem(forFolderPath: folder.name) },
                onEditName: { startRenamingFolder(folder.name) },
                isSolelySelected: { noteStore.selection == [id] },
            )
            .reportRowFrame(id)
            .hoverableRow(id: id, content: .folder(folder, noteStore.subfolders(of: folder), noteStore.recentNotes(in: folder)))
            .nsContextMenu {
                if !noteStore.isSelected(id) {
                    noteStore.replaceSelection(with: id)
                }
                if noteStore.selection.count > 1 {
                    return NoteListMenus.selectionMenu(noteStore: noteStore, l10n: l10n)
                }
                return NoteListMenus.folderMenu(
                    folder: folder,
                    noteStore: noteStore,
                    l10n: l10n,
                    onRename: { startRenamingFolder(folder.name) },
                    onDelete: {
                        deletingFolderName = folder.name
                        showDeleteFolderConfirm = true
                    },
                    onNewFolderInside: {
                        noteStore.navigateToSubfolder(folder)
                        DispatchQueue.main.async { noteStore.pendingNewFolder = true }
                    },
                )
            }
        }
    }

    // MARK: - Note Row with Context Menu

    @ViewBuilder
    private func noteRowWithContextMenu(note: Note) -> some View {
        if noteRename.renamingNoteID == note.id {
            inlineNoteRenameEditor(note: note)
        } else {
            let id = NoteStore.SelectableID.note(note.id)
            NoteRowView(
                note: note,
                iconWidth: iconWidth,
                isSelected: noteStore.isSelected(id),
            )
            .rowClick(
                onSingle: { mods in
                    noteStore.handleSelectionClick(
                        on: id,
                        isShift: mods.contains(.shift),
                        isCommand: mods.contains(.command),
                        visibleOrder: visibleOrder,
                    )
                },
                onDouble: { noteStore.openNote(note) },
                dragItem: { NoteDrag.pasteboardItem(for: note) },
            )
            .reportRowFrame(id)
            .hoverableRow(id: id, content: .note(note))
            .nsContextMenu {
                if !noteStore.isSelected(id) {
                    noteStore.replaceSelection(with: id)
                }
                if noteStore.selection.count > 1 {
                    return NoteListMenus.selectionMenu(noteStore: noteStore, l10n: l10n)
                }
                return NoteListMenus.noteMenu(
                    note: note,
                    noteStore: noteStore,
                    l10n: l10n,
                    onRename: { startRenamingNote(note) },
                )
            }
        }
    }

    // MARK: - Inline Note Rename Editor

    private func inlineNoteRenameEditor(note: Note) -> some View {
        InlineRenameEditor(
            icon: "doc.text",
            placeholder: l10n["common.noteTitlePlaceholder"],
            text: $noteRename.text,
            isFocused: $isNoteRenameFocused,
            isConflicting: noteRename.isConflicting(in: noteStore),
            iconWidth: iconWidth,
            onCommit: { noteRename.commit(note: note, noteStore: noteStore) },
            onCancel: { noteRename.cancel(noteStore: noteStore) },
            onFocusLost: { noteRename.commitOrCancel(note: note, noteStore: noteStore) },
        )
    }

    // MARK: - Inline Folder Editor

    private var inlineFolderEditor: some View {
        InlineRenameEditor(
            icon: "folder.fill",
            iconColor: .accentColor,
            placeholder: l10n["common.folderNamePlaceholder"],
            text: $folderRename.creationText,
            isFocused: $isFolderFieldFocused,
            isConflicting: folderRename.isCreateConflicting(siblings: childFolders),
            iconWidth: iconWidth,
            onCommit: { folderRename.commitCreate(parent: noteStore.selectedFolder?.name ?? "", noteStore: noteStore, siblings: childFolders) },
            onCancel: { folderRename.cancelCreate() },
            onFocusLost: { folderRename.commitOrCancelCreate(parent: noteStore.selectedFolder?.name ?? "", noteStore: noteStore, siblings: childFolders) },
        )
    }

    // MARK: - Inline Folder Rename Editor

    private func inlineFolderRenameEditor(folderName: String) -> some View {
        InlineRenameEditor(
            icon: "folder.fill",
            iconColor: .accentColor,
            placeholder: l10n["common.folderNamePlaceholder"],
            text: $folderRename.renameText,
            isFocused: $isFolderRenameFocused,
            isConflicting: folderRename.isRenameConflicting(siblings: childFolders),
            iconWidth: iconWidth,
            onCommit: { folderRename.commitRename(folderName, noteStore: noteStore, siblings: childFolders) },
            onCancel: { folderRename.cancelRename() },
            onFocusLost: { folderRename.commitOrCancelRename(folderName, noteStore: noteStore, siblings: childFolders) },
        )
    }

    // MARK: - Empty State

    private var emptyState: some View {
        EmptyStateView(
            icon: "note.text",
            title: l10n["noteList.empty.title"],
            subtitle: l10n["noteList.empty.subtitle"],
        )
    }

    // MARK: - Navigation

    private func navigateBack() {
        noteStore.navigateBack()
    }

    // MARK: - Note Actions

    private func createNote() {
        let folder = noteStore.selectedFolder?.name ?? ""
        let note = noteStore.createNote(in: folder)
        noteRename.beginCreate(note: note)
        DispatchQueue.main.async { isNoteRenameFocused = true }
    }

    private func startRenamingNote(_ note: Note) {
        noteRename.beginRename(note)
        DispatchQueue.main.async { isNoteRenameFocused = true }
    }

    // MARK: - Folder Actions

    private func startCreatingFolder() {
        folderRename.beginCreate()
        DispatchQueue.main.async { isFolderFieldFocused = true }
    }

    // MARK: - Folder Rename Actions

    private func startRenamingFolder(_ name: String) {
        folderRename.beginRename(folderName: name)
        DispatchQueue.main.async { isFolderRenameFocused = true }
    }
}
