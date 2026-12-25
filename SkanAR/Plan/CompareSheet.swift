import SwiftUI

/// Puts another plan over this one and lists the difference of every wall.
struct CompareSheet: View {
    let plan: FloorPlan
    let excluding: UUID
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @State private var other: FloorPlan?

    init(plan: FloorPlan, excluding: UUID, other: FloorPlan? = nil) {
        self.plan = plan
        self.excluding = excluding
        _other = State(initialValue: other)
    }

    private var choices: [(id: UUID, plan: FloorPlan)] {
        (store.spaces.map { ($0.id, $0.plan(at: 1.2)) } + store.plans.map { ($0.id, $0) }).filter { $0.0 != excluding && $0.1.walls.count >= 3 }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let other, let result = PlanComparison(plan, other) {
                    report(result)
                } else if choices.isEmpty {
                    ContentUnavailableView("Համեմատելու բան չկա", systemImage: "square.2.layers.3d",
                                           description: Text("Նույն սենյակը մեկ էլ «Գծել կետերով» կամ «Իրական չափագրում» արա։"))
                } else {
                    List(choices, id: \.id) { choice in
                        Button { other = choice.plan } label: {
                            LabeledContent(choice.plan.name, value: choice.plan.area.map { String(format: "%.2f մ²", $0) } ?? "")
                        }
                    }
                }
            }
            .navigationTitle("Համեմատում").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Փակել") { dismiss() } }
                if other != nil && !choices.isEmpty {
                    ToolbarItem(placement: .primaryAction) { Button("Ուրիշը") { other = nil } }
                }
            }
        }
    }

    private func report(_ result: PlanComparison) -> some View {
        List {
            Section {
                Overlay(result: result).frame(height: 300).listRowInsets(EdgeInsets())
                Label(result.first.name, systemImage: "square").foregroundStyle(.primary)
                Label(result.second.name, systemImage: "square").foregroundStyle(.orange)
            }
            Section {
                ForEach(result.rows, id: \.wall) { row in
                    HStack {
                        Text("Պատ \(row.wall + 1)")
                        Spacer()
                        Text(String(format: "%.3f", row.first))
                        Text(row.second.map { String(format: "%.3f", $0) } ?? "—").foregroundStyle(.orange).frame(width: 64, alignment: .trailing)
                        Text(row.difference.map { String(format: "%+.1f սմ", $0 * 100) } ?? "ձևը տարբեր է")
                            .foregroundStyle(abs(row.difference ?? 1) > 0.03 ? Color.red : .green).frame(width: 96, alignment: .trailing)
                    }
                    .font(.subheadline).monospacedDigit()
                }
            } header: {
                Text("Պատերը՝ մետրով")
            } footer: {
                Text(summary(result))
            }
        }
    }

    private func summary(_ result: PlanComparison) -> String {
        var text = String(format: "Գծերը իրարից միջինը %.1f սմ են հեռու։", result.gap * 100)
        if let worst = result.worst { text += String(format: " Պատի ամենամեծ տարբերությունը՝ %.1f սմ։", worst * 100) }
        if result.rows.contains(where: { $0.second == nil }) { text += " «Ձևը տարբեր է»՝ մի գծագրում այդտեղ սյուն կամ խորշ կա, մյուսում՝ չկա։" }
        return text
    }
}

private struct Overlay: UIViewRepresentable {
    let result: PlanComparison

    final class Canvas: UIView {
        var result: PlanComparison? { didSet { setNeedsDisplay() } }

        override func draw(_ rect: CGRect) {
            guard let result else { return }
            let drawing = PlanDrawing(plan: result.first, area: bounds.insetBy(dx: 34, dy: 34))
            stroke(result.first, drawing, .label, width: 4)
            stroke(result.second, drawing, .systemOrange, width: 2)
            for (index, wall) in result.first.walls.enumerated() {
                let (a, b) = result.first.ends(wall)
                let place = drawing.page((a + b) * 0.5 + result.first.outward(wall) * Double(16 / drawing.scale))
                let text = NSAttributedString(string: "\(index + 1)", attributes: [
                    .font: UIFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: UIColor.label])
                text.draw(at: CGPoint(x: place.x - text.size().width / 2, y: place.y - text.size().height / 2))
            }
        }

        private func stroke(_ plan: FloorPlan, _ drawing: PlanDrawing, _ colour: UIColor, width: CGFloat) {
            let path = UIBezierPath()
            for wall in plan.walls {
                let (a, b) = plan.ends(wall)
                path.move(to: drawing.page(a))
                path.addLine(to: drawing.page(b))
            }
            path.lineWidth = width
            path.lineCapStyle = .square
            colour.setStroke()
            path.stroke()
        }
    }

    func makeUIView(context: Context) -> Canvas {
        let view = Canvas()
        view.contentMode = .redraw
        view.backgroundColor = .secondarySystemGroupedBackground
        return view
    }

    func updateUIView(_ view: Canvas, context: Context) { view.result = result }
}
