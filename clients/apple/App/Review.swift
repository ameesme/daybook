import StoreKit
import SwiftUI

struct ReviewAsk: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.requestReview) private var ask
    @Environment(\.scenePhase) private var phase

    private var busy: Bool {
        #if os(macOS)
        model.finding || model.focused?.dirty == true
        #else
        model.finding || model.typing
        #endif
    }

    func body(content: Content) -> some View {
        content.task(id: phase == .active && model.ready) {
            guard phase == .active, model.ready, Usage.opened(on: Day.today.string, in: .standard) else { return }
            repeat {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
            } while busy
            Usage.asked(in: .standard)
            ask()
        }
    }
}
