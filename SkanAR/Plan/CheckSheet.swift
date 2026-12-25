import SwiftUI

/// Goes through the plan wall by wall, so that a laser or tape reading can be typed beside
/// what the phone measured. Typed lengths become exact, and teach the app this phone's error.
struct CheckSheet: View {
    let onChange: (FloorPlan, String?) -> Void
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @State private var plan: FloorPlan
    @State private var typed: [UUID: String] = [:]
    @State private var diagonals: [Int: String] = [:]
    @State private var problem: String?

    init(plan: FloorPlan, onChange: @escaping (FloorPlan, String?) -> Void) {
        _plan = State(initialValue: plan)
        self.onChange = onChange
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    PlanCanvas(plan: numbered, selected: nil, showsArea: false, wallNumbers: true) { _ in }
                        .frame(height: 280).listRowInsets(EdgeInsets())
                }
                Section {
                    ForEach(Array(plan.walls.enumerated()), id: \.element.id) { index, wall in
                        row("Պատ \(index + 1)", plan.length(wall), error: wall.error, text: binding(wall.id))
                    }
                } header: {
                    header
                } footer: {
                    Text(problem ?? "Լրացրու միայն այն, ինչ չափել ես լազերով կամ մետրով։ Մնացածը կհարմարվի։")
                        .foregroundStyle(problem == nil ? Color.secondary : .red)
                }
                if !plan.diagonals.isEmpty {
                    Section {
                        ForEach(Array(plan.diagonals.enumerated()), id: \.offset) { index, line in
                            row("Անկյունագիծ \(index + 1)", line.length, error: nil, text: Binding(
                                get: { diagonals[index] ?? "" }, set: { diagonals[index] = $0 }))
                            if let real = Double(metres: diagonals[index] ?? ""), real > 0.3 { verdict(real - line.length) }
                        }
                    } header: {
                        Text("Անկյունագծեր")
                    } footer: {
                        Text("Գծագրում կետագծերն են։ Եթե համընկնում են, սենյակի անկյուններն էլ են ճիշտ։")
                    }
                }
                if let heights = plan.cornerHeights, let low = heights.min(), let high = heights.max() {
                    Section("Բարձրությունը անկյուններում") {
                        LabeledContent("Ցածրից բարձր", value: String(format: "%.3f – %.3f մ", low, high)).monospacedDigit()
                    }
                }
            }
            .navigationTitle("Ստուգել լազերով").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Փակել") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Պահել", action: save) }
            }
        }
    }

    private var numbered: FloorPlan {
        var result = plan
        result.items = []
        return result
    }

    private var header: some View {
        HStack {
            Text("Պատ")
            Spacer()
            Text("Հեռախոս")
            Text("Լազեր (մ)").frame(width: 92, alignment: .trailing)
        }
    }

    private func binding(_ id: UUID) -> Binding<String> {
        Binding(get: { typed[id] ?? "" }, set: { typed[id] = $0 })
    }

    private func row(_ title: String, _ length: Double, error: Double?, text: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            VStack(alignment: .trailing, spacing: 0) {
                Text(String(format: "%.3f", length))
                if let error { Text(String(format: "±%.0f մմ", error * 1000)).font(.caption2).foregroundStyle(.secondary) }
            }
            TextField("—", text: text).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .textFieldStyle(.roundedBorder).frame(width: 92)
        }
        .monospacedDigit()
    }

    private func verdict(_ difference: Double) -> some View {
        Label(String(format: "Տարբերությունը %+.1f սմ", difference * 100),
              systemImage: abs(difference) < 0.015 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .font(.footnote).foregroundStyle(abs(difference) < 0.015 ? .green : .red)
    }

    private func save() {
        var changed = plan, checks: [(measured: Double, real: Double)] = []
        for (index, wall) in plan.walls.enumerated() {
            let text = (typed[wall.id] ?? "").trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            guard let real = Double(metres: text), real > 0.01 else {
                problem = "Պատ \(index + 1). թիվը մետրով գրիր, օրինակ՝ 3.425"
                return
            }
            do { changed = try changed.settingLength(real, of: wall.id) } catch {
                problem = "Պատ \(index + 1). այս չափը չի համընկնում մյուսների հետ։ Ստուգիր՝ նույն պա՞տն է"
                return
            }
            if wall.exactLength == nil { checks.append((plan.length(wall), real)) }
        }
        store.learn(checks, with: plan.sensor)
        onChange(changed, checks.isEmpty || plan.sensor == nil ? nil : store.calibrationText)
        dismiss()
    }
}

/// What the app has learned about this phone's sensor.
struct CalibrationSheet: View {
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Համեմատված չափեր", value: "\(store.calibration.checks.count)")
                    if let error = store.calibration.usualError {
                        LabeledContent("Սովորական տարբերությունը", value: String(format: "%.1f սմ", error.before * 100))
                        LabeledContent("Ճշտումից հետո", value: String(format: "%.1f սմ", error.after * 100))
                    }
                    Toggle("Ճշտել հաջորդ չափումները", isOn: isOn)
                } footer: {
                    Text("Ամեն հեռախոսի սենսոր մի քիչ երկար կամ կարճ է չափում, միշտ նույն կերպ։ Երբ «Ստուգել լազերով» էջում իրական չափեր ես գրում, ծրագիրը սովորում է քո հեռախոսի սխալը և հաջորդ չափումներից հանում է այն։ Սկսում է գործել 2 չափից, լավ է՝ 5-10 տարբեր երկարության պատ։")
                }
                Section {
                    Button("Մոռանալ ու սկսել նորից", role: .destructive) { store.forgetCalibration() }
                        .disabled(store.calibration.checks.isEmpty)
                }
            }
            .navigationTitle("Հեռախոսի ճշտում").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Պատրաստ է") { dismiss() } } }
        }
    }

    private var isOn: Binding<Bool> {
        Binding(get: { store.calibration.isOn }, set: { store.setCalibration(on: $0) })
    }
}
