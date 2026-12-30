import SwiftUI

@main
struct WatchApp: App {
    @Environment(\.scenePhase) private var phase
    private let model = WatchModel.shared

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                if model.ready { TodayPage() } else { JoinPage() }
            }
            .environment(model)
            .onChange(of: phase) { _, now in
                if now == .active { model.wake() } else if now == .background { model.rest() }
            }
        }
    }
}

// Every page starts and ends at the edge of its title. A List would shrink its rows near the bottom and shift them.
struct Page<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .scenePadding(.horizontal)
                .padding(.bottom, 12)
        }
        .navigationTitle(title)
    }
}

struct JoinPage: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        Page(title: "daybook") {
            Text("today, on your wrist.").font(.headline)
            Text(model.trouble ?? String(localized: "open daybook on your phone, then connect.")).foregroundStyle(.secondary).padding(.top, 4)
            Button { Task { await model.join() } } label: {
                Text(model.joining ? "connecting" : "connect").frame(maxWidth: .infinity)
            }
            .disabled(model.joining)
            .padding(.top, 12)
        }
    }
}

struct TodayPage: View {
    @Environment(WatchModel.self) private var model

    private func row(_ item: TodoItem) -> some View {
        Button { model.tick(item) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: item.done ? "checkmark.square.fill" : "square").frame(width: 17, alignment: .leading)
                Text(item.plain).strikethrough(item.done).multilineTextAlignment(.leading)
            }
            .foregroundStyle(item.done ? .secondary : .primary)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.plain)
        .accessibilityValue(item.done ? "done" : "open")
    }

    var body: some View {
        Page(title: "today") {
            if model.items.isEmpty, model.lines.isEmpty { Text("a fresh page.").foregroundStyle(.secondary).padding(.vertical, 9).transition(.identity) }
            // Open tasks first: a small screen should not begin with what is behind you.
            ForEach(model.items.filter { !$0.done } + model.items.filter(\.done)) { row($0) }
            if !model.lines.isEmpty {
                Text(model.lines.joined(separator: "\n")).lineSpacing(3).foregroundStyle(.secondary).padding(.vertical, 9)
            }
            HStack(spacing: 8) {
                TextFieldLink(prompt: Text("a task for today")) { Text("+ task").lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity) } onSubmit: { model.add($0, task: true) }
                TextFieldLink(prompt: Text("a line for today")) { Text("+ line").lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity) } onSubmit: { model.add($0, task: false) }
            }
            .padding(.top, 12)
            if let trouble = model.trouble { Text(trouble).font(.footnote).foregroundStyle(.secondary).padding(.top, 12) }
        }
        .animation(.easeOut(duration: 0.2), value: model.items)
    }
}
