import QuickLookThumbnailing
import SwiftUI

struct LibraryScreen: View {
    private enum Capture: Identifiable {
        case new
        case resume(PendingScan)
        var id: String {
            switch self {
            case .new: "new"
            case .resume(let scan): scan.id.uuidString
            }
        }
    }

    @EnvironmentObject private var store: ScanStore
    @State private var path: [UUID] = []
    @State private var capture: Capture?

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 14)]

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: 14) {
                    ForEach(store.pending) { scan in pendingRow(scan) }
                    if store.items.isEmpty { empty } else { grid }
                }
                .padding()
            }
            .navigationTitle("Իմ սկաները")
            .safeAreaInset(edge: .bottom) { scanButton }
            .navigationDestination(for: UUID.self) { id in
                if let item = store.items.first(where: { $0.id == id }) {
                    DetailScreen(item: item)
                }
            }
        }
        .fullScreenCover(item: $capture) { capture in
            CaptureScreen(library: store.library, resume: scan(of: capture)) { path = [$0.id] }
        }
        .alert("Սխալ", isPresented: errorShown) {
            Button("Լավ", role: .cancel) {}
        } message: {
            Text(store.errorText ?? "")
        }
    }

    private var errorShown: Binding<Bool> {
        Binding(get: { store.errorText != nil }, set: { if !$0 { store.errorText = nil } })
    }

    private func scan(of capture: Capture) -> PendingScan? {
        if case .resume(let scan) = capture { return scan }
        return nil
    }

    private var grid: some View {
        LazyVGrid(columns: columns, spacing: 14) {
            ForEach(store.items) { item in
                NavigationLink(value: item.id) { card(item) }.buttonStyle(.plain)
            }
        }
    }

    private func card(_ item: ScanItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Thumbnail(url: store.library.modelURL(item.id))
                .aspectRatio(1, contentMode: .fit)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
            Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(item.realSize?.label ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var empty: some View {
        ContentUnavailableView(
            "Դեռ սկան չկա", systemImage: "cube.transparent",
            description: Text("Սկսիր կոշիկից, արձանիկից կամ տուփից։ Ապակին ու փայլուն մետաղը վատ են սկանավորվում։"))
        .padding(.top, 80)
    }

    private func pendingRow(_ scan: PendingScan) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text("Անավարտ սկան").font(.headline)
                Text("\(scan.photoCount) նկար").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Սարքել 3D") { capture = .resume(scan) }.buttonStyle(.borderedProminent)
            Button(role: .destructive) { store.discard(scan) } label: { Image(systemName: "trash") }
                .buttonStyle(.bordered).accessibilityLabel("Ջնջել նկարները")
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    @ViewBuilder private var scanButton: some View {
        Group {
            if CaptureFlow.isSupported {
                Button { capture = .new } label: {
                    Label("Նոր սկան", systemImage: "viewfinder").font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
            } else {
                Text("Սկանի համար պետք է LiDAR-ով iPhone Pro")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(.bar)
    }
}

private struct Thumbnail: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().padding(8)
            } else {
                Image(systemName: "cube").font(.largeTitle).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) {
            let request = QLThumbnailGenerator.Request(
                fileAt: url, size: CGSize(width: 220, height: 220), scale: 3,
                representationTypes: .thumbnail)
            image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).uiImage
        }
    }
}
