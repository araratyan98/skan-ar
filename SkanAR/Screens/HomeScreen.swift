import QuickLookThumbnailing
import SwiftUI

struct HomeScreen: View {
    private enum Tool: Identifiable {
        case object(ScanQuality)
        case resume(PendingScan)
        case room
        case space
        case survey
        case outline
        case ruler
        case tour
        case walk

        var id: String {
            switch self {
            case .object: "object"
            case .resume(let scan): scan.id.uuidString
            case .room: "room"
            case .space: "space"
            case .survey: "survey"
            case .outline: "outline"
            case .ruler: "ruler"
            case .tour: "tour"
            case .walk: "walk"
            }
        }
    }

    private enum Place: Hashable {
        case scan(UUID)
        case plan(UUID)
        case space(UUID)
        case tour(UUID)
        case walk(UUID)
    }

    @EnvironmentObject private var store: ScanStore
    @State private var path: [Place] = []
    @State private var tool: Tool?
    @State private var choosingQuality = false
    @State private var preparingCar = false
    @State private var choosingRoom = false
    @State private var choosingHand = false
    @State private var calibrating = false
    @State private var preparingTour = false

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 14)]

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    menu
                    ForEach(store.pending) { scan in pendingRow(scan) }
                    if !store.walks.isEmpty { section("Քայլելու սիմուլյատորներ") { walks } }
                    if !store.tours.isEmpty { section("3D տուրեր") { tours } }
                    if !store.plans.isEmpty || !store.spaces.isEmpty { section("Հատակագծեր") { plans } }
                    if !store.items.isEmpty { section("3D առարկաներ") { scans } }
                }
                .padding()
            }
            .navigationTitle("Ի՞նչ ենք անում")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Հեռախոսի ճշտում", systemImage: "scope") { calibrating = true }
                }
            }
            .navigationDestination(for: Place.self, destination: destination)
        }
        .sheet(isPresented: $choosingQuality) {
            QualitySheet { quality in
                choosingQuality = false
                open(.object(quality))
            }
        }
        .sheet(isPresented: $choosingRoom) {
            RoomSheet { isTrue in
                choosingRoom = false
                open(isTrue ? .space : .room)
            }
        }
        .sheet(isPresented: $choosingHand) {
            HandSheet { turning in
                choosingHand = false
                open(turning ? .survey : .outline)
            }
        }
        .sheet(isPresented: $preparingTour) {
            VirtualSheet { walking in
                preparingTour = false
                open(walking ? .walk : .tour)
            }
        }
        .sheet(isPresented: $calibrating) { CalibrationSheet() }
        .sheet(isPresented: $preparingCar) {
            CarSheet {
                preparingCar = false
                open(.object(.car))
            }
        }
        .fullScreenCover(item: $tool, content: screen)
        .alert("Սխալ", isPresented: errorShown) {
            Button("Լավ", role: .cancel) {}
        } message: {
            Text(store.errorText ?? "")
        }
    }

    /// The sheet has to be gone before the full-screen camera can open.
    private func open(_ next: Tool) {
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            tool = next
        }
    }

    // MARK: Menu

    private var menu: some View {
        VStack(spacing: 14) {
            MenuCard(title: "Տան սկան", detail: "Դատարկ տունը՝ ինչպես կա. պատ, հեծան, խորշ, բացվածք",
                     icon: "square.split.bottomrightquarter", colours: [Color(red: 0.1, green: 0.36, blue: 0.62), Color(red: 0.06, green: 0.2, blue: 0.42)],
                     isLarge: true) { choosingRoom = true }
                .disabled(!RoomScanScreen.isSupported || !SpaceScanScreen.isSupported)
            MenuCard(title: "Ձեռքով չափագրում", detail: "Լազերի պես. կանգնիր մեջտեղում, պտտվիր, պատերը կչափվեն",
                     icon: "scope", colours: [Color(red: 0.1, green: 0.42, blue: 0.34), Color(red: 0.05, green: 0.26, blue: 0.24)],
                     isLarge: true) { choosingHand = true }
                .disabled(!SpaceScanScreen.isSupported)
            MenuCard(title: "Սիմուլյատոր", detail: "Քայլիր տնով ու նկարիր, հետո քայլիր դրա մեջ հեռախոսով կամ կայքում",
                     icon: "figure.walk.motion", colours: [Color(red: 0.72, green: 0.3, blue: 0.02), Color(red: 0.44, green: 0.14, blue: 0.04)],
                     isLarge: true) { preparingTour = true }
                .disabled(!TourScanScreen.isSupported)
            HStack(spacing: 14) {
                MenuCard(title: "Առարկա", detail: "3D սկան՝ իրական չափով",
                         icon: "cube.transparent", colours: [Color(red: 0.86, green: 0.33, blue: 0.06), Color(red: 0.62, green: 0.14, blue: 0.1)]) { choosingQuality = true }
                    .disabled(!CaptureFlow.isSupported)
                MenuCard(title: "Մեքենա", detail: "Թյունինգ՝ մմ-ով, CAD",
                         icon: "car.side", colours: [Color(red: 0.24, green: 0.27, blue: 0.32), Color(red: 0.1, green: 0.11, blue: 0.14)]) { preparingCar = true }
                    .disabled(!CaptureFlow.isSupported)
                MenuCard(title: "Քանոն", detail: "Արագ չափել",
                         icon: "ruler", colours: [Color(red: 0.36, green: 0.27, blue: 0.56), Color(red: 0.22, green: 0.15, blue: 0.38)]) { tool = .ruler }
            }
        }
    }

    @ViewBuilder private func screen(_ tool: Tool) -> some View {
        switch tool {
        case .object(let quality):
            CaptureScreen(library: store.library, quality: quality) { path = [.scan($0.id)] }
        case .resume(let scan):
            CaptureScreen(library: store.library, quality: store.library.isArea(scan.id) ? .car : .best, resume: scan) { path = [.scan($0.id)] }
        case .room:
            RoomScanScreen(onDone: open)
        case .space:
            SpaceScanScreen { space, dots in
                store.save(space, dots: dots)
                path = [.space(space.id)]
            }
        case .survey:
            SurveyScreen(onDone: open)
        case .outline:
            MeasureScreen(mode: .outline, onDone: open)
        case .ruler:
            MeasureScreen(mode: .ruler) { _ in }
        case .walk:
            WalkScanScreen(library: store.library) { walk in
                store.reload()
                path = [.walk(walk.id)]
            }
        case .tour:
            TourScanScreen(library: store.library) { tour in
                store.reload()
                path = [.tour(tour.id)]
            }
        }
    }

    private func open(_ plan: FloorPlan) {
        store.save(plan)
        path = [.plan(plan.id)]
    }

    @ViewBuilder private func destination(_ place: Place) -> some View {
        switch place {
        case .scan(let id):
            if let item = store.items.first(where: { $0.id == id }) { DetailScreen(item: item) }
        case .plan(let id):
            if let plan = store.plans.first(where: { $0.id == id }) { PlanScreen(plan: plan) }
        case .space(let id):
            if let space = store.spaces.first(where: { $0.id == id }) {
                SpaceScreen(space: space, dots: store.library.dots(of: id))
            }
        case .walk(let id):
            if let walk = store.walks.first(where: { $0.id == id }) { WalkScreen(walk: walk) }
        case .tour(let id):
            if let tour = store.tours.first(where: { $0.id == id }) { TourScreen(tour: tour) }
        }
    }

    private var walks: some View {
        LazyVGrid(columns: columns, spacing: 14) {
            ForEach(store.walks) { walk in
                NavigationLink(value: Place.walk(walk.id)) {
                    card(walk.name, detail: walk.isReady ? String(format: "%.0f մ ճանապարհ", walk.length) : "Դեռ պատրաստ չէ") {
                        TourThumbnail(url: store.library.walkPicture(walk.id))
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var tours: some View {
        LazyVGrid(columns: columns, spacing: 14) {
            ForEach(store.tours) { tour in
                NavigationLink(value: Place.tour(tour.id)) {
                    card(tour.name, detail: "\(tour.points.count) կետ") {
                        TourThumbnail(url: tour.first.map { store.library.tourPicture($0.id, in: tour.id) })
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var errorShown: Binding<Bool> {
        Binding(get: { store.errorText != nil }, set: { if !$0 { store.errorText = nil } })
    }

    // MARK: Saved work

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.bold()).padding(.top, 10)
            content()
        }
    }

    private var plans: some View {
        LazyVGrid(columns: columns, spacing: 14) {
            ForEach(store.spaces) { space in
                let plan = space.plan(at: 1.2)
                NavigationLink(value: Place.space(space.id)) {
                    card(space.name, detail: plan.area.map { String(format: "%.2f մ², իրական", $0) } ?? "") {
                        PlanThumbnail(plan: plan)
                    }
                }
                .buttonStyle(.plain)
            }
            ForEach(store.plans) { plan in
                NavigationLink(value: Place.plan(plan.id)) {
                    card(plan.name, detail: plan.area.map { String(format: "%.2f մ²", $0) } ?? "Բաց գիծ") {
                        PlanThumbnail(plan: plan)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var scans: some View {
        LazyVGrid(columns: columns, spacing: 14) {
            ForEach(store.items) { item in
                NavigationLink(value: Place.scan(item.id)) {
                    card(item.name, detail: item.realSize?.label ?? " ") {
                        Thumbnail(url: store.library.modelURL(item.id))
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func card(_ name: String, detail: String, @ViewBuilder picture: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            picture()
                .aspectRatio(1, contentMode: .fit)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
            Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func pendingRow(_ scan: PendingScan) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text("Անավարտ սկան").font(.headline)
                Text("\(scan.photoCount) նկար").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Սարքել 3D") { tool = .resume(scan) }.buttonStyle(.borderedProminent)
            Button(role: .destructive) { store.discard(scan) } label: { Image(systemName: "trash") }
                .buttonStyle(.bordered).accessibilityLabel("Ջնջել նկարները")
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct MenuCard: View {
    let title: String
    let detail: String
    let icon: String
    let colours: [Color]
    var isLarge = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: icon).font(.system(size: isLarge ? 34 : 26, weight: .medium))
                Spacer(minLength: isLarge ? 10 : 12)
                Text(title).font(isLarge ? .title2.bold() : .headline)
                Text(isEnabled ? detail : "Պետք է LiDAR-ով iPhone Pro").font(isLarge ? .subheadline : .caption).opacity(0.85)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: isLarge ? 100 : 96, maxHeight: isLarge ? nil : .infinity, alignment: .leading)
            .padding(18)
            .foregroundStyle(.white)
            .background(LinearGradient(colors: colours, startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 24))
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.5)
    }
}

struct QualitySheet: View {
    let onPick: (ScanQuality) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ինչպե՞ս սկանավորենք").font(.title2.bold())
            option("Արագ", "1 շրջան՝ ուղիղ, ցածրից, վերևից, ու միանգամից 3D", "hare", .fast)
            option("Որակյալ", "3 շրջան՝ մեջտեղից, ցածրից, վերևից", "sparkles", .best)
            VStack(alignment: .leading, spacing: 6) {
                Text("Որ լավ ստացվի").font(.headline)
                Label("Փայլուն սեղանին թերթ կամ գործվածք փռիր", systemImage: "newspaper")
                Label("Լույսը փափուկ լինի, առանց փայլի", systemImage: "lightbulb")
                Label("Շուրջը ազատ տեղ թող, որ պտտվես", systemImage: "arrow.triangle.2.circlepath")
            }
            .font(.subheadline).padding(.top, 6)
            Spacer(minLength: 0)
        }
        .padding(24)
        .presentationDetents([.medium, .large])
    }

    private func option(_ title: String, _ detail: String, _ icon: String, _ quality: ScanQuality) -> some View {
        Button { onPick(quality) } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.title2).frame(width: 36).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading) {
                    Text(title).font(.headline)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding()
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
    }
}

/// Two ways to measure by hand.
struct HandSheet: View {
    /// True for turning on the spot, false for corner after corner.
    let onPick: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ձեռքով չափագրում").font(.title2.bold())
            ChoiceRow(title: "Պտտվել ու չափել", detail: "Կանգնում ես մեջտեղում և պտտվում։ Ամեն պատը ինքն է բռնվում", icon: "arrow.triangle.2.circlepath") { onPick(true) }
            ChoiceRow(title: "Անկյուն առ անկյուն", detail: "Հատակի ամեն անկյունում ինքդ ես կետ դնում", icon: "point.topleft.down.to.point.bottomright.curvepath") { onPick(false) }
            VStack(alignment: .leading, spacing: 6) {
                Text("Որ ճշգրիտ լինի").font(.headline)
                Label("Մնա նույն տեղում, միայն պտտվիր", systemImage: "figure.stand")
                Label("Լույսը միացրու, լրիվ սպիտակ պատին թերթ փակցրու", systemImage: "lightbulb")
                Label("Վերջում 2-3 պատ ստուգիր լազերով", systemImage: "checkmark.seal")
            }
            .font(.subheadline).padding(.top, 6)
            Spacer(minLength: 0)
        }
        .padding(24)
        .presentationDetents([.medium, .large])
    }
}

struct ChoiceRow: View {
    let title: String
    let detail: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.title2).frame(width: 36).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading) {
                    Text(title).font(.headline)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding()
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
    }
}

/// Two ways to get a floor plan from the camera.
struct RoomSheet: View {
    /// True for the exact measuring, false for the quick plan.
    let onPick: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ինչպե՞ս չափենք սենյակը").font(.title2.bold())
            option("Իրական չափագրում", "Ինչպես կա՝ հեծան, սյուն, խորշ, առաստաղի ամեն մակարդակ, կտրվածքներ", "square.stack.3d.up", true)
            option("Արագ հատակագիծ", "Պատեր, դռներ, պատուհաններ, կահույք։ Հեծանները չի ցույց տալիս", "hare", false)
            VStack(alignment: .leading, spacing: 6) {
                Text("Իրականի համար").font(.headline)
                Label("Դանդաղ շրջիր ամբողջ սենյակով", systemImage: "figure.walk")
                Label("Հեծանների տակն ու երկու կողմը ցույց տուր", systemImage: "arrow.up")
                Label("Հայելին ծածկիր, դուռը փակիր", systemImage: "door.left.hand.closed")
            }
            .font(.subheadline).padding(.top, 6)
            Spacer(minLength: 0)
        }
        .padding(24)
        .presentationDetents([.medium, .large])
    }

    private func option(_ title: String, _ detail: String, _ icon: String, _ isTrue: Bool) -> some View {
        Button { onPick(isTrue) } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.title2).frame(width: 36).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading) {
                    Text(title).font(.headline)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding()
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
    }
}

/// A car's shiny paint is the hardest thing to scan, so preparation decides the result.
struct CarSheet: View {
    let onStart: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Մեքենայի սկան").font(.title2.bold())
                step("1", "Փայլը վերացրու", "Փայլուն ներկը, քրոմն ու ապակին տեսախցիկը չի հասկանում։ Սփռիր լվացվող փայլատ սփրեյ կամ փակցրու ներկարարական ժապավենի կտորներ՝ 5-10 սմ իրարից, անկանոն։")
                step("2", "Նշիր չափման կետեր", "Ժապավենի վրա 3 զույգ խաչ արա և արանքները քանոնով չափիր, օրինակ՝ 500 մմ։ Դրանցով մոդելը կճշտվի, ու կերևա իրական սխալը։")
                step("3", "Ընտրիր լույսը", "Ամպամած օր կամ ամբողջական ստվեր։ Ուղիղ արև և լամպի արտացոլանք չլինի։")
                step("4", "Սկանավորիր մաս-մաս", "Մեկ սկանը՝ մինչև 1.8 մ։ Վերցրու նաև դետալի շուրջը 10-20 սմ, որ նոր մասը նստելու տեղ ունենա։")
                step("5", "Գնա դանդաղ, շարքերով", "30-50 սմ հեռվից, երեք բարձրությունից։ Կետերը ցույց են տալիս արդեն սկանավորված տեղերը։")
                Button(action: onStart) {
                    Label("Պատրաստ է, սկսել", systemImage: "camera.aperture").font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                Text("Տպելուց առաջ միշտ նախ բարակ, փոքր կտոր տպիր ու դիր մեքենայի վրա։")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(24)
        }
    }

    private func step(_ number: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text(number).font(.headline).foregroundStyle(.white).frame(width: 30, height: 30)
                .background(Color.accentColor, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

/// Bare walls without numbers, readable at a small size.
private struct PlanThumbnail: View {
    let plan: FloorPlan

    var body: some View {
        Canvas { context, size in
            let bounds = PlanDrawing.bounds(of: plan)
            let area = CGRect(origin: .zero, size: size).insetBy(dx: 22, dy: 22)
            let scale = min(area.width / max(bounds.width, 0.5), area.height / max(bounds.height, 0.5))
            var path = Path()
            for wall in plan.walls {
                for (index, corner) in [wall.start, wall.end].enumerated() {
                    let point = CGPoint(x: area.midX + (plan.corners[corner].x - bounds.midX) * scale,
                                        y: area.midY + (plan.corners[corner].y - bounds.midY) * scale)
                    if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
            }
            context.stroke(path, with: .color(.primary), style: StrokeStyle(lineWidth: 4, lineCap: .square))
        }
    }
}

private struct Thumbnail: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().padding(8)
            } else {
                Image(systemName: "cube").font(.largeTitle).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) {
            let request = QLThumbnailGenerator.Request(
                fileAt: url, size: CGSize(width: 220, height: 220), scale: 3,
                representationTypes: .thumbnail)
            image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).uiImage
        }
    }
}
