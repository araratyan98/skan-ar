import Foundation

/// Camera that circles a model: one finger turns, two fingers move, a pinch zooms.
/// Up stays up, so the model never tips over.
struct OrbitCamera: Equatable {
    static let pitchRange: ClosedRange<Float> = -1.45...1.52

    /// Radius of a ball around the whole model.
    let radius: Float
    private let homeYaw: Float
    private let homePitch: Float

    private(set) var yaw: Float
    private(set) var pitch: Float
    private(set) var target = SIMD3<Float>(repeating: 0)
    /// 1 = the whole model fits; 2 = twice as close.
    private(set) var zoom: Float = 1

    init(radius: Float, yaw: Float, pitch: Float) {
        self.radius = max(radius, 0.001)
        homeYaw = yaw
        homePitch = pitch
        self.yaw = yaw
        self.pitch = pitch
    }

    var isHome: Bool { zoom == 1 && target == SIMD3(repeating: 0) && yaw == homeYaw && pitch == homePitch }

    /// Distance at which the ball fits a view with this vertical field of view.
    func distance(fieldOfView: Float, aspect: Float) -> Float {
        let half = tan(fieldOfView / 2)
        let narrow = atan(half * min(aspect, 1))
        return radius * 1.05 / sin(narrow) / zoom
    }

    /// Direction from the target to the camera.
    var back: SIMD3<Float> { SIMD3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch)) }
    var right: SIMD3<Float> { SIMD3(cos(yaw), 0, -sin(yaw)) }
    var up: SIMD3<Float> { SIMD3(-sin(yaw) * sin(pitch), cos(pitch), -cos(yaw) * sin(pitch)) }

    /// `dx`, `dy` are finger movement as a share of the view's shorter side.
    mutating func rotate(dx: Float, dy: Float) {
        yaw = (yaw - dx * .pi * 1.2).truncatingRemainder(dividingBy: 2 * .pi)
        pitch = min(max(pitch + dy * .pi * 0.9, Self.pitchRange.lowerBound), Self.pitchRange.upperBound)
    }

    /// Finger movement as a share of the view's height; the model stays under the fingers.
    mutating func move(dx: Float, dy: Float, fieldOfView: Float, aspect: Float) {
        let height = 2 * tan(fieldOfView / 2) * distance(fieldOfView: fieldOfView, aspect: aspect)
        target += (up * dy - right * dx) * height
        let away = (target * target).sum().squareRoot()
        if away > radius * 1.2 { target *= radius * 1.2 / away }
    }

    mutating func magnify(_ factor: Float) {
        guard factor.isFinite, factor > 0 else { return }
        zoom = min(max(zoom * factor, 0.5), 12)
    }

    mutating func goHome() { self = OrbitCamera(radius: radius, yaw: homeYaw, pitch: homePitch) }
}

/// Position of a flat drawing under the fingers.
struct SheetPosition: Equatable {
    var zoom: Double = 1
    /// How far the middle of the drawing is from the middle of the view.
    var x: Double = 0
    var y: Double = 0

    var isHome: Bool { self == SheetPosition() }

    mutating func move(dx: Double, dy: Double) {
        x += dx
        y += dy
    }

    /// Zooms so that the spot between the fingers stays between the fingers.
    /// `focusX`, `focusY` are measured from the middle of the view.
    mutating func magnify(_ factor: Double, focusX: Double, focusY: Double) {
        guard factor.isFinite, factor > 0 else { return }
        let next = min(max(zoom * factor, 0.7), 10)
        let real = next / zoom
        x = focusX - (focusX - x) * real
        y = focusY - (focusY - y) * real
        zoom = next
    }

    /// Part of the drawing always stays on the screen.
    mutating func keepVisible(width: Double, height: Double) {
        let reachX = width / 2 * max(zoom, 1), reachY = height / 2 * max(zoom, 1)
        x = min(max(x, -reachX), reachX)
        y = min(max(y, -reachY), reachY)
    }
}
