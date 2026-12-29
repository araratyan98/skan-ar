import Foundation

/// Real-world size in metres.
struct ModelSize: Codable, Equatable {
    var width: Float
    var height: Float
    var depth: Float

    func scaled(by factor: Float) -> ModelSize {
        ModelSize(width: width * factor, height: height * factor, depth: depth * factor)
    }

    /// "42 × 80 × 40 սմ"; small objects keep one decimal.
    var label: String {
        let parts = [width, height, depth].map { metres -> String in
            let cm = Double(metres) * 100
            return cm < 10 ? String(format: "%.1f", cm) : String(format: "%.0f", cm)
        }
        return parts.joined(separator: " × ") + " սմ"
    }
}

struct ScanItem: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    let createdAt: Date
    /// Size measured from the model, before correction.
    var measuredSize: ModelSize?
    /// Multiplier that makes the model match a size the user measured by hand.
    var correction: Float = 1
    /// Hide the ragged edge at the bottom. Optional, because older scans were saved without it.
    var cleanBase: Bool?
    /// Hand-measured distances that set the scale. Optional for the same reason.
    var references: [ScaleReference]?

    var realSize: ModelSize? { measuredSize?.scaled(by: correction) }
}

/// A capture whose photos exist but whose model was never finished.
struct PendingScan: Identifiable, Equatable {
    let id: UUID
    let photoCount: Int
}

/// Files on disk. No UI and no Apple-only frameworks, so it can be tested anywhere.
///
///     root/Scans/<id>/model.usdz, meta.json
///     root/Work/<id>/Images, Checkpoint
struct ScanLibrary {
    static let minimumPhotos = 20

    let root: URL
    private var files: FileManager { .default }

    init(root: URL) {
        self.root = root
    }

    private var scans: URL { root.appendingPathComponent("Scans", isDirectory: true) }
    private var work: URL { root.appendingPathComponent("Work", isDirectory: true) }

    func folder(_ id: UUID) -> URL { scans.appendingPathComponent(id.uuidString, isDirectory: true) }
    func modelURL(_ id: UUID) -> URL { folder(id).appendingPathComponent("model.usdz") }
    func workFolder(_ id: UUID) -> URL { work.appendingPathComponent(id.uuidString, isDirectory: true) }
    func imagesFolder(_ id: UUID) -> URL {
        workFolder(id).appendingPathComponent("Images", isDirectory: true)
    }
    func checkpointFolder(_ id: UUID) -> URL {
        workFolder(id).appendingPathComponent("Checkpoint", isDirectory: true)
    }
    func draftModelURL(_ id: UUID) -> URL { workFolder(id).appendingPathComponent("model.usdz") }

    /// `area`: a large thing that cannot be walked around, such as a car part.
    func prepareWork(_ id: UUID, area: Bool = false) throws {
        try files.createDirectory(at: imagesFolder(id), withIntermediateDirectories: true)
        try files.createDirectory(at: checkpointFolder(id), withIntermediateDirectories: true)
        if area { try Data().write(to: areaMark(id)) }
    }

    private func areaMark(_ id: UUID) -> URL { workFolder(id).appendingPathComponent("area") }
    func isArea(_ id: UUID) -> Bool { files.fileExists(atPath: areaMark(id).path) }

    func discardWork(_ id: UUID) {
        try? files.removeItem(at: workFolder(id))
    }

    func save(_ item: ScanItem) throws {
        try files.createDirectory(at: folder(item.id), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(item)
        try data.write(to: folder(item.id).appendingPathComponent("meta.json"), options: .atomic)
    }

    /// Photos kept for building a finer model on a computer.
    func photosFolder(_ id: UUID) -> URL { folder(id).appendingPathComponent("Photos", isDirectory: true) }
    func hasPhotos(_ id: UUID) -> Bool { files.fileExists(atPath: photosFolder(id).path) }
    func deletePhotos(_ id: UUID) throws { try files.removeItem(at: photosFolder(id)) }

    /// Moves a finished model into the library, then drops the photos or keeps them beside it.
    func finish(
        _ id: UUID, name: String, size: ModelSize?, keepPhotos: Bool = false, date: Date = Date()
    ) throws -> ScanItem {
        var item = ScanItem(id: id, name: name, createdAt: date, measuredSize: size)
        // A car part has no table under it, so nothing there is a scanning leftover.
        if keepPhotos { item.cleanBase = false }
        try files.createDirectory(at: folder(id), withIntermediateDirectories: true)
        if files.fileExists(atPath: modelURL(id).path) {
            try files.removeItem(at: modelURL(id))
        }
        try files.moveItem(at: draftModelURL(id), to: modelURL(id))
        if keepPhotos, !hasPhotos(id) {
            try files.moveItem(at: imagesFolder(id), to: photosFolder(id))
        }
        try save(item)
        discardWork(id)
        return item
    }

    func delete(_ id: UUID) throws {
        try files.removeItem(at: folder(id))
    }

    /// Newest first. A folder without a readable meta or a model is skipped, not deleted.
    func items() -> [ScanItem] {
        ids(in: scans).compactMap { id -> ScanItem? in
            guard files.fileExists(atPath: modelURL(id).path),
                  let data = try? Data(contentsOf: folder(id).appendingPathComponent("meta.json"))
            else { return nil }
            return try? JSONDecoder().decode(ScanItem.self, from: data)
        }
        .sorted { $0.createdAt > $1.createdAt }
    }

    func pending() -> [PendingScan] {
        ids(in: work).compactMap { id in
            let photos = (try? files.contentsOfDirectory(atPath: imagesFolder(id).path)) ?? []
            let count = photos.filter { $0.lowercased().hasSuffix(".heic") }.count
            return count >= Self.minimumPhotos ? PendingScan(id: id, photoCount: count) : nil
        }
    }

    // MARK: Floor plans: root/Plans/<id>.json

    private var plansFolder: URL { root.appendingPathComponent("Plans", isDirectory: true) }
    private func planURL(_ id: UUID) -> URL { plansFolder.appendingPathComponent(id.uuidString + ".json") }

    func save(_ plan: FloorPlan) throws {
        try files.createDirectory(at: plansFolder, withIntermediateDirectories: true)
        try JSONEncoder().encode(plan).write(to: planURL(plan.id), options: .atomic)
    }

    func deletePlan(_ id: UUID) throws { try files.removeItem(at: planURL(id)) }

    func plans() -> [FloorPlan] {
        ((try? files.contentsOfDirectory(at: plansFolder, includingPropertiesForKeys: nil)) ?? [])
            .compactMap { try? JSONDecoder().decode(FloorPlan.self, from: Data(contentsOf: $0)) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    // MARK: True room shapes: root/Spaces/<id>.json and <id>.dots

    private var spacesFolder: URL { root.appendingPathComponent("Spaces", isDirectory: true) }
    private func spaceURL(_ id: UUID, _ type: String) -> URL {
        spacesFolder.appendingPathComponent(id.uuidString).appendingPathExtension(type)
    }

    func save(_ space: SpaceModel, dots: SpaceDots? = nil) throws {
        try files.createDirectory(at: spacesFolder, withIntermediateDirectories: true)
        if let dots { try dots.data.write(to: spaceURL(space.id, "dots"), options: .atomic) }
        try JSONEncoder().encode(space).write(to: spaceURL(space.id, "json"), options: .atomic)
    }

    func dots(of id: UUID) -> SpaceDots { SpaceDots(data: (try? Data(contentsOf: spaceURL(id, "dots"))) ?? Data()) }

    func deleteSpace(_ id: UUID) throws {
        try files.removeItem(at: spaceURL(id, "json"))
        try? files.removeItem(at: spaceURL(id, "dots"))
    }

    func spaces() -> [SpaceModel] {
        ((try? files.contentsOfDirectory(at: spacesFolder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> SpaceModel? in
                // Rooms measured with an earlier version learn to tell hung things from beams.
                var space = try? JSONDecoder().decode(SpaceModel.self, from: Data(contentsOf: url))
                space?.markHung()
                return space
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    // MARK: Walkable tours: root/Tours/<id>/tour.json and site/, which is a finished website

    private var toursFolder: URL { root.appendingPathComponent("Tours", isDirectory: true) }
    func tourFolder(_ id: UUID) -> URL { toursFolder.appendingPathComponent(id.uuidString, isDirectory: true) }
    func tourSite(_ id: UUID) -> URL { tourFolder(id).appendingPathComponent("site", isDirectory: true) }

    func save(_ tour: Tour) throws {
        try files.createDirectory(at: tourSite(tour.id), withIntermediateDirectories: true)
        try JSONEncoder().encode(tour).write(to: tourFolder(tour.id).appendingPathComponent("tour.json"), options: .atomic)
        try tour.script().write(to: tourSite(tour.id).appendingPathComponent("tour.js"), options: .atomic)
    }

    func deleteTour(_ id: UUID) throws { try files.removeItem(at: tourFolder(id)) }

    func tours() -> [Tour] {
        ids(in: toursFolder)
            .compactMap { try? JSONDecoder().decode(Tour.self, from: Data(contentsOf: tourFolder($0).appendingPathComponent("tour.json"))) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// Two sizes of a point's picture, as files that a page may read even without a server.
    func savePhotos(of point: Int, in tour: UUID, large: Data, small: Data, depth: [Float]) throws {
        let folder = tourSite(tour).appendingPathComponent("photos", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try small.write(to: folder.appendingPathComponent("\(point).jpg"), options: .atomic)
        try TourFile.script("\(point)-s", photo: small, depth: depth).write(to: folder.appendingPathComponent("\(point)-s.js"), options: .atomic)
        try TourFile.script("\(point)", photo: large, depth: nil).write(to: folder.appendingPathComponent("\(point).js"), options: .atomic)
    }

    func tourPicture(_ point: Int, in tour: UUID) -> URL { tourSite(tour).appendingPathComponent("photos/\(point).jpg") }

    /// One square of the full-size picture.
    func saveTile(_ photo: Data, column: Int, row: Int, of point: Int, in tour: UUID) throws {
        let folder = tourSite(tour).appendingPathComponent("photos", isDirectory: true), name = "\(point)-\(column)-\(row)"
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try TourFile.script(name, photo: photo, depth: nil).write(to: folder.appendingPathComponent(name + ".js"), options: .atomic)
    }

    func deletePhotos(of point: Int, in tour: UUID) {
        let folder = tourSite(tour).appendingPathComponent("photos", isDirectory: true)
        for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix("\(point)-") || name.hasPrefix("\(point).") {
            try? files.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    // MARK: Free walks: root/Walks/<id>/walk.json, data/ with the pictures, site/ with the website

    private var walksFolder: URL { root.appendingPathComponent("Walks", isDirectory: true) }
    func walkFolder(_ id: UUID) -> URL { walksFolder.appendingPathComponent(id.uuidString, isDirectory: true) }
    func walkData(_ id: UUID) -> URL { walkFolder(id).appendingPathComponent("data", isDirectory: true) }
    func walkPart(_ part: Int, of id: UUID) -> URL { walkData(id).appendingPathComponent("part-\(part)", isDirectory: true) }
    func walkSite(_ id: UUID) -> URL { walkFolder(id).appendingPathComponent("site", isDirectory: true) }
    func walkPicture(_ id: UUID) -> URL { walkFolder(id).appendingPathComponent("picture.jpg") }

    func save(_ walk: Walk) throws {
        try files.createDirectory(at: walkSite(walk.id), withIntermediateDirectories: true)
        try JSONEncoder().encode(walk).write(to: walkFolder(walk.id).appendingPathComponent("walk.json"), options: .atomic)
        try walk.script().write(to: walkSite(walk.id).appendingPathComponent("scene.js"), options: .atomic)
    }

    func deleteWalk(_ id: UUID) throws { try files.removeItem(at: walkFolder(id)) }

    func walks() -> [Walk] {
        ids(in: walksFolder)
            .compactMap { try? JSONDecoder().decode(Walk.self, from: Data(contentsOf: walkFolder($0).appendingPathComponent("walk.json"))) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// Turns pictures and points in `data/` into one task for the trainer per part of the home.
    func prepareWalk(_ id: UUID, name: String, frames: [WalkFrame], mostSeeds: Int = 260_000) throws -> Walk {
        guard let first = frames.first else { throw CocoaError(.fileReadCorruptFile) }
        var seeds = SeedCloud()
        for frame in frames {
            guard let data = try? Data(contentsOf: walkData(id).appendingPathComponent(frame.file + ".points")) else { continue }
            seeds.add(WalkPoints(data: data), from: frame)
        }
        guard seeds.count > 500 else { throw CocoaError(.fileReadCorruptFile) }
        let path = frames.map(\.position), areas = WalkArea.parts(of: path)
        var parts: [Walk.Part] = []
        for (index, area) in areas.enumerated() {
            // A little beyond its border, so that neighbours fit without a seam.
            let inside = frames.filter { area.contains($0.position, margin: 1.5) }, folder = walkPart(index, of: id)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try WalkDataset.transforms(inside, folder: "../").write(to: folder.appendingPathComponent("transforms.json"), options: .atomic)
            try WalkDataset.ply(seeds.points(in: area, margin: 5, most: mostSeeds)).write(to: folder.appendingPathComponent("points3D.ply"), options: .atomic)
            parts.append(Walk.Part(area: area, pictures: inside.count))
        }
        let walk = Walk(id: id, name: name, pictures: frames.count, width: first.width, height: first.height, path: path.map { [$0.x, $0.y, $0.z] },
                        heading: atan2(first.forward.x, -first.forward.z), parts: parts)
        try save(walk)
        return walk
    }

    /// Stores what the trainer made of one part, without what belongs to its neighbours.
    func finishPart(_ index: Int, of walk: Walk, ply: URL, deflate: (Data) throws -> Data) throws -> Walk {
        var cloud = try SplatCloud(ply: Data(contentsOf: ply, options: .mappedIfSafe))
        cloud.keep(walk.parts[index].area, near: walk.path.map { SIMD3($0[0], $0[1], $0[2]) })
        guard !cloud.splats.isEmpty else { throw SplatCloud.Failure.unreadable }
        let folder = walkSite(walk.id).appendingPathComponent("splats", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        var script = Data("WALK_FILE('\(index)','".utf8)
        script.append(try cloud.spz(deflate: deflate).base64EncodedData())
        script.append(Data("')".utf8))
        try script.write(to: folder.appendingPathComponent("\(index).js"), options: .atomic)
        var walk = walk
        walk.parts[index].splats = cloud.splats.count
        try save(walk)
        return walk
    }

    /// The pictures are needed only to make the walk again.
    func deleteWalkPictures(_ id: UUID) throws { try files.removeItem(at: walkData(id)) }
    func hasWalkPictures(_ id: UUID) -> Bool { files.fileExists(atPath: walkPart(0, of: id).path) }

    private func ids(in directory: URL) -> [UUID] {
        ((try? files.contentsOfDirectory(atPath: directory.path)) ?? []).compactMap(UUID.init(uuidString:))
    }
}
