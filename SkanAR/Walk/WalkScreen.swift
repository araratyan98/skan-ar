import SwiftUI
import WebKit

/// A walk: first the pictures, then the making, then walking through it.
struct WalkScreen: View {
    let walk: Walk
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var maker = WalkMaker.shared
    @State private var quality = WalkMaker.Quality.fine
    @State private var shared: SharedFile?
    @State private var isPacking = false
    @State private var naming = false
    @State private var name = ""
    @State private var question: Question?

    private enum Question: Identifiable {
        case delete, again, dropPictures
        var id: Self { self }
    }

    private var isMine: Bool { maker.isRunning && maker.walk?.id == walk.id }

    var body: some View {
        screen
        .sheet(item: $shared) { ShareSheet(url: $0.url) }
        .alert("Անուն", isPresented: $naming) {
            TextField("Օրինակ՝ Իմ տունը", text: $name)
            Button("Պահել", action: rename)
            Button("Չեղարկել", role: .cancel) {}
        }
        .alert("Սխալ", isPresented: hasError) {
            Button("Լավ", role: .cancel) {}
        } message: { Text(maker.errorText ?? "") }
        .confirmationDialog(questionText, isPresented: hasQuestion, titleVisibility: .visible, presenting: question, actions: answers)
        .onChange(of: scenePhase, initial: true) { _, phase in maker.setActive(phase == .active) }
    }

    private var hasError: Binding<Bool> { Binding(get: { maker.errorText != nil }, set: { if !$0 { maker.errorText = nil } }) }
    private var hasQuestion: Binding<Bool> { Binding(get: { question != nil }, set: { if !$0 { question = nil } }) }

    @ViewBuilder private func answers(_ asked: Question) -> some View {
        switch asked {
        case .delete: Button("Ջնջել", role: .destructive) { store.delete(walk); dismiss() }
        case .again: Button("Նորից հաշվարկել", action: startOver)
        case .dropPictures: Button("Ջնջել նկարները", role: .destructive) { store.deletePictures(of: walk) }
        }
    }

    private func rename() {
        var new = walk
        new.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !new.name.isEmpty { store.save(new) }
    }

    private func startOver() {
        var new = walk
        for index in new.parts.indices { new.parts[index].splats = 0 }
        store.save(new)
    }

    private var screen: some View {
        Group {
            if walk.isReady, !isMine {
                WalkPage(folder: store.library.walkSite(walk.id), title: walk.name).ignoresSafeArea(edges: .bottom).background(.black)
            } else {
                ScrollView { if isMine { progress } else { plan } }
            }
        }
        .navigationTitle(walk.name).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if walk.isReady {
                ToolbarItem(placement: .topBarTrailing) { Button("Ուղարկել կայքը", systemImage: "square.and.arrow.up", action: pack).disabled(isPacking) }
            }
            ToolbarItem(placement: .topBarTrailing) { menu }
        }
        .overlay { if isPacking { ProgressView("Պատրաստում եմ կայքը…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20)) } }
    }

    private var questionText: String {
        switch question {
        case .delete: "Ջնջե՞լ այս սիմուլյատորը"
        case .again: "Հինը կջնջվի, ու հաշվարկը նորից կսկսվի"
        default: "Սիմուլյատորը կմնա, բայց նորից հաշվարկել այլևս չի լինի"
        }
    }

    private var menu: some View {
        Menu("Ավելին", systemImage: "ellipsis.circle") {
            Button("Փոխել անունը", systemImage: "pencil") { name = walk.name; naming = true }
            if walk.isReady, store.library.hasWalkPictures(walk.id) {
                Button("Նորից հաշվարկել", systemImage: "arrow.clockwise") { question = .again }
                Button("Ջնջել նկարները, տեղ ազատել", systemImage: "photo.badge.minus") { question = .dropPictures }
            }
            Button("Ջնջել", systemImage: "trash", role: .destructive) { question = .delete }
        }
        .disabled(isMine)
    }

    // MARK: Before and during the work

    private var plan: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("\(walk.pictures) նկար, \(String(format: "%.0f", walk.length)) մ ճանապարհ", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
            Text("Հիմա հեռախոսը այս նկարներից կսարքի սիմուլյատորը։ Ամեն ինչ հեռախոսի մեջ է մնում, ոչինչ ինտերնետ չի գնում։").foregroundStyle(.secondary)
            Picker("Որակ", selection: $quality) {
                Text("Արագ փորձ").tag(WalkMaker.Quality.quick)
                Text("Լավագույն").tag(WalkMaker.Quality.fine)
            }
            .pickerStyle(.segmented)
            VStack(alignment: .leading, spacing: 8) {
                Label("Միացրու լիցքավորիչը", systemImage: "bolt.fill")
                Label("Հավելվածը բաց թող, էկրանը չի հանգչի", systemImage: "iphone")
                Label("Կտաքանա, դա նորմալ է։ Պատյանը հանիր", systemImage: "thermometer.medium")
                if walk.parts.count > 1 { Label("\(walk.parts.count) մաս է, ամեն պատրաստ մասը պահվում է", systemImage: "square.split.2x2") }
            }
            .font(.subheadline)
            Button { maker.start(walk, quality: quality, store: store) } label: {
                Label(walk.splats > 0 ? "Շարունակել" : "Սարքել սիմուլյատորը", systemImage: "wand.and.stars").font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).disabled(maker.isRunning || !store.library.hasWalkPictures(walk.id))
            if maker.isRunning { Text("Մեկ ուրիշ սիմուլյատոր է սարքվում, սպասիր ավարտին").font(.footnote).foregroundStyle(.secondary) }
        }
        .padding(24)
    }

    private var progress: some View {
        VStack(spacing: 18) {
            Group {
                if let picture = maker.picture { Image(uiImage: picture).resizable().scaledToFit() } else { ProgressView().frame(maxWidth: .infinity, minHeight: 260) }
            }
            .frame(maxHeight: 420).clipShape(RoundedRectangle(cornerRadius: 18))
            ProgressView(value: maker.share)
            Text(walk.parts.count > 1 ? "Մաս \(maker.part + 1) / \(walk.parts.count), \(Int(maker.share * 100))%" : "\(Int(maker.share * 100))%").font(.headline).monospacedDigit()
            if let left = maker.secondsLeft { Text("Այս մասին մնաց մոտ \(max(Int(left / 60 + 0.5), 1)) րոպե").foregroundStyle(.secondary) }
            if let note = maker.note { Text(note).font(.footnote).foregroundStyle(.orange) }
            Button("Դադարեցնել", role: .cancel) { maker.stop() }.buttonStyle(.bordered)
        }
        .padding(24)
    }

    private func pack() {
        isPacking = true
        let site = store.library.walkSite(walk.id), name = walk.name
        Task {
            let result = await Task.detached { Result { try SiteFiles.pack(site, from: "WalkSite", pages: ["index.html", "walk.js"], name: name) } }.value
            isPacking = false
            switch result {
            case .success(let url): shared = SharedFile(url: url)
            case .failure(let error): store.errorText = error.localizedDescription
            }
        }
    }
}

private struct WalkPage: UIViewRepresentable {
    let folder: URL
    /// The page shows it, so a new name loads it anew.
    let title: String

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
        guard context.coordinator.title != title else { return }
        context.coordinator.title = title
        try? SiteFiles.refresh(folder, from: "WalkSite", pages: ["index.html", "walk.js"])
        var page = URLComponents(url: folder.appendingPathComponent("index.html"), resolvingAgainstBaseURL: false)
        page?.queryItems = [URLQueryItem(name: "lang", value: "hy")]
        if let url = page?.url { view.loadFileURL(url, allowingReadAccessTo: folder) }
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "skan")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var title: String?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            #if targetEnvironment(simulator)
            PageLog.note("\(message.body)")
            #endif
        }

        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url, !url.isFileURL else { decisionHandler(.allow); return }
            if ["http", "https", "tel", "mailto"].contains(url.scheme?.lowercased() ?? "") { UIApplication.shared.open(url) }
            decisionHandler(.cancel)
        }

        /// iOS may take a page's memory away while the app is in the background.
        func webViewWebContentProcessDidTerminate(_ view: WKWebView) { view.reload() }
    }
}
