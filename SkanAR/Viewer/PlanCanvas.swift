import SwiftUI

/// Floor plan drawing: one or two fingers move it, a pinch zooms where the fingers are,
/// a double tap zooms in or shows everything, a tap on a wall opens its measurements.
struct PlanCanvas: UIViewRepresentable {
    let plan: FloorPlan
    let selected: UUID?
    var dots: [PlanPoint] = []
    var showsAngles = true
    var showsArea = true
    var weak: Set<UUID> = []
    var cuts: [PlanDrawing.CutMark] = []
    var showsDiagonals = false
    var wallNumbers = false
    let onTap: (UUID) -> Void

    func makeUIView(context: Context) -> PlanSheetView { PlanSheetView(frame: .zero) }

    func updateUIView(_ view: PlanSheetView, context: Context) {
        view.plan = plan
        view.selected = selected
        view.dots = dots
        view.showsAngles = showsAngles
        view.showsArea = showsArea
        view.weak = weak
        view.cuts = cuts
        view.showsDiagonals = showsDiagonals || wallNumbers
        view.wallNumbers = wallNumbers
        view.onTap = onTap
        view.setNeedsDisplay()
    }
}

final class PlanSheetView: UIView, UIGestureRecognizerDelegate {
    var plan: FloorPlan?
    var selected: UUID?
    var dots: [PlanPoint] = []
    var showsAngles = true
    var showsArea = true
    var weak: Set<UUID> = []
    var cuts: [PlanDrawing.CutMark] = []
    var showsDiagonals = false
    var wallNumbers = false
    var onTap: ((UUID) -> Void)?
    private var position = SheetPosition()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentMode = .redraw
        backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.07, alpha: 1) : .white }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        let twice = UITapGestureRecognizer(target: self, action: #selector(tappedTwice(_:)))
        twice.numberOfTapsRequired = 2
        let once = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        once.require(toFail: twice)
        for gesture in [pan, pinch, twice, once] {
            gesture.delegate = self
            addGestureRecognizer(gesture)
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: PlanSheetView, _: UITraitCollection) in
            view.setNeedsDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used from a storyboard") }

    private var drawing: PlanDrawing? {
        guard let plan, bounds.width > 120, bounds.height > 120 else { return nil }
        let area = bounds.insetBy(dx: 52, dy: 52)
        let fitting = PlanDrawing(plan: plan, area: area).scale
        var result = PlanDrawing(
            plan: plan, area: area.offsetBy(dx: position.x, dy: position.y), scale: fitting * position.zoom,
            selected: selected, dark: traitCollection.userInterfaceStyle == .dark)
        result.textScale = 1.3
        result.dots = dots
        result.showsAngles = showsAngles
        result.showsArea = showsArea
        result.weak = weak
        result.cuts = cuts
        result.showsDiagonals = showsDiagonals
        result.wallNumbers = wallNumbers
        return result
    }

    override func draw(_ rect: CGRect) { drawing?.draw() }

    func gestureRecognizer(
        _ first: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith second: UIGestureRecognizer
    ) -> Bool {
        first is UIPinchGestureRecognizer || second is UIPinchGestureRecognizer
    }

    private func settle() {
        position.keepVisible(width: bounds.width, height: bounds.height)
        setNeedsDisplay()
    }

    private func zoom(by factor: CGFloat, at point: CGPoint) {
        position.magnify(factor, focusX: point.x - bounds.midX, focusY: point.y - bounds.midY)
        settle()
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        let step = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        position.move(dx: step.x, dy: step.y)
        settle()
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        guard gesture.state == .changed else { return }
        zoom(by: gesture.scale, at: gesture.location(in: self))
        gesture.scale = 1
    }

    @objc private func tappedTwice(_ gesture: UITapGestureRecognizer) {
        if position.isHome {
            zoom(by: 2.5, at: gesture.location(in: self))
        } else {
            position = SheetPosition()
            setNeedsDisplay()
        }
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        if let wall = drawing?.wall(at: gesture.location(in: self)) { onTap?(wall) }
    }
}
