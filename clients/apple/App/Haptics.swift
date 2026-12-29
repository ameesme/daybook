import SwiftUI

#if os(iOS)
import UIKit

// An iPad has no motor of its own: there feedback plays through a Pencil Pro or a trackpad, which needs the view and the spot touched.
@MainActor
enum Haptics {
    private static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle, _ strength: CGFloat, in view: UIView, at point: CGPoint) {
        if #available(iOS 17.5, *) {
            UIImpactFeedbackGenerator(style: style, view: view).impactOccurred(intensity: strength, at: point)
        } else {
            UIImpactFeedbackGenerator(style: style).impactOccurred(intensity: strength)
        }
    }

    static func tick(done: Bool, in view: UIView, at point: CGPoint) {
        impact(done ? .light : .soft, done ? 1 : 0.7, in: view, at: point)
    }

    static func step(in view: UIView) {
        impact(.rigid, 0.7, in: view, at: CGPoint(x: view.bounds.midX, y: view.bounds.midY))
    }

    private static var lifter: UIImpactFeedbackGenerator?

    // Woken when the finger lands, so the tick of a line coming loose is not late.
    static func readyLift(in view: UIView) {
        if #available(iOS 17.5, *) {
            lifter = UIImpactFeedbackGenerator(style: .medium, view: view)
        } else {
            lifter = UIImpactFeedbackGenerator(style: .medium)
        }
        lifter?.prepare()
    }

    static func lift(in view: UIView, at point: CGPoint) {
        if lifter == nil { readyLift(in: view) }
        if #available(iOS 17.5, *) {
            lifter?.impactOccurred(intensity: 1, at: point)
        } else {
            lifter?.impactOccurred(intensity: 1)
        }
        lifter = nil
    }

    static func select(in view: UIView) {
        if #available(iOS 17.5, *) {
            UISelectionFeedbackGenerator(view: view).selectionChanged(at: CGPoint(x: view.bounds.midX, y: view.bounds.midY))
        } else {
            UISelectionFeedbackGenerator().selectionChanged()
        }
    }
}
#endif

// Where someone is in the app; a change of it is one tick, however many parts of it moved at once.
struct Whereabouts: Equatable {
    var route: Route
    var pane: Pane
    var side: Bool
    var narrowSide: Bool
    var finding: Bool
    var month: Day
    var fresh: UUID?
}

extension View {
    @ViewBuilder
    func feedback<T: Equatable>(trigger: T, _ kind: @escaping (T, T) -> SensoryFeedback?) -> some View {
        #if os(iOS)
        sensoryFeedback(trigger: trigger, kind)
        #else
        self
        #endif
    }
}
