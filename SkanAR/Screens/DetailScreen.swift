import SceneKit
import SwiftUI

struct DetailScreen: View {
    let item: ScanItem
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @State private var showAR = false
    @State private var renaming = false
    @State private var calibrating = false
    @State private var measuring = false
    @State private var distance: Float?
    @State private var exporting: String?
    @State private var shared: SharedFile?
    @State private var problem: String?
    @State private var deleting = false
    @State private var text = ""

    private var modelURL: URL { store.library.modelURL(item.id) }

    var body: some View {
        VStack(spacing: 16) {
            ModelViewer(version: item.id, measuring: measuring, onMeasure: { points in
                distance = points.count == 2 ? simd_distance(points[0], points[1]) : nil
            }, makeScene: { try? SCNScene(url: modelURL) })
                .clipShape(RoundedRectangle(cornerRadius: 24))
                .overlay { if let exporting { ProgressView(exporting).padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18)) } }
            if measuring { measurePanel } else { mainPanel }
        }
        .padding()
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .fullScreenCover(isPresented: $showAR) {
            PlacementScreen(library: store.library, item: item)
        }
        .alert("Նոր անուն", isPresented: $renaming) {
            TextField("Անուն", text: $text)
            Button("Պահել", action: rename)
            Button("Չեղարկել", role: .cancel) {}
        }
        .sheet(item: $shared) { ShareSheet(url: $0.url) }
        .alert("Չստացվեց", isPresented: problemShown) {
            Button("Լավ", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
        .alert("Իրական հեռավորությունը (մմ)", isPresented: $calibrating) {
            TextField("Օրինակ՝ 500", text: $text).keyboardType(.decimalPad)
            Button("Պահել", action: calibrate)
            Button("Չեղարկել", role: .cancel) {}
        } message: {
            Text("Գրիր նույն երկու կետի արանքը՝ քանոնով չափած։ Որքան երկար լինի, այնքան ճշգրիտ։")
        }
        .confirmationDialog("Ջնջե՞լ մոդելը", isPresented: $deleting, titleVisibility: .visible) {
            Button("Ջնջել", role: .destructive) {
                dismiss()
                store.delete(item)
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                Section("Համակարգչի ու 3D տպիչի համար (մմ)") {
                    Button("STL՝ 3D տպում, CAD", systemImage: "cube") { export(.stl) }
                    Button("OBJ՝ Blender, CAD", systemImage: "cube.transparent") { export(.obj) }
                    Button("Կտրվածքներ 50 մմ-ը մեկ (DXF)", systemImage: "square.stack.3d.down.right") { export(.cuts) }
                }
                Section {
                    Button("USDZ՝ գույներով", systemImage: "photo.on.rectangle") { shared = SharedFile(url: modelURL) }
                    if store.library.hasPhotos(item.id) {
                        Button("Նկարները (ZIP)՝ մաքսիմալ որակի համար", systemImage: "photo.stack") { export(.photos) }
                    }
                }
            } label: {
                Label("Պահել", systemImage: "square.and.arrow.up")
            }
            Menu {
                Button("Վերանվանել", systemImage: "pencil") {
                    text = item.name
                    renaming = true
                }
                if item.references?.isEmpty == false {
                    Button("Ջնջել ճշտումները", systemImage: "arrow.counterclockwise", action: clearReferences)
                }
                if store.library.hasPhotos(item.id) {
                    Button("Ջնջել նկարները, մոդելը թողնել", systemImage: "photo.badge.minus", action: deletePhotos)
                }
                Toggle("Մաքրել տակի եզրը", systemImage: "scissors", isOn: cleanBase)
                Button("Ջնջել", systemImage: "trash", role: .destructive) { deleting = true }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }

    private var cleanBase: Binding<Bool> {
        Binding(get: { item.cleanBase ?? true }, set: { on in
            var changed = item
            changed.cleanBase = on
            store.update(changed)
        })
    }

    private func rename() {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var changed = item
        changed.name = name
        store.update(changed)
    }

    // MARK: Panels

    private var mainPanel: some View {
        VStack(spacing: 14) {
            Text("1 մատով պտտիր, 2 մատով տեղաշարժիր ու մեծացրու, 2 անգամ հպվիր՝ սկզբին գալու համար")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let size = item.realSize {
                LabeledContent("Լ × Բ × Խ", value: size.label).monospacedDigit()
            }
            HStack {
                Button { showAR = true } label: {
                    Label("Դնել սենյակում", systemImage: "arkit").font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button { measuring = true } label: { Label("Չափել", systemImage: "ruler").font(.headline) }
                    .buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
    }

    private var measurePanel: some View {
        VStack(spacing: 12) {
            if let distance {
                Text(Self.millimetres(distance * item.correction)).font(.system(size: 34, weight: .bold)).monospacedDigit()
            } else {
                Text("Մեծացրու ու հպվիր երկու կետի").font(.headline)
            }
            Text(accuracyText).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack {
                Button {
                    text = ""
                    calibrating = true
                } label: {
                    Label("Գրել իրական չափը", systemImage: "checkmark.seal").font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).disabled(distance == nil)
                Button("Պատրաստ է") {
                    measuring = false
                    distance = nil
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
    }

    /// Says honestly what is known about the size of the errors.
    private var accuracyText: String {
        let references = item.references ?? []
        if let error = ScaleFit.error(references) {
            return "Ճշտված է \(references.count) չափով։ Ամենամեծ տարբերությունը՝ \(Self.millimetres(error))"
        }
        return references.isEmpty
            ? "Չափը դեռ ճշտված չէ։ Չափիր երկու կետի արանքը քանոնով ու գրիր այստեղ։"
            : "Ճշտված է 1 չափով։ Ավելացրու ևս 1-2 չափ, որ սխալի մեծությունը երևա։"
    }

    private static func millimetres(_ metres: Float) -> String { String(format: "%.1f մմ", metres * 1000) }

    private var problemShown: Binding<Bool> {
        Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })
    }

    // MARK: Scale

    private func calibrate() {
        guard let distance, distance > 0, let typed = Double(metres: text), typed > 0 else { return }
        let real = Float(typed / 1000)
        // A tenfold slip means centimetres were typed, not that the scan is so far off.
        guard (0.7...1.4).contains(real / distance) else {
            problem = "Սկանում այդ հեռավորությունը \(Self.millimetres(distance)) է, իսկ դու գրեցիր \(text) մմ։ Ստուգիր՝ միլիմետրո՞վ ես գրել և նույն երկու կե՞տն է։"
            return
        }
        var changed = item
        let references = (item.references ?? []) + [ScaleReference(onModel: distance, real: real)]
        changed.references = references
        changed.correction = ScaleFit.factor(references) ?? item.correction
        store.update(changed)
    }

    private func clearReferences() {
        var changed = item
        changed.references = nil
        changed.correction = 1
        store.update(changed)
    }

    private func deletePhotos() {
        do { try store.library.deletePhotos(item.id) } catch { problem = error.localizedDescription }
        store.reload()
    }

    // MARK: Files

    private func export(_ kind: ObjectFiles.Kind) {
        exporting = kind == .photos ? "Հավաքում եմ նկարները…" : "Պատրաստում եմ ֆայլը…"
        let item = item, library = store.library
        Task {
            do {
                let url = try await Task.detached { try ObjectFiles.make(kind, item: item, library: library) }.value
                shared = SharedFile(url: url)
            } catch {
                problem = error.localizedDescription
            }
            exporting = nil
        }
    }
}

/// Files made from a scan. Slow, so never called on the main thread.
enum ObjectFiles {
    enum Kind { case stl, obj, cuts, photos }

    static func make(_ kind: Kind, item: ScanItem, library: ScanLibrary) throws -> URL {
        let safe = item.name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(item.id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if kind == .photos {
            return try zip(library.photosFolder(item.id), to: folder.appendingPathComponent(safe + " նկարներ.zip"))
        }
        let mesh = SceneMesh.read(try SCNScene(url: library.modelURL(item.id)).rootNode)
        guard !mesh.triangles.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let (data, ending) = switch kind {
        case .stl: (MeshFiles.stl(mesh, scale: item.correction), ".stl")
        case .obj: (MeshFiles.obj(mesh, scale: item.correction), ".obj")
        default: (MeshFiles.sections(mesh, scale: item.correction, step: 50), " կտրվածքներ.dxf")
        }
        let url = folder.appendingPathComponent(safe + ending)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// The system itself makes a ZIP when a folder is read for uploading.
    private static func zip(_ source: URL, to target: URL) throws -> URL {
        var outer: NSError?, inner: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: .forUploading, error: &outer) { packed in
            do {
                if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
                try FileManager.default.copyItem(at: packed, to: target)
            } catch { inner = error }
        }
        if let error = outer ?? inner { throw error }
        return target
    }
}
