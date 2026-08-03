import Cocoa
import SwiftUI

// MARK: - Singleton menu action dispatcher

/// Single long-lived target for all NSMenuItem closure actions.
/// Uses tag-based dispatch: each menu item gets a unique tag mapped to its closure.
///
/// This avoids two pitfalls with per-item action targets:
/// 1. `NSMenuItem.target` is **weak** — per-item objects can be freed before the action fires.
/// 2. SwiftUI may recreate the NSViewRepresentable host during a popup, releasing any
///    retained references stored on the old view.
///
/// The singleton lives for the process lifetime, so neither issue applies.
@objc(EMMenuDispatch)
private final class MenuDispatch: NSObject {
    static let shared = MenuDispatch()

    private var actions: [Int: () -> Void] = [:]
    private var nextTag = 1

    /// Register a closure and return a unique tag for the menu item.
    func register(_ action: @escaping () -> Void) -> Int {
        let tag = nextTag
        nextTag += 1
        actions[tag] = action
        return tag
    }

    /// Remove all registered closures (call after the menu dismisses).
    func clear() {
        actions.removeAll()
        nextTag = 1
    }

    @objc(run:)
    func run(_ sender: NSMenuItem) {
        actions[sender.tag]?()
    }
}

// MARK: - NSMenu Context Menu Modifier

/// Attaches an NSMenu as the right-click context menu for any SwiftUI view.
/// Unlike SwiftUI's `.contextMenu`, NSMenu items reliably show SF Symbol icons on macOS.
struct NSContextMenuModifier: ViewModifier {
    let menuBuilder: () -> NSMenu
    /// When true, the catcher is placed *behind* the content (`.background`)
    /// instead of on top. Used for empty-area menus so row-level `.nsContextMenu`
    /// overlays, which sit above, claim right-clicks on rows first — only
    /// clicks on the gaps between rows fall through to this catcher.
    var behind: Bool = false

    func body(content: Content) -> some View {
        if behind {
            content.background {
                NSContextMenuOverlay(menuBuilder: menuBuilder)
            }
        } else {
            content.overlay {
                NSContextMenuOverlay(menuBuilder: menuBuilder)
            }
        }
    }
}

extension View {
    /// Attach an NSMenu as the right-click context menu (icons render reliably).
    func nsContextMenu(_ menuBuilder: @escaping () -> NSMenu) -> some View {
        modifier(NSContextMenuModifier(menuBuilder: menuBuilder))
    }

    /// Attach an NSMenu as a *background* right-click menu — any row-level
    /// `.nsContextMenu` overlays above this view win on their own bounds, so
    /// this only fires on empty space between/around rows.
    func nsContextMenuBackground(_ menuBuilder: @escaping () -> NSMenu) -> some View {
        modifier(NSContextMenuModifier(menuBuilder: menuBuilder, behind: true))
    }
}

// MARK: - NSViewRepresentable overlay

private struct NSContextMenuOverlay: NSViewRepresentable {
    let menuBuilder: () -> NSMenu

    func makeNSView(context _: Context) -> ContextMenuCatcher {
        ContextMenuCatcher()
    }

    func updateNSView(_ nsView: ContextMenuCatcher, context _: Context) {
        nsView.menuBuilder = menuBuilder
    }

    /// Transparent NSView that intercepts right-clicks to show an NSMenu,
    /// while passing all other events (left-click, scroll, drag) through to SwiftUI.
    final class ContextMenuCatcher: NSView {
        var menuBuilder: (() -> NSMenu)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Only intercept right-clicks; pass everything else through
            if let event = NSApp.currentEvent, event.type == .rightMouseDown {
                let local = convert(point, from: superview)
                if bounds.contains(local) {
                    return self
                }
            }
            return nil
        }

        override func rightMouseDown(with event: NSEvent) {
            if let menu = menuBuilder?() {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
                MenuDispatch.shared.clear()
            }
        }
    }
}

// MARK: - Row Click Modifier (single + double click, no SwiftUI delay)

/// Attaches an AppKit-driven click handler to a row.
/// SwiftUI's `.onTapGesture(count: 1)` waits for the multi-tap window before firing,
/// which feels laggy. AppKit delivers each `mouseDown` immediately with `clickCount`
/// indicating 1 or 2 — so we fire the single-click action right away and the
/// double-click action when the second click arrives.
struct RowClickModifier: ViewModifier {
    let onSingle: (NSEvent.ModifierFlags) -> Void
    let onDouble: () -> Void
    /// Optional pasteboard-writable drag payload. When set, dragging past a
    /// small threshold starts an AppKit drag session instead of firing a click.
    var dragItem: (() -> NSPasteboardWriting?)?
    /// Finder-style rename: when the row is already the sole selection, a
    /// second single-click (after the double-click interval) calls this
    /// instead of being swallowed as a no-op. Double-click cancels the pending
    /// rename and still fires `onDouble`.
    var onEditName: (() -> Void)?
    /// Returns whether this row is currently the sole selected item — used to
    /// decide whether a single-click should schedule `onEditName`.
    var isSolelySelected: (() -> Bool)?

    func body(content: Content) -> some View {
        content.overlay {
            RowClickOverlay(
                onSingle: onSingle,
                onDouble: onDouble,
                dragItem: dragItem,
                onEditName: onEditName,
                isSolelySelected: isSolelySelected,
            )
        }
    }
}

extension View {
    /// Attach an instant single/double click handler.
    /// Single click fires immediately on mouse-down with the active modifier flags.
    /// Double click fires when the second click arrives.
    /// `dragItem`, when provided, makes the row draggable: a press-and-move past
    /// threshold starts an AppKit drag carrying the returned pasteboard item.
    /// `onEditName` + `isSolelySelected` enable Finder-style delayed rename on
    /// a second click of an already-selected row.
    func rowClick(
        onSingle: @escaping (NSEvent.ModifierFlags) -> Void,
        onDouble: @escaping () -> Void,
        dragItem: (() -> NSPasteboardWriting?)? = nil,
        onEditName: (() -> Void)? = nil,
        isSolelySelected: (() -> Bool)? = nil,
    ) -> some View {
        modifier(RowClickModifier(
            onSingle: onSingle,
            onDouble: onDouble,
            dragItem: dragItem,
            onEditName: onEditName,
            isSolelySelected: isSolelySelected,
        ))
    }
}

private struct RowClickOverlay: NSViewRepresentable {
    let onSingle: (NSEvent.ModifierFlags) -> Void
    let onDouble: () -> Void
    var dragItem: (() -> NSPasteboardWriting?)?
    var onEditName: (() -> Void)?
    var isSolelySelected: (() -> Bool)?

    func makeNSView(context _: Context) -> RowClickCatcher {
        RowClickCatcher()
    }

    func updateNSView(_ nsView: RowClickCatcher, context _: Context) {
        nsView.onSingle = onSingle
        nsView.onDouble = onDouble
        nsView.dragItem = dragItem
        nsView.onEditName = onEditName
        nsView.isSolelySelected = isSolelySelected
    }

    /// Transparent NSView that intercepts only left-mouse-down (so right-clicks,
    /// scrolls, hovers and drags continue to flow into SwiftUI as normal).
    /// When `dragItem` is set, a press-and-move past threshold starts an AppKit
    /// drag session instead of firing the click — the SwiftUI `.draggable`
    /// modifier can't be used here because this catcher sits above the row and
    /// consumes the mouse-down that would otherwise start a SwiftUI drag.
    final class RowClickCatcher: NSView, NSDraggingSource {
        var onSingle: ((NSEvent.ModifierFlags) -> Void)?
        var onDouble: (() -> Void)?
        var dragItem: (() -> NSPasteboardWriting?)?
        var onEditName: (() -> Void)?
        var isSolelySelected: (() -> Bool)?

        private var pendingRenameWorkItem: DispatchWorkItem?

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Only intercept left-clicks; pass everything else through.
            if let event = NSApp.currentEvent, event.type == .leftMouseDown {
                let local = convert(point, from: superview)
                if bounds.contains(local) {
                    return self
                }
            }
            return nil
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount >= 2 {
                cancelPendingRename()
                onDouble?()
                return
            }

            // A drag-capable row waits to see whether this is a click or a drag:
            // track the mouse until it moves past threshold (→ drag) or releases
            // (→ click). Non-draggable rows fire the click immediately as before.
            if let dragItem {
                trackForDrag(startingAt: event, provider: dragItem)
                return
            }
            handleSingleClick(event)
        }

        private func handleSingleClick(_ event: NSEvent) {
            // Snapshot before selection mutates — Finder only renames when the
            // row was already the sole selection (second click, not first).
            let wasSole = isSolelySelected?() ?? false
            let mods = event.modifierFlags
            let noMultiSelectMods = !mods.contains(.shift) && !mods.contains(.command)

            onSingle?(mods)

            if wasSole, noMultiSelectMods, onEditName != nil {
                scheduleRename()
            } else {
                cancelPendingRename()
            }
        }

        /// Delay past the system double-click interval so a real double-click
        /// can cancel before rename begins.
        private func scheduleRename() {
            cancelPendingRename()
            let work = DispatchWorkItem { [weak self] in
                self?.onEditName?()
            }
            pendingRenameWorkItem = work
            DispatchQueue.main.asyncAfter(
                deadline: .now() + NSEvent.doubleClickInterval,
                execute: work,
            )
        }

        private func cancelPendingRename() {
            pendingRenameWorkItem?.cancel()
            pendingRenameWorkItem = nil
        }

        /// Poll mouse-dragged/up until we can classify the gesture. Fires the
        /// single-click on release-without-drag, or begins a drag session once
        /// the pointer moves past a few points.
        private func trackForDrag(startingAt down: NSEvent, provider: () -> NSPasteboardWriting?) {
            let start = down.locationInWindow
            let threshold: CGFloat = 4
            // `.eventTracking` run-loop mode is the standard for a modal
            // mouse-tracking loop — it keeps the app responsive and avoids
            // starving other input while we classify click-vs-drag.
            while let event = window?.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp],
                until: .distantFuture,
                inMode: .eventTracking,
                dequeue: true,
            ) {
                switch event.type {
                case .leftMouseUp:
                    // No drag — treat as a normal single click.
                    handleSingleClick(down)
                    return
                case .leftMouseDragged:
                    let dx = event.locationInWindow.x - start.x
                    let dy = event.locationInWindow.y - start.y
                    if (dx * dx + dy * dy).squareRoot() >= threshold {
                        cancelPendingRename()
                        beginDrag(with: event, provider: provider)
                        return
                    }
                default:
                    return
                }
            }
        }

        private func beginDrag(with event: NSEvent, provider: () -> NSPasteboardWriting?) {
            guard let writing = provider() else { return }
            let dragItem = NSDraggingItem(pasteboardWriter: writing)
            // A small drag image so there's visible feedback under the cursor.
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

// MARK: - NSMenu Builder Helpers

extension NSMenu {
    /// Pop up this menu (built with addActionItem) at a point in a view without an NSEvent.
    /// Blocks until dismissed, then clears MenuDispatch closures.
    func popUpAtPoint(_ point: NSPoint, in view: NSView) {
        popUp(positioning: nil, at: point, in: view)
        MenuDispatch.shared.clear()
    }

    /// Pop up this menu at a screen-coordinate point.
    /// AppKit automatically flips the menu above the cursor when near the bottom of the screen.
    func popUpAtScreenPoint(_ screenPoint: NSPoint) {
        popUp(positioning: nil, at: screenPoint, in: nil)
        MenuDispatch.shared.clear()
    }

    /// Add a menu item with an SF Symbol icon and a closure action.
    @discardableResult
    func addActionItem(
        title: String,
        icon: String,
        action: @escaping () -> Void,
    ) -> NSMenuItem {
        let tag = MenuDispatch.shared.register(action)
        let item = NSMenuItem(
            title: title,
            action: #selector(MenuDispatch.run(_:)),
            keyEquivalent: "",
        )
        item.tag = tag
        item.target = MenuDispatch.shared
        item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        addItem(item)
        return item
    }
}
