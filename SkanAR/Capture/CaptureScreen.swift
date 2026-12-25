import RealityKit
import SwiftUI

struct CaptureScreen: View {
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var flow: CaptureFlow
    private let onDone: (ScanItem) -> Void

    init(library: ScanLibrary, resume: PendingScan? = nil, onDone: @escaping (ScanItem) -> Void) {
        _flow = StateObject(wrappedValue: CaptureFlow(library: library, resume: resume))
        self.onDone = onDone
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let session = flow.session {
                ObjectCaptureView(session: session).ignoresSafeArea()
            }
            VStack(spacing: 12) {
                topBar
                Spacer()
                controls
            }
            .padding()
        }
        .preferredColorScheme(.dark)
        .onAppear { flow.start() }
        .onDisappear {
            flow.close()
            store.reload()
        }
        .onChange(of: flow.phase) { _, phase in
            if case .done(let item) = phase {
                store.reload()
                dismiss()
                onDone(item)
            }
        }
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "xmark").padding(12).background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("Փակել")
            Spacer()
            if flow.phase == .shooting {
                Label("\(flow.photoCount)", systemImage: "photo.stack")
                    .monospacedDigit()
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
            }
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder private var controls: some View {
        switch flow.phase {
        case .preparing:
            ProgressView("Տեսախցիկը միանում է…")
        case .aiming:
            message("Առարկան պահիր կենտրոնում")
            mainButton("Ընտրել առարկան", icon: "viewfinder", action: flow.selectObject)
        case .adjustingBox:
            message("Կետերից ու եզրերից քաշիր տուփը, որ միայն առարկան մնա մեջը")
            HStack {
                sideButton("Նորից", icon: "arrow.counterclockwise", action: flow.resetBox)
                mainButton("Սկսել սկանը", icon: "camera.aperture", action: flow.startShooting)
            }
        case .shooting:
            if flow.passCompleted { passMenu } else { shootingControls }
        case .saving:
            ProgressView("Նկարները պահվում են…")
        case .building(let fraction):
            building(fraction)
        case .done:
            EmptyView()
        case .failed(let text):
            failure(text)
        }
    }

    private var shootingControls: some View {
        VStack(spacing: 12) {
            message("Դանդաղ պտտվիր առարկայի շուրջը")
            if flow.canFinish {
                sideButton("Ավարտել հիմա", icon: "checkmark", action: flow.finishShooting)
            }
        }
    }

    private var passMenu: some View {
        VStack(spacing: 10) {
            Text("Շրջանը պատրաստ է").font(.headline)
            Text("Լավ որակի համար արա 3 շրջան՝ տարբեր բարձրություններից։")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            mainButton("Եվս մեկ շրջան", icon: "arrow.triangle.2.circlepath", action: flow.anotherPass)
            if flow.canFlip {
                sideButton("Շրջել և սկանել տակը", icon: "arrow.up.arrow.down", action: flow.flipped)
            }
            sideButton("Ավարտել և սարքել 3D", icon: "cube", action: flow.finishShooting)
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
    }

    private func building(_ fraction: Double) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "cube.transparent").font(.system(size: 56))
            Text("Սարքում եմ 3D մոդելը").font(.headline)
            ProgressView(value: min(max(fraction, 0), 1))
            Text("\(Int(fraction * 100))%").monospacedDigit()
            Text("Հավելվածը բաց պահիր։ Փակելու դեպքում նկարները կմնան, ու կշարունակես հետո։")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
    }

    private func failure(_ text: String) -> some View {
        VStack(spacing: 12) {
            Text("Չստացվեց").font(.headline)
            Text(text).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if flow.canFinish {
                mainButton("Նորից փորձել 3D-ն", icon: "arrow.clockwise", action: flow.build)
            }
            sideButton("Փակել", icon: "xmark") { dismiss() }
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
    }

    /// A live problem replaces the general instruction.
    private func message(_ text: String) -> some View {
        Text(flow.hint ?? text)
            .font(.callout.weight(.medium))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
    }

    private func mainButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent).controlSize(.large)
    }

    private func sideButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: icon) }
            .buttonStyle(.bordered).controlSize(.large).tint(.white)
    }
}
