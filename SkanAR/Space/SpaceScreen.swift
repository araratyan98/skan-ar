import SceneKit
import SwiftUI

/// Drawings of a measured room: plan and upright cuts at any place, and the 3D shape.
struct SpaceScreen: View {
    enum Tab { case plan, section, model }
    private enum Question { case name, length(SpaceModel.Axis, Double, Double) }

    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @State private var space: SpaceModel
    @State private var history: [SpaceModel] = []
    @State private var tab: Tab
    @State private var level = 1.2
    @State private var axis = SpaceModel.Axis.x
    @State private var cutX: Double
    @State private var cutZ: Double
    @State private var showsDots = true
    @State private var showsCuts = false
    @State private var evidence = Evidence()
    @State private var selected: UUID?
    @State private var asking: Question?
    @State private var text = ""
    @State private var deleting = false
    @State private var comparing = false
    @State private var working = false
    @State private var shared: SharedFile?
    @State private var problem: String?
    private let dots: SpaceDots

    init(space: SpaceModel, dots: SpaceDots, tab: Tab = .plan) {
        self.dots = dots
        _space = State(initialValue: space)
        _tab = State(initialValue: tab)
        _cutX = State(initialValue: space.usualCut(across: .x))
        _cutZ = State(initialValue: space.usualCut(across: .z))
    }

    var body: some View {
        VStack(spacing: 12) {
            Picker("Տեսք", selection: $tab) {
                Text("Հատակագիծ").tag(Tab.plan)
                Text("Կտրվածք").tag(Tab.section)
                Text("3D").tag(Tab.model)
            }
            .pickerStyle(.segmented)
            content.clipShape(RoundedRectangle(cornerRadius: 20))
            slider
            facts
        }
        .padding()
        .navigationTitle(space.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .overlay { if working { ProgressView("Պատրաստում եմ ֆայլերը…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18)) } }
        .sheet(item: $shared) { ShareSheet(url: $0.url) }
        .sheet(isPresented: $comparing) { CompareSheet(plan: space.plan(at: level), excluding: space.id) }
        .alert(questionTitle, isPresented: askingShown) {
            TextField("", text: $text).keyboardType(isAskingName ? .default : .decimalPad)
            Button("Պահել", action: answer)
            Button("Չեղարկել", role: .cancel) {}
        } message: {
            if !isAskingName { Text("Գրիր ձեռքով չափածը մետրով, օրինակ՝ 3.425։ Մնացած անկյունները կմնան ուղիղ։") }
        }
        .alert("Չստացվեց", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("Լավ", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
        .confirmationDialog("Ջնջե՞լ չափագրումը", isPresented: $deleting, titleVisibility: .visible) {
            Button("Ջնջել", role: .destructive) {
                dismiss()
                store.delete(space)
            }
        }
    }

    // MARK: Drawings

    private var drawing: FloorPlan {
        tab == .plan ? space.plan(at: level) : space.section(across: axis, at: axis == .x ? cutX : cutZ)
    }

    @ViewBuilder private var content: some View {
        if tab == .model {
            ModelViewer(version: SceneVersion(space: space, dots: showsDots), yaw: 0.45, pitch: 0.8) {
                SpaceScene.make(space, dots: showsDots ? dots : nil)
            }
        } else {
            let plan = drawing
            PlanCanvas(plan: plan, selected: selected, dots: visibleDots, showsArea: tab == .plan,
                       weak: tab == .plan ? weak(in: plan) : [], cuts: tab == .plan && showsCuts ? cuts : []) { id in
                ask(about: id, in: plan)
            }
        }
    }

    private struct SceneVersion: Hashable {
        var planes: [Double]
        var low: Bool
        var dots: Bool
        init(space: SpaceModel, dots: Bool) {
            planes = space.xs + space.ys + space.zs
            low = space.keepsLow
            self.dots = dots
        }
    }

    private var cuts: [PlanDrawing.CutMark] {
        [PlanDrawing.CutMark(letter: "Ա", axis: .x, value: cutX), PlanDrawing.CutMark(letter: "Բ", axis: .z, value: cutZ)]
    }

    /// Counting points is slow, and dragging the slider mostly stays within one layer.
    private final class Evidence {
        var plan: FloorPlan?
        var seen: [UUID: Double] = [:]
    }

    private func seen(_ plan: FloorPlan) -> [UUID: Double] {
        if evidence.plan?.corners != plan.corners {
            evidence.plan = plan
            evidence.seen = space.seen(plan, dots: dots)
        }
        return evidence.seen
    }

    private func weak(in plan: FloorPlan) -> Set<UUID> { Set(seen(plan).filter { $0.value < 0.35 }.map(\.key)) }

    /// Share of the wall length that points confirm.
    private var confirmed: Double {
        let plan = space.plan(at: level), seen = seen(plan)
        let total = plan.perimeter
        return total > 0 ? plan.walls.reduce(0) { $0 + plan.length($1) * (seen[$1.id] ?? 0) } / total : 0
    }

    private var visibleDots: [PlanPoint] {
        guard showsDots else { return [] }
        return tab == .plan ? dots.slice(level: level) : dots.slice(across: axis, at: axis == .x ? cutX : cutZ)
    }

    @ViewBuilder private var slider: some View {
        switch tab {
        case .plan:
            HStack {
                Text(String(format: "Կտրված %.2f մ-ի վրա", level)).font(.footnote).monospacedDigit().frame(width: 150, alignment: .leading)
                Slider(value: $level, in: 0.05...max(space.height - 0.02, 0.1))
            }
        case .section:
            HStack {
                Picker("Ուղղություն", selection: $axis) {
                    Text("Ա-Ա").tag(SpaceModel.Axis.x)
                    Text("Բ-Բ").tag(SpaceModel.Axis.z)
                }
                .pickerStyle(.segmented).frame(width: 130)
                if axis == .x {
                    Slider(value: $cutX, in: range(space.xs))
                } else {
                    Slider(value: $cutZ, in: range(space.zs))
                }
            }
        case .model:
            EmptyView()
        }
    }

    /// The first and the last box lie outside the room.
    private func range(_ planes: [Double]) -> ClosedRange<Double> {
        guard planes.count >= 4 else { return 0...1 }
        return planes[1] + 0.01...planes[planes.count - 2] - 0.01
    }

    private var facts: some View {
        VStack(spacing: 8) {
            HStack {
                fact("Մակերես", String(format: "%.2f մ²", space.plan(at: level).area ?? 0))
                fact("Բարձրություն", String(format: "%.2f մ", space.height))
                fact("Ծավալ", String(format: "%.1f մ³", space.volume))
            }
            HStack {
                Text(quality).font(.footnote).foregroundStyle(confirmed < 0.6 ? Color.red : .secondary)
                Spacer()
                if tab == .plan { Toggle("Ա, Բ", isOn: $showsCuts).toggleStyle(.button).font(.footnote).controlSize(.small) }
                Toggle("Կետեր", isOn: $showsDots).toggleStyle(.button).font(.footnote).controlSize(.small)
                Button(action: undo) { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.bordered).controlSize(.small).disabled(history.isEmpty).accessibilityLabel("Հետ տալ")
            }
        }
    }

    private var quality: String {
        if tab == .section { return "Սենյակը կողքից՝ կտրված կապույտ գծով։ Բարակ գծերը հետևում են" }
        var text = "Պատերի \(Int(confirmed * 100))%-ը հաստատված է չափումով"
        if let lean = (space.leanX + space.leanZ).map(abs).max(), lean >= 1 {
            text += String(format: "։ Ամենաթեք պատը՝ մոտ %.0f°", lean)
        }
        if confirmed < 0.6 { text += "։ Մոխրագույն պատերը մետրով ստուգիր" }
        return text
    }

    private func fact(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.headline).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Buttons

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("Տպել", systemImage: "printer", action: printAll)
            Menu {
                Button("Ճարտարապետի փաթեթ (ZIP)", systemImage: "shippingbox") { export(.package) }
                Section("Առանձին") {
                    Button("PDF՝ գծագիր և կտրվածքներ", systemImage: "doc.richtext") { export(.pdf) }
                    Button("DXF 2D՝ AutoCAD, ArchiCAD", systemImage: "square.on.square.squareshape.controlhandles") { export(.drawing) }
                    Button("DXF 3D", systemImage: "cube.transparent") { export(.solid) }
                    Button("USDZ 3D", systemImage: "cube") { export(.usdz) }
                    Button("STL 3D", systemImage: "cube.fill") { export(.stl) }
                }
            } label: {
                Label("Պահել", systemImage: "square.and.arrow.up")
            }
            Menu {
                Button("Համեմատել ուրիշ գծագրի հետ", systemImage: "square.2.layers.3d") { comparing = true }
                Toggle("Ցույց տալ հատակի ու պատի իրերը", systemImage: "sofa", isOn: keepsLow)
                Button("Վերանվանել", systemImage: "pencil") {
                    text = space.name
                    asking = .name
                }
                Button("Ջնջել", systemImage: "trash", role: .destructive) { deleting = true }
            } label: {
                Label("Ավելին", systemImage: "ellipsis.circle")
            }
        }
    }

    private var keepsLow: Binding<Bool> {
        Binding(get: { space.keepsLow }, set: { on in change { $0.keepsLow = on } })
    }

    private func change(_ edit: (inout SpaceModel) throws -> Void) {
        var next = space
        do {
            try edit(&next)
            history.append(space)
            space = next
            store.save(next)
        } catch {
            problem = "Այս չափը հնարավոր չէ։ Գրիր մետրով, օրինակ՝ 3.425։"
        }
    }

    private func undo() {
        guard let previous = history.popLast() else { return }
        space = previous
        store.save(previous)
    }

    // MARK: Exact lengths

    private var isAskingName: Bool { if case .name = asking { true } else { false } }
    private var questionTitle: String { isAskingName ? "Նոր անուն" : "Իրական երկարությունը (մ)" }
    private var askingShown: Binding<Bool> {
        Binding(get: { asking != nil }, set: { if !$0 { asking = nil; selected = nil } })
    }

    private func ask(about id: UUID, in plan: FloorPlan) {
        guard let wall = plan.walls.first(where: { $0.id == id }) else { return }
        let (a, b) = plan.ends(wall)
        let isAcross = abs(b.x - a.x) > abs(b.y - a.y)
        selected = id
        text = String(format: "%.3f", plan.length(wall))
        if tab == .plan {
            asking = isAcross ? .length(.x, a.x, b.x) : .length(.z, a.y, b.y)
        } else if isAcross {
            asking = .length(axis == .x ? .z : .x, a.x, b.x)
        } else {
            // On the page heights grow downwards with a minus.
            asking = .length(.y, -a.y, -b.y)
        }
    }

    private func answer() {
        switch asking {
        case .name:
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { change { $0.name = name } }
        case .length(let axis, let from, let to):
            guard let typed = Double(metres: text) else {
                problem = "Երկարությունը թվով գրիր, օրինակ՝ 3.425։"
                return
            }
            let measured = abs(to - from)
            change { try $0.setDistance(axis, from: from, to: to, exact: typed) }
            store.learn([(measured, typed)], with: space.sensor)
        case nil: break
        }
        selected = nil
    }

    // MARK: Files

    private var files: SpaceFiles { SpaceFiles(
        space: space, level: level, cutX: cutX, cutZ: cutZ, weak: weak(in: space.plan(at: level)), confirmed: confirmed) }

    private func export(_ kind: SpaceFiles.Kind) {
        working = true
        let files = files
        Task {
            do {
                shared = SharedFile(url: try await Task.detached { try files.make(kind) }.value)
            } catch {
                problem = error.localizedDescription
            }
            working = false
        }
    }

    private func printAll() {
        let printer = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.jobName = space.name
        printer.printInfo = info
        printer.printInfo?.orientation = .landscape
        printer.printingItem = files.pdf
        printer.present(animated: true)
    }
}
