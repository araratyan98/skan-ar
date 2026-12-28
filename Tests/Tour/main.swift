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
check(gapBefore > 0.25 && gapAfter < 0.18, "photos of a round are turned onto each other: \(gapBefore)° became \(gapAfter)°")
// As fine as the photos themselves: in a coarser one the narrow joints between tiles get lost.
let roundPicture = PanoramaBuilder.build(tourRound.shots, width: 2048, parts: 3) { tourRound.photos[$0] }!
let oneStrip = PanoramaBuilder.build(tourRound.shots, width: 2048, parts: 1) { tourRound.photos[$0] }!
let trueShots = PanoramaBuilder.build(tourRound.truth, width: 2048, align: false) { tourRound.photos[$0] }!
let crooked = PanoramaBuilder.build(tourRound.shots, width: 2048, align: false) { tourRound.photos[$0] }!
let errors = [roundPicture, trueShots, crooked].map { shop.error($0) }
check(roundPicture.picture.bytes == oneStrip.picture.bytes, "sewing in strips gives the same picture")
check(errors[0] < 0.045 && errors[0] < errors[1] * 1.6, "the round picture shows the shop: error \(errors[0]), with perfect directions \(errors[1]), without turning \(errors[2])")
check(roundPicture.covered > 0.95 && abs((roundPicture.floor ?? 9)) < 0.03, "covers \(roundPicture.covered) of the ball, floor at \(roundPicture.floor ?? 9)")
check(PanoramaBuilder.build(Array(tourRound.shots.prefix(2)), width: 256) { tourRound.photos[$0] } == nil, "two photos are no round")

var guide = TourRound(position: SIMD3(2, 1.4, 1), forward: SIMD3(1, -0.2, 0)), guided = 0
check(guide.total == 27 && abs(guide.heading - .pi / 2) < 0.01, "a round starts where the phone looks")
for _ in 0..<200 where !guide.left.isEmpty {
    let way = guide.left[guide.next(guide.left[0])!], place = guide.centre + SIMD3(way.x, 0, way.z) * 0.28
    _ = guide.advise(position: place, forward: way, turning: 0, moving: 0, passed: 0.15)
    if guide.advise(position: place, forward: way, turning: 0, moving: 0, passed: 0.15) == .shoot { guide.took(way); guided += 1 }
}
check(guided == 27, "every direction is photographed once: \(guided)")
guide = TourRound(position: SIMD3(0, 1.4, 0), forward: SIMD3(0, 0, -1))
check(guide.advise(position: SIMD3(1, 1.4, 0), forward: SIMD3(0, 0, -1), turning: 0, moving: 0, passed: 1) == .comeBack, "calls back who walks away")
check(guide.advise(position: SIMD3(0, 1.4, 0), forward: SIMD3(0, 0, -1), turning: 1, moving: 0, passed: 1) == .hold, "never shoots while turning")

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
lib.deletePhotos(of: 1, in: tour.id)
check((try? FileManager.default.contentsOfDirectory(atPath: lib.tourSite(tour.id).appendingPathComponent("photos").path))?.isEmpty == true, "a deleted point leaves no pictures")
try lib.deleteTour(tour.id)
check(lib.tours().isEmpty, "a tour can be deleted")
try? FileManager.default.removeItem(at: root)
exit(failures == 0 ? 0 : 1)
