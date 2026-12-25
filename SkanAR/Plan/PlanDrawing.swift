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
        plan.items.forEach(drawItem)
        plan.overheads?.forEach(drawOverhead)
        plan.columns?.forEach(drawColumn)
        drawWalls()
        drawDots()
        plan.openings.forEach(drawOpening)
        drawMarks()
        plan.walls.forEach(drawDimension)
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
        let size = String(format: "%.0f×%.0f, h %.2f", min(beam.width, beam.depth) * 100, beam.drop * 100, beam.bottom)
        let text = label(beam.isBeam ? size : String(format: "h %.2f", beam.bottom), size: 7.5, colour: ink.withAlphaComponent(0.85), bold: true)
        if text.size().width < long { put(text, at: page(beam.middle), angle: beam.width >= beam.depth ? 0 : -.pi / 2) }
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
        if let outer = plan.outerOutline(thickness: Self.wallThickness), let loop = plan.loop {
            let path = polygon(outer)
            path.append(polygon(loop.map { plan.corners[$0] }))
            path.usesEvenOddFillRule = true
            ink.setFill()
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

    private func drawDimension(_ wall: PlanWall) {
        let (a, b) = plan.ends(wall)
        let out = plan.outward(wall)
        let gap = Double(18 / scale) + Self.wallThickness
        let from = a + out * gap, to = b + out * gap
        let colour = wall.id == selected ? UIColor.systemOrange : ink.withAlphaComponent(0.7)
        colour.setStroke()
        line(from, to, width: 0.6)
        for (corner, end) in [(a, from), (b, to)] {
            line(corner + out * (Self.wallThickness + Double(4 / scale)), end + out * Double(4 / scale), width: 0.5)
            // Slanted ticks, as on architectural drawings.
            let tick = ((b - a).unit + out).unit * Double(3.5 / scale)
            line(end - tick, end + tick, width: 1.1)
        }
        var angle = atan2(b.y - a.y, b.x - a.x)
        if angle > .pi / 2 + 0.01 { angle -= .pi } else if angle < -.pi / 2 + 0.01 { angle += .pi }
        // Two decimals of a metre; the dot marks a length that was typed in by hand.
        let text = String(format: "%.2f", plan.length(wall)) + (wall.exactLength == nil ? "" : " •")
        put(label(text, size: 10, colour: colour.withAlphaComponent(1), bold: true),
            // Numbers of very short walls stand further out, clear of their neighbours.
            at: page((from + to) * 0.5 + out * Double((plan.length(wall) * Double(scale) < 30 ? 20 : 9) * textScale / scale)),
            angle: CGFloat(angle))
    }

    private func drawAngles() {
        guard let loop = plan.loop else { return }
        let angles = plan.angles
        for position in loop.indices {
            guard let angle = angles[loop[position]] else { continue }
            let here = plan.corners[loop[position]]
            let before = (plan.corners[loop[(position + loop.count - 1) % loop.count]] - here).unit
            let after = (plan.corners[loop[(position + 1) % loop.count]] - here).unit
            var inside = (before + after).unit
            if angle > 180 { inside = PlanPoint(x: -inside.x, y: -inside.y) }
            let square = abs(angle - 90) < 0.05 || abs(angle - 270) < 0.05
            let text = square ? String(format: "%.0f°", angle) : String(format: "%.1f°", angle)
            put(label(text, size: 7.5, colour: square ? ink.withAlphaComponent(0.5) : .systemRed),
                at: page(here + inside * Double(20 * textScale / scale)), angle: 0)
        }
    }

    private func drawArea(_ area: Double) {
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
    static func pdf(_ plan: FloorPlan) -> Data { pdf([Sheet(plan: plan)]) }

    struct Sheet {
        var plan: FloorPlan
        var title: String?
        /// Upright cuts have no floor area.
        var isSection = false
    }

    static func pdf(_ sheets: [Sheet]) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: short, height: long)).pdfData { context in
            for sheet in sheets { draw(sheet, context) }
        }
    }

    private static func draw(_ sheet: Sheet, _ context: UIGraphicsPDFRendererContext) {
        let plan = sheet.plan
        let bounds = PlanDrawing.bounds(of: plan)
        let wide = bounds.width > bounds.height
        let page = CGRect(x: 0, y: 0, width: wide ? long : short, height: wide ? short : long)
        let legend = legendLines(plan)
        let legendHeight = CGFloat((legend.count + 2) / 3) * 14
        let area = CGRect(x: 70, y: 70, width: page.width - 140, height: page.height - 200 - legendHeight)
        let ratio = [10, 20, 25, 50, 75, 100, 150, 200, 250, 500, 1000].first {
            let scale = pointsPerMetre / CGFloat($0)
            return bounds.width * scale <= area.width && bounds.height * scale <= area.height
        } ?? 2000
        context.beginPage(withBounds: page, pageInfo: [:])
        var drawing = PlanDrawing(plan: plan, area: area, scale: pointsPerMetre / CGFloat(ratio))
        drawing.showsArea = !sheet.isSection
        drawing.showsAngles = plan.overheads == nil && !sheet.isSection
        drawing.draw()
        for (index, line) in legend.enumerated() {
            let place = CGPoint(x: 40 + CGFloat(index % 3) * (page.width - 80) / 3,
                                y: page.height - 104 - legendHeight + CGFloat(index / 3) * 14)
            (line.0 as NSString).draw(at: place, withAttributes: [
                .font: UIFont.systemFont(ofSize: 8.5, weight: .medium), .foregroundColor: line.1])
        }
        titleBlock(sheet, ratio: ratio, page: page)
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
        let beams = (plan.overheads ?? []).map { beam in
            (beam.isBeam
                ? String(format: "Հեծան %.0f×%.0f սմ, տակը %.2f մ", min(beam.width, beam.depth) * 100, beam.drop * 100, beam.bottom)
                : String(format: "Ցածր առաստաղ %.2f×%.2f մ, h %.2f", beam.width, beam.depth, beam.bottom), UIColor.darkGray)
        }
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
        if let title = sheet.title { cells.append(("Թերթ", title)) }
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
