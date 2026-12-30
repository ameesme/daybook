import SwiftUI
import WidgetKit

@main
struct DaybookWidgets: WidgetBundle {
    var body: some Widget { TodayWidget() }
}

struct Moment: TimelineEntry {
    let date: Date
    let items: [TodoItem]
    var lines: [String] = []

    var day: Day { Day(date) }
    var left: [TodoItem] { items.filter { !$0.done } }
    // What is still open comes first, so a short widget never shows only what is behind you.
    var sorted: [TodoItem] { left + items.filter(\.done) }
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Moment {
        Moment(date: .now, items: [(String(localized: "water the plants"), true), (String(localized: "pick up the film"), false), (String(localized: "book the ferry"), false)].enumerated().map {
            TodoItem(path: "", nth: $0.offset, text: $0.element.0, done: $0.element.1)
        })
    }

    private func now(_ glance: Glance) -> Moment { Moment(date: .now, items: glance.items(on: .today), lines: glance.lines(on: .today)) }

    func getSnapshot(in context: Context, completion: @escaping (Moment) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : now(Glance.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Moment>) -> Void) {
        let glance = Glance.load(), tomorrow = Day.today.adding(days: 1)
        let midnight = Calendar.current.startOfDay(for: tomorrow.date)
        completion(Timeline(entries: [now(glance), Moment(date: midnight, items: glance.items(on: tomorrow), lines: glance.lines(on: tomorrow))], policy: .never))
    }
}

struct TodayWidget: Widget {
    private var families: [WidgetFamily] {
        #if os(watchOS)
        [.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline]
        #else
        [.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline]
        #endif
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "today", provider: Provider()) { moment in
            TodayView(moment: moment).containerBackground(for: .widget) { Color("Ground") }
        }
        .configurationDisplayName("today")
        .description("today's note, with its tasks to tick.")
        .supportedFamilies(families)
    }
}

struct TodayView: View {
    @Environment(\.widgetFamily) private var family
    let moment: Moment

    private var count: some View {
        Gauge(value: Double(moment.items.count - moment.left.count), in: 0...Double(max(1, moment.items.count))) {
            Text("today")
        } currentValueLabel: {
            if moment.items.isEmpty {
                Image(systemName: moment.lines.isEmpty ? "plus" : "text.alignleft")
            } else if moment.left.isEmpty {
                Image(systemName: "checkmark")
            } else {
                Text(verbatim: "\(moment.left.count)")
            }
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .accessibilityLabel("\(moment.left.count) tasks left today")
    }

    private var line: String {
        guard let next = moment.left.first else { return moment.items.isEmpty ? moment.lines.first ?? String(localized: "a fresh page") : String(localized: "all done") }
        return moment.left.count > 1 ? "\(next.plain) +\(moment.left.count - 1)" : next.plain
    }

    private var short: some View {
        VStack(alignment: .leading, spacing: 1) {
            if moment.left.isEmpty {
                Text("today").font(.headline)
                Text(line)
            }
            ForEach(moment.left.prefix(3)) { item in
                Label { Text(item.plain).lineLimit(1) } icon: { Image(systemName: "square").imageScale(.small) }.labelStyle(Tight())
            }
        }
        .font(.system(size: 14))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        switch family {
        case .accessoryCircular: count
        case .accessoryRectangular: short
        case .accessoryInline: Text(line)
        #if os(watchOS)
        case .accessoryCorner:
            Text(verbatim: "\(moment.left.count)").font(.title2.bold()).widgetLabel(line)
        #else
        default: Sheet(moment: moment, family: family)
        #endif
        #if os(watchOS)
        default: count
        #endif
        }
    }
}

struct Tight: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            configuration.title
        }
    }
}

#if os(iOS)
private struct Tick: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square").font(.system(size: 17))
            configuration.label.strikethrough(configuration.isOn).lineLimit(1).opacity(configuration.isOn ? 0.55 : 1)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

private struct Sheet: View {
    @Environment(\.widgetRenderingMode) private var mode
    let moment: Moment
    let family: WidgetFamily

    private var room: Int { family == .systemLarge ? 10 : 4 }

    private func font(_ size: CGFloat, bold: Bool = false) -> Font { .custom(bold ? "HelveticaNeue-Bold" : "HelveticaNeue", size: size) }

    private func row(_ item: TodoItem) -> some View {
        Toggle(isOn: item.done, intent: TickTask(item)) { Text(item.plain) }.toggleStyle(Tick())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text("today").font(font(20, bold: true)).kerning(-0.6)
                Spacer(minLength: 0)
                if moment.left.count > room { Text(verbatim: "+\(moment.left.count - room)").font(font(13)).opacity(0.55) }
            }
            if moment.items.isEmpty, moment.lines.isEmpty { Text("a fresh page.").opacity(0.55) }
            ForEach(moment.sorted.prefix(room)) { row($0) }
            if moment.items.count < room, !moment.lines.isEmpty {
                Text(moment.lines.joined(separator: "\n")).lineSpacing(3).lineLimit(room - moment.items.count).opacity(moment.items.isEmpty ? 1 : 0.55)
            }
            Spacer(minLength: 0)
        }
        .font(font(15))
        .foregroundStyle(mode == .fullColor ? Color("Ink") : .primary)
    }
}
#endif
