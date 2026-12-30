import SwiftUI

// The daybook mark. Its six marks fill in as the way in goes on.
struct Mark: View {
    var lit = 6
    var size: CGFloat = 112

    private static let marks: [CGRect] = [
        CGRect(x: 14, y: 16, width: 8, height: 8), CGRect(x: 28, y: 16, width: 8, height: 8), CGRect(x: 42, y: 16, width: 8, height: 8),
        CGRect(x: 14, y: 30, width: 8, height: 8), CGRect(x: 28, y: 30, width: 22, height: 8), CGRect(x: 14, y: 44, width: 22, height: 5),
    ]

    var body: some View {
        let k = size / 64
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 14 * k).fill(Color.fg)
            ForEach(0..<6, id: \.self) { i in
                let r = Mark.marks[i]
                RoundedRectangle(cornerRadius: 2 * k)
                    .fill(Color.bg)
                    .opacity(i < lit ? 1 : 0.22)
                    .frame(width: r.width * k, height: r.height * k)
                    .offset(x: r.minX * k, y: r.minY * k)
            }
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.4), value: lit)
        .accessibilityHidden(true)
    }
}

struct BigButton: ButtonStyle {
    var quiet = false
    var outline = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let clear = quiet || outline
        Hovering { hover in
            configuration.label
                .font(.ui(17, bold: !quiet))
                .padding(.bottom, 3)
                .frame(maxWidth: .infinity)
                .frame(height: quiet ? 36 : 52)
                .foregroundStyle(clear ? Color.fg : Color.bg)
                .background(!clear ? Color.fg : hover && enabled ? Color.tint : Color.clear)
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(Color.fg, lineWidth: Theme.edge).opacity(outline ? 1 : 0))
                .contentShape(Capsule())
                .opacity(!enabled ? 0.3 : configuration.isPressed ? 0.7 : hover && !clear ? 0.85 : 1)
        }
    }
}

// One answer, typed in place at the size of the answer, with a line under it.
private struct AnswerField: View {
    @Binding var text: String
    let placeholder: String
    var mono = false
    var active = true
    var asked = true
    var submit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 6) {
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(mono ? .mono(26, bold: true) : .ui(26, bold: true))
                .kerning(mono ? 1 : -0.5)
                .multilineTextAlignment(.center)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(mono ? .characters : .never)
                .keyboardType(mono ? .asciiCapable : .URL)
                .submitLabel(.next)
                #endif
                .focused($focused)
                .onSubmit(submit)
                .task(id: active) { if active { focused = true } }
                .onChange(of: asked) { _, now in if !now { focused = false } }
            Color.fg.frame(height: 2)
        }
        .padding(.top, Theme.s)
    }
}

private struct Waiting: View {
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text)
        }
        .foregroundStyle(Color.dim)
        .padding(.top, Theme.s)
    }
}

private struct Stage<Content: View, Actions: View>: View {
    @Environment(\.accessibilityReduceMotion) private var still
    let title: String
    var lit = 6
    var back: (() -> Void)?
    @ViewBuilder var content: () -> Content
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        GeometryReader { geo in
            let tight = geo.size.height < 540
            VStack(spacing: 0) {
                HStack {
                    if let back {
                        Button(action: back) { Icon(name: "chevron.left", size: 20) }
                            .buttonStyle(PillStyle(ghost: true, icon: true, size: 40))
                            .accessibilityLabel("back")
                    }
                    Spacer(minLength: 0)
                }
                .frame(height: 40)
                Spacer(minLength: tight ? 8 : 24)
                Mark(lit: lit, size: tight ? 56 : 112)
                ZStack(alignment: .top) {
                    VStack(spacing: 12) {
                        Text(title).font(.ui(30, bold: true)).kerning(-1).fixedSize(horizontal: false, vertical: true)
                        content()
                    }
                    .font(.ui(17))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                    .id(title)
                    .transition(Motion(still: still).slide(y: 10))
                }
                .animation(Motion.quick, value: title)
                .padding(.top, tight ? 16 : 36)
                Spacer(minLength: tight ? 8 : 24)
                VStack(spacing: 10) { actions() }
            }
            .padding(Theme.p)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

enum Home: CaseIterable {
    case icloud, own

    var title: String { self == .own ? String(localized: "self hosted") : "iCloud" }

    var icon: String { self == .own ? "server.rack" : "icloud" }

    var line: String {
        self == .own
            ? String(localized: "you run the daybook server yourself, on Home Assistant or anything with Docker.")
            : String(localized: "your notes sync through the iCloud account on this device.")
    }

    var points: [String] {
        self == .own
            ? [String(localized: "your notes in any browser too"), String(localized: "sharing"), String(localized: "needs a machine that stays on")]
            : [String(localized: "nothing to set up"), String(localized: "only works on Apple devices"), String(localized: "no notes on the web, no sharing")]
    }
}

private struct HomeCard: View {
    let home: Home
    let choose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: Theme.s) {
                Text(home.title).font(.ui(22, bold: true)).kerning(-0.5)
                Spacer(minLength: 0)
                Icon(name: home.icon, size: 22).accessibilityHidden(true)
            }
            Text(home.line).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(home.points, id: \.self) { point in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: "\u{2022}").accessibilityHidden(true)
                        Text(point).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer(minLength: 0)
            Button(home == .own ? "continue with self hosted" : "continue with iCloud", action: choose)
                .buttonStyle(BigButton(outline: home == .own))
        }
        .font(.ui(15))
        .multilineTextAlignment(.leading)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .boxed()
    }
}

private struct HomeStage: View {
    let back: () -> Void
    let choose: (Home) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: back) { Icon(name: "chevron.left", size: 20) }
                    .buttonStyle(PillStyle(ghost: true, icon: true, size: 40))
                    .accessibilityLabel("back")
                Spacer(minLength: 0)
            }
            .frame(height: 40)
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: Theme.p) {
                        ForEach(Home.allCases, id: \.self) { each in
                            HomeCard(home: each) { choose(each) }
                        }
                    }
                    .padding(.top, Theme.p)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(Theme.p)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// The way in: find the server, then one question per screen in the order the server needs the answers.
struct Onboarding: View {
    @Environment(AppModel.self) private var model

    enum Step {
        case intro, home, looking, server, code, name, folder, icloud, done
    }

    @State private var step: Step = .intro
    @State private var home = Home.own
    @State private var greeted = false
    // The screens so far, the way back in order. Going on adds one, going back takes the last ones off.
    @State private var path: [Step] = [.intro]
    @Environment(\.accessibilityReduceMotion) private var still
    #if os(iOS)
    @State private var place: Int? = 0
    @State private var heading: Int?
    @State private var turning = false
    #else
    @State private var forward = true
    #endif
    @State private var address = ""
    @State private var found: String?
    @State private var code = ""
    @State private var name = Onboarding.suggested
    @State private var failed = ""
    @State private var failing = Step.intro
    @State private var busy = false
    #if os(macOS)
    @State private var folder: URL?
    #endif

    private static let alphabet = Set("ABCDEFGHJKMNPQRSTVWXYZ23456789")

    #if DEBUG
    private static let skipLooking = ProcessInfo.processInfo.environment["DAYBOOK_NO_LOOK"] != nil
    #else
    private static let skipLooking = false
    #endif

    private static var suggested: String {
        #if os(macOS)
        let raw = Host.current().localizedName ?? "mac"
        #else
        let raw = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        #endif
        return clean(raw)
    }

    private static func clean(_ raw: String) -> String {
        let s = Rx("[^a-z0-9]+").replace(raw.lowercased(), with: "-")
        return String(s.drop { $0 == "-" }.prefix(32))
    }

    // Only what a code can hold ever arrives, so there is nothing to tell anyone off about.
    private var codeBinding: Binding<String> {
        Binding(get: { code.count > 4 ? code.prefix(4) + "-" + code.dropFirst(4) : code },
                set: { code = String($0.uppercased().filter { Onboarding.alphabet.contains($0) }.prefix(8)) })
    }

    private var nameBinding: Binding<String> {
        Binding(get: { name }, set: { name = Onboarding.clean($0) })
    }

    private func lit(_ step: Step) -> Int {
        switch step {
        case .intro, .home: return 6
        case .looking, .server: return 1
        case .code: return 2
        case .name: return 3
        case .folder: return 4
        case .icloud: return 5
        case .done: return 6
        }
    }

    private func title(_ step: Step) -> String {
        switch step {
        case .intro, .home: return "daybook"
        case .looking: return found == nil ? String(localized: "looking for your daybook") : String(localized: "there it is!")
        case .server: return String(localized: "server please")
        case .code: return String(localized: "code please")
        case .name: return String(localized: "name this device")
        case .folder: return String(localized: "a home for your notes")
        case .icloud: return failed.isEmpty ? String(localized: "saying hi to iCloud") : String(localized: "no iCloud yet")
        case .done: return String(localized: "your daybook is ready")
        }
    }

    // Nothing to go back from: something is under way, or it is all done.
    private var held: Bool { busy || step == .done || step == .icloud && failed.isEmpty }

    private func back(_ step: Step) -> (() -> Void)? {
        guard !held, let at = path.firstIndex(of: step), at > 0 else { return nil }
        return { go(path[at - 1]) }
    }

    private func go(_ next: Step) {
        guard next != step else { return }
        #if os(iOS)
        // On the way back the page left behind keeps saying what it said until it is out of sight.
        if !path.contains(next) { failed = "" }
        #else
        failed = ""
        #endif
        let was = step
        step = next
        #if os(iOS)
        if let at = path.firstIndex(of: next) {
            turn(to: at)
        } else if was == .looking, next == .server {
            path[path.count - 1] = next
        } else {
            path.append(next)
            turn(to: path.count - 1)
        }
        #else
        let at = path.firstIndex(of: next)
        forward = at == nil
        withAnimation(Motion.quick) {
            if let at { path = Array(path[...at]) } else { path = looked(path) + [next] }
        }
        #endif
    }

    private func fail(_ why: String) {
        failed = why
        failing = step
    }

    // Looking around happens once: the way back from there leads to the address.
    private func looked(_ steps: [Step]) -> [Step] { steps.map { $0 == .looking ? .server : $0 } }

    #if os(iOS)
    // One slide at a time: scrolling on while the last one is still going gets stuck in between.
    private func turn(to at: Int) {
        heading = at
        if turning { return }
        turning = true
        Task { @MainActor in
            if still || place == at {
                place = at
                turning = false
                arrive()
            } else {
                withAnimation(.smooth(duration: 0.4)) { place = at }
            }
        }
    }

    // The pages came to rest, by themselves or let go of by a finger.
    private func arrive() {
        guard let at = place, path.indices.contains(at) else { return }
        if let heading, heading != at { return turn(to: heading) }
        heading = nil
        step = path[at]
        if failing != step { failed = "" }
        if step != .done { path = looked(Array(path[..<at])) + [step] }
    }
    #endif

    // Keeps asking for a while: the first tries fail while iOS still shows its local network question.
    private func look() async {
        found = nil
        var first: String?
        let giveUp = Date().addingTimeInterval(20)
        while first == nil, step == .looking, Date() < giveUp, !Task.isCancelled {
            first = await withTaskGroup(of: String?.self) { group -> String? in
                for candidate in ["http://homeassistant.local:8750", "http://homeassistant:8750"] {
                    group.addTask { await API.probe(candidate) }
                }
                for await hit in group where hit != nil {
                    group.cancelAll()
                    return hit
                }
                return nil
            }
            if first == nil { try? await Task.sleep(nanoseconds: 1_000_000_000) }
        }
        guard step == .looking else { return }
        guard let first else { return go(.server) }
        found = first
        address = first
        try? await Task.sleep(nanoseconds: 1_800_000_000)
        if step == .looking { go(.code) }
    }

    private func connect() {
        guard !busy, !address.isEmpty else { return }
        busy = true
        failed = ""
        Task {
            if let base = await API.probe(address) {
                address = base
                go(.code)
            } else {
                #if os(iOS)
                fail(String(localized: "nothing answers there. check the address and the port, and that daybook may use the local network: Settings, Privacy & Security, Local Network"))
                #else
                fail(String(localized: "nothing answers there. check the address and the port, 8750 unless you changed it"))
                #endif
            }
            busy = false
        }
    }

    private func pair() {
        guard !busy else { return }
        busy = true
        failed = ""
        Task {
            do {
                #if os(macOS)
                if let folder { model.choose(folder: folder) }
                #endif
                try await model.pair(url: address, code: code, name: name)
                go(.done)
            } catch APIError.server(let message, let status) {
                let wrongCode = status == 403 || status == 429
                if wrongCode { code = "" }
                go(wrongCode ? .code : .name)
                fail(message)
            } catch {
                fail(error.localizedDescription)
            }
            busy = false
        }
    }

    private func join() async {
        failed = ""
        do {
            #if os(macOS)
            if let folder { model.choose(folder: folder) }
            #endif
            try await model.join()
            go(.done)
        } catch is CancellationError {
        } catch {
            fail(error is URLError ? String(localized: "this device is offline. connect it and try again.") : error.localizedDescription)
        }
    }

    private func chosen(_ next: Home) {
        home = next
        if next == .own { return go(Onboarding.skipLooking ? .server : .looking) }
        #if os(macOS)
        go(.folder)
        #else
        go(.icloud)
        #endif
    }

    @ViewBuilder private func content(_ step: Step) -> some View {
        let active = isActive(step), asked = [.server, .code, .name].contains(self.step)
        switch step {
        case .intro, .home:
            EmptyView()
        case .looking:
            if let found {
                Text(found.replacingOccurrences(of: "http://", with: "").replacingOccurrences(of: "https://", with: ""))
            } else {
                Waiting(text: String(localized: "asking around on this network"))
            }
        case .server:
            Text("the address of the machine that keeps your notes.").foregroundStyle(Color.dim)
            AnswerField(text: $address, placeholder: "homeassistant.local:8750", active: active, asked: asked, submit: connect)
        case .code:
            Text("the first one is in the server's log. after that, devices in the web app hands them out.").foregroundStyle(Color.dim)
            AnswerField(text: codeBinding, placeholder: "XXXX-XXXX", mono: true, active: active, asked: asked) { if code.count == 8 { go(.name) } }
        case .name:
            Text("it signs every change made here.").foregroundStyle(Color.dim)
            AnswerField(text: nameBinding, placeholder: "my-laptop", active: active, asked: asked, submit: next)
        case .folder:
            Text("plain files in a folder. open them with anything.").foregroundStyle(Color.dim)
            #if os(macOS)
            Text((folder ?? AppModel.defaultFolder).path).font(.mono(12)).lineLimit(2).truncationMode(.head).padding(.top, Theme.s)
            #endif
        case .icloud:
            if failed.isEmpty { Waiting(text: String(localized: "checking the account on this device")) }
        case .done:
            Text("have a good day").foregroundStyle(Color.dim)
        }
        if !failed.isEmpty, step == failing {
            Text(failed)
                .font(.ui(13, bold: true))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .foregroundStyle(Color.bg)
                .background(Color.fg)
                .clipShape(RoundedRectangle(cornerRadius: Theme.box))
                .padding(.top, 10)
        }
    }

    private func next() {
        guard !name.isEmpty else { return }
        #if os(macOS)
        go(.folder)
        #else
        pair()
        #endif
    }

    @ViewBuilder private func buttons(_ step: Step) -> some View {
        switch step {
        case .intro, .home:
            EmptyView()
        case .looking:
            if found == nil {
                Button("type the address") { go(.server) }.buttonStyle(BigButton(quiet: true))
            }
        case .server:
            Button(busy ? "connecting" : "connect", action: connect).buttonStyle(BigButton()).disabled(busy || address.isEmpty)
        case .code:
            Button("next") { go(.name) }.buttonStyle(BigButton()).disabled(code.count != 8)
        case .name:
            #if os(macOS)
            Button("next", action: next).buttonStyle(BigButton()).disabled(name.isEmpty)
            #else
            Button(busy ? "pairing" : "pair", action: next).buttonStyle(BigButton()).disabled(busy || name.isEmpty)
            #endif
        case .folder:
            #if os(macOS)
            if home == .icloud {
                Button("next") { go(.icloud) }.buttonStyle(BigButton())
            } else {
                Button(busy ? "pairing" : "pair", action: pair).buttonStyle(BigButton()).disabled(busy)
            }
            Button("choose another folder") { folder = pickFolder() ?? folder }.buttonStyle(BigButton(quiet: true))
            #endif
        case .icloud:
            if !failed.isEmpty { Button("try again") { Task { await join() } }.buttonStyle(BigButton()) }
        case .done:
            Button("open today") { model.welcomed() }.buttonStyle(BigButton())
        }
    }

    // A page takes the keyboard once it is there, not while it is still on its way.
    private func isActive(_ page: Step) -> Bool {
        #if os(iOS)
        return page == step && heading == nil
        #else
        return page == step
        #endif
    }

    @ViewBuilder private func screen(_ page: Step) -> some View {
        switch page {
        case .intro:
            Intro(splash: !greeted) {
                greeted = true
                go(model.ready ? .done : .home)
            }
        case .home:
            HomeStage(back: { go(.intro) }, choose: chosen)
        default:
            Stage(title: title(page), lit: lit(page), back: back(page)) {
                content(page)
            } actions: {
                buttons(page)
            }
        }
    }

    #if os(iOS)
    private var screens: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(path.indices, id: \.self) { i in
                    screen(path[i])
                        .containerRelativeFrame(.horizontal)
                        .accessibilityHidden(path[i] != step)
                        .id(i)
                }
            }
            .scrollTargetLayout()
            .environment(\.isScrollEnabled, true)
        }
        .scrollDisabled(held)
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $place)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .scrollDismissesKeyboard(.never)
        .onScrollPhaseChange { _, now in
            if now == .interacting { heading = nil }
            turning = now != .idle
            if now == .idle { arrive() }
        }
    }
    #else
    private var screens: some View {
        ZStack {
            screen(step)
                .id(path.count)
                .transition(Motion(still: still).slide(x: forward ? 40 : -40))
        }
    }
    #endif

    var body: some View {
        screens
        .task(id: step) {
            if step == .looking { await look() }
            if step == .icloud { await join() }
        }
        .onAppear {
            if model.ready, !model.replaying {
                step = .done
                path = [.done]
            }
        }
        .feedback(trigger: step) { _, now in now == .done ? .success : .selection }
        .feedback(trigger: failed) { _, now in now.isEmpty ? nil : .error }
        .feedback(trigger: found) { _, now in now == nil ? nil : .success }
    }
}
