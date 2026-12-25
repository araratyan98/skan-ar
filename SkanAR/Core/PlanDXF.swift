import Foundation

/// Plain DXF (R12) in millimetres. Opens in AutoCAD, ArchiCAD, SketchUp and others.
enum PlanDXF {
    static func text(for plan: FloorPlan) -> String {
        var out = ["0", "SECTION", "2", "HEADER", "9", "$ACADVER", "1", "AC1009",
                   "9", "$INSUNITS", "70", "4", "0", "ENDSEC",
                   "0", "SECTION", "2", "TABLES", "0", "TABLE", "2", "LAYER", "70", "4"]
        for (layer, colour) in [("WALLS", 7), ("DOORS", 3), ("WINDOWS", 5), ("DIMENSIONS", 1), ("FURNITURE", 8)] {
            out += ["0", "LAYER", "2", layer, "70", "0", "62", "\(colour)", "6", "CONTINUOUS"]
        }
        out += ["0", "ENDTAB", "0", "ENDSEC", "0", "SECTION", "2", "ENTITIES"]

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
            for index in shape.indices { line(&out, "FURNITURE", shape[index], shape[(index + 1) % 4]) }
        }
        out += ["0", "ENDSEC", "0", "EOF", ""]
        return out.joined(separator: "\r\n")
    }

    /// CAD counts `y` upwards, the plan counts it downwards.
    private static func number(_ metres: Double) -> String { String(format: "%.2f", metres * 1000) }

    private static func line(_ out: inout [String], _ layer: String, _ a: PlanPoint, _ b: PlanPoint) {
        guard (b - a).length > 0.0005 else { return }
        out += ["0", "LINE", "8", layer, "10", number(a.x), "20", number(-a.y), "30", "0",
                "11", number(b.x), "21", number(-b.y), "31", "0"]
    }

    private static func label(_ out: inout [String], _ text: String, at point: PlanPoint, angle: Double) {
        var degrees = angle * 180 / .pi
        if degrees > 90.01 { degrees -= 180 } else if degrees < -89.99 { degrees += 180 }
        out += ["0", "TEXT", "8", "DIMENSIONS", "10", number(point.x), "20", number(-point.y), "30", "0",
                "40", "120", "1", text, "50", String(format: "%.2f", degrees)]
    }
}
