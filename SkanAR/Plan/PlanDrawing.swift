import UIKit

/// Draws a floor plan into the current UIKit context. The screen, the PDF and the
/// picture all use this one drawing, so they always match.
struct PlanDrawing {
    static let wallThickness = 0.1

    let plan: FloorPlan
    /// Points on the page for one metre.
    let scale: CGFloat
    let origin: CGPoint
    var selected: UUID?
    var dark = false
    /// Measured points shown under the lines, so that everyone can see how true the lines are.
    var dots: [PlanPoint] = []
    var showsAngles = true
    var showsArea = true
    /// Walls on which hardly any point was measured.
    var weak: Set<UUID> = []
    /// Where the upright cuts go, drawn over the plan.
    var cuts: [CutMark] = []
    var showsDiagonals = false
    /// Wall numbers instead of lengths, for going through them one by one.
    var wallNumbers = false
    /// Words on the drawing, such as floor and ceiling on a cut.
    var captions: [(text: String, place: PlanPoint)] = []

    struct CutMark {
        var letter: String
        var axis: SpaceModel.Axis
        var value: Double
    }

    private var ink: UIColor { dark ? .white : .black }
    private var paper: UIColor { dark ? UIColor(white: 0.07, alpha: 1) : .white }
    /// Bigger numbers on the phone than on paper.
    var textScale: CGFloat = 1

    /// Centres the plan in `area`, at the given scale or as large as fits.
    init(plan: FloorPlan, area: CGRect, scale fixed: CGFloat? = nil, selected: UUID? = nil, dark: Bool = false) {
        let bounds = Self.bounds(of: plan)
        let fitting = min(area.width / max(bounds.width, 0.5), area.height / max(bounds.height, 0.5))
        self.plan = plan
        scale = fixed ?? fitting
        origin = CGPoint(x: area.midX - bounds.midX * scale, y: area.midY - bounds.midY * scale)
        self.selected = selected
        self.dark = dark
    }

    static func bounds(of plan: FloorPlan) -> CGRect {
        let points = plan.corners + plan.items.map(\.center)
        guard let first = points.first else { return .zero }
        var rect = CGRect(x: first.x, y: first.y, width: 0, height: 0)
        for point in points { rect = rect.union(CGRect(x: point.x, y: point.y, width: 0, height: 0)) }
        return rect.insetBy(dx: -wallThickness, dy: -wallThickness)
    }

    func page(_ point: PlanPoint) -> CGPoint {
        CGPoint(x: origin.x + CGFloat(point.x) * scale, y: origin.y + CGFloat(point.y) * scale)
    }

    func wall(at point: CGPoint, reach: CGFloat = 28) -> UUID? {
        let target = PlanPoint(x: Double((point.x - origin.x) / scale), y: Double((point.y - origin.y) / scale))
        let distances = plan.walls.map { wall -> (UUID, Double) in
            let (a, b) = plan.ends(wall)
            let along = min(max((target - a).dot((b - a).unit), 0), (b - a).length)
            return (wall.id, (a + (b - a).unit * along - target).length)
        }
        guard let best = distances.min(by: { $0.1 < $1.1 }), CGFloat(best.1) * scale < reach else { return nil }
        return best.0
    }

    func draw() {
        plan.recesses?.filter(\.isNiche).forEach(drawRecess)
        drawWalls()
        plan.items.forEach(drawItem)
        plan.recesses?.filter { !$0.isNiche }.forEach(drawRecess)
        plan.overheads?.forEach(drawOverhead)
        plan.columns?.forEach(drawColumn)
        drawDots()
        if showsDiagonals { drawDiagonals() }
        drawWeakWalls()
        drawDetails()
        plan.openings.forEach(drawOpening)
        drawMarks()
        cuts.forEach { drawCut($0) }
        recessMarks().forEach { put($0.text, at: $0.place, angle: $0.angle) }
        arranged().forEach(drawDimension)
        for (text, place) in captions {
            let words = label(text, size: 8, colour: ink.withAlphaComponent(0.6)), size = words.size(), spot = page(place)
            paper.setFill()
            UIRectFill(CGRect(x: spot.x - size.width / 2 - 3, y: spot.y - size.height / 2, width: size.width + 6, height: size.height))
            put(words, at: spot, angle: 0)
        }
        if showsAngles { drawAngles() }
        if showsArea, let area = plan.area { drawArea(area) }
    }

    // MARK: Parts

    /// Beams are above the cut, so by custom they are dashed.
    private func drawOverhead(_ beam: PlanOverhead) {
        let path = polygon(beam.corners)
        UIColor.systemOrange.withAlphaComponent(0.1).setFill()
        path.fill()
        path.setLineDash([5, 3], count: 2, phase: 0)
        path.lineWidth = 0.8
        ink.withAlphaComponent(0.75).setStroke()
        path.stroke()
        let long = CGFloat(max(beam.width, beam.depth)) * scale
        // Over a doorway the clear size of the opening is what counts.
        if beam.isPassage == true {
            let text = label(String(format: "%.2f×%.2f", max(beam.width, beam.depth), beam.bottom), size: 7.5, colour: Self.colour(of: .door, dark: dark), bold: true)
            put(text, at: page(beam.middle), angle: beam.width >= beam.depth ? 0 : -.pi / 2)
            return
        }
        let size = String(format: "Հեծան %.0f×%.0f, h %.2f", beam.across * 100, beam.drop * 100, beam.bottom)
        let short = String(format: "%.0f×%.0f", beam.across * 100, beam.drop * 100), height = String(format: "h %.2f", beam.bottom)
        // The fullest wording that fits along the beam.
        for words in beam.isBeam ? [size, short + ", " + height, short] : ["Ցածր առաստաղ " + height, height] {
            let text = label(words, size: 7.5, colour: ink.withAlphaComponent(0.85), bold: true)
            guard text.size().width < long - 6 else { continue }
            put(text, at: page(beam.middle), angle: beam.width >= beam.depth ? 0 : -.pi / 2)
            break
        }
    }

    private func drawWeakWalls() {
        for wall in plan.walls where weak.contains(wall.id) && wall.id != selected {
            stroke(wall, colour: paper)
            stroke(wall, colour: ink.withAlphaComponent(0.35))
        }
    }

    private func drawDetails() {
        ink.withAlphaComponent(0.45).setStroke()
        for detail in plan.details ?? [] { line(detail.from, detail.to, width: 0.6) }
    }

    /// Dash-dotted line across the plan; the arrows show which way the cut looks.
    func drawCut(_ cut: CutMark, reach: CGFloat = 50) {
        let bounds = Self.bounds(of: plan), more = Double(reach * textScale / scale)
        let isX = cut.axis == .x
        let from = isX ? PlanPoint(x: cut.value, y: Double(bounds.minY) - more) : PlanPoint(x: Double(bounds.minX) - more, y: cut.value)
        let to = isX ? PlanPoint(x: cut.value, y: Double(bounds.maxY) + more) : PlanPoint(x: Double(bounds.maxX) + more, y: cut.value)
        let colour = UIColor.systemBlue
        let path = UIBezierPath()
        path.move(to: page(from))
        path.addLine(to: page(to))
        path.setLineDash([12, 3, 2, 3], count: 4, phase: 0)
        path.lineWidth = 0.9
        colour.setStroke()
        path.stroke()
        for end in [from, to] {
            let place = page(end), tip = isX ? CGPoint(x: place.x + 14, y: place.y) : CGPoint(x: place.x, y: place.y - 14)
            let arrow = UIBezierPath()
            arrow.move(to: place)
            arrow.addLine(to: tip)
            arrow.move(to: isX ? CGPoint(x: tip.x - 5, y: tip.y - 3.5) : CGPoint(x: tip.x - 3.5, y: tip.y + 5))
            arrow.addLine(to: tip)
            arrow.addLine(to: isX ? CGPoint(x: tip.x - 5, y: tip.y + 3.5) : CGPoint(x: tip.x + 3.5, y: tip.y + 5))
            arrow.lineWidth = 1.3
            arrow.stroke()
            let side: CGFloat = 9 * textScale
            put(label(cut.letter, size: 11, colour: colour, bold: true),
                at: isX ? CGPoint(x: place.x - side, y: place.y) : CGPoint(x: place.x, y: place.y + side), angle: 0)
        }
    }

    /// Only walls, for the little plan that shows where a cut is.
    func drawKey(_ cut: CutMark) {
        ink.setStroke()
        for wall in plan.walls {
            let (a, b) = plan.ends(wall)
            line(a, b, width: 1.6)
        }
        drawCut(cut, reach: 6)
    }

    /// Niches and ledges that do not reach from floor to ceiling: thin outline and a mark.
    private func drawRecess(_ recess: PlanRecess) {
        let path = polygon(recess.shape), colour = Self.recessColour(dark: dark)
        colour.withAlphaComponent(0.14).setFill()
        path.fill()
        path.lineWidth = 0.9
        path.setLineDash([3, 2], count: 2, phase: 0)
        colour.setStroke()
        path.stroke()
    }

    static func recessColour(dark: Bool) -> UIColor {
        dark ? UIColor(red: 0.4, green: 0.85, blue: 0.8, alpha: 1) : UIColor(red: 0, green: 0.45, blue: 0.43, alpha: 1)
    }

    /// The mark of a niche stands in the room before it, the mark of a ledge beside it.
    private func recessMarks() -> [(text: NSAttributedString, place: CGPoint, angle: CGFloat)] {
        guard let loop = plan.loop else { return [] }
        let shape = loop.map { plan.corners[$0] }
        return plan.recessMarks.map { mark, recess in
            let along: PlanPoint = (recess.shape[1] - recess.shape[0]).unit
            var into = PlanPoint(x: -along.y, y: along.x)
            if !FloorPlan.contains(shape, recess.middle + into * (recess.depth / 2 + 0.15)) { into = into * -1 }
            let text = label(String(format: "%@ %.0f×%.0f", mark, recess.width * 100, recess.depth * 100), size: 8, colour: Self.recessColour(dark: dark), bold: true)
            let spot = page(recess.middle + into * (recess.depth / 2 + Double(8 * textScale / scale)))
            var angle = atan2(along.y, along.x)
            if angle > .pi / 2 + 0.01 { angle -= .pi } else if angle < -.pi / 2 + 0.01 { angle += .pi }
            return (text, spot, CGFloat(angle))
        }
    }

    private func drawDiagonals() {
        for diagonal in plan.diagonals {
            let a = plan.corners[diagonal.from], b = plan.corners[diagonal.to]
            let path = UIBezierPath()
            path.move(to: page(a))
            path.addLine(to: page(b))
            path.setLineDash([2, 4], count: 2, phase: 0)
            path.lineWidth = 0.7
            UIColor.systemPurple.setStroke()
            path.stroke()
            // Off the middle, where crossing diagonals leave each other room, and clear of the area.
            let middle = plan.labelPoint.map(page)
            let part = [0.3, 0.7, 0.22, 0.78].first { part in
                let spot = page(a + (b - a) * part)
                return middle.map { abs($0.x - spot.x) > 62 * textScale || abs($0.y - spot.y) > 18 * textScale } ?? true
            } ?? 0.3
            let text = label(String(format: "%.2f", diagonal.length), size: 8, colour: .systemPurple, bold: true), size = text.size()
            let spot = page(a + (b - a) * part)
            paper.setFill()
            UIRectFill(CGRect(x: spot.x - size.width / 2 - 2, y: spot.y - size.height / 2, width: size.width + 4, height: size.height))
            put(text, at: spot, angle: 0)
        }
    }

    private func drawColumn(_ column: PlanOverhead) {
        ink.setFill()
        polygon(column.corners).fill()
    }

    private func drawDots() {
        guard !dots.isEmpty, let context = UIGraphicsGetCurrentContext() else { return }
        context.setFillColor(UIColor.systemRed.withAlphaComponent(0.55).cgColor)
        context.fill(dots.map { dot in
            let place = page(dot)
            return CGRect(x: place.x - 0.6, y: place.y - 0.6, width: 1.2, height: 1.2)
        })
    }

    private func drawWalls() {
        if let loop = plan.loop {
            // A broad line along the outline with the room cut out of it leaves the walls,
            // also where a thin wall has rooms on both of its sides.
            let path = polygon(loop.map { plan.corners[$0] })
            path.lineWidth = CGFloat(Self.wallThickness) * scale * 2
            path.lineJoinStyle = .miter
            ink.setStroke()
            path.stroke()
            plan.recesses?.filter(\.isNiche).forEach { recess in
                paper.setFill()
                polygon(recess.shape).fill()
            }
            paper.setFill()
            path.fill()
        } else {
            for wall in plan.walls { stroke(wall, colour: ink) }
        }
        if let selected, let wall = plan.walls.first(where: { $0.id == selected }) {
            stroke(wall, colour: .systemOrange)
        }
    }

    private func stroke(_ wall: PlanWall, colour: UIColor) {
        let (a, b) = plan.ends(wall)
        let shift = plan.loop == nil ? PlanPoint(x: 0, y: 0) : plan.outward(wall) * (Self.wallThickness / 2)
        let path = UIBezierPath()
        path.move(to: page(a + shift))
        path.addLine(to: page(b + shift))
        path.lineWidth = max(CGFloat(Self.wallThickness) * scale, 2)
        path.lineCapStyle = plan.loop == nil ? .square : .butt
        colour.setStroke()
        path.stroke()
    }

    private func drawOpening(_ opening: PlanOpening) {
        guard let wall = plan.walls.first(where: { $0.id == opening.wall }) else { return }
        let (a, b) = plan.ends(wall)
        let along = (b - a).unit, out = plan.outward(wall)
        let closed = plan.loop != nil
        let inner = closed ? out * 0 : out * (-Self.wallThickness / 2)
        let from = a + along * opening.offset + inner, to = from + along * opening.width
        let thick = out * Self.wallThickness

        let gap = polygon([from, to, to + thick, from + thick])
        paper.setFill()
        gap.fill()
        Self.colour(of: opening.kind, dark: dark).setStroke()
        switch opening.kind {
        case .window:
            gap.lineWidth = 0.8
            gap.stroke()
            line(from + thick * 0.5, to + thick * 0.5, width: 0.8)
        case .door:
            // Leaf opened inwards, with its swing.
            let tip = from - out * opening.width
            line(from, tip, width: 1.4)
            let swing = UIBezierPath()
            swing.move(to: page(tip))
            for step in 1...16 {
                let turn = Double(step) / 16 * .pi / 2
                swing.addLine(to: page(from - out * (opening.width * cos(turn)) + along * (opening.width * sin(turn))))
            }
            swing.lineWidth = 0.6
            swing.stroke()
        case .passage:
            break
        }
        ink.setStroke()
        line(from, from + thick, width: 0.8)
        line(to, to + thick, width: 0.8)
    }

    static func colour(of kind: PlanOpening.Kind, dark: Bool) -> UIColor {
        switch kind {
        case .window: dark ? UIColor(red: 0.45, green: 0.72, blue: 1, alpha: 1) : UIColor(red: 0.05, green: 0.36, blue: 0.72, alpha: 1)
        case .door: dark ? UIColor(red: 0.95, green: 0.66, blue: 0.4, alpha: 1) : UIColor(red: 0.58, green: 0.29, blue: 0.08, alpha: 1)
        case .passage: dark ? .lightGray : .darkGray
        }
    }

    /// Mark and size beside every door and window.
    private func drawMarks() {
        for (mark, opening) in plan.openingMarks {
            guard let wall = plan.walls.first(where: { $0.id == opening.wall }) else { continue }
            let (a, b) = plan.ends(wall)
            let along = (b - a).unit, out = plan.outward(wall)
            // Inside the room; for a door, just past its swing.
            let depth = switch opening.kind {
            case .door: opening.width + Double(8 * textScale / scale)
            case .window: Double(11 * textScale / scale)
            case .passage: Double(30 * textScale / scale)
            }
            let place = a + along * (opening.offset + opening.width / 2) - out * depth
            var angle = atan2(along.y, along.x)
            if angle > .pi / 2 + 0.01 { angle -= .pi } else if angle < -.pi / 2 + 0.01 { angle += .pi }
            put(label("\(mark) \(Self.size(opening))", size: 8, colour: Self.colour(of: opening.kind, dark: dark), bold: true),
                at: page(place), angle: CGFloat(angle))
        }
    }

    static func size(_ opening: PlanOpening) -> String { String(format: "%.2f×%.2f", opening.width, opening.height) }

    private func drawItem(_ item: PlanItem) {
        let shape = [(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)].map {
            item.center + PlanPoint(x: $0.0 * item.width, y: $0.1 * item.depth).rotated(by: item.angle)
        }
        let path = polygon(shape)
        ink.withAlphaComponent(0.06).setFill()
        path.fill()
        ink.withAlphaComponent(0.45).setStroke()
        path.lineWidth = 0.7
        path.stroke()
        let room = CGFloat(max(item.width, item.depth)) * scale
        let text = label(item.name, size: 7, colour: ink.withAlphaComponent(0.6))
        if text.size().width < room { put(text, at: page(item.center), angle: 0) }
    }

    private struct Dimension {
        var wall: PlanWall
        /// Points between the wall and the number; negative means inside the room.
        var gap: CGFloat
        var text: NSAttributedString
        var place: CGPoint
        var angle: CGFloat
        var frame: CGRect
    }

    /// Finds a free spot for every number: outside the wall, further out, or inside the room.
    private func arranged() -> [Dimension] {
        var taken: [CGRect] = []
        if showsArea, plan.area != nil, let place = plan.labelPoint {
            let spot = page(place)
            taken.append(CGRect(x: spot.x - 45 * textScale, y: spot.y - 12 * textScale, width: 90 * textScale, height: 24 * textScale))
        }
        if showsAngles {
            for (text, place) in angleMarks() {
                let size = text.size()
                taken.append(CGRect(x: place.x - size.width / 2, y: place.y - size.height / 2, width: size.width, height: size.height))
            }
        }
        for mark in recessMarks() {
            let size = mark.text.size(), isFlat = abs(cos(mark.angle)) > 0.7
            let width = isFlat ? size.width : size.height, height = isFlat ? size.height : size.width
            taken.append(CGRect(x: mark.place.x - width / 2, y: mark.place.y - height / 2, width: width, height: height))
        }
        for beam in plan.overheads ?? [] {
            let middle = page(beam.middle), long: CGFloat = 46 * textScale, thin: CGFloat = 6 * textScale
            let flat = beam.width >= beam.depth
            taken.append(CGRect(x: middle.x - (flat ? long : thin), y: middle.y - (flat ? thin : long),
                                width: 2 * (flat ? long : thin), height: 2 * (flat ? thin : long)))
        }
        let blocks = plan.walls.map { wall -> CGRect in
            let (a, b) = plan.ends(wall)
            let first = page(a), second = page(b), out = plan.outward(wall) * Self.wallThickness
            let shift = CGPoint(x: CGFloat(out.x) * scale, y: CGFloat(out.y) * scale)
            return CGRect(x: min(first.x, second.x, first.x + shift.x, second.x + shift.x), y: min(first.y, second.y, first.y + shift.y, second.y + shift.y),
                          width: abs(second.x - first.x) + abs(shift.x), height: abs(second.y - first.y) + abs(shift.y))
        }
        // Numbers must not sit on the cut lines either.
        for cut in cuts {
            let place = page(PlanPoint(x: cut.value, y: cut.value))
            taken.append(cut.axis == .x
                ? CGRect(x: place.x - 3, y: -5000, width: 6, height: 10_000)
                : CGRect(x: -5000, y: place.y - 3, width: 10_000, height: 6))
        }
        var words = taken
        var result: [Dimension] = []
        for index in plan.walls.indices.sorted(by: { plan.length(plan.walls[$0]) > plan.length(plan.walls[$1]) }) {
            var best: (dimension: Dimension, cost: CGFloat)?
            for (rank, gap) in [CGFloat(18), -9, 34, 50, -22, 66].enumerated() {
                let option = dimension(plan.walls[index], gap: gap)
                var cost = CGFloat(rank) * 3
                for rect in taken { cost += Self.shared(option.frame, rect) * 2 }
                // Its own lines should not run through a number that is already there.
                if gap > 0 {
                    for line in lines(of: option) { for word in words { cost += Self.shared(line, word) } }
                }
                for (other, block) in blocks.enumerated() where other != index || gap < 0 {
                    if other != index { cost += Self.shared(option.frame, block) * 2 }
                }
                if cost < best?.cost ?? .infinity { best = (option, cost) }
            }
            if let best {
                result.append(best.dimension)
                taken.append(best.dimension.frame)
                words.append(best.dimension.frame)
                if best.dimension.gap > 0 { taken += lines(of: best.dimension) }
            }
        }
        return result
    }

    /// Room taken by the dimension line and the two lines leading to it.
    private func lines(of item: Dimension) -> [CGRect] {
        let (a, b) = plan.ends(item.wall), out = plan.outward(item.wall)
        let away = out * (Double(item.gap / scale) + Self.wallThickness)
        return [(a + away, b + away), (a, a + away), (b, b + away)].map { from, to in
            let first = page(from), second = page(to)
            return CGRect(x: min(first.x, second.x) - 2, y: min(first.y, second.y) - 2,
                          width: abs(first.x - second.x) + 4, height: abs(first.y - second.y) + 4)
        }
    }

    private static func shared(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let both = a.intersection(b)
        return both.isNull ? 0 : max(both.width, 1) * max(both.height, 1)
    }

    private func dimension(_ wall: PlanWall, gap: CGFloat) -> Dimension {
        let (a, b) = plan.ends(wall), out = plan.outward(wall)
        // Two decimals of a metre; a dot marks a length typed in by hand, ≈ one hardly measured.
        var number = String(format: "%.2f", plan.length(wall))
        if weak.contains(wall.id) { number = "≈" + number }
        if wall.exactLength != nil { number += " •" }
        if wallNumbers, let index = plan.index(of: wall.id) { number = "\(index + 1)" }
        let colour = wall.id == selected ? UIColor.systemOrange : ink
        let text = label(number, size: 10, colour: colour, bold: true), size = text.size()
        var angle = atan2(b.y - a.y, b.x - a.x)
        if angle > .pi / 2 + 0.01 { angle -= .pi } else if angle < -.pi / 2 + 0.01 { angle += .pi }
        let away: CGFloat = gap > 0 ? CGFloat(Self.wallThickness) * scale + gap + 8 * textScale : gap * textScale
        let middle = page((a + b) * 0.5)
        let place = CGPoint(x: middle.x + CGFloat(out.x) * away, y: middle.y + CGFloat(out.y) * away)
        let c = abs(CGFloat(cos(angle))), s = abs(CGFloat(sin(angle)))
        let width = size.width * c + size.height * s, height = size.width * s + size.height * c
        return Dimension(wall: wall, gap: gap, text: text, place: place, angle: CGFloat(angle),
                         frame: CGRect(x: place.x - width / 2, y: place.y - height / 2, width: width, height: height))
    }

    private func drawDimension(_ item: Dimension) {
        put(item.text, at: item.place, angle: item.angle)
        // Inside the room the number stands right at its wall and needs no line.
        guard item.gap > 0 else { return }
        let (a, b) = plan.ends(item.wall), out = plan.outward(item.wall)
        let gap = Double(item.gap / scale) + Self.wallThickness
        let from = a + out * gap, to = b + out * gap
        (item.wall.id == selected ? UIColor.systemOrange : ink.withAlphaComponent(0.7)).setStroke()
        line(from, to, width: 0.6)
        for (corner, end) in [(a, from), (b, to)] {
            line(corner + out * (Self.wallThickness + Double(4 / scale)), end + out * Double(4 / scale), width: 0.5)
            // Slanted ticks, as on architectural drawings.
            let tick = ((b - a).unit + out).unit * Double(3.5 / scale)
            line(end - tick, end + tick, width: 1.1)
        }
    }

    private func drawAngles() {
        for (text, place) in angleMarks() { put(text, at: place, angle: 0) }
    }

    private func angleMarks() -> [(NSAttributedString, CGPoint)] {
        guard let loop = plan.loop else { return [] }
        var result: [(NSAttributedString, CGPoint)] = []
        let angles = plan.angles
        for position in loop.indices {
            guard let angle = angles[loop[position]] else { continue }
            let here = plan.corners[loop[position]]
            let before = (plan.corners[loop[(position + loop.count - 1) % loop.count]] - here).unit
            let after = (plan.corners[loop[(position + 1) % loop.count]] - here).unit
            var inside = (before + after).unit
            if angle > 180 { inside = PlanPoint(x: -inside.x, y: -inside.y) }
            // Right angles go without saying; only the others are worth a number.
            guard abs(angle - 90) > 0.05, abs(angle - 270) > 0.05 else { continue }
            result.append((label(String(format: "%.1f°", angle), size: 7.5, colour: .systemRed), page(here + inside * Double(20 * textScale / scale))))
        }
        return result
    }

    private func drawArea(_ area: Double) {
        if let rooms = plan.rooms, rooms.count > 1 {
            for room in rooms {
                put(label("Սենյակ \(room.number)", size: 9, colour: ink.withAlphaComponent(0.65)), at: CGPoint(x: page(room.place).x, y: page(room.place).y - 9 * textScale), angle: 0)
                put(label(String(format: "%.2f մ²", room.area), size: 12, colour: ink, bold: true), at: CGPoint(x: page(room.place).x, y: page(room.place).y + 5 * textScale), angle: 0)
            }
            return
        }
        guard let place = plan.labelPoint else { return }
        let middle = page(place)
        let text = label(String(format: "%.2f մ²", area), size: 15, colour: ink, bold: true)
        let size = text.size()
        paper.withAlphaComponent(0.8).setFill()
        UIBezierPath(roundedRect: CGRect(x: middle.x - size.width / 2 - 5, y: middle.y - size.height / 2 - 2,
                                         width: size.width + 10, height: size.height + 4), cornerRadius: 5).fill()
        put(text, at: middle, angle: 0)
    }

    // MARK: Tools

    private func polygon(_ points: [PlanPoint]) -> UIBezierPath {
        let path = UIBezierPath()
        for (index, point) in points.enumerated() {
            if index == 0 { path.move(to: page(point)) } else { path.addLine(to: page(point)) }
        }
        path.close()
        return path
    }

    private func line(_ a: PlanPoint, _ b: PlanPoint, width: CGFloat) {
        let path = UIBezierPath()
        path.move(to: page(a))
        path.addLine(to: page(b))
        path.lineWidth = width
        path.stroke()
    }

    private func label(_ text: String, size: CGFloat, colour: UIColor, bold: Bool = false) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: UIFont.monospacedDigitSystemFont(ofSize: size * textScale, weight: bold ? .semibold : .regular),
            .foregroundColor: colour
        ])
    }

    private func put(_ text: NSAttributedString, at point: CGPoint, angle: CGFloat) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let size = text.size()
        context.saveGState()
        context.translateBy(x: point.x, y: point.y)
        context.rotate(by: angle)
        text.draw(at: CGPoint(x: -size.width / 2, y: -size.height / 2))
        context.restoreGState()
    }
}

/// Files made from a plan.
enum PlanFiles {
    /// A4 in PDF points.
    private static let short: CGFloat = 595.28, long: CGFloat = 841.89
    private static let pointsPerMetre: CGFloat = 72 / 0.0254

    /// Prints true to scale: 1:50 on paper really is 1:50.
    static func pdf(_ plan: FloorPlan) -> Data {
        var facts = [("Պարագիծ", String(format: "%.2f մ", plan.perimeter)), ("Բարձրություն", String(format: "%.2f մ", plan.height))]
        if let area = plan.area { facts.insert(("Մակերես", String(format: "%.2f մ²", area)), at: 0) }
        let picture = SceneSnapshot.image(PlanScene.make(plan), yaw: 0.45, pitch: 0.85)
        return pdf([Sheet(plan: plan, note: "Սենյակը վերևից։ Թվերը պատերի երկարությունն են՝ մետրով, մանուշակագույն կետագծերը՝ անկյունագծերը, ստուգելու համար։", showsDiagonals: true)], cover: Cover(name: plan.name, date: plan.createdAt, picture: picture, facts: facts))
    }

    struct Sheet {
        var plan: FloorPlan
        var title = "Հատակագիծ"
        /// One plain sentence on what the sheet shows, for people who do not read drawings.
        var note = "Սենյակը վերևից։ Թվերը պատերի երկարությունն են՝ մետրով։"
        /// Upright cuts have no floor area.
        var isSection = false
        var weak: Set<UUID> = []
        var showsDiagonals = false
        var cuts: [PlanDrawing.CutMark] = []
        /// Small plan in the corner of a cut, showing where it was made.
        var key: (plan: FloorPlan, cut: PlanDrawing.CutMark)?
    }

    /// First page: what the room looks like, and its main numbers.
    struct Cover {
        var name: String
        var date: Date
        var picture: UIImage?
        var facts: [(String, String)]
    }

    static func pdf(_ sheets: [Sheet], cover: Cover? = nil) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: short, height: long)).pdfData { context in
            if let cover { draw(cover, context) }
            for sheet in sheets { draw(sheet, context) }
        }
    }

    private static func draw(_ cover: Cover, _ context: UIGraphicsPDFRendererContext) {
        let page = CGRect(x: 0, y: 0, width: long, height: short)
        context.beginPage(withBounds: page, pageInfo: [:])
        write(cover.name, at: CGPoint(x: 40, y: 34), size: 22, weight: .bold)
        write("3D տեսք և հիմնական չափերը, " + cover.date.formatted(date: .numeric, time: .omitted), at: CGPoint(x: 40, y: 64), size: 11, colour: .darkGray)
        let frame = CGRect(x: 40, y: 92, width: 520, height: page.height - 132)
        if let picture = cover.picture {
            let fit = min(frame.width / picture.size.width, frame.height / picture.size.height)
            let size = CGSize(width: picture.size.width * fit, height: picture.size.height * fit)
            picture.draw(in: CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height))
        }
        var y: CGFloat = 100
        for (title, value) in cover.facts {
            write(title, at: CGPoint(x: 590, y: y), size: 10, colour: .darkGray)
            let box = CGRect(x: 590, y: y + 14, width: page.width - 630, height: 60)
            let text = NSAttributedString(string: value, attributes: [.font: UIFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: UIColor.black])
            text.draw(with: box, options: .usesLineFragmentOrigin, context: nil)
            y += 26 + min(text.boundingRect(with: CGSize(width: box.width, height: 60), options: .usesLineFragmentOrigin, context: nil).height, 60)
        }
    }

    private static func write(_ text: String, at place: CGPoint, size: CGFloat, weight: UIFont.Weight = .regular, colour: UIColor = .black) {
        (text as NSString).draw(at: place, withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: colour])
    }

    private static func draw(_ sheet: Sheet, _ context: UIGraphicsPDFRendererContext) {
        let plan = sheet.plan
        let bounds = PlanDrawing.bounds(of: plan)
        let wide = bounds.width > bounds.height
        let page = CGRect(x: 0, y: 0, width: wide ? long : short, height: wide ? short : long)
        var legend = legendLines(plan)
        if !sheet.weak.isEmpty { legend.append(("Մոխրագույն պատ, ≈ թիվ՝ քիչ է չափվել, ստուգել մետրով", .darkGray)) }
        let legendHeight = CGFloat((legend.count + 2) / 3) * 14
        let area = CGRect(x: 90, y: 142, width: page.width - 180, height: page.height - 312 - legendHeight)
        let ratio = [10, 20, 25, 50, 75, 100, 150, 200, 250, 500, 1000].first {
            let scale = pointsPerMetre / CGFloat($0)
            return bounds.width * scale <= area.width && bounds.height * scale <= area.height
        } ?? 2000
        context.beginPage(withBounds: page, pageInfo: [:])
        var drawing = PlanDrawing(plan: plan, area: area, scale: pointsPerMetre / CGFloat(ratio))
        drawing.showsArea = !sheet.isSection
        drawing.weak = sheet.weak
        drawing.cuts = sheet.cuts
        drawing.showsDiagonals = sheet.showsDiagonals
        if sheet.isSection { drawing.captions = levels(plan) }
        drawing.draw()
        write(sheet.title, at: CGPoint(x: 40, y: 30), size: 18, weight: .bold)
        (sheet.note as NSString).draw(
            with: CGRect(x: 40, y: 54, width: page.width - (sheet.key == nil ? 80 : 240), height: 40), options: .usesLineFragmentOrigin,
            attributes: [.font: UIFont.systemFont(ofSize: 10), .foregroundColor: UIColor.darkGray], context: nil)
        if let key = sheet.key {
            let corner = CGRect(x: page.width - 180, y: 34, width: 130, height: 78)
            PlanDrawing(plan: key.plan, area: corner).drawKey(key.cut)
        }
        for (index, line) in legend.enumerated() {
            let place = CGPoint(x: 40 + CGFloat(index % 3) * (page.width - 80) / 3,
                                y: page.height - 104 - legendHeight + CGFloat(index / 3) * 14)
            (line.0 as NSString).draw(at: place, withAttributes: [
                .font: UIFont.systemFont(ofSize: 8.5, weight: .medium), .foregroundColor: line.1])
        }
        titleBlock(sheet, ratio: ratio, page: page)
    }

    /// Names the floor and the ceiling on an upright cut.
    private static func levels(_ plan: FloorPlan) -> [(text: String, place: PlanPoint)] {
        let xs = plan.corners.map(\.x), ys = plan.corners.map(\.y)
        guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max() else { return [] }
        let middle = left + (right - left) * 0.3
        return [("Հատակ 0.00", PlanPoint(x: middle, y: bottom - 0.12)),
                (String(format: "Առաստաղ +%.2f", bottom - top), PlanPoint(x: middle, y: top + 0.36))]
    }

    /// Table of doors and windows, as builders expect it on the sheet.
    private static func legendLines(_ plan: FloorPlan) -> [(String, UIColor)] {
        let openings = plan.openingMarks.map { mark, opening in
            let name = switch opening.kind {
            case .door: "Դուռ"
            case .window: "Պատուհան"
            case .passage: "Բացվածք"
            }
            let sill = opening.kind == .window ? String(format: ", հատակից %.2f", opening.sill) : ""
            return ("\(mark)  \(name) \(PlanDrawing.size(opening)) մ\(sill)", PlanDrawing.colour(of: opening.kind, dark: false))
        }
        var beams: [(String, UIColor)] = []
        for room in plan.rooms ?? [] where (plan.rooms?.count ?? 0) > 1 {
            beams.append((String(format: "Սենյակ %d՝ %.2f մ², բարձրությունը %.2f մ", room.number, room.area, room.height), .black))
        }
        for (mark, recess) in plan.recessMarks {
            beams.append((mark + "  " + recess.label + " մ", PlanDrawing.recessColour(dark: false)))
        }
        if let heights = plan.cornerHeights, let low = heights.min(), let high = heights.max(), high - low > 0.008 {
            beams.append((String(format: "Բարձրությունը անկյուններում՝ %.2f–%.2f մ", low, high), .darkGray))
        }
        let lines = (plan.overheads ?? []).filter { $0.isPassage != true }.map { beam in
            (beam.isBeam
                ? String(format: "Հեծան՝ լայնքը %.0f սմ, իջնում է %.0f սմ, տակը %.2f մ", beam.across * 100, beam.drop * 100, beam.bottom)
                : String(format: "Ցածր առաստաղ %.2f×%.2f մ, h %.2f", beam.width, beam.depth, beam.bottom), UIColor.darkGray)
        }
        // Equal pieces of a beam, cut apart by a column, are listed once.
        for line in lines where !beams.contains(where: { $0.0 == line.0 }) { beams.append(line) }
        return openings + beams
    }

    static func picture(_ plan: FloorPlan) -> Data? {
        let page = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        return UIGraphicsImageRenderer(bounds: page, format: format).image { context in
            UIColor.white.setFill()
            context.fill(page)
            PlanDrawing(plan: plan, area: page.insetBy(dx: 80, dy: 80)).draw()
        }.pngData()
    }

    private static func titleBlock(_ sheet: Sheet, ratio: Int, page: CGRect) {
        let plan = sheet.plan
        let box = CGRect(x: 40, y: page.height - 96, width: page.width - 80, height: 56)
        UIColor.black.setStroke()
        let frame = UIBezierPath(rect: box)
        frame.lineWidth = 0.8
        frame.stroke()
        var cells = [("Անվանում", plan.name), ("Մասշտաբ", "1:\(ratio)")]
        if !sheet.isSection {
            if let area = plan.area { cells.append(("Մակերես", String(format: "%.2f մ²", area))) }
            cells.append(("Պարագիծ", String(format: "%.2f մ", plan.perimeter)))
        }
        cells.append(("Բարձրություն", String(format: "%.2f մ", plan.height)))
        cells.append(("Ամսաթիվ", plan.createdAt.formatted(date: .numeric, time: .omitted)))
        // The name gets a double-width cell.
        let unit = box.width / CGFloat(cells.count + 1)
        var x = box.minX
        for (index, cell) in cells.enumerated() {
            let width = index == 0 ? unit * 2 : unit
            let inner = CGRect(x: x + 8, y: box.minY + 10, width: width - 12, height: 40)
            (cell.0 as NSString).draw(in: inner, withAttributes: [
                .font: UIFont.systemFont(ofSize: 7), .foregroundColor: UIColor.darkGray])
            (cell.1 as NSString).draw(
                with: inner.offsetBy(dx: 0, dy: 13), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: [.font: UIFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: UIColor.black],
                context: nil)
            x += width
            if index < cells.count - 1 {
                let divider = UIBezierPath()
                divider.move(to: CGPoint(x: x, y: box.minY))
                divider.addLine(to: CGPoint(x: x, y: box.maxY))
                divider.lineWidth = 0.5
                divider.stroke()
            }
        }
    }

    /// Writes a file with a readable name for sharing.
    static func write(_ data: Data, plan: FloorPlan, type: String) throws -> URL {
        try write(data, name: plan.name, ending: "." + type, folder: plan.id.uuidString)
    }

    static func safe(_ name: String) -> String {
        name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
    }

    static func write(_ data: Data, name: String, ending: String, folder: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(safe(name) + ending)
        try data.write(to: url, options: .atomic)
        return url
    }
}
