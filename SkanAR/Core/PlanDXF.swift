import Foundation

/// Plain DXF (R12) in millimetres. Opens in AutoCAD, ArchiCAD, SketchUp and others.
enum PlanDXF {
    static func text(for plan: FloorPlan) -> String { sheet([("", plan)]) }

    /// Several drawings side by side in one file, each with its title under it.
    static func sheet(_ drawings: [(title: String, plan: FloorPlan)]) -> String {
        var out = header
        var right = 0.0
        for (title, plan) in drawings {
            let xs = plan.corners.map(\.x), ys = plan.corners.map(\.y)
            guard let left = xs.min(), let end = xs.max(), let bottom = ys.max() else { continue }
            var moved = plan
            let shift = PlanPoint(x: right - left, y: 0)
            moved.corners = plan.corners.map { $0 + shift }
            for index in moved.items.indices { moved.items[index].center = moved.items[index].center + shift }
            moved.overheads = plan.overheads?.map { $0.moved(by: shift) }
            moved.columns = plan.columns?.map { $0.moved(by: shift) }
            moved.recesses = plan.recesses?.map { PlanRecess(isNiche: $0.isNiche, shape: $0.shape.map { $0 + shift }, bottom: $0.bottom, top: $0.top) }
            moved.rooms = plan.rooms?.map { PlanRoom(number: $0.number, area: $0.area, height: $0.height, place: $0.place + shift) }
            moved.details = plan.details?.map { PlanLine(from: $0.from + shift, to: $0.to + shift) }
            draw(moved, &out)
            if !title.isEmpty { label(&out, title, at: PlanPoint(x: right, y: bottom + 1), angle: 0, size: 180) }
            right += end - left + 2
        }
        out += ["0", "ENDSEC", "0", "EOF", ""]
        return out.joined(separator: "\r\n")
    }

    /// The true 3D shape as faces, z up.
    static func solid(_ space: SpaceModel) -> String {
        var out = header
        for part in SpaceModel.Part.allCases {
            let mesh = space.mesh(part)
            let layer = switch part {
            case .floor: "FLOOR"
            case .ceiling: "CEILING"
            case .wall: "WALLS"
            case .beam: "BEAMS"
            }
            for triangle in mesh.triangles {
                let corners = [triangle.x, triangle.y, triangle.z, triangle.z].map { MeshFiles.cad(mesh.points[Int($0)], scale: 1) }
                out += ["0", "3DFACE", "8", layer]
                for (index, corner) in corners.enumerated() {
                    out += ["\(10 + index)", String(format: "%.1f", corner.x), "\(20 + index)", String(format: "%.1f", corner.y),
                            "\(30 + index)", String(format: "%.1f", corner.z)]
                }
            }
        }
        out += ["0", "ENDSEC", "0", "EOF", ""]
        return out.joined(separator: "\r\n")
    }

    private static var header: [String] {
        var out = ["0", "SECTION", "2", "HEADER", "9", "$ACADVER", "1", "AC1009",
                   "9", "$INSUNITS", "70", "4", "9", "$LTSCALE", "40", "1", "0", "ENDSEC",
                   "0", "SECTION", "2", "TABLES",
                   "0", "TABLE", "2", "LTYPE", "70", "2",
                   "0", "LTYPE", "2", "CONTINUOUS", "70", "0", "3", "Solid", "72", "65", "73", "0", "40", "0",
                   "0", "LTYPE", "2", "DASHED", "70", "0", "3", "Dashed", "72", "65", "73", "2", "40", "150",
                   "49", "100", "49", "-50", "0", "ENDTAB",
                   "0", "TABLE", "2", "LAYER", "70", "11"]
        for (layer, colour, line) in [
            ("WALLS", 7, "CONTINUOUS"), ("DOORS", 3, "CONTINUOUS"), ("WINDOWS", 5, "CONTINUOUS"),
            ("DIMENSIONS", 1, "CONTINUOUS"), ("FURNITURE", 8, "CONTINUOUS"), ("BEAMS", 6, "DASHED"),
            ("COLUMNS", 2, "CONTINUOUS"), ("FLOOR", 9, "CONTINUOUS"), ("CEILING", 4, "CONTINUOUS"), ("BEHIND", 8, "CONTINUOUS"), ("NICHES", 4, "DASHED")] {
            out += ["0", "LAYER", "2", layer, "70", "0", "62", "\(colour)", "6", line]
        }
        return out + ["0", "ENDTAB", "0", "ENDSEC", "0", "SECTION", "2", "ENTITIES"]
    }

    private static func draw(_ plan: FloorPlan, _ out: inout [String]) {
        for wall in plan.walls {
            let (a, b) = plan.ends(wall)
            let along = (b - a).unit, side = plan.outward(wall)
            var cursor = 0.0
            for opening in plan.openings(on: wall.id) {
                line(&out, "WALLS", a + along * cursor, a + along * opening.offset)
                let from = a + along * opening.offset, to = a + along * (opening.offset + opening.width)
                line(&out, opening.kind == .window ? "WINDOWS" : "DOORS", from, to)
                cursor = opening.offset + opening.width
            }
            line(&out, "WALLS", a + along * cursor, b)
            label(&out, String(format: "%.0f", plan.length(wall) * 1000), at: (a + b) * 0.5 + side * 0.25,
                  angle: atan2(-(b.y - a.y), b.x - a.x))
        }
        for item in plan.items {
            let shape = [(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)].map {
                item.center + PlanPoint(x: $0.0 * item.width, y: $0.1 * item.depth).rotated(by: item.angle)
            }
            frame(&out, "FURNITURE", shape)
        }
        for detail in plan.details ?? [] { line(&out, "BEHIND", detail.from, detail.to) }
        for recess in plan.recesses ?? [] {
            frame(&out, "NICHES", recess.shape)
            let size = String(format: "%.0fx%.0f h=%.0f-%.0f", recess.width * 1000, recess.depth * 1000, recess.bottom * 1000, recess.top * 1000)
            label(&out, size, at: recess.middle, angle: 0, size: 80)
        }
        for room in plan.rooms ?? [] where (plan.rooms?.count ?? 0) > 1 {
            label(&out, String(format: "%d: %.2f m2", room.number, room.area), at: room.place, angle: 0, size: 160)
        }
        for column in plan.columns ?? [] { frame(&out, "COLUMNS", column.corners) }
        for beam in plan.overheads ?? [] {
            frame(&out, "BEAMS", beam.corners)
            let size = String(format: "%.0fx%.0f h=%.0f", beam.across * 1000, beam.drop * 1000, beam.bottom * 1000)
            label(&out, size, at: beam.middle, angle: beam.width >= beam.depth ? 0 : .pi / 2, size: 80)
        }
    }

    private static func frame(_ out: inout [String], _ layer: String, _ shape: [PlanPoint]) {
        for index in shape.indices { line(&out, layer, shape[index], shape[(index + 1) % shape.count]) }
    }

    /// CAD counts `y` upwards, the plan counts it downwards.
    private static func number(_ metres: Double) -> String { String(format: "%.2f", metres * 1000) }

    private static func line(_ out: inout [String], _ layer: String, _ a: PlanPoint, _ b: PlanPoint) {
        guard (b - a).length > 0.0005 else { return }
        out += ["0", "LINE", "8", layer, "10", number(a.x), "20", number(-a.y), "30", "0",
                "11", number(b.x), "21", number(-b.y), "31", "0"]
    }

    private static func label(_ out: inout [String], _ text: String, at point: PlanPoint, angle: Double, size: Int = 120) {
        var degrees = angle * 180 / .pi
        if degrees > 90.01 { degrees -= 180 } else if degrees < -89.99 { degrees += 180 }
        out += ["0", "TEXT", "8", "DIMENSIONS", "10", number(point.x), "20", number(-point.y), "30", "0",
                "40", "\(size)", "1", text, "50", String(format: "%.2f", degrees)]
    }
}
