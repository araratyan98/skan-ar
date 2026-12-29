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
try? FileManager.default.removeItem(at: root)
exit(failures == 0 ? 0 : 1)
