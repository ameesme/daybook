import SwiftUI

#if !PACKAGE
@main
#endif
struct DaybookApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    #else
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    #endif
    @Environment(\.scenePhase) private var phase
    private let model = AppModel.shared

    private var root: some View {
        RootView()
            .modifier(ReviewAsk())
            .environment(model)
            .onChange(of: phase) { _, now in
                if now == .active {
                    model.wake()
                } else {
                    model.background()
                }
            }
    }

    var body: some Scene {
        #if os(macOS)
        Window("daybook", id: "main") {
            root.frame(minWidth: 380, minHeight: 480).background(WindowLook())
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 780)
        .commands { DaybookCommands(model: model) }
        #else
        WindowGroup {
            root
        }
        .commands { DaybookCommands(model: model) }
        #endif
    }
}

struct DaybookCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("new note") { model.newNote() }.keyboardShortcut("n")
        }
        CommandGroup(replacing: .appSettings) {
            Button("settings\u{2026}") { model.go(.settings) }.keyboardShortcut(",")
        }
        CommandMenu("go") {
            Button("find") { model.finding.toggle() }.keyboardShortcut("k")
            Button("side pane") { model.showSide(!model.sideShown) }.keyboardShortcut("\\")
            Button("today") { model.go(.day(.today)) }.keyboardShortcut("t")
            Divider()
            Button("day before") { model.step(-1) }.keyboardShortcut(",", modifiers: [.command, .shift])
            Button("day after") { model.step(1) }.keyboardShortcut(".", modifiers: [.command, .shift])
        }
    }
}

#if os(iOS)

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        AppModel.shared.listen()
        Wrist.shared.start()
        #if DEBUG
        CloudProbe.start()
        #endif
        return true
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification info: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        await AppModel.shared.nudged() ? .newData : .failed
    }
}

#endif

#if os(macOS)

// An empty toolbar gives the window's buttons more room, and nothing is drawn behind them.
struct WindowLook: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Finder() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.toolbar = NSToolbar(identifier: "daybook")
            window.toolbarStyle = .unifiedCompact
            window.titlebarSeparatorStyle = .none
            window.titlebarAppearsTransparent = true
            NotificationCenter.default.addObserver(self, selector: #selector(tidy), name: NSWindow.didUpdateNotification, object: window)
        }

        @objc private func tidy() { Pocket.hide(in: window?.standardWindowButton(.closeButton)?.superview) }
    }
}

// Behind a page that runs under the title bar the system draws a solid strip with a line; the pages here bring their own blur.
@MainActor
enum Pocket {
    static func hide(in view: NSView?) {
        for sub in view?.subviews ?? [] {
            if String(describing: type(of: sub)).contains("ScrollPocket") {
                if !sub.isHidden { sub.isHidden = true }
            } else if String(describing: type(of: sub)).contains("Titlebar") {
                hide(in: sub)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, didReceiveRemoteNotification info: [String: Any]) {
        Task { await AppModel.shared.nudged() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { FileWindows.shared.open(url) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppModel.shared.listen()
        askForFolder()
        #if DEBUG
        DebugDriver.start()
        #endif
    }

    // Without its folder the app would quietly write somewhere else.
    @MainActor private func askForFolder() {
        let model = AppModel.shared
        while let path = model.missing {
            let alert = NSAlert()
            alert.messageText = String(localized: "the notes folder is not there")
            alert.informativeText = path.isEmpty ? String(localized: "connect the drive it is on, or pick the folder again.") : String(localized: "daybook kept your notes in \(path). connect the drive it is on, or pick the folder again.")
            alert.addButton(withTitle: String(localized: "look again"))
            alert.addButton(withTitle: String(localized: "pick a folder\u{2026}"))
            alert.addButton(withTitle: String(localized: "quit"))
            switch alert.runModal() {
            case .alertFirstButtonReturn: model.findFolder()
            case .alertSecondButtonReturn: if let url = pickFolder() { model.choose(folder: url) }
            default: exit(0)
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppModel.shared.background()
        FileWindows.shared.saveAll()
        if let window = FileWindows.shared.unsaved, !FileWindows.shared.windowShouldClose(window) { return .terminateCancel }
        return .terminateNow
    }
}

// Text files opened from Finder that live outside the notes folder get a window of their own.
@MainActor
final class FileWindows: NSObject, NSWindowDelegate {
    static let shared = FileWindows()
    private var items: [(window: NSWindow, doc: Doc)] = []

    func saveAll() {
        for item in items { item.doc.save() }
    }

    func open(_ url: URL) {
        let model = AppModel.shared
        if model.ready, let path = model.relative(url) {
            model.open(path: path)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        if let item = items.first(where: { $0.doc.url == url }) {
            item.window.makeKeyAndOrderFront(nil)
            return
        }
        _ = url.startAccessingSecurityScopedResource()
        let doc = Doc(outside: url, model: model)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = url.lastPathComponent
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.backgroundColor = Theme.bg
        window.contentView = NSHostingView(rootView: FileView(doc: doc).environment(model))
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("file:" + url.path)
        window.makeKeyAndOrderFront(nil)
        items.append((window, doc))
    }

    // Text that could not be saved would go with the window.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let doc = items.first(where: { $0.window === sender })?.doc else { return true }
        doc.save()
        if !doc.dirty { return true }
        let alert = NSAlert()
        alert.messageText = String(localized: "\(doc.name) could not be saved")
        alert.informativeText = doc.note
        alert.addButton(withTitle: String(localized: "keep it open"))
        alert.addButton(withTitle: String(localized: "close without saving"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    var unsaved: NSWindow? { items.first { $0.doc.dirty }?.window }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let i = items.firstIndex(where: { $0.window === window }) else { return }
        items[i].doc.save()
        items.remove(at: i)
    }
}

struct FileView: View {
    @Environment(AppModel.self) private var model
    let doc: Doc

    private var folder: String {
        let path = doc.url?.deletingLastPathComponent().path ?? ""
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    var body: some View {
        ScrollView {
            CardView(doc: doc, deletable: false)
                .frame(maxWidth: Theme.col)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 200)
        }
        .topped {
            HStack(alignment: .top, spacing: Theme.s) {
                VStack(alignment: .leading, spacing: Theme.s) {
                    Text(doc.url?.lastPathComponent ?? "").font(.ui(30, bold: true)).kerning(-1).fixedSize(horizontal: false, vertical: true)
                    Text(folder).foregroundStyle(Color.dim).lineLimit(1).truncationMode(.head)
                }
                Spacer(minLength: 0)
                SaveState(text: doc.note.isEmpty ? (doc.dirty ? SaveState.saving : SaveState.saved) : doc.note).frame(height: Theme.ctl)
                if model.ready {
                    Button("import") {
                        if model.adopt(doc) { NSApp.keyWindow?.close() }
                    }
                    .buttonStyle(PillStyle())
                    .help("copy this file into the book")
                }
            }
            .padding([.top, .horizontal], Theme.p)
            .padding(.bottom, Theme.s)
            .frame(maxWidth: Theme.col)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            StripSlot(doc: model.focusedID == doc.id && !doc.plain ? doc : nil, spare: doc)
        }
        .background(WindowLook())
        .background(Color.bg.ignoresSafeArea())
        .foregroundStyle(Color.fg)
        .font(.ui(15))
        .tint(Color.fg)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                doc.reloadIfChanged()
            }
        }
    }
}

#endif
