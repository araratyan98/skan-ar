import Foundation

var failures = 0
func check(_ condition: Bool, _ name: String) {
    print(condition ? "ok   " : "FAIL ", name)
    if !condition { failures += 1 }
}
let root = FileManager.default.temporaryDirectory.appendingPathComponent("skan-tour-\(UUID().uuidString)")
let lib = ScanLibrary(root: root)

// MARK: Walkable tours
let shop = Shop(), tourRound = shop.round(at: SIMD3(7.6, 1.5, 3.9))
let roundEye = tourRound.shots.reduce(SIMD3<Float>(repeating: 0)) { $0 + $1.position } / Float(tourRound.shots.count)
let roundDepth = PanoramaBuilder.roundDepth(tourRound.shots, eye: roundEye)
let turnedShots = PanoramaAlignment.align(tourRound.shots, tourRound.photos.map(SmallPhoto.init), eye: roundEye, depth: roundDepth)
let gapBefore = Shop.gap(tourRound.shots, tourRound.truth), gapAfter = Shop.gap(turnedShots, tourRound.truth)
let awayBefore = Shop.away(tourRound.shots, tourRound.truth), awayAfter = Shop.away(turnedShots, tourRound.truth)
check(awayAfter < awayBefore * 1.1, "places of the photos: \(awayBefore) mm became \(awayAfter) mm")
check(gapBefore > 0.25 && gapAfter < 0.1, "photos of a round are turned onto each other: \(gapBefore)° became \(gapAfter)°")
// As fine as the photos themselves: in a coarser one the narrow joints between tiles get lost.
let roundPicture = PanoramaBuilder.build(tourRound.shots, width: 2048, parts: 3) { tourRound.photos[$0] }!
let oneStrip = PanoramaBuilder.build(tourRound.shots, width: 2048, parts: 1) { tourRound.photos[$0] }!
let trueShots = PanoramaBuilder.build(tourRound.truth, width: 2048, align: false) { tourRound.photos[$0] }!
let crooked = PanoramaBuilder.build(tourRound.shots, width: 2048, align: false) { tourRound.photos[$0] }!
let errors = [roundPicture, trueShots, crooked].map { shop.error($0) }
check(roundPicture.picture.bytes == oneStrip.picture.bytes, "sewing in strips gives the same picture")
check(errors[0] < 0.045 && errors[0] < errors[1] * 1.6, "the round picture shows the shop: error \(errors[0]), with perfect directions \(errors[1]), without turning \(errors[2])")
check(roundPicture.covered > 0.95 && abs((roundPicture.floor ?? 9)) < 0.03, "covers \(roundPicture.covered) of the ball, floor at \(roundPicture.floor ?? 9)")
let tileStore = TileStore()
let tiled = PanoramaBuilder.build(tourRound.shots, width: 2048, parts: 4, tiles: .init(size: 512) { tileStore.put($0, $1, $2) }) { tourRound.photos[$0] }!
check(tileStore.squares.count == 8 && tiled.picture.width == 512 && tileStore.whole(width: 2048, size: 512) == oneStrip.picture.bytes, "the squares make up the full picture")

// A window six times as bright as a white wall, with a view of bars that only the dark photos catch.
var bright = Shop()
bright.paint = { spot, face in
    guard face == 0, spot.x > 8, spot.y > 0.9, spot.y < 2.3, spot.z > 1.2, spot.z < 3.2 else { return nil }
    return SIMD3<Float>(repeating: Int((spot.z * 4).rounded(.down)) % 2 == 0 ? 6 : 2.4)
}
func barContrast(_ picture: Panorama) -> Float {
    var light: Float = 0, dark: Float = 0
    for step in 0..<8 { for level in 0..<8 {
        let spot = SIMD3<Float>(9, 1.2 + Float(level) * 0.1, 1.325 + Float(step) * 0.25), at = PanoramaBuilder.place(spot - picture.eye), size = picture.picture
        let index = (Int(at.v * Float(size.height)) * size.width + Int(at.u * Float(size.width))) * 4, value = Float(size.bytes[index]) / 8
        if Int((spot.z * 4).rounded(.down)) % 2 == 0 { light += value } else { dark += value }
    } }
    return (light - dark) / 4
}
let windowPlain = bright.round(at: SIMD3(7.6, 1.5, 3.9)), windowBoth = bright.round(at: SIMD3(7.6, 1.5, 3.9), dark: true)
let plainView = PanoramaBuilder.build(windowPlain.shots, width: 2048) { windowPlain.photos[$0] }!, bothView = PanoramaBuilder.build(windowBoth.shots, width: 2048) { windowBoth.photos[$0] }!
check(windowBoth.shots.count > 28 && barContrast(plainView) < 8 && barContrast(bothView) > 25,
      "dark photos show what is outside the window: \(barContrast(plainView)) became \(barContrast(bothView)) with \(windowBoth.shots.count) photos")
// The wall beside the window may not get a dark outline, and must look like the wall farther away.
func wallLight(_ picture: Panorama, _ z: Float) -> Float {
    let at = PanoramaBuilder.place(SIMD3<Float>(9, 1.6, z) - picture.eye), size = picture.picture
    return Float(size.bytes[(Int(at.v * Float(size.height)) * size.width + Int(at.u * Float(size.width))) * 4])
}
check(wallLight(bothView, 3.26) > wallLight(bothView, 4.1) * 0.8, "no dark outline around the window: \(wallLight(bothView, 3.26)) beside, \(wallLight(bothView, 4.1)) farther away")

check(PanoramaBuilder.build(Array(tourRound.shots.prefix(2)), width: 256) { tourRound.photos[$0] } == nil, "two photos are no round")

var guide = TourRound(position: SIMD3(2, 1.4, 1), forward: SIMD3(1, -0.2, 0)), guided = 0
check(guide.total == 27 && abs(guide.heading - .pi / 2) < 0.01, "a round starts where the phone looks")
for _ in 0..<200 where !guide.left.isEmpty {
    let way = guide.left[guide.next(guide.left[0])!], place = guide.centre + SIMD3(way.x, 0, way.z) * 0.28
    _ = guide.advise(position: place, forward: way, blur: 0, passed: 0.1)
    if guide.advise(position: place, forward: way, blur: 0, passed: 0.1) == .shoot { guide.took(way); guided += 1 }
}
check(guided == 27, "every direction is photographed once: \(guided)")
guide = TourRound(position: SIMD3(0, 1.4, 0), forward: SIMD3(0, 0, -1))
check(guide.advise(position: SIMD3(1, 1.4, 0), forward: SIMD3(0, 0, -1), blur: 0, passed: 1) == .comeBack, "calls back who walks away")
check(guide.advise(position: SIMD3(0, 1.4, 0), forward: SIMD3(0, 0, -1), blur: 40, passed: 5) == .hold, "never shoots while turning")
check(guide.advise(position: SIMD3(0, 1.4, 0), forward: SIMD3(0, 0, -1), blur: 4, passed: 1) == .shoot, "an unsteady hand gets its photo after a while")
check(abs(TourRound.blur(turning: 0.02, moving: 0, exposure: 1 / 50, focal: 3000) - 1.2) < 0.001, "smear in pixels")

check(Tour.link("shop.am/a b") == "https://shop.am/a b" && Tour.link("+374 91 12-34-56") == "tel:+37491123456" && Tour.link("a@b.am") == "mailto:a@b.am"
    && Tour.link(" HTTPS://x.am ") == "HTTPS://x.am" && Tour.link("  ").isEmpty && Tour.link("javascript:alert(1)").hasPrefix("https://"), "links are completed and stay harmless")
var tour = Tour(name: "Խանութ \"Ա\"", points: [.init(id: 1, eye: [0, 1.4, 0], floor: 0), .init(id: 2, name: "Դրամարկղ", eye: [2, 1.4, 0], floor: 0)])
tour.tags = [.init(title: "Աթոռ", link: "shop.am", place: [1, 1, 1])]
try lib.save(tour)
try lib.savePhotos(of: 1, in: tour.id, large: Data([1, 2, 3]), small: Data([4]), depth: [1.5, .nan, 100])
check(lib.tours().first?.points == tour.points && lib.tours().first?.tags == tour.tags, "a tour is stored")
let tourText = String(decoding: try Data(contentsOf: lib.tourSite(tour.id).appendingPathComponent("tour.js")), as: UTF8.self)
check(tourText.hasPrefix("window.TOUR={") && tourText.contains("https:\\/\\/shop.am") && !tourText.contains("\"button\""), "the website learns the tour")
let smallFile = String(decoding: try Data(contentsOf: lib.tourSite(tour.id).appendingPathComponent("photos/1-s.js")), as: UTF8.self)
check(smallFile == "TOUR_FILE('1-s',{\"photo\":\"data:image/jpeg;base64,BA==\",\"depth\":\"3AUAAP//\"})", "a point's file: \(smallFile)")
try lib.saveTile(Data([5]), column: 3, row: 1, of: 1, in: tour.id)
try lib.savePhotos(of: 11, in: tour.id, large: Data([1]), small: Data([4]), depth: [])
lib.deletePhotos(of: 1, in: tour.id)
check((try? FileManager.default.contentsOfDirectory(atPath: lib.tourSite(tour.id).appendingPathComponent("photos").path))?.sorted() == ["11-s.js", "11.jpg", "11.js"], "a deleted point leaves no pictures, and point 11 stays")
try lib.deleteTour(tour.id)
check(lib.tours().isEmpty, "a tour can be deleted")
// MARK: Free walks
var walkPicker = WalkPicker()
let north = SIMD3<Float>(0, 0, -1)
check(walkPicker.offer(position: .zero, forward: north, blur: 5) == .wait && walkPicker.offer(position: .zero, forward: north, blur: 1) == .take, "the first picture has to be sharp")
check(walkPicker.offer(position: SIMD3(0.05, 0, 0), forward: north, blur: 0.1) == .wait, "nothing new, no picture")
check(walkPicker.offer(position: SIMD3(0.27, 0, 0), forward: north, blur: 3) == .wait && walkPicker.offer(position: SIMD3(0.27, 0, 0), forward: north, blur: 1.5) == .take, "waits for a sharp one")
check(walkPicker.offer(position: SIMD3(1.2, 0, 0), forward: north, blur: 30) == .tooFast, "tells who walks too fast")

var walked = WalkSimulation(shop: Shop())
let walkShots = walked.walk()
var coverage = WalkCoverage()
for shot in walkShots { coverage.add(position: shot.told.position, forward: shot.told.forward) }
check((250...700).contains(walkShots.count), "a walk of four rounds gives \(walkShots.count) pictures")
check(coverage.share > 0.9, "after four rounds nearly everything was looked at: \(coverage.share)")
var narrow = WalkCoverage()
for step in 0..<20 { narrow.add(position: SIMD3(Float(step) * 0.2, 1.4, 0), forward: SIMD3(1, 0, 0)) }
check(narrow.missing(at: SIMD3(2, 1.4, 0), heading: SIMD3(1, 0, 0)) == [.left, .right, .behind, .up, .down], "names the sides not looked at")
check(narrow.missing(at: SIMD3(2, 1.4, 0), heading: SIMD3(0, 0, -1)).contains(.right) == false, "sides turn with the person")

let walkID = UUID(), walkFolder = lib.walkData(walkID)
try FileManager.default.createDirectory(at: walkFolder, withIntermediateDirectories: true)
var largest: Float = 0
for shot in walkShots {
    let points = WalkPoints(shot.depth, step: 6) { u, _ in SIMD3(u, 0.5, 0.25) }, again = WalkPoints(data: points.data)
    largest = max(largest, zip(points.places, again.places).map { Vector.length($0 - $1) }.max() ?? 1)
    try points.data.write(to: walkFolder.appendingPathComponent(shot.told.file + ".points"))
}
check(largest < 0.001, "points survive storing within a millimetre")
var walkDone = try lib.prepareWalk(walkID, name: "Տուն \"1\"", frames: walkShots.map(\.told))
check(walkDone.parts.count >= 2 && walkDone.parts.allSatisfy { $0.pictures > 40 } && !walkDone.isReady, "a large place is worked on in \(walkDone.parts.count) parts of \(walkDone.parts.map(\.pictures)) pictures")
let everywhere = (0..<400).map { SIMD3<Float>(Float($0 % 20) - 5, 1, Float($0 / 20) - 5) }
check(everywhere.allSatisfy { place in walkDone.parts.filter { $0.area.contains(place) }.count == 1 }, "parts neither overlap nor leave gaps")
let seedText = try Data(contentsOf: lib.walkPart(0, of: walkID).appendingPathComponent("points3D.ply"))
let seedLine = String(decoding: seedText.prefix(200), as: UTF8.self).split(separator: "\n").first { $0.hasPrefix("element vertex") }!
let seedCount = Int(seedLine.split(separator: " ")[2])!
let seedStart = seedText.range(of: Data("end_header\n".utf8))!.upperBound
check(seedCount > 5000 && seedText.count - seedStart == seedCount * 15, "\(seedCount) seeds in the file")
// Every seed must lie on a surface of the shop.
var offWall = 0
for index in stride(from: 0, to: seedCount, by: 37) {
    let at = seedText.startIndex + seedStart + index * 15
    var place = SIMD3<Float>(repeating: 0)
    for axis in 0..<3 {
        var bits: UInt32 = 0
        for part in 0..<4 { bits |= UInt32(seedText[at + axis * 4 + part]) << UInt32(part * 8) }
        place[axis] = Float(bitPattern: bits)
    }
    let toLow: Float = place.min(), toHigh: Float = (Shop().high - place).min()
    let shopGap: Float = min(toLow, toHigh)
    var boxGap = Float.infinity
    for solid in Shop().solids {
        let middle = (solid.low + solid.high) / 2, half = (solid.high - solid.low) / 2, out = place - middle
        let gaps = SIMD3<Float>(abs(out.x), abs(out.y), abs(out.z)) - half
        boxGap = min(boxGap, abs(gaps.max()))
    }
    if min(abs(shopGap), boxGap) > 0.06 { offWall += 1 }
}
check(offWall * 37 < seedCount / 50, "seeds lie on the walls and goods: \(offWall) of \(seedCount / 37) do not")
struct Task: Decodable { struct Frame: Decodable { var file_path: String, transform_matrix: [[Float]], cx: Float, w: Int }; var frames: [Frame] }
let walkTask = try JSONDecoder().decode(Task.self, from: Data(contentsOf: lib.walkPart(0, of: walkID).appendingPathComponent("transforms.json")))
check(walkTask.frames.count == walkDone.parts[0].pictures && walkTask.frames[0].file_path.hasPrefix("../") && walkTask.frames[0].cx == 720 && walkTask.frames[0].transform_matrix[3] == [0, 0, 0, 1], "the trainer's task lists the pictures")

/// A result file as the trainer writes it.
func trained(_ places: [SIMD3<Float>], terms: Int) -> Data {
    var names: [String] = ["x", "y", "z", "nx", "ny", "nz", "f_dc_0", "f_dc_1", "f_dc_2"]
    for term in 0..<terms * 3 { names.append("f_rest_\(term)") }
    names.append(contentsOf: ["opacity", "scale_0", "scale_1", "scale_2", "rot_0", "rot_1", "rot_2", "rot_3"])
    var header = "ply\nformat binary_little_endian 1.0\ncomment msplat v1\nelement vertex \(places.count)\n"
    for name in names { header += "property float \(name)\n" }
    var data = Data((header + "end_header\n").utf8)
    for (index, place) in places.enumerated() {
        var row: [Float] = [place.x, place.y, place.z, 0, 0, 0, 1, 0, -1]
        for term in 0..<terms * 3 { row.append(Float(term) / 100) }
        row.append(index % 10 == 9 ? -6 : 3)
        row.append(contentsOf: [-4, -4.5, -5, 0.5, 0.5, -0.5, 0.5] as [Float])
        for value in row { withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) } }
    }
    return data
}
func stored(_ data: Data) -> Data {
    var out = Data(), at = 0
    while at < data.count {
        let count = min(65_535, data.count - at)
        out.append(at + count == data.count ? 1 : 0)
        for value in [UInt16(count), ~UInt16(count)] { out.append(UInt8(value & 255)); out.append(UInt8(value >> 8)) }
        out.append(data[(data.startIndex + at)..<(data.startIndex + at + count)])
        at += count
    }
    return out
}
let readBack = try SplatCloud(ply: trained(everywhere, terms: 3))
check(readBack.splats.count == 400 && readBack.splats[7].place == everywhere[7] && readBack.splats[0].turn == SIMD4(0.5, -0.5, 0.5, 0.5) && readBack.splats[0].shine == [0, 0.03, 0.06, 0.01, 0.04, 0.07, 0.02, 0.05, 0.08], "a trained file is read")
check((try? SplatCloud(ply: Data("ply\nnonsense".utf8))) == nil && (try? SplatCloud(ply: trained(everywhere, terms: 0).dropLast(50))) == nil, "a broken file is refused")
check(SplatCloud.checksum(Data("123456789".utf8)) == 0xcbf4_3926, "checksum")
let trainedFile = root.appendingPathComponent("trained.ply")
try trained(everywhere, terms: 3).write(to: trainedFile)
for index in walkDone.parts.indices { walkDone = try lib.finishPart(index, of: walkDone, ply: trainedFile, deflate: stored) }
check(walkDone.isReady && walkDone.splats == 360 && lib.walks().first == walkDone, "all parts together hold every visible splat once: \(walkDone.splats)")
let sceneText = String(decoding: try Data(contentsOf: lib.walkSite(walkID).appendingPathComponent("scene.js")), as: UTF8.self)
check(sceneText.hasPrefix("window.WALK={") && sceneText.components(separatedBy: "\"name\"").count - 1 == walkDone.parts.count, "the website learns the parts")
check(lib.hasWalkPictures(walkID), "pictures are still there")
try lib.deleteWalkPictures(walkID)
check(!lib.hasWalkPictures(walkID) && lib.walks().count == 1, "pictures can go, the walk stays")
try lib.deleteWalk(walkID)
check(lib.walks().isEmpty, "a walk can be deleted")
try? FileManager.default.removeItem(at: root)
exit(failures == 0 ? 0 : 1)
