#if DEBUG && os(macOS)
import AppKit

// Drives the Mac app from inside when DAYBOOK_DRIVE is set, so a run can be checked without a person at the screen.
@MainActor
enum DebugDriver {
    private static var dir: String { NSTemporaryDirectory() + "drive/" }

    static func start() {
        guard ProcessInfo.processInfo.environment["DAYBOOK_DRIVE"] != nil else { return }
        try? FileManager.default.removeItem(atPath: dir)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            snap("1-start")
            guard let editor = find(in: NSApp.windows.first { $0.title == "daybook" }?.contentView) else { return log("no editor found") }
            if let box = editor.firstBox() {
                let at = editor.convert(box, to: nil)
                if let event = NSEvent.mouseEvent(with: .leftMouseDown, location: at, modifierFlags: [], timestamp: 0, windowNumber: editor.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    editor.mouseDown(with: event)
                }
            } else {
                log("no box found")
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
            snap("2-ticked")
            editor.focus()
            let end = NSRange(location: editor.storage.length, length: 0)
            editor.setSelectedRange(end)
            editor.insertText("- [ ] from the mac", replacementRange: end)
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            editor.insertText("second, ", replacementRange: editor.selectedRange())
            if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: editor.window?.windowNumber ?? 0, context: nil, characters: "b", charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11) {
                _ = editor.performKeyEquivalent(with: key)
            }
            editor.insertText("bold", replacementRange: editor.selectedRange())
            log("text after typing:\n" + editor.storage.string)
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            snap("3-typed")
            for _ in 0..<4 {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                snap("4-later")
            }
        }
    }

    private static func find(in view: NSView?) -> MarkdownTextView? {
        guard let view else { return nil }
        if let editor = view as? MarkdownTextView { return editor }
        for sub in view.subviews {
            if let hit = find(in: sub) { return hit }
        }
        return nil
    }

    private static func log(_ line: String) {
        let path = dir + "log.txt"
        let old = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        try? (old + line + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    private static func snap(_ name: String) {
        for (i, window) in NSApp.windows.enumerated() where window.isVisible {
            guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            let title = window.title.isEmpty ? "\(i)" : window.title
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + name + "-" + title + ".png"))
        }
    }
}

extension MarkdownTextView {
    func firstBox() -> CGPoint? {
        var found: CGPoint?
        storage.enumerateAttribute(.dbMark, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard value as? String == "box", let layout = layoutManager else { return }
            let g = layout.glyphIndexForCharacter(at: range.location)
            let frag = layout.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            found = CGPoint(x: frag.minX + layout.location(forGlyphAt: g).x + 9, y: frag.midY - 4)
            stop.pointee = true
        }
        return found
    }
}
#endif
