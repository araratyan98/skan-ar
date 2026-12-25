import SwiftUI

#if targetEnvironment(simulator)
struct SurveyScreen: View {
    let onDone: (FloorPlan) -> Void
    var body: some View { Color.black }
}
#else
import RealityKit

/// Measuring by hand, as with a laser: stand in the middle, turn slowly, and every wall is
/// caught by itself. Then doors, windows, niches, ledges and beams are pointed at.
struct SurveyScreen: View {
    let onDone: (FloorPlan) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var tool = SurveyController()

    var body: some View {
        ZStack {
            SurveyContainer(tool: tool).ignoresSafeArea()
            reticle.ignoresSafeArea().allowsHitTesting(false)
            VStack(spacing: 12) {
                HStack(alignment: .top) {
                    round("xmark", "Փակել") { dismiss() }
                    Spacer()
                    if tool.view.corners.count > 1 { SurveyMap(view: tool.view).frame(width: 132, height: 132) }
                }
                Text(tool.view.message).font(.callout.weight(.medium)).multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                Spacer()
                if let live = tool.view.live {
                    Text(live).font(.system(size: 34, weight: .bold)).monospacedDigit().shadow(radius: 4)
                }
                controls
            }
            .padding()
        }
        .preferredColorScheme(.dark)
        .onAppear { tool.start() }
        .onDisappear { tool.stop() }
    }

    /// The ring fills while a wall is being caught.
    private var reticle: some View {
        GeometryReader { space in
            ZStack {
                Circle().stroke(.white.opacity(0.5), lineWidth: 3)
                Circle().trim(from: 0, to: tool.view.progress).stroke(.green, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: tool.view.isKnown ? "checkmark" : "plus").font(.title3.weight(.semibold))
                    .foregroundStyle(tool.view.isKnown ? .green : .white)
            }
            .frame(width: 64, height: 64).shadow(radius: 3)
            .position(x: space.size.width / 2, y: space.size.height / 2)
        }
    }

    @ViewBuilder private var controls: some View {
        switch tool.view.step {
        case .walls:
            HStack {
                side("Ջնջել վերջինը", "arrow.uturn.backward", tool.removeLast).disabled(tool.view.walls == 0)
                if tool.view.canClose { side("Փակել սենյակը", "checkmark", tool.closeRoom) }
            }
        case .levels:
            side("Շարունակել առանց առաստաղի", "forward", tool.skipLevels)
        case .marks:
            if tool.view.marking == nil {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 8) {
                    kind("Դուռ", "door.left.hand.closed", .door)
                    kind("Պատուհան", "window.vertical.closed", .window)
                    kind("Խորշ", "square.dashed.inset.filled", .niche)
                    kind("Ելուստ", "square.3.layers.3d.down.right", .ledge)
                    kind("Հեծան", "rectangle.split.3x1", .beam)
                    Button(action: tool.removeMark) {
                        Label("Հետ", systemImage: "arrow.uturn.backward").font(.footnote).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered).tint(.white).disabled(tool.view.marks == 0)
                }
                main(tool.view.marks == 0 ? "Ոչինչ չկա, բացել գծագիրը" : "Պատրաստ է, բացել գծագիրը", "checkmark", finish)
            } else {
                main("Դնել կետ", "plus", tool.placePoint).disabled(!tool.view.canPlace)
                side("Չեղարկել", "xmark", tool.cancelMark)
            }
        }
    }

    private func finish() {
        guard let plan = tool.plan() else { return }
        dismiss()
        onDone(plan)
    }

    private func kind(_ title: String, _ icon: String, _ mark: SurveyController.Mark) -> some View {
        Button { tool.begin(mark) } label: {
            VStack(spacing: 3) {
                Image(systemName: icon)
                Text(title).font(.footnote)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered).tint(.white)
    }

    private func main(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: icon).font(.headline).frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent).controlSize(.large)
    }

    private func side(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: icon) }.buttonStyle(.bordered).controlSize(.large).tint(.white)
    }

    private func round(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
        }
        .foregroundStyle(.white).accessibilityLabel(label)
    }
}

/// The room as far as it is known, seen from above.
private struct SurveyMap: View {
    let view: SurveyController.ViewState

    var body: some View {
        Canvas { context, size in
            let points = view.corners
            let xs = points.map(\.x), ys = points.map(\.y)
            guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max() else { return }
            let scale = min((size.width - 24) / max(right - left, 0.5), (size.height - 24) / max(bottom - top, 0.5))
            func place(_ p: PlanPoint) -> CGPoint {
                CGPoint(x: size.width / 2 + (p.x - (left + right) / 2) * scale, y: size.height / 2 + (p.y - (top + bottom) / 2) * scale)
            }
            var path = Path()
            for (index, point) in points.enumerated() {
                if index == 0 { path.move(to: place(point)) } else { path.addLine(to: place(point)) }
            }
            if view.isClosed { path.closeSubpath() }
            context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            for index in view.doubtful where points.indices.contains(index) {
                let spot = place(points[index])
                context.fill(Path(ellipseIn: CGRect(x: spot.x - 6, y: spot.y - 6, width: 12, height: 12)), with: .color(.red))
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .accessibilityLabel("Չափված պատերի գծագիրը")
    }
}

private struct SurveyContainer: UIViewRepresentable {
    let tool: SurveyController
    func makeUIView(context: Context) -> ARView { tool.arView }
    func updateUIView(_ view: ARView, context: Context) {}
}
#endif
