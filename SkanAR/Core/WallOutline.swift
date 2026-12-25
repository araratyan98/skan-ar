import Foundation

/// A wall marked by pointing anywhere at it, for rooms whose corners are hidden behind things.
struct WallMark: Equatable {
    /// A spot on the wall, seen from above.
    var point: PlanPoint
    /// Direction out of the wall into the room, length one.
    var normal: PlanPoint

    /// Best upright plane through measured points. Nil when they do not lie on one flat wall.
    init?(points: [SIMD3<Float>]) {
        guard points.count >= 30 else { return nil }
        let flat = points.map { PlanPoint(x: Double($0.x), y: Double($0.z)) }
        var chosen = flat
        var middle = PlanPoint(x: 0, y: 0), angle = 0.0
        for _ in 0..<4 {
            let count = Double(chosen.count)
            middle = chosen.reduce(PlanPoint(x: 0, y: 0)) { $0 + $1 } * (1 / count)
            var xx = 0.0, yy = 0.0, xy = 0.0
            for point in chosen {
                let way: PlanPoint = point - middle
                xx += way.x * way.x
                yy += way.y * way.y
                xy += way.x * way.y
            }
            angle = atan2(2 * xy, xx - yy) / 2
            let along = PlanPoint(x: cos(angle), y: sin(angle))
            // Things standing in front of the wall are left out of the next round.
            let near = flat.filter { abs(($0 - middle).cross(along)) < 0.03 }
            guard near.count >= flat.count / 2 else { return nil }
            chosen = near
        }
        let along = PlanPoint(x: cos(angle), y: sin(angle))
        let run = chosen.map { ($0 - middle).dot(along) }
        // A narrow patch says little about the direction of a wall.
        guard (run.max() ?? 0) - (run.min() ?? 0) > 0.08 else { return nil }
        point = middle
        normal = PlanPoint(x: -along.y, y: along.x)
    }

    init(point: PlanPoint, normal: PlanPoint) {
        self.point = point
        self.normal = normal.unit
    }

    /// Where two walls meet; nil when they run almost parallel.
    func corner(with other: WallMark) -> PlanPoint? {
        let sine = normal.cross(other.normal)
        guard abs(sine) > 0.34 else { return nil }
        let a = normal.dot(point), b = other.normal.dot(other.point)
        return PlanPoint(x: (a * other.normal.y - b * normal.y) / sine, y: (b * normal.x - a * other.normal.x) / sine)
    }

    /// Corners of a room whose walls were marked one after another all the way round.
    static func corners(_ walls: [WallMark]) -> [PlanPoint]? {
        guard walls.count >= 3 else { return nil }
        var result: [PlanPoint] = []
        for index in walls.indices {
            guard let corner = walls[index].corner(with: walls[(index + 1) % walls.count]) else { return nil }
            result.append(corner)
        }
        return result
    }
}
