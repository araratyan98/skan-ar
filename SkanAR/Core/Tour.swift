import Foundation

/// A place that people walk through on their phone or on a website.
struct Tour: Codable, Identifiable, Equatable {
    /// A spot where a round picture was taken.
    struct Point: Codable, Identifiable, Equatable {
        var id: Int
        var name = ""
        var eye: [Float]
        /// Height of the floor below it.
        var floor: Float
        /// Direction that a visitor sees first, in radians.
        var look: Float?
        /// Squares across the full-size picture; older tours have none.
        var tiles: Int?
    }

    /// Something to press on: a price, a product, a link.
    struct Tag: Codable, Identifiable, Equatable {
        var id = UUID()
        var title: String
        var text = ""
        var link = ""
        var place: [Float]
    }

    var id = UUID()
    var name: String
    var createdAt = Date()
    var points: [Point] = []
    var tags: [Tag] = []
    var accent = "#f5c518"
    var buttonText = ""
    var buttonLink = ""
    var start: Int?

    var first: Point? { points.first { $0.id == start } ?? points.first }

    /// "example.am" and "+374 91 …" become links that a browser understands.
    static func link(_ text: String) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return "" }
        if let scheme = clean.range(of: "^(https?://|tel:|mailto:)", options: [.regularExpression, .caseInsensitive]), !scheme.isEmpty { return clean }
        let digits = clean.filter { !" -()".contains($0) }
        if digits.range(of: "^\\+?[0-9]{6,15}$", options: .regularExpression) != nil { return "tel:" + digits }
        if clean.range(of: "^[^@\\s/]+@[^@\\s/]+\\.[^@\\s/]+$", options: .regularExpression) != nil { return "mailto:" + clean }
        return "https://" + clean
    }

    private struct Page: Encodable {
        struct Button: Encodable { var text: String, url: String }
        struct Mark: Encodable { var id: UUID, title: String, text: String, link: String, place: [Float] }
        var title: String, accent: String, button: Button?, start: Int?, points: [Point], tags: [Mark]
    }

    private var marks: [Page.Mark] {
        tags.map { Page.Mark(id: $0.id, title: $0.title, text: $0.text, link: Self.link($0.link), place: $0.place) }
    }

    /// `tour.js` of the website.
    func script() throws -> Data {
        let url = Self.link(buttonLink)
        let page = Page(title: name, accent: accent, button: url.isEmpty ? nil : .init(text: buttonText, url: url), start: first?.id, points: points, tags: marks)
        return try Data("window.TOUR=".utf8) + JSONEncoder().encode(page)
    }

    /// The tags alone, to refresh an open page.
    func tagList() throws -> String { String(decoding: try JSONEncoder().encode(marks), as: UTF8.self) }
}

enum TourFile {
    /// A picture as a script: pages opened from a disk may load scripts, but not read pictures.
    static func script(_ name: String, photo: Data, depth: [Float]?) -> Data {
        var data = Data("TOUR_FILE('\(name)',{\"photo\":\"data:image/jpeg;base64,".utf8)
        data.append(photo.base64EncodedData())
        if let depth {
            var bytes = Data(capacity: depth.count * 2)
            for far in depth {
                let value = UInt16(min(max(far.isFinite ? far : 0, 0) * 1000, 65535))
                bytes.append(UInt8(value & 255))
                bytes.append(UInt8(value >> 8))
            }
            data.append(Data("\",\"depth\":\"".utf8))
            data.append(bytes.base64EncodedData())
        }
        data.append(Data("\"})".utf8))
        return data
    }
}

/// Leads through one round of photos: what comes next and when to press the shutter.
struct TourRound {
    enum Advice: Equatable { case aim, hold, comeBack, shoot }

    static let near: Float = 4.5 * .pi / 180

    /// Around which the photographer turns, a little behind the phone.
    let centre: SIMD3<Float>
    let heading: Float
    private(set) var left: [SIMD3<Float>]
    let total: Int
    private var calm: Double = 0
    /// Seconds spent aiming at the same dot.
    private var patience: Double = 0

    init(position: SIMD3<Float>, forward: SIMD3<Float>) {
        let flat = SIMD3(forward.x, 0, forward.z), size = Vector.length(flat)
        let ahead = size > 0.1 ? flat / size : SIMD3(0, 0, -1)
        centre = position - ahead * 0.28
        heading = atan2(ahead.x, -ahead.z)
        let turn = heading * 180 / .pi
        left = PanoramaGuide.looks.map { PanoramaGuide.direction((turn: $0.turn + turn, rise: $0.rise)) }
        total = left.count
    }

    var done: Int { total - left.count }

    /// Pixels by which a photo would be smeared now. Unsteady hands get a little more
    /// tolerance with every second, so that nobody stands there forever.
    var allowedBlur: Float { 1.5 + Float(min(max(patience - 1.2, 0) * 1.2, 4)) }

    /// How far things run over the photo while it is being exposed.
    static func blur(turning: Float, moving: Float, exposure: Float, focal: Float) -> Float {
        (turning + moving / 1.8) * exposure * focal
    }

    /// The free direction closest to where the phone looks now.
    func next(_ forward: SIMD3<Float>) -> Int? {
        left.indices.max { Vector.dot(left[$0], forward) < Vector.dot(left[$1], forward) }
    }

    /// `blur` in pixels of the photo that would be taken now.
    mutating func advise(position: SIMD3<Float>, forward: SIMD3<Float>, blur: Float, passed: Double) -> Advice {
        let away = position - centre
        guard Vector.length(SIMD3(away.x, 0, away.z)) < 0.6 else { (calm, patience) = (0, 0); return .comeBack }
        guard let next = next(forward), acos(min(max(Vector.dot(left[next], forward), -1), 1)) < Self.near else { (calm, patience) = (0, 0); return .aim }
        patience += passed
        guard blur < allowedBlur else { calm = 0; return .hold }
        calm += passed
        return calm > 0.12 ? .shoot : .hold
    }

    mutating func took(_ forward: SIMD3<Float>) {
        (calm, patience) = (0, 0)
        if let next = next(forward) { left.remove(at: next) }
    }
}
