import RealityKit
import SwiftUI

#if targetEnvironment(simulator)
enum CaptureFlow { static let isSupported = true }
struct CaptureScreen: View {
    let library: ScanLibrary
    let quality: ScanQuality
    var resume: PendingScan?
    let onDone: (ScanItem) -> Void
    var body: some View { Color.black }
}
#else

struct CaptureScreen: View {
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var flow: CaptureFlow
    private let onDone: (ScanItem) -> Void

    init(library: ScanLibrary, quality: ScanQuality, resume: PendingScan? = nil, onDone: @escaping (ScanItem) -> Void) {
        _flow = StateObject(wrappedValue: CaptureFlow(library: library, quality: quality, resume: resume))
        self.onDone = onDone
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let session = flow.session {
                ObjectCaptureView(session: session).hideObjectReticle(flow.quality == .car).ignoresSafeArea()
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
            VStack(spacing: 10) {
                ProgressView("Տեսախցիկը միանում է…")
                Text("Ուղղիր առարկային ու հեռախոսը դանդաղ շարժիր").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(20)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
        case .aiming:
            if flow.quality == .car {
                message("Կանգնիր դետալից 30-50 սմ հեռու")
                mainButton("Սկսել սկանը", icon: "camera.aperture", action: flow.startShooting)
            } else {
                message("Առարկան պահիր կենտրոնում")
                mainButton("Ընտրել առարկան", icon: "viewfinder", action: flow.selectObject)
            }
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
            message(passAdvice)
            HStack {
                if flow.canFinish {
                    sideButton("Ավարտել", icon: "checkmark", action: flow.finishShooting)
                }
                Button(action: flow.shoot) {
                    Image(systemName: "camera.fill").font(.title2).padding(8)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.circle)
                .disabled(!flow.canShoot).accessibilityLabel("Նկարել հիմա")
            }
        }
    }

    /// The low pass is what gives a clean bottom edge.
    private var passAdvice: String {
        switch flow.quality {
        case .car: carAdvice
        case .fast: fastAdvice
        case .best: bestAdvice
        }
    }

    /// Slow rows at different heights, so that every spot is seen from several sides.
    private var carAdvice: String {
        switch flow.photoCount {
        case ..<15: "Դանդաղ գնա ձախից աջ, դետալին զուգահեռ"
        case ..<35: "Իջիր ցածր ու հետ արի, տակը թեքությամբ նկարիր"
        case ..<60: "Բարձրացիր ու անցիր վերևի շարքով"
        default: "Լավ է։ Եզրերն ու բարդ տեղերը մոտիկից ավելացրու, հետո ավարտիր"
        }
    }

    /// One lap in a wave: straight, low, high.
    private var fastAdvice: String {
        if flow.isLapDone { return "Մի քիչ էլ. \(flow.photoCount)/\(CaptureFlow.fastPhotos) նկար" }
        return switch flow.photoCount {
        case ..<14: "Պտտվիր շուրջը, կանգնել պետք չէ"
        case ..<28: "Շարունակիր՝ հեռախոսը ցածր պահելով"
        default: "Շարունակիր՝ հեռախոսը վերևից պահելով"
        }
    }

    private var bestAdvice: String {
        switch flow.pass {
        case 1: "Պտտվիր շուրջը, կանգնել պետք չէ"
        case 2: "Հեռախոսը իջեցրու ցածր, որ տակի եզրը երևա"
        default: "Հիմա բարձրացրու ու նկարիր վերևից"
        }
    }

    private var passMenu: some View {
        VStack(spacing: 10) {
            Text("\(flow.pass)-րդ շրջանը պատրաստ է").font(.headline)
            Text(nextPassText).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if flow.pass < 3 {
                mainButton("Հաջորդ շրջանը", icon: "arrow.triangle.2.circlepath", action: flow.anotherPass)
                if flow.canFlip { flipButton }
                sideButton("Ավարտել և սարքել 3D", icon: "cube", action: flow.finishShooting)
            } else {
                mainButton("Սարքել 3D", icon: "cube", action: flow.finishShooting)
                if flow.canFlip { flipButton }
            }
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
    }

    private var flipButton: some View {
        sideButton("Շրջել և սկանել տակը", icon: "arrow.up.arrow.down", action: flow.flipped)
    }

    private var nextPassText: String {
        switch flow.pass {
        case 1: "Հաջորդը՝ ցածրից, սեղանի մակարդակին մոտ։ Դրանով տակի եզրը մաքուր կստացվի։"
        case 2: "Հաջորդը՝ վերևից, մոտ 45° անկյան տակ։"
        default: "Բոլոր կողմերը կան։ Կարող ես սարքել մոդելը։"
        }
    }

    private func building(_ fraction: Double) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "cube.transparent").font(.system(size: 56))
            Text("Սարքում եմ 3D մոդելը").font(.headline)
            ProgressView(value: min(max(fraction, 0), 1))
            HStack {
                Text("\(Int(fraction * 100))%")
                if let time = flow.remaining, time > 1 {
                    Text("մնաց մոտ \(Duration.seconds(time.rounded()).formatted(.time(pattern: .minuteSecond)))")
                        .foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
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
            if flow.canRetryCamera {
                mainButton("Նորից միացնել տեսախցիկը", icon: "arrow.clockwise", action: flow.retryCamera)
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
#endif
