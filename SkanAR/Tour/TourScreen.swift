import SwiftUI
import WebKit

/// Walking through a finished tour, naming its spots, putting tags and giving it away as a website.
struct TourScreen: View {
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @State private var tour: Tour
    @State private var here: Int?
    @State private var newTag: Tour.Tag?
    @State private var showsSettings: Bool
    @State private var naming = false
    @State private var name = ""
    @State private var shared: SharedFile?
    @State private var isPacking = false
    @State private var asksToDelete = false
    /// Changing it loads the page anew.
    @State private var edition = 0
    @AppStorage("tourHintSeen") private var hintSeen = false

    init(tour: Tour, showsSettings: Bool = false) {
        _tour = State(initialValue: tour)
        _showsSettings = State(initialValue: showsSettings)
    }

    var body: some View {
        TourPage(folder: store.library.tourSite(tour.id), tags: (try? tour.tagList()) ?? "[]", start: here, edition: edition) { event in
            switch event {
            case .arrived(let point): here = point
            case .spot(let place): newTag = Tour.Tag(title: "", place: place)
            case .removeTag(let id): change { $0.tags.removeAll { $0.id == id } }
            }
        }
        .ignoresSafeArea(edges: .bottom)
        .background(.black)
        .overlay(alignment: .bottom) { if !hintSeen { hint } }
        .overlay { if isPacking { ProgressView("Պատրաստում եմ կայքը…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20)) } }
        .navigationTitle(tour.name).navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.black, for: .navigationBar).toolbarBackground(.visible, for: .navigationBar).toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Ուղարկել կայքը", systemImage: "square.and.arrow.up", action: pack).disabled(isPacking)
            }
            ToolbarItem(placement: .topBarTrailing) { menu }
        }
        .sheet(isPresented: $showsSettings) { TourSettings(tour: tour) { new in change(reload: true) { $0 = new } } }
        .sheet(item: $newTag) { tag in TagSheet(tag: tag) { done in change { $0.tags.append(done) } } }
        .sheet(item: $shared) { ShareSheet(url: $0.url) }
        .alert("Ի՞նչ տեղ է սա", isPresented: $naming) {
            TextField("Օրինակ՝ Դրամարկղ", text: $name)
            Button("Պահել") { rename() }
            Button("Չեղարկել", role: .cancel) {}
        }
        .confirmationDialog("Ջնջե՞լ տուրը", isPresented: $asksToDelete, titleVisibility: .visible) {
            Button("Ջնջել", role: .destructive) { store.delete(tour); dismiss() }
        }
    }

    private var menu: some View {
        Menu("Ավելին", systemImage: "ellipsis.circle") {
            Button("Անվանել այս տեղը", systemImage: "character.cursor.ibeam") {
                name = tour.points.first { $0.id == here }?.name ?? ""
                naming = true
            }
            .disabled(here == nil)
            Button("Տուրը սկսել այստեղից", systemImage: "flag") { change { $0.start = here } }.disabled(here == nil || here == tour.first?.id)
            Button("Անուն, կոճակ, գույն", systemImage: "paintbrush") { showsSettings = true }
            Divider()
            Button("Ջնջել այս կետը", systemImage: "mappin.slash", role: .destructive, action: removePoint).disabled(here == nil || tour.points.count < 2)
            Button("Ջնջել տուրը", systemImage: "trash", role: .destructive) { asksToDelete = true }
        }
    }

    private var hint: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Սեղմիր սպիտակ օղակին, որ քայլես", systemImage: "figure.walk")
            Label("Մատդ պահիր ապրանքի վրա, որ պիտակ դնես", systemImage: "hand.tap")
            Label("⋯ մենյուից անվանիր տեղերը", systemImage: "character.cursor.ibeam")
            Button("Հասկացա") { hintSeen = true }.buttonStyle(.borderedProminent).frame(maxWidth: .infinity)
        }
        .font(.subheadline).padding(18).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20)).padding()
    }

    private func change(reload: Bool = false, _ edit: (inout Tour) -> Void) {
        edit(&tour)
        store.save(tour)
        if reload { edition += 1 }
    }

    private func rename() {
        change(reload: true) { tour in
            guard let index = tour.points.firstIndex(where: { $0.id == here }) else { return }
            tour.points[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func removePoint() {
        guard let gone = here, tour.points.count > 1 else { return }
        here = nil
        change(reload: true) { tour in
            tour.points.removeAll { $0.id == gone }
            if tour.start == gone { tour.start = nil }
        }
        store.library.deletePhotos(of: gone, in: tour.id)
    }

    private func pack() {
        isPacking = true
        let site = store.library.tourSite(tour.id), name = tour.name
        Task {
            let result = await Task.detached { Result { try TourSite.pack(site, name: name) } }.value
            isPacking = false
            switch result {
            case .success(let url): shared = SharedFile(url: url)
            case .failure(let error): store.errorText = error.localizedDescription
            }
        }
    }
}

/// Websites that the app makes: a page and its script beside the data.
enum SiteFiles {
    /// Page and script come with the app, so that older work gets improvements too.
    static func refresh(_ folder: URL, from resource: String, pages: [String]) throws {
        guard let source = Bundle.main.url(forResource: resource, withExtension: nil) else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in pages {
            try Data(contentsOf: source.appendingPathComponent(name)).write(to: folder.appendingPathComponent(name), options: .atomic)
        }
    }

    static func pack(_ site: URL, from resource: String, pages: [String], name: String) throws -> URL {
        try refresh(site, from: resource, pages: pages)
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>.,")).joined(separator: "-")
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(safe.isEmpty ? "site" : safe).appendingPathExtension("zip")
        try? FileManager.default.removeItem(at: target)
        return try ObjectFiles.zip(site, to: target)
    }
}

enum TourSite {
    private static let pages = ["index.html", "viewer.js"]
    static func refresh(_ folder: URL) throws { try SiteFiles.refresh(folder, from: "TourSite", pages: pages) }
    static func pack(_ site: URL, name: String) throws -> URL { try SiteFiles.pack(site, from: "TourSite", pages: pages, name: name) }
}

#if targetEnvironment(simulator)
/// The cloud build reads what pages reported.
enum PageLog {
    static func note(_ text: String) {
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("tour.log")
        let old = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        try? (old + "\(Date()) \(text)\n").write(to: file, atomically: true, encoding: .utf8)
    }
}
#endif

private struct TourPage: UIViewRepresentable {
    enum Event { case arrived(Int), spot([Float]), removeTag(UUID) }

    let folder: URL
    let tags: String
    let start: Int?
    let edition: Int
    let onEvent: (Event) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "skan")
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.isScrollEnabled = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.navigationDelegate = context.coordinator
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onEvent = onEvent
        if coordinator.edition != edition {
            coordinator.edition = edition
            coordinator.tags = tags
            try? TourSite.refresh(folder)
            var page = URLComponents(url: folder.appendingPathComponent("index.html"), resolvingAgainstBaseURL: false)
            page?.queryItems = [URLQueryItem(name: "lang", value: "hy")] + (start.map { [URLQueryItem(name: "point", value: String($0))] } ?? [])
            if let url = page?.url { view.loadFileURL(url, allowingReadAccessTo: folder) }
        } else if coordinator.tags != tags {
            coordinator.tags = tags
            view.evaluateJavaScript("TOUR_VIEW.setTags(\(tags))")
        }
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "skan")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var onEvent: (Event) -> Void = { _ in }
        var edition: Int?
        var tags = ""

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let kind = body["kind"] as? String else { return }
            #if targetEnvironment(simulator)
            Self.note("\(body)")
            #endif
            switch kind {
            case "arrived": if let point = body["point"] as? Int { onEvent(.arrived(point)) }
            case "spot": if let place = body["place"] as? [Double], place.count == 3 { onEvent(.spot(place.map { Float($0) })) }
            case "removeTag": if let id = (body["id"] as? String).flatMap(UUID.init(uuidString:)) { onEvent(.removeTag(id)) }
            default: break
            }
        }

        #if targetEnvironment(simulator)
        private static func note(_ text: String) { PageLog.note(text) }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
            Self.note("page loaded")
            Task { @MainActor in
                for _ in 0..<15 {
                    let state = try? await view.evaluateJavaScript("JSON.stringify([typeof TOUR, window.TOUR_VIEW && TOUR_VIEW.state(), document.getElementById('loading').hidden, performance.now()])")
                    Self.note("state \(state ?? "none")")
                    try? await Task.sleep(for: .seconds(5))
                }
            }
        }

        func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { Self.note("failed \(error)") }
        func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { Self.note("not started \(error)") }
        #endif

        /// Links of tags and of the button belong in Safari or the phone app.
        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url, !url.isFileURL else { decisionHandler(.allow); return }
            if ["http", "https", "tel", "mailto"].contains(url.scheme?.lowercased() ?? "") { UIApplication.shared.open(url) }
            decisionHandler(.cancel)
        }
    }
}

private struct TagSheet: View {
    @State var tag: Tour.Tag
    let onDone: (Tour.Tag) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Վերնագիր, օրինակ՝ Բազմոց «Լիա»", text: $tag.title)
                TextField("Գին, նկարագրություն", text: $tag.text, axis: .vertical).lineLimit(3...6)
                TextField("Հղում կամ հեռախոս", text: $tag.link).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            }
            .navigationTitle("Նոր պիտակ").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Փակել") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Դնել") { onDone(tag); dismiss() }.disabled(tag.title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct TourSettings: View {
    @State var tour: Tour
    let onDone: (Tour) -> Void
    @Environment(\.dismiss) private var dismiss

    private var colour: Binding<Color> {
        Binding(get: { Color(hex: tour.accent) }, set: { tour.accent = $0.hex })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Անուն") { TextField("Օրինակ՝ «Արարատ» հյուրանոց", text: $tour.name) }
                Section {
                    TextField("Գրառում, օրինակ՝ Պատվիրել", text: $tour.buttonText)
                    TextField("Կայք, հեռախոս կամ էլ. փոստ", text: $tour.buttonLink).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                } header: { Text("Մեծ կոճակը") } footer: { Text("Առանց հղման կոճակը չի երևա։") }
                Section { ColorPicker("Գույնը", selection: colour, supportsOpacity: false) }
            }
            .navigationTitle("Տուրի տեսքը").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Փակել") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Պահել") { onDone(tour); dismiss() }.disabled(tour.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

struct TourThumbnail: View {
    let url: URL?

    var body: some View {
        Color.clear.overlay {
            if let url, let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "figure.walk.motion").font(.largeTitle).foregroundStyle(.secondary)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }
}

private extension Color {
    init(hex: String) {
        let value = Int(hex.dropFirst(), radix: 16) ?? 0xF5C518
        self.init(.sRGB, red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }

    var hex: String {
        var (r, g, b): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: nil)
        let parts = [r, g, b].map { Int((min(max($0, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", parts[0], parts[1], parts[2])
    }
}
