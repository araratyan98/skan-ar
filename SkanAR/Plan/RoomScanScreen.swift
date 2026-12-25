import SwiftUI

#if targetEnvironment(simulator)
struct RoomScanScreen: View {
    static let isSupported = true
    let onDone: (FloorPlan) -> Void
    var body: some View { Color.black }
}
#else
import RoomPlan
import simd

/// Walk around the room; walls, doors, windows and furniture are measured automatically.
struct RoomScanScreen: View {
    static var isSupported: Bool { RoomCaptureSession.isSupported }

    let onDone: (FloorPlan) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var scanner = RoomScanner()

    var body: some View {
        ZStack {
            RoomCaptureContainer(scanner: scanner).ignoresSafeArea()
            VStack {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").padding(12).background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel("Փակել")
                    Spacer()
                }
                Spacer()
                controls
            }
            .padding()
        }
        .preferredColorScheme(.dark)
        .onAppear { scanner.start() }
        .onDisappear { scanner.close() }
    }

    @ViewBuilder private var controls: some View {
        switch scanner.phase {
        case .scanning:
            button("Ավարտել սկանը", icon: "checkmark", action: scanner.finish)
        case .processing:
            ProgressView("Հաշվում եմ պատերը…").padding().background(.regularMaterial, in: Capsule())
        case .ready(let plan):
            button("Բացել հատակագիծը", icon: "ruler") {
                dismiss()
                onDone(plan)
            }
        case .failed(let text):
            VStack(spacing: 12) {
                Text(text).multilineTextAlignment(.center)
                button("Նորից սկսել", icon: "arrow.clockwise", action: scanner.start)
            }
            .padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
        }
    }

    private func button(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.headline).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent).controlSize(.large)
    }
}

private struct RoomCaptureContainer: UIViewRepresentable {
    let scanner: RoomScanner
    func makeUIView(context: Context) -> RoomCaptureView { scanner.view }
    func updateUIView(_ view: RoomCaptureView, context: Context) {}
}

@MainActor
private final class RoomScanner: ObservableObject {
    enum Phase {
        case scanning, processing
        case ready(FloorPlan)
        case failed(String)
    }

    @Published private(set) var phase = Phase.scanning
    let view = RoomCaptureView(frame: UIScreen.main.bounds)
    private let listener = RoomListener()

    init() {
        view.delegate = listener
        listener.onResult = { [weak self] room, error in
            Task { @MainActor in self?.receive(room, error) }
        }
    }

    func start() {
        phase = .scanning
        UIApplication.shared.isIdleTimerDisabled = true
        view.captureSession.run(configuration: RoomCaptureSession.Configuration())
    }

    func finish() {
        phase = .processing
        view.captureSession.stop()
    }

    func close() {
        listener.onResult = nil
        view.captureSession.stop()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func receive(_ room: CapturedRoom?, _ error: Error?) {
        if let room, room.walls.count >= 2 {
            phase = .ready(RoomConverter.plan(from: room))
        } else {
            phase = .failed(error?.localizedDescription ?? "Պատեր չգտա։ Դանդաղ շրջիր սենյակով ու ցույց տուր բոլոր պատերը։")
        }
    }
}

/// RoomPlan's delegate has to be an NSCoding object, so it is kept apart from the rest.
@objc(SkanARRoomListener)
private final class RoomListener: NSObject, RoomCaptureViewDelegate {
    var onResult: ((CapturedRoom?, Error?) -> Void)?

    override init() { super.init() }
    required init?(coder: NSCoder) { super.init() }
    func encode(with coder: NSCoder) {}

    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        if let error { onResult?(nil, error) }
        return error == nil
    }

    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        onResult?(processedResult, error)
    }
}

private enum RoomConverter {
    static func plan(from room: CapturedRoom) -> FloorPlan {
        let floor = room.walls.map { $0.transform.columns.3.y - $0.dimensions.y / 2 }.min() ?? 0
        let walls = room.walls.map { wall -> RawWall in
            let half = axis(wall.transform) * (Double(wall.dimensions.x) / 2)
            let middle = place(wall.transform)
            return RawWall(start: middle - half, end: middle + half, height: Double(wall.dimensions.y))
        }
        let openings = openings(room.doors, .door, floor) + openings(room.windows, .window, floor)
            + openings(room.openings, .passage, floor)
        let items = room.objects.map { object -> PlanItem in
            let direction = axis(object.transform)
            return PlanItem(name: name(object.category), center: place(object.transform),
                            width: Double(object.dimensions.x), depth: Double(object.dimensions.z),
                            height: Double(object.dimensions.y), angle: atan2(direction.y, direction.x))
        }
        let title = "Սենյակ " + Date().formatted(date: .numeric, time: .shortened)
        return PlanBuilder.build(name: title, walls: walls, openings: openings, items: items)
    }

    private static func openings(
        _ surfaces: [CapturedRoom.Surface], _ kind: PlanOpening.Kind, _ floor: Float
    ) -> [RawOpening] {
        surfaces.map { surface in
            let bottom = surface.transform.columns.3.y - surface.dimensions.y / 2 - floor
            return RawOpening(kind: kind, center: place(surface.transform), width: Double(surface.dimensions.x),
                              height: Double(surface.dimensions.y), sill: kind == .door ? 0 : Double(max(bottom, 0)))
        }
    }

    private static func place(_ matrix: simd_float4x4) -> PlanPoint {
        PlanPoint(x: Double(matrix.columns.3.x), y: Double(matrix.columns.3.z))
    }

    private static func axis(_ matrix: simd_float4x4) -> PlanPoint {
        PlanPoint(x: Double(matrix.columns.0.x), y: Double(matrix.columns.0.z)).unit
    }

    private static func name(_ category: CapturedRoom.Object.Category) -> String {
        switch category {
        case .bathtub: "Լոգարան"
        case .bed: "Մահճակալ"
        case .chair: "Աթոռ"
        case .dishwasher: "Սպասք լվացող"
        case .fireplace: "Բուխարի"
        case .oven: "Փուռ"
        case .refrigerator: "Սառնարան"
        case .sink: "Լվացարան"
        case .sofa: "Բազմոց"
        case .stairs: "Աստիճան"
        case .storage: "Պահարան"
        case .stove: "Գազօջախ"
        case .table: "Սեղան"
        case .television: "Հեռուստացույց"
        case .toilet: "Զուգարան"
        case .washerDryer: "Լվացքի մեքենա"
        @unknown default: "Իր"
        }
    }
}
#endif
