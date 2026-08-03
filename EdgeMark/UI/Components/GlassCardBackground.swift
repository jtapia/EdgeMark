import SwiftUI

/// The rounded card background used across all screens. Two implementations,
/// chosen at runtime by OS version — modeled on Nemit's `PanelGlassBackground`:
///
/// • **macOS 26+ (Tahoe):** real Liquid Glass via `GlassEffectContainer` +
///   `.glassEffect(.regular…)`. The container is what unlocks the system's
///   full edge-highlight + refraction pass — a bare `.glassEffect()` renders an
///   isolated element without it. Liquid Glass adapts to light/dark itself, so
///   no scrim is needed; the user's panel tint is applied glass-natively via
///   `.tint()` so it refracts rather than flattening into a frosted wash.
///
/// • **macOS < 26 (down to the 15.7 deployment target):** Liquid Glass doesn't
///   exist, so fall back to the existing `VisualEffectView` material + tint
///   sublayer, unchanged.
///
/// `cornerRadius` matches the card's `.clipShape` so the glass layer's geometry
/// tracks the rounded card.
struct GlassCardBackground: View {
    /// User's panel tint. `nil` = no tint (system material / untinted glass).
    var tint: NSColor?
    /// Legacy fallback material used only on macOS < 26.
    var material: NSVisualEffectView.Material = .sidebar
    var cornerRadius: CGFloat = 10

    var body: some View {
        if #available(macOS 26.0, *) {
            // The glass shape must fill the card's bounds. As a `.background`,
            // this view is handed the host's size, but `Color.clear` alone has
            // no intrinsic size to hand the glass shape — `.frame(maxWidth/
            // maxHeight: .infinity)` forces it to expand to fill so Liquid Glass
            // renders across the whole card, not a collapsed sliver.
            GlassEffectContainer {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .glassEffect(glass, in: .rect(cornerRadius: cornerRadius))
            }
        } else {
            // Pre-Tahoe fallback. A bare `.behindWindow` material vanishes into
            // a flat white rectangle when the region behind the window is bright
            // (nothing to blur/tint). Layer a faint fill + hairline stroke on top
            // so the card's edges and surface read as glass even over white.
            VisualEffectView(tint: tint, material: material)
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(.white.opacity(0.04))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .strokeBorder(.white.opacity(0.18), lineWidth: 1)
                }
        }
    }

    @available(macOS 26.0, *)
    private var glass: Glass {
        // `.regular.interactive()` is the panel-style Liquid Glass (refracts and
        // tints rather than blurring). When the user picked a tint, wash it over
        // the glass with `.tint()`; the low sublayer alpha (0.18) that read as a
        // subtle wash under the old material reads the same over glass, and
        // Liquid Glass's own light/dark adaptation carries contrast in both modes.
        let base = Glass.regular.interactive()
        if let tint {
            return base.tint(Color(nsColor: tint))
        }
        return base
    }
}

/// Full-window Liquid Glass for standard titled windows (Settings, Update) —
/// the panel/peek cards use `GlassCardBackground`; these are ordinary `NSWindow`s
/// whose opaque `windowBackgroundColor` must first be cleared so the glass reads.
///
/// • **macOS 26+ (Tahoe):** clears the window background and fills it with real
///   Liquid Glass, matching the panel and peek surfaces. Adapts to light/dark
///   automatically.
/// • **macOS < 26:** clears the window and falls back to an `.underWindowBackground`
///   `VisualEffectView`, the standard translucent window material.
///
/// Apply with `.windowGlassBackground()`; it fills behind the whole window and
/// ignores safe areas so the titlebar region is glass too.
struct WindowGlassBackground: View {
    var tint: NSColor?

    var body: some View {
        Group {
            if #available(macOS 26.0, *) {
                GlassEffectContainer {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .glassEffect(glass, in: .rect)
                }
            } else {
                VisualEffectView(tint: tint, material: .underWindowBackground)
            }
        }
        .background(ClearWindowBackground())
        .ignoresSafeArea()
    }

    @available(macOS 26.0, *)
    private var glass: Glass {
        let base = Glass.regular
        if let tint {
            return base.tint(Color(nsColor: tint))
        }
        return base
    }
}

/// Makes the host `NSWindow` non-opaque with a clear background so a glass /
/// material layer behind the content shows through instead of the default
/// `windowBackgroundColor`.
private struct ClearWindowBackground: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context _: Context) {
        guard let window = nsView.window else { return }
        window.isOpaque = false
        window.backgroundColor = .clear
    }
}

extension View {
    /// Places full-window Liquid Glass (or a translucent material fallback)
    /// behind this view and clears the host window's opaque background.
    func windowGlassBackground(tint: NSColor? = nil) -> some View {
        background(WindowGlassBackground(tint: tint))
    }
}
