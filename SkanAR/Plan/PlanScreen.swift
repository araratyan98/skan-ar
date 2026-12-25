import SwiftUI

struct PlanScreen: View {
    private enum Tab { case drawing, model }

    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @State private var plan: FloorPlan
    @State private var history: [FloorPlan] = []
    @State private var tab = Tab.drawing
    @State private var selected: UUID?
    @State private var editingWall: PlanWall?
    @State private var notice: String?
    @State private var shared: SharedFile?
    @State private var asking: Question?
    @State private var text = ""
    @State private var deleting = false
    @State private var comparing = false
    @State private var checking = false
    @State private var showsDiagonals = false

    private enum Question { case name, height }

    init(plan: FloorPlan, show3D: Bool = false) {
        _plan = State(initialValue: plan)
        _tab = State(initialValue: show3D ? .model : .drawing)
    }

    var body: some View {
        VStack(spacing: 14) {
            Picker("Տեսք", selection: $tab) {
                Text("Գծագիր").tag(Tab.drawing)
                Text("3D").tag(Tab.model)
            }
            .pickerStyle(.segmented)
            content
            facts
            fixButton
        }
        .padding()
        .navigationTitle(plan.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .sheet(item: $editingWall) { wall in
            WallSheet(plan: plan, wall: wall) { apply($0, message: $1) }
        }
        .sheet(item: $shared) { ShareSheet(url: $0.url) }
        .sheet(isPresented: $checking) { CheckSheet(plan: plan) { apply($0, message: $1) } }
        .sheet(isPresented: $comparing) { CompareSheet(plan: plan, excluding: plan.id) }
        .alert(asking == .name ? "Նոր անուն" : "Առաստաղի բարձրությունը (մ)", isPresented: askingShown) {
            TextField("", text: $text).keyboardType(asking == .name ? .default : .decimalPad)
            Button("Պահել", action: answer)
            Button("Չեղարկել", role: .cancel) {}
        }
        .confirmationDialog("Ջնջե՞լ հատակագիծը", isPresented: $deleting, titleVisibility: .visible) {
            Button("Ջնջել", role: .destructive) {
                dismiss()
                store.delete(plan)
            }
        }
    }

    @ViewBuilder private var content: some View {
        Group {
            if tab == .drawing {
                PlanCanvas(plan: plan, selected: selected, showsDiagonals: showsDiagonals) { wall in
                    selected = wall
                    editingWall = plan.walls.first { $0.id == wall }
                }
            } else {
                ModelViewer(version: plan, yaw: 0.45, pitch: 0.85) { PlanScene.make(plan) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .overlay(alignment: .bottom) {
            if let notice {
                Text(notice).font(.footnote.weight(.medium)).multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)).padding(12)
            }
        }
        .onChange(of: editingWall) { _, wall in if wall == nil { selected = nil } }
    }

    private var facts: some View {
        HStack {
            fact("Մակերես", plan.area.map { String(format: "%.2f մ²", $0) } ?? "բաց է")
            fact("Պարագիծ", String(format: "%.2f մ", plan.perimeter))
            fact("Բարձրություն", String(format: "%.2f մ", plan.height))
        }
    }

    private func fact(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.headline).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var fixButton: some View {
        HStack {
            Button { checking = true } label: { Image(systemName: "checkmark.seal").font(.headline) }
                .buttonStyle(.bordered).accessibilityLabel("Ստուգել լազերով")
            Button(action: straighten) {
                Label(plan.isSquared ? "Անկյուններն ուղիղ են" : "Ուղղել անկյունները",
                      systemImage: plan.isSquared ? "checkmark" : "wand.and.stars")
                    .font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).disabled(plan.isSquared)
            Button(action: undo) { Image(systemName: "arrow.uturn.backward").font(.headline) }
                .buttonStyle(.bordered).disabled(history.isEmpty).accessibilityLabel("Հետ տալ")
        }
        .controlSize(.large)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("Տպել", systemImage: "printer", action: printPlan)
            Menu {
                Section("Պահել կամ ուղարկել") {
                    Button("PDF՝ մասշտաբով", systemImage: "doc.richtext") { share("pdf") }
                    Button("Նկար (PNG)", systemImage: "photo") { share("png") }
                    Button("AutoCAD (DXF)", systemImage: "square.on.square.squareshape.controlhandles") { share("dxf") }
                    Button("3D մոդել (USDZ)", systemImage: "cube") { share("usdz") }
                }
                Section {
                    Button("Ստուգել լազերով", systemImage: "checkmark.seal") { checking = true }
                    Toggle("Անկյունագծեր", systemImage: "line.diagonal", isOn: $showsDiagonals)
                    Button("Համեմատել ուրիշ գծագրի հետ", systemImage: "square.2.layers.3d") { comparing = true }
                    Button("Վերանվանել", systemImage: "pencil") { ask(.name, plan.name) }
                    Button("Փոխել բարձրությունը", systemImage: "arrow.up.and.down") {
                        ask(.height, String(format: "%.2f", plan.height))
                    }
                    Button("Ջնջել", systemImage: "trash", role: .destructive) { deleting = true }
                }
            } label: {
                Label("Պահել", systemImage: "square.and.arrow.up")
            }
        }
    }

    // MARK: Changes

    private func apply(_ changed: FloorPlan, message: String?) {
        history.append(plan)
        plan = changed
        notice = message
        store.save(changed)
    }

    private func straighten() {
        do {
            let fixed = try plan.squared()
            let change = fixed.largestLengthChange(from: plan) * 100
            let slanted = fixed.angles.values.filter { abs($0 - 90) > 0.05 && abs($0 - 270) > 0.05 }.count
            var message = String(format: "Ուղղվեց։ Պատերի չափը փոխվեց ամենաշատը %.1f սմ", change)
            if slanted > 0 { message += "\nԻրոք թեք պատերը թողեցի թեք" }
            apply(fixed, message: message)
        } catch {
            notice = "Ձեռքով գրված չափերը իրար հակասում են, 90° չի ստացվում։ Ստուգիր «•» նշանով չափերը։"
        }
    }

    private func undo() {
        guard let previous = history.popLast() else { return }
        plan = previous
        notice = nil
        store.save(previous)
    }

    private var askingShown: Binding<Bool> {
        Binding(get: { asking != nil }, set: { if !$0 { asking = nil } })
    }

    private func ask(_ question: Question, _ value: String) {
        text = value
        asking = question
    }

    private func answer() {
        var changed = plan
        if asking == .name {
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            changed.name = name
        } else {
            guard let height = Double(metres: text), (0.5...20).contains(height) else { return }
            changed.height = height
        }
        apply(changed, message: nil)
    }

    // MARK: Files

    private func share(_ type: String) {
        do {
            switch type {
            case "usdz": shared = SharedFile(url: try PlanScene.usdz(plan))
            case "dxf": try share(Data(PlanDXF.text(for: plan).utf8), type)
            case "png": try share(PlanFiles.picture(plan) ?? Data(), type)
            default: try share(PlanFiles.pdf(plan), type)
            }
        } catch {
            notice = "Ֆայլը չստացվեց. \(error.localizedDescription)"
        }
    }

    private func share(_ data: Data, _ type: String) throws {
        shared = SharedFile(url: try PlanFiles.write(data, plan: plan, type: type))
    }

    private func printPlan() {
        let printer = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.jobName = plan.name
        info.outputType = .general
        printer.printInfo = info
        printer.printingItem = PlanFiles.pdf(plan)
        printer.present(animated: true)
    }
}

extension Double {
    /// Accepts "3,45" as well as "3.45".
    init?(metres text: String) {
        let clean = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(clean) else { return nil }
        self = value
    }
}

/// Exact length, doors and windows of one wall.
private struct WallSheet: View {
    let wall: PlanWall
    let onChange: (FloorPlan, String?) -> Void
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @State private var plan: FloorPlan
    @State private var length: String
    @State private var problem: String?
    @State private var wholeRoom = false

    init(plan: FloorPlan, wall: PlanWall, onChange: @escaping (FloorPlan, String?) -> Void) {
        self.wall = wall
        self.onChange = onChange
        _plan = State(initialValue: plan)
        _length = State(initialValue: String(format: "%.3f", plan.length(wall)))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    row("Երկարություն (մ)", text: $length)
                    if canScaleRoom {
                        Toggle("Սենյակի մյուս չափերն էլ ուղղել նույն տոկոսով", isOn: $wholeRoom)
                    }
                } header: {
                    Text("Պատ")
                } footer: {
                    Text(problem ?? hint)
                        .foregroundStyle(problem == nil ? Color.secondary : .red)
                }
                ForEach($plan.openings) { $opening in
                    if opening.wall == wall.id { section(for: $opening) }
                }
                Section {
                    Button("Ավելացնել դուռ", systemImage: "door.left.hand.open") { add(.door) }
                    Button("Ավելացնել պատուհան", systemImage: "window.vertical.closed") { add(.window) }
                }
            }
            .navigationTitle("Պատի չափերը").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Չեղարկել") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Պահել", action: save) }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var hint: String {
        let base = "Գրիր լազերային մետրով չափածը, և գծագիրը ճշգրիտ կհարմարվի դրան։"
        return wall.error.map { String(format: "Հեռախոսով չափված է մոտ ±%.0f մմ ճշգրտությամբ։ ", $0 * 1000) + base } ?? base
    }

    /// Only while no other wall has a hand-measured length that scaling would spoil.
    private var canScaleRoom: Bool {
        !plan.walls.contains { $0.exactLength != nil && $0.id != wall.id }
    }

    private func section(for opening: Binding<PlanOpening>) -> some View {
        Section(title(opening.wrappedValue.kind)) {
            number("Պատի սկզբից (մ)", opening.offset)
            number("Լայնություն (մ)", opening.width)
            number("Բարձրություն (մ)", opening.height)
            if opening.wrappedValue.kind == .window { number("Հատակից (մ)", opening.sill) }
            Button("Հանել", role: .destructive) {
                let id = opening.wrappedValue.id
                plan.openings.removeAll { $0.id == id }
            }
        }
    }

    private func title(_ kind: PlanOpening.Kind) -> String {
        switch kind {
        case .door: "Դուռ"
        case .window: "Պատուհան"
        case .passage: "Բացվածք"
        }
    }

    private func row(_ title: String, text: Binding<String>) -> some View {
        LabeledContent(title) {
            TextField("0.00", text: text).keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
        }
    }

    private func number(_ title: String, _ value: Binding<Double>) -> some View {
        LabeledContent(title) { MetreField(value: value) }
    }

    private func add(_ kind: PlanOpening.Kind) {
        let width = min(kind == .door ? 0.9 : 1.4, plan.length(wall) * 0.8)
        plan.openings.append(PlanOpening(
            kind: kind, wall: wall.id, offset: (plan.length(wall) - width) / 2, width: width,
            height: kind == .door ? 2.1 : 1.4, sill: kind == .door ? 0 : 0.9))
    }

    private func save() {
        guard let typed = Double(metres: length) else {
            problem = "Երկարությունը թվով գրիր, օրինակ՝ 3.45"
            return
        }
        var changed = plan
        do {
            // An untouched field must not turn a measured length into a typed one.
            if wholeRoom && canScaleRoom {
                changed = try plan.scaledToMatch(typed, wall: wall.id)
            } else if abs(typed - plan.length(wall)) > 0.0006 {
                changed = try plan.settingLength(typed, of: wall.id)
            }
            if wall.exactLength == nil, abs(typed - plan.length(wall)) > 0.0006 { store.learn([(plan.length(wall), typed)], with: plan.sensor) }
            changed.clampOpenings()
            onChange(changed, plan.isSquared && !changed.isSquared ? "Այս չափով անկյունները էլ ուղիղ 90° չեն" : nil)
            dismiss()
        } catch {
            problem = "Այս չափը հնարավոր չէ մյուս պատերի չափերի հետ։"
        }
    }
}

/// Applies every keystroke, so nothing is lost when Save is pressed while typing.
private struct MetreField: View {
    @Binding var value: Double
    @State private var text: String

    init(value: Binding<Double>) {
        _value = value
        _text = State(initialValue: String(format: "%.2f", value.wrappedValue))
    }

    var body: some View {
        TextField("0.00", text: $text)
            .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
            .onChange(of: text) { _, typed in
                if let metres = Double(metres: typed), metres >= 0, metres < 100 { value = metres }
            }
    }
}
