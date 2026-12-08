import AppKit
import SwiftUI

/// Keeps the menu bar window exactly as tall as its content.
///
/// SwiftUI's `.window`-style MenuBarExtra grows when content grows but doesn't shrink back,
/// leaving an empty translucent area under the menu (for example after a VM is deleted or a
/// message is dismissed). Whenever `trigger` changes, this sizes the window to fit, keeping its
/// top edge in place under the menu bar.
struct FitWindowToContent: NSViewRepresentable {
    let trigger: Int

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        // After SwiftUI has laid out the new content.
        DispatchQueue.main.async {
            guard let window = view.window, let content = window.contentView else { return }
            let height = content.fittingSize.height
            guard height > 0, abs(window.frame.height - height) > 0.5 else { return }
            var frame = window.frame
            frame.origin.y += frame.height - height
            frame.size.height = height
            window.setFrame(frame, display: true, animate: false)
        }
    }
}
