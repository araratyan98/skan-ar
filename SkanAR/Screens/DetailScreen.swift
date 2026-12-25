import SceneKit
import SwiftUI

struct DetailScreen: View {
    let item: ScanItem
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @State private var scene: SCNScene?
    @State private var showAR = false
    @State private var renaming = false
    @State private var calibrating = false
    @State private var deleting = false
    @State private var text = ""

    private var modelURL: URL { store.library.modelURL(item.id) }

    var body: some View {
        VStack(spacing: 16) {
            SceneView(scene: scene, options: [.allowsCameraControl, .autoenablesDefaultLighting])
                .clipShape(RoundedRectangle(cornerRadius: 24))
            if let size = item.realSize {
                LabeledContent("Լ × Բ × Խ", value: size.label).monospacedDigit()
            }
            Button { showAR = true } label: {
                Label("Դնել սենյակում", systemImage: "arkit").font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
        }
        .padding()
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .task { scene = loadScene() }
        .fullScreenCover(isPresented: $showAR) {
            PlacementScreen(library: store.library, item: item)
        }
        .alert("Նոր անուն", isPresented: $renaming) {
            TextField("Անուն", text: $text)
            Button("Պահել", action: rename)
            Button("Չեղարկել", role: .cancel) {}
        }
        .alert("Իրական բարձրությունը (սմ)", isPresented: $calibrating) {
            TextField("Օրինակ՝ 80", text: $text).keyboardType(.decimalPad)
            Button("Պահել", action: calibrate)
            Button("Չեղարկել", role: .cancel) {}
        } message: {
            Text("Քանոնով չափիր առարկան, և մոդելը ճշգրիտ 1:1 կդառնա։")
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
            ShareLink(item: modelURL)
            Menu {
                Button("Վերանվանել", systemImage: "pencil") {
                    text = item.name
                    renaming = true
                }
                Button("Ճշտել չափը", systemImage: "ruler") {
                    text = ""
                    calibrating = true
                }
                .disabled(item.measuredSize == nil)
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

    private func loadScene() -> SCNScene? {
        let scene = try? SCNScene(url: modelURL)
        scene?.background.contents = UIColor.secondarySystemBackground
        return scene
    }

    private func rename() {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var changed = item
        changed.name = name
        store.update(changed)
    }

    private func calibrate() {
        guard let measured = item.measuredSize, measured.height > 0,
              let centimetres = Float(text.replacingOccurrences(of: ",", with: ".")), centimetres > 0
        else { return }
        var changed = item
        changed.correction = centimetres / 100 / measured.height
        store.update(changed)
    }
}
