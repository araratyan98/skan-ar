import Foundation

// Runs on any machine:  swiftc $(ls SkanAR/Core/*.swift | grep -v ScanStore) Tests/main.swift Tests/SpaceSimulation.swift -o t && ./t
var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok   " : "FAIL ", what)
    if !ok { failures += 1 }
}

let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let lib = ScanLibrary(root: root)
func addPhotos(_ id: UUID, _ count: Int) throws {
    try lib.prepareWork(id)
    for n in 0..<count { try Data([1]).write(to: lib.imagesFolder(id).appendingPathComponent("\(n).HEIC")) }
}

check(lib.items().isEmpty && lib.pending().isEmpty, "empty library reads as empty")

let first = UUID(), second = UUID(), short = UUID()
try addPhotos(first, 25)
try addPhotos(short, 3)
check(lib.pending() == [PendingScan(id: first, photoCount: 25)], "only captures with enough photos can be resumed")

do {
    _ = try lib.finish(first, name: "x", size: nil)
    check(false, "finish without a model must throw")
} catch {
    check(lib.pending().count == 1, "failed finish keeps the photos")
    check(lib.items().isEmpty, "failed finish adds nothing to the library")
}

let size = ModelSize(width: 0.42, height: 0.8, depth: 0.054)
try Data([9]).write(to: lib.draftModelURL(first))
_ = try lib.finish(first, name: "Աթոռ", size: size, date: Date(timeIntervalSince1970: 1))
check(!FileManager.default.fileExists(atPath: lib.workFolder(first).path), "finish drops the photos")

try addPhotos(second, 20)
try Data([9]).write(to: lib.draftModelURL(second))
var newer = try lib.finish(second, name: "Սեղան", size: nil, date: Date(timeIntervalSince1970: 2))
check(lib.items().map(\.name) == ["Սեղան", "Աթոռ"], "newest first")

newer.name = "Նոր"; newer.correction = 1.5
try lib.save(newer)
check(lib.items().first == newer, "edits survive a reload")

check(size.label == "42 × 80 × 5.4 սմ", "size label: \(size.label)")
check(size.scaled(by: 2).label == "84 × 160 × 11 սմ", "scaled label")

try Data("broken".utf8).write(to: lib.folder(second).appendingPathComponent("meta.json"))
check(lib.items().count == 1, "a damaged entry does not hide the others")
try lib.delete(first)
check(lib.items().isEmpty, "delete")

// Scans saved by version 0.1 have no cleanBase key.
let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Հին","createdAt":0,"correction":1}"#
check((try? JSONDecoder().decode(ScanItem.self, from: Data(old.utf8)))?.name == "Հին", "scans from 0.1 still open")

// MARK: Floor plans
func near(_ a: Double, _ b: Double, _ tolerance: Double = 0.0011) -> Bool { abs(a - b) < tolerance }
func p(_ x: Double, _ y: Double) -> PlanPoint { PlanPoint(x: x, y: y) }

let exact = PlanBuilder.outline(name: "4x3", points: [p(0, 0), p(4, 0), p(4, 3), p(0, 3)], closed: true, height: 2.7)
check(near(exact.area!, 12) && near(exact.perimeter, 14), "area and perimeter")
check(exact.angles.values.allSatisfy { near($0, 90) } && exact.angles.count == 4, "right angles")
let reversed = PlanBuilder.outline(name: "r", points: exact.corners.reversed(), closed: true, height: 2.7)
check(reversed.angles.values.allSatisfy { near($0, 90) }, "angles do not depend on the walking direction")
for plan in [exact, reversed] {
    let outside = plan.walls.allSatisfy { wall in
        let (a, b) = plan.ends(wall)
        let q = (a + b) * 0.5 + plan.outward(wall) * 0.1
        return q.x < 0 || q.x > 4 || q.y < 0 || q.y > 3
    }
    check(outside, "outward points out of the room")
    let outer = plan.outerOutline(thickness: 0.1)!
    check(outer.allSatisfy { ($0.x < -0.09 || $0.x > 4.09) && ($0.y < -0.09 || $0.y > 3.09) }
          && outer.contains { near($0.x, 4.1) && near($0.y, 3.1) }, "outer outline is a clean mitre")
}
let ell = PlanBuilder.outline(name: "L", points: [p(0, 0), p(5, 0), p(5, 2), p(2, 2), p(2, 4), p(0, 4)], closed: true, height: 2.7)
check(near(ell.area!, 14) && near(ell.angles[3]!, 270), "L-shaped room, inner corner 270")
check(PlanBuilder.outline(name: "o", points: [p(0, 0), p(1, 0), p(1, 1)], closed: false, height: 2).area == nil, "open outline has no area")

let label = ell.labelPoint!
check(FloorPlan.contains(ell.corners, label) && !FloorPlan.contains(ell.corners, p(4, 3)), "area label stays inside an L-shaped room")

// A crooked, turned L-shape must become exactly square.
let wobble = [p(0.03, -0.02), p(-0.02, 0.04), p(0.04, 0.01), p(-0.03, -0.03), p(0.02, 0.03), p(-0.04, 0.02)]
var crooked = ell
crooked.corners = zip(ell.corners, wobble).map { ($0 + $1).rotated(by: 0.6) }
let straight = try crooked.squared()
check(straight.angles.values.allSatisfy { near($0, 90, 1e-6) || near($0, 270, 1e-6) }, "one button makes every corner exact")
check(straight.largestLengthChange(from: crooked) < 0.08, "straightening barely changes lengths")
check(near(straight.area!, 14, 0.35), "area stays close: \(straight.area!)")
check(try straight.squared().corners.enumerated().allSatisfy { near($1.x, straight.corners[$0].x) && near($1.y, straight.corners[$0].y) }, "pressing it twice changes nothing")

// A real slanted wall must survive.
let bay = PlanBuilder.outline(name: "bay", points: [p(0, 0), p(4, 0.03), p(5, 1), p(5.02, 3), p(0, 3)], closed: true, height: 2.7)
let bayFixed = try bay.squared()
check(near(bayFixed.angles[1]!, 135, 2) && near(bayFixed.angles[0]!, 90, 1e-6), "a slanted wall stays slanted")

// Typed lengths.
var typed = try straight.settingLength(5.123, of: straight.walls[0].id)
typed = try typed.settingLength(4.01, of: typed.walls[5].id)
check(near(typed.length(typed.walls[0]), 5.123) && near(typed.length(typed.walls[5]), 4.01), "typed lengths are exact")
check(typed.angles.values.allSatisfy { near($0, 90, 1e-6) || near($0, 270, 1e-6) }, "corners stay square after typing")
var both = try exact.squared().settingLength(4.0, of: exact.walls[0].id)
do {
    both = try both.settingLength(3.0, of: exact.walls[2].id)
    check(!both.isSquared && near(both.length(both.walls[2]), 3) && near(both.length(both.walls[0]), 4), "unequal opposite walls give an honest skewed plan")
    do { _ = try both.squared(); check(false, "contradiction must be reported") } catch { check(error as? PlanError == .contradiction, "contradiction is reported, not hidden") }
}
do { _ = try exact.settingLength(100, of: exact.walls[0].id).settingLength(1, of: exact.walls[1].id).settingLength(1, of: exact.walls[2].id).settingLength(1, of: exact.walls[3].id)
    check(false, "impossible lengths must fail") } catch { check(true, "impossible lengths fail") }
do { _ = try exact.settingLength(-1, of: exact.walls[0].id); check(false, "negative length") } catch { check(true, "negative length refused") }

// Loose walls as the room scanner gives them: gaps, mixed directions, noise.
let raw = [RawWall(start: p(0.05, 0), end: p(3.9, 0.02), height: 2.7), RawWall(start: p(4.02, 2.95), end: p(4, 0.1), height: 2.71),
           RawWall(start: p(0.1, 3), end: p(3.92, 3.02), height: 2.7), RawWall(start: p(0, 0.12), end: p(0.01, 2.9), height: 2.69)]
let room = PlanBuilder.build(name: "room", walls: raw, openings: [
    RawOpening(kind: .door, center: p(1, 0.05), width: 0.9, height: 2.1, sill: 0),
    RawOpening(kind: .window, center: p(4, 1.5), width: 1.4, height: 1.3, sill: 0.9)], items: [])
check(room.corners.count == 4 && near(room.area!, 12, 0.15), "loose walls join into one room: \(room.area ?? -1)")
check(room.openings.count == 2 && room.openings[1].wall == room.walls[1].id, "openings land on their walls")
let doorWall = room.pieces(of: room.walls[0]), windowWall = room.pieces(of: room.walls[1])
check(doorWall.count == 3 && windowWall.count == 4, "door leaves 3 wall pieces, window 4")
let solid = windowWall.reduce(0) { $0 + $1.width * $1.height }
check(near(solid, room.length(room.walls[1]) * 2.71 - 1.4 * 1.3, 0.001), "wall pieces cover everything except the window")
check(try room.squared().angles.values.allSatisfy { near($0, 90, 1e-6) }, "scanned room straightens")

try lib.save(room)
check(lib.plans() == [room], "plan survives saving")
try PlanDXF.text(for: room.squared()).write(toFile: NSTemporaryDirectory() + "skanar-test.dxf", atomically: true, encoding: .utf8)

// MARK: Object base and rays
var cup: [SIMD3<Float>] = [], table: [SIMD3<Float>] = []
for step in 0..<720 {
    let a = Float(step) * .pi / 360
    let rag: Float = 0.003 + 0.003 * sin(a * 7)
    for level in 0..<20 { cup.append(SIMD3(0.05 * cos(a), rag + (0.08 - rag) * Float(level) / 19, 0.05 * sin(a))) }
    table.append(SIMD3(0.5 * cos(a), 0.7, 0.5 * sin(a)))
}
let cut = ObjectBase.ragged(cup)
check(cut > 0.003 && cut <= 0.0065, "ragged cup base is trimmed: \(cut)")
check(ObjectBase.ragged(cup.map { SIMD3($0.x, max($0.y, 0.006), $0.z) }) < 0.0005, "a flat base is left alone")
for x in [Float(-0.33), 0.33] { for z in [Float(-0.33), 0.33] { for y in 0..<50 { table.append(SIMD3(x, Float(y) * 0.014, z)) } } }
check(ObjectBase.ragged(table) == 0, "table legs are not cut off")
let shade = ObjectBase.shadow(cup, side: 64, spread: 1.6)
check(shade[32 * 64 + 32] > 100 && shade[0] == 0 && shade[63] == 0, "shadow is dark in the middle, clear at the edge")
check((0..<64).allSatisfy { shade[$0] == 0 && shade[63 * 64 + $0] == 0 && shade[$0 * 64] == 0 && shade[$0 * 64 + 63] == 0 }, "no visible shadow border")
let eye = SIMD3<Float>(0, 1.5, 0)
let hit = Rays.floor(origin: eye, direction: SIMD3(0.6, -0.8, 0), height: 0)!
check(abs(hit.x - 1.125) < 0.001, "floor ray")
check(Rays.floor(origin: eye, direction: SIMD3(0.6, 0.8, 0), height: 0) == nil, "looking up misses the floor")
check(abs(Rays.height(origin: eye, direction: SIMD3(0.6, 0.36, 0), above: SIMD3(2, 0, 0))! - 2.7) < 0.001, "ceiling height")

// MARK: Files for CAD
// A 200 × 100 × 50 mm box (width x, height y, depth z), standing upright.
var box = TriangleMesh()
for x in [Float(0), 0.2] { for y in [Float(0), 0.1] { for z in [Float(0), 0.05] { box.points.append(SIMD3(x, y, z)) } } }
let boxCorners: [[Int32]] = [[0, 1, 3], [0, 3, 2], [4, 6, 7], [4, 7, 5], [0, 4, 5], [0, 5, 1], [2, 3, 7], [2, 7, 6], [0, 2, 6], [0, 6, 4], [1, 5, 7], [1, 7, 3]]
box.triangles = boxCorners.map { SIMD3<Int32>($0[0], $0[1], $0[2]) }
let stl = MeshFiles.stl(box, scale: 1.01)
check(stl.count == 84 + 12 * 50, "STL has the right size")
try stl.write(to: URL(fileURLWithPath: NSTemporaryDirectory() + "skanar-test.stl"))
try MeshFiles.obj(box, scale: 1.01).write(to: URL(fileURLWithPath: NSTemporaryDirectory() + "skanar-test.obj"))
try MeshFiles.sections(box, scale: 1, step: 50).write(to: URL(fileURLWithPath: NSTemporaryDirectory() + "skanar-cuts.dxf"))
var twice = box
twice.append(box)
check(twice.points.count == 16 && twice.triangles[12] == box.triangles[0] &+ SIMD3(repeating: 8), "joining meshes")

let one = [ScaleReference(onModel: 0.51, real: 0.52)]
check(near(Double(ScaleFit.factor(one)!), 0.52 / 0.51, 1e-5) && ScaleFit.error(one) == nil, "one reference sets the scale, error unknown")
let three = one + [ScaleReference(onModel: 0.99, real: 1.0095), ScaleReference(onModel: 0.2, real: 0.203)]
check(ScaleFit.error(three)! > 0.0002 && ScaleFit.error(three)! < 0.0015, "several references reveal the error: \(ScaleFit.error(three)! * 1000) mm")
check(ScaleFit.factor([]) == nil, "no references, no scale")

let photoScan = UUID()
try addPhotos(photoScan, 30)
try Data([9]).write(to: lib.draftModelURL(photoScan))
let car = try lib.finish(photoScan, name: "Բամպեր", size: nil, keepPhotos: true)
check(lib.hasPhotos(photoScan) && car.cleanBase == false && lib.pending().allSatisfy { $0.id != photoScan }, "car scan keeps its photos")
try lib.deletePhotos(photoScan)
check(!lib.hasPhotos(photoScan) && lib.items().contains { $0.id == photoScan }, "photos can go while the model stays")

// MARK: Better plans
let bigger = try exact.scaledToMatch(4.04, wall: exact.walls[0].id)
check(near(bigger.length(bigger.walls[1]), 3.03) && near(bigger.height, 2.727), "one exact wall corrects the whole room")
do { _ = try bigger.scaledToMatch(3, wall: bigger.walls[1].id); check(false, "second exact wall") } catch { check(true, "scaling never breaks an exact wall") }
check(room.openingMarks.map(\.mark) == ["Դ1", "Պ1"], "doors and windows get their own marks")
let wallHit = Rays.wall(origin: SIMD3(1, 1.5, 1), direction: SIMD3(0.6, 0.16, 0.784), from: SIMD3(0, 0.1, 3), to: SIMD3(4, 0.1, 3))!
check(abs(wallHit.along - (1 + 2 * 0.6 / 0.784)) < 0.001 && abs(wallHit.height - (1.4 + 2 * 0.16 / 0.784)) < 0.001, "point on a wall")
let otherWay = Rays.wall(origin: SIMD3(1, 1.5, 1), direction: SIMD3(0.6, 0.16, 0.784), from: SIMD3(4, 0.1, 3), to: SIMD3(0, 0.1, 3))!
check(abs(otherWay.along + wallHit.along - 4) < 0.001, "wall direction does not matter")
check(Rays.wall(origin: SIMD3(1, 1.5, 1), direction: SIMD3(0, 0, -1), from: SIMD3(0, 0, 3), to: SIMD3(4, 0, 3)) == nil, "a wall behind is not hit")

func volume(_ mesh: TriangleMesh) -> Double {
    mesh.triangles.reduce(0) { sum, t in
        let a = mesh.points[Int(t.x)], b = mesh.points[Int(t.y)], c = mesh.points[Int(t.z)]
        let n = SIMD3(b.y * c.z - b.z * c.y, b.z * c.x - b.x * c.z, b.x * c.y - b.y * c.x)
        return sum + Double((a * n).sum()) / 6
    }
}
for plan in [exact, reversed, ell, crooked, straight, bay, room] {
    let slab = plan.floorSlab(thickness: 0.05, middle: p(1, 1))
    check(near(volume(slab), plan.area! * 0.05, 0.0005), "floor of \(plan.corners.count) corners is whole and faces outwards")
}

// MARK: True shape of a room
testSurvey { check($0, $1) }
try testSpaces { check($0, $1) }

// MARK: Looking around with the fingers
var orbit = OrbitCamera(radius: 0.1, yaw: 0.5, pitch: 0.3)
func dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { (a * b).sum() }
func square(_ o: OrbitCamera) -> Bool {
    abs(dot(o.right, o.up)) < 1e-5 && abs(dot(o.right, o.back)) < 1e-5 && abs(dot(o.up, o.back)) < 1e-5
        && abs(dot(o.up, o.up) - 1) < 1e-5 && abs(dot(o.back, o.back) - 1) < 1e-5 && o.up.y >= 0
}
check(square(orbit), "camera axes are square")
for step in 0..<500 { orbit.rotate(dx: 0.07, dy: step % 3 == 0 ? -0.2 : 0.15) }
check(square(orbit) && OrbitCamera.pitchRange.contains(orbit.pitch), "never tips over after long turning")
let fov: Float = 0.7, sideDistance = OrbitCamera(radius: 0.1, yaw: 0, pitch: 0).distance(fieldOfView: fov, aspect: 0.5)
check(atan(0.5 * tan(fov / 2)) > asin(0.1 / sideDistance), "whole model fits a tall screen")
var slide = OrbitCamera(radius: 0.1, yaw: 0, pitch: 0)
slide.move(dx: 0.1, dy: 0, fieldOfView: fov, aspect: 0.5)
check(slide.target.x < 0 && slide.target.y == 0, "two fingers right: the model follows right")
slide.move(dx: 50, dy: 50, fieldOfView: fov, aspect: 0.5)
check(dot(slide.target, slide.target).squareRoot() < 0.121, "the model cannot be lost off screen")
slide.magnify(1000); slide.magnify(.nan)
check(slide.zoom == 12, "zoom is limited")
slide.goHome()
check(slide.isHome, "double tap returns home")
var sheet = SheetPosition()
sheet.move(dx: 10, dy: -5)
let spot = ((70 - sheet.x) / sheet.zoom, (40 - sheet.y) / sheet.zoom)
sheet.magnify(2.3, focusX: 70, focusY: 40)
check(near((70 - sheet.x) / sheet.zoom, spot.0) && near((40 - sheet.y) / sheet.zoom, spot.1), "pinch keeps the spot under the fingers")
sheet.move(dx: 1e6, dy: 0); sheet.keepVisible(width: 300, height: 500)
check(sheet.x <= 150 * sheet.zoom + 0.001, "the drawing cannot be lost off screen")
try? FileManager.default.removeItem(at: root)
exit(failures == 0 ? 0 : 1)
