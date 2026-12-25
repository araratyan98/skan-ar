import Foundation

/// Every phone's sensor measures a little long or short, always in the same way. A few
/// lengths checked with a tape or a laser reveal by how much, and later scans are corrected.
struct DepthCalibration: Codable, Equatable {
    struct Check: Codable, Equatable {
        /// What the phone said, and what the tape said, in metres.
        var measured: Double
        var real: Double
    }

    /// The correction that a drawing was made with. Kept in the drawing, because the app may
    /// have learned more since then.
    struct Applied: Codable, Hashable {
        var share = 0.0
        var constant = 0.0

        /// The length as the bare sensor would have given it.
        func undone(_ length: Double) -> Double { (length - 2 * constant) / (1 + share) }

        func corrected(_ depth: [Float]) -> [Float] {
            guard share != 0 || constant != 0 else { return depth }
            let factor = Float(1 + share), shift = Float(constant)
            return depth.map { $0 > 0 ? $0 * factor + shift : $0 }
        }
    }

    private(set) var checks: [Check] = []
    var isOn = true

    /// Slips such as a wrong wall or centimetres for metres do not belong here.
    mutating func add(measured corrected: Double, real: Double, with applied: Applied = Applied()) -> Bool {
        let measured = applied.undone(corrected)
        guard measured > 0.5, real > 0.5, abs(real - measured) < 0.03 + measured * 0.03 else { return false }
        checks.append(Check(measured: measured, real: real))
        if checks.count > 30 { checks.removeFirst() }
        return true
    }

    mutating func clear() { checks = [] }

    /// A room is measured from inside, so its length holds the constant error twice:
    /// real = measured · (1 + share) + 2 · constant
    var applied: Applied {
        guard isOn, checks.count >= 2 else { return Applied() }
        let count = Double(checks.count)
        let mx = checks.reduce(0) { $0 + $1.measured } / count
        let md = checks.reduce(0) { $0 + $1.real - $1.measured } / count
        var xx = 2.0, xd = 0.0
        for check in checks {
            let x = check.measured - mx
            xx += x * x
            xd += x * (check.real - check.measured - md)
        }
        // With lengths that are all alike the share stays near zero and the constant does the work.
        let share = xd / xx
        return Applied(share: share, constant: (md - share * mx) / 2)
    }

    func corrected(_ depth: [Float]) -> [Float] { applied.corrected(depth) }

    /// What the correction does to a wall of this length, in metres.
    func change(at length: Double) -> Double {
        length * applied.share + 2 * applied.constant
    }

    /// Usual difference between phone and tape, before and after the correction.
    var usualError: (before: Double, after: Double)? {
        guard !checks.isEmpty else { return nil }
        let count = Double(checks.count)
        let before = checks.reduce(0) { $0 + abs($1.real - $1.measured) } / count
        let after = checks.reduce(0) { $0 + abs($1.real - $1.measured - change(at: $1.measured)) } / count
        return (before, after)
    }
}
