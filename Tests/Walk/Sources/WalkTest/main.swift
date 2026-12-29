import CoreGraphics
import Foundation
import ImageIO
import Msplat

setvbuf(stdout, nil, _IONBF, 0)
let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let steps = CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2])! : 2000
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func jpeg(_ picture: PixelImage, _ url: URL, quality: Double = 0.92) {
    let provider = CGDataProvider(data: Data(picture.bytes) as CFData)!
    let image = CGImage(width: picture.width, height: picture.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: picture.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let target = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    CGImageDestinationFinalize(target)
}

var start = Date()
var walk = WalkSimulation(shop: Shop())
let shots = walk.walk()
let data = out.appendingPathComponent("data", isDirectory: true)
try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
var seeds = SeedCloud()
for shot in shots {
    let picture = walk.picture(shot.real, light: shot.light)
    jpeg(picture, data.appendingPathComponent(shot.told.file))
    seeds.add(shot.depth) { u, v in
        let at = (min(Int(v * Float(picture.height)), picture.height - 1) * picture.width + min(Int(u * Float(picture.width)), picture.width - 1)) * 4
        return SIMD3(Float(picture.bytes[at]), Float(picture.bytes[at + 1]), Float(picture.bytes[at + 2])) / 255
    }
}
var plan = SplatTrainer.Plan()
plan.steps = steps
let points = seeds.points(most: plan.splats * 6 / 10)
try WalkDataset.transforms(shots.map(\.told)).write(to: data.appendingPathComponent("transforms.json"))
try WalkDataset.ply(points).write(to: data.appendingPathComponent("points3D.ply"))
print("\(shots.count) pictures, \(points.count) seeds of \(seeds.size) m, made in \(Date().timeIntervalSince(start)) s")

start = Date()
let ply = out.appendingPathComponent("trained.ply")
// Places and directions nobody photographed, all on the way that was walked.
var views: [WalkFrame] = []
for index in 0..<16 {
    let spot = WalkSimulation.place((Float(index) + 0.5) / 16)
    views.append(walk.camera(SIMD3(spot.x + 0.05, 1.5, spot.y - 0.05), turn: Float(index) * 137.5, rise: Float(index % 3) * 14 - 14))
}
let session = try await MsplatSession(datasetURL: data, options: SplatTrainer.options(width: walk.width, height: walk.height, plan: plan),
                                      config: SplatTrainer.config(plan, pictures: shots.count), maximumGaussianCount: plan.splats)
// Inside, the trainer works with a home moved to the middle and made small.
let places = shots.map(\.told.position), middle = places.reduce(SIMD3<Float>(repeating: 0), +) / Float(places.count)
let shrink = 1 / places.map { place in let away = place - middle; return max(abs(away.x), abs(away.y), abs(away.z)) }.max()!
let inside = try await session.cameraPose(at: 0).elements, first = (places[0] - middle) * shrink
print("camera 0 inside at \([inside[3], inside[7], inside[11]]), expected \(first)")
func judge(_ step: Int) async throws {
    var sum = 0.0, worst = 99.0
    for (index, view) in views.enumerated() {
        var pose: [Float] = []
        for row in 0..<3 { pose += [view.axisX[row], view.axisY[row], view.axisZ[row], (view.position[row] - middle[row]) * shrink] }
        let got = try await session.renderRGBA(pose: CameraPose(elements: pose + [0, 0, 0, 1])), real = walk.picture(view)
        // The trainer may have made its pictures smaller; compare at its size.
        let scale = Float(real.width) / Float(got.width)
        var error = 0.0, pair = PixelImage(width: got.width, height: got.height * 2, bytes: [UInt8](repeating: 255, count: got.width * got.height * 8))
        for y in 0..<got.height { for x in 0..<got.width {
            let from = (min(Int((Float(y) + 0.5) * scale), real.height - 1) * real.width + min(Int((Float(x) + 0.5) * scale), real.width - 1)) * 4, at = (y * got.width + x) * 4
            for part in 0..<3 {
                let one = got.data[at + part], two = real.bytes[from + part], gap = (Double(one) - Double(two)) / 255
                error += gap * gap
                pair.bytes[at + part] = one
                pair.bytes[got.width * got.height * 4 + at + part] = two
            }
        } }
        let quality = -10 * log10(error / Double(got.width * got.height * 3))
        sum += quality
        worst = min(worst, quality)
        if step == steps, index % 3 == 0 { jpeg(pair, out.appendingPathComponent("view\(index).jpg"), quality: 0.8) }
    }
    print("step \(step): \(String(format: "%.2f", sum / Double(views.count))) dB, worst \(String(format: "%.2f", worst)), \(try await session.splatCount) splats, \(String(format: "%.0f", Date().timeIntervalSince(start))) s")
}
for step in 1...steps {
    try await session.step()
    if step % max(steps / 5, 1) == 0 { try await judge(step) }
}
try await session.exportPLY(to: ply)
try await session.close()
try JSONEncoder().encode(shots.map(\.told)).write(to: out.appendingPathComponent("frames.json"))
let cloud = try SplatCloud(ply: Data(contentsOf: ply))
print("read back \(cloud.splats.count) splats")

// The way the app does it, from stored pictures to the files of the website.
for wish in [SplatTrainer.Plan(steps: 1500, splats: 250_000, edge: 960), SplatTrainer.Plan(steps: 5000, splats: 450_000, edge: 1440)] {
    let need = try SplatTrainer.memory(wish, width: 1920, height: 1440), tight = SplatTrainer.fitting(wish, width: 1920, height: 1440, free: need * 3 / 4)
    print("plan of \(wish.splats) splats needs \(need / 1_000_000) MB; with less memory \(tight.splats) splats at \(tight.edge)")
    guard tight.splats < wish.splats, SplatTrainer.fitting(wish, width: 1920, height: 1440, free: need * 2) == wish else { fatalError("plan does not adapt") }
}
let lib = ScanLibrary(root: out.appendingPathComponent("data/library")), id = UUID(), pictures = lib.walkData(id)
try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
for shot in shots {
    try FileManager.default.copyItem(at: data.appendingPathComponent(shot.told.file), to: pictures.appendingPathComponent(shot.told.file))
    try WalkPoints(shot.depth) { _, _ in SIMD3(repeating: 0.6) }.data.write(to: pictures.appendingPathComponent(shot.told.file + ".points"))
}
var made = try lib.prepareWalk(id, name: "Shop", frames: shots.map(\.told))
for index in made.parts.indices {
    let began = Date(), folder = lib.walkPart(index, of: id), result = folder.appendingPathComponent("trained.ply")
    nonisolated(unsafe) var reports = 0, seen = 0
    try await SplatTrainer.train(folder, to: result, pictures: made.parts[index].pictures, width: made.width, height: made.height, plan: .init(steps: 400, splats: 250_000, edge: 960)) { report in
        reports += 1
        if report.picture != nil { seen += 1 }
    }
    made = try lib.finishPart(index, of: made, ply: result) { try ($0 as NSData).compressed(using: .zlib) as Data }
    let size = try Data(contentsOf: lib.walkSite(id).appendingPathComponent("splats/\(index).js")).count
    print("part \(index + 1) of \(made.parts.count): \(made.parts[index].pictures) pictures, \(made.parts[index].splats) splats, \(size / 1_000_000) MB, \(reports) reports, \(seen) pictures, \(Int(Date().timeIntervalSince(began))) s")
}
guard made.isReady, lib.walks().first == made else { fatalError("walk is not ready") }
print("app chain works")
