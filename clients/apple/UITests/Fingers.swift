import XCTest

struct Finger {
    var from: CGPoint
    var down: Double
    var moves: [(CGPoint, Double)]
    var up: Double

    static func rest(at p: CGPoint, for time: Double) -> Finger {
        Finger(from: p, down: 0, moves: stride(from: 0.8, to: time, by: 0.05).enumerated().map { (CGPoint(x: p.x + CGFloat($0 % 2), y: p.y), $1) }, up: time)
    }

    static func drag(from a: CGPoint, to b: CGPoint, at start: Double, taking time: Double) -> Finger {
        Finger(from: a, down: start, moves: (1...10).map { n in
            let part = CGFloat(n) / 10
            return (CGPoint(x: a.x + (b.x - a.x) * part, y: a.y + (b.y - a.y) * part), start + time * Double(part))
        }, up: start + time * 1.05)
    }
}

extension XCTestCase {
    // XCTest has no public way to let one finger rest while another moves.
    func fingers(_ paths: [Finger]) {
        typealias Make = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Unmanaged<AnyObject>
        typealias Move = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Void
        typealias Lift = @convention(c) (AnyObject, Selector, Double) -> Void
        typealias Named = @convention(c) (AnyObject, Selector, NSString) -> Unmanaged<AnyObject>
        typealias Play = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> Bool
        func call<T>(_ o: AnyObject, _ name: String, _ type: T.Type) -> (T, Selector) {
            let sel = NSSelectorFromString(name)
            return (unsafeBitCast(o.method(for: sel), to: type), sel)
        }
        func new(_ name: String) -> AnyObject { (NSClassFromString(name) as AnyObject).perform(NSSelectorFromString("alloc")).takeUnretainedValue() }
        let blank = new("XCSynthesizedEventRecord"), named = call(blank, "initWithName:", Named.self)
        let record = named.0(blank, named.1, "fingers").takeUnretainedValue()
        for p in paths {
            let raw = new("XCPointerEventPath"), make = call(raw, "initForTouchAtPoint:offset:", Make.self)
            let path = make.0(raw, make.1, p.from, p.down).takeUnretainedValue()
            for (to, at) in p.moves {
                let move = call(path, "moveToPoint:atOffset:", Move.self)
                move.0(path, move.1, to, at)
            }
            let lift = call(path, "liftUpAtOffset:", Lift.self)
            lift.0(path, lift.1, p.up)
            _ = record.perform(NSSelectorFromString("addPointerEventPath:"), with: path)
        }
        let play = call(record, "synthesizeWithError:", Play.self)
        var error: NSError?
        XCTAssertTrue(play.0(record, play.1, &error), "\(String(describing: error))")
    }
}
