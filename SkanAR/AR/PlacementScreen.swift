import RealityKit
import SwiftUI

#if targetEnvironment(simulator)
struct PlacementScreen: View {
    let library: ScanLibrary
    let item: ScanItem
    var body: some View { Color.black }
}
#else

private struct ARContainer: UIViewRepresentable {
    let controller: PlacementController
    func makeUIView(context: Context) -> ARView { controller.arView }
    func updateUIView(_ view: ARView, context: Context) {}
}

struct PlacementScreen: View {
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller: PlacementController
    @State private var showLight = false

    init(library: ScanLibrary, item: ScanItem) {
        _controller = StateObject(wrappedValue: PlacementController(library: library, item: item))
    }

    var body: some View {
        ZStack {
            ARContainer(controller: controller).ignoresSafeArea()
            VStack(spacing: 12) {
                topBar
                if let notice = controller.notice { pill(notice) }
                Spacer()
                if showLight { lightPanel }
                if controller.hasSelection {
                    selectionPanel
                } else {
                    pill("Հպվիր հատակին կամ սեղանին՝ «\(controller.current.name)»-ը դնելու համար")
                }
            }
            .padding()
        }
        .onAppear { controller.start() }
        .onDisappear { controller.stop() }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            round("xmark", label: "Փակել") { dismiss() }
            Spacer()
            modelMenu
            round("sun.max", label: "Լույս") { showLight.toggle() }
            round(controller.occlusion ? "square.on.square.dashed" : "square.on.square",
                  label: "Թաքցնել իրական իրերի հետևում") { controller.occlusion.toggle() }
            round("camera", label: "Լուսանկարել", action: controller.takePhoto)
        }
    }

    /// With a selected object this swaps it; otherwise it picks what to place next.
    private var modelMenu: some View {
        Menu {
            Section(controller.hasSelection ? "Փոխարինել սրանով" : "Ինչ դնել") {
                ForEach(store.items) { item in
                    Button(item.name) { controller.replaceSelected(with: item) }
                }
            }
        } label: {
            circle("arrow.left.arrow.right")
        }
        .accessibilityLabel("Փոխարինել մոդելը")
    }

    private var lightPanel: some View {
        HStack {
            Image(systemName: "sun.min")
            Slider(value: $controller.brightness, in: -1.5...2.5)
            Image(systemName: "sun.max.fill")
        }
        .padding().background(.regularMaterial, in: Capsule())
        .accessibilityElement(children: .contain).accessibilityLabel("Մոդելի լույսը")
    }

    private var selectionPanel: some View {
        VStack(spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(Int((controller.selectedScale * 100).rounded()))%").font(.title2.bold())
                    if let size = controller.selectedSize {
                        Text(size.label).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .monospacedDigit()
                Spacer()
                Button("1:1", action: controller.resetToRealSize)
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.selectedScale == 1)
            }
            HStack {
                tool("minus", "Փոքրացնել") { controller.resize(by: 1 / 1.1) }
                tool("plus", "Մեծացնել") { controller.resize(by: 1.1) }
                tool("plus.square.on.square", "Կրկնօրինակել", action: controller.duplicate)
                tool("trash", "Ջնջել", action: controller.deleteSelected)
            }
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
    }

    private func pill(_ text: String) -> some View {
        Text(text).font(.callout).multilineTextAlignment(.center)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            .allowsHitTesting(false)
    }

    private func circle(_ icon: String) -> some View {
        Image(systemName: icon).frame(width: 44, height: 44)
            .background(.regularMaterial, in: Circle())
    }

    private func round(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { circle(icon) }.accessibilityLabel(label)
    }

    private func tool(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(maxWidth: .infinity, minHeight: 28)
        }
        .buttonStyle(.bordered).accessibilityLabel(label)
    }
}
#endif
