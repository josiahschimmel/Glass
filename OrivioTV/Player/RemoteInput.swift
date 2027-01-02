import UIKit
import SwiftUI
import GameController

/// Window-level remote catchers (§7.8 layer 5). Menu and ⏯ always go through
/// here so they can't be lost; Select/arrows are captured only on bare video,
/// the bar and in scrub mode (elsewhere real buttons need them). The touch
/// surface is read two ways: pan translation (swipes, scrub) and the
/// GameController's absolute dpad position (edge clicks, the jog wheel ring).
final class RemoteInputView: UIView, UIGestureRecognizerDelegate {
    var onPress: ((RemotePress) -> Void)?
    var onSwipe: ((CGFloat, CGFloat) -> Void)?
    var onPanDelta: ((CGFloat) -> Void)?
    var onLightTap: (() -> Void)?
    var onWheel: ((Double) -> Void)?
    var onWheelEnd: (() -> Void)?
    var isScrubbing: () -> Bool = { false }

    // Remember where the click began. If tvOS already moved focus, the sheet
    // ignores the click instead of stepping twice.
    var infoFocus: (() -> PlayerFocus?)?
    var onInfoArrow: ((PlayerFocus, Edge) -> Void)?
    private var pressOrigin: PlayerFocus?
    private var swipeOrigin: PlayerFocus?
    var capturesInfoArrows = false { didSet { updateArrows() } }

    private func updateArrows() {
        for (index, recognizer) in arrowRecognizers.enumerated() {
            // The first two recognizers are Left and Right. Vertical moves stay native.
            recognizer.isEnabled = capturesArrows || (capturesInfoArrows && index < 2)
        }
    }

    var capturesSelect = true { didSet { selectTap.isEnabled = capturesSelect } }
    var capturesArrows = true {
        didSet {
            updateArrows()
            if capturesArrows != oldValue { PlayerProbe.event("input", "view \(instance) arrows \(capturesArrows ? "captured" : "released")") }
        }
    }
    /// Tells this catcher apart from any other attached to the window (diagnostics).
    private let instance = String(UUID().uuidString.prefix(4))
    private var focusFailObserver: NSObjectProtocol?

    private let selectTap = UITapGestureRecognizer()
    private let playPauseTap = UITapGestureRecognizer()
    private let menuTap = UITapGestureRecognizer()
    private var arrowRecognizers: [UITapGestureRecognizer] = []
    private let lightTap = UITapGestureRecognizer()
    private let pan = UIPanGestureRecognizer()
    private weak var attachedWindow: UIWindow?

    private var lastPan = CGPoint.zero
    private var lastPressAt = Date.distantPast
    private var touchStartedAt: Date?
    private var dpad = CGPoint.zero
    private var dpadAt = Date.distantPast
    private var ringSince: Date?
    private var wheelAngle: Double?
    private var gcObserver: NSObjectProtocol?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear

        selectTap.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
        selectTap.addTarget(self, action: #selector(selectPressed))
        playPauseTap.allowedPressTypes = [NSNumber(value: UIPress.PressType.playPause.rawValue)]
        playPauseTap.addTarget(self, action: #selector(playPausePressed))
        menuTap.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        menuTap.addTarget(self, action: #selector(menuPressed))
        for (type, sel) in [(UIPress.PressType.leftArrow, #selector(leftPressed)), (.rightArrow, #selector(rightPressed)),
                            (.upArrow, #selector(upPressed)), (.downArrow, #selector(downPressed))] {
            let r = UITapGestureRecognizer(target: self, action: sel)
            r.allowedPressTypes = [NSNumber(value: type.rawValue)]
            arrowRecognizers.append(r)
        }
        lightTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        lightTap.allowedPressTypes = []
        lightTap.addTarget(self, action: #selector(lightTapped))
        lightTap.cancelsTouchesInView = false
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        pan.cancelsTouchesInView = false
        pan.addTarget(self, action: #selector(panned(_:)))
        for r in [lightTap, pan] as [UIGestureRecognizer] { r.delegate = self }
        selectTap.delegate = self
        arrowRecognizers.forEach { $0.delegate = self }

        gcObserver = NotificationCenter.default.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] _ in
            self?.configureControllers()
        }
        configureControllers()
        // Diagnostics: an arrow the focus engine got but could not act on.
        focusFailObserver = NotificationCenter.default.addObserver(forName: UIFocusSystem.movementDidFailNotification,
                                                                   object: nil, queue: .main) { note in
            let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
            let from = context?.previouslyFocusedItem.map { String(describing: type(of: $0)) } ?? "-"
            PlayerProbe.event("input", "focus move failed heading=\(context?.focusHeading.rawValue ?? 0) from=\(from)")
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let gcObserver { NotificationCenter.default.removeObserver(gcObserver) }
        if let focusFailObserver { NotificationCenter.default.removeObserver(focusFailObserver) }
    }

    private var all: [UIGestureRecognizer] { [selectTap, playPauseTap, menuTap, lightTap, pan] + arrowRecognizers }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        detach()
        guard let w = window else { return }
        all.forEach { w.addGestureRecognizer($0) }
        attachedWindow = w
    }

    func detach() {
        guard let w = attachedWindow else { return }
        all.forEach { w.removeGestureRecognizer($0) }
        attachedWindow = nil
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // MARK: GameController (absolute touch position)

    private func configureControllers() {
        for c in GCController.controllers() {
            guard let pad = c.microGamepad else { continue }
            pad.reportsAbsoluteDpadValues = true
            pad.allowsRotation = false
            pad.dpad.valueChangedHandler = { [weak self] _, x, y in
                self?.dpadChanged(CGPoint(x: CGFloat(x), y: CGFloat(y)))
            }
        }
    }

    private func dpadChanged(_ p: CGPoint) {
        let touching = p != .zero
        dpad = p
        dpadAt = Date()
        if touching, touchStartedAt == nil { touchStartedAt = Date() }
        if !touching { touchStartedAt = nil }
        guard isScrubbing() else { ringSince = nil; wheelAngle = nil; return }
        // Rest on the outer ring (> 0.72 radius) for 0.15 s → fine-tune wheel.
        let r = hypot(p.x, p.y)
        if touching, r > 0.72 {
            if ringSince == nil { ringSince = Date() }
            if let since = ringSince, Date().timeIntervalSince(since) > 0.15 {
                let angle = atan2(Double(p.y), Double(p.x))
                if let last = wheelAngle {
                    var d = angle - last
                    if d > .pi { d -= 2 * .pi }
                    if d < -.pi { d += 2 * .pi }
                    // Clockwise (negative atan2 delta) moves forward.
                    onWheel?(-d)
                }
                wheelAngle = angle
            }
        } else {
            if wheelAngle != nil { onWheelEnd?() }
            ringSince = nil
            wheelAngle = nil
        }
    }

    // MARK: Presses

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === pan { swipeOrigin = capturesInfoArrows ? infoFocus?() : nil }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
        if capturesInfoArrows, press.type == .leftArrow || press.type == .rightArrow {
            pressOrigin = infoFocus?()
        }
        return true
    }

    @objc private func selectPressed() {
        lastPressAt = Date()
        // A click on the clickpad's edge (1st-gen remote) reports as Select; read where the finger was.
        if Date().timeIntervalSince(dpadAt) < 0.4 {
            if dpad.x < -0.6 { onPress?(.edge(.leading)); return }
            if dpad.x > 0.6 { onPress?(.edge(.trailing)); return }
            if dpad.y > 0.6 { onPress?(.edge(.top)); return }
            if dpad.y < -0.6 { onPress?(.edge(.bottom)); return }
        }
        onPress?(.select)
    }

    @objc private func playPausePressed() { lastPressAt = Date(); onPress?(.playPause(source: "window")) }
    @objc private func menuPressed() { lastPressAt = Date(); onPress?(.menu) }
    @objc private func leftPressed() { arrow(.leading) }
    @objc private func rightPressed() { arrow(.trailing) }
    @objc private func upPressed() { arrow(.top) }
    @objc private func downPressed() { arrow(.bottom) }

    private func arrow(_ edge: Edge) {
        lastPressAt = Date()
        // A catcher left on the window by an earlier player shows up here as a second view id.
        PlayerProbe.event("input", "view \(instance) caught \(edge) window=\(window != nil)")
        if capturesInfoArrows {
            if let origin = pressOrigin ?? infoFocus?() { onInfoArrow?(origin, edge) }
            pressOrigin = nil
            return
        }
        onPress?(.edge(edge))
    }

    /// Touch < 0.6 s, no click, no swipe.
    @objc private func lightTapped() {
        guard Date().timeIntervalSince(lastPressAt) > 0.35 else { return }
        if let start = touchStartedAt, Date().timeIntervalSince(start) > 0.6 { return }
        onLightTap?()
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        switch g.state {
        case .began:
            lastPan = .zero
        case .changed:
            if isScrubbing(), wheelAngle == nil {
                onPanDelta?(t.x - lastPan.x)
            }
            lastPan = t
        case .ended:
            if capturesInfoArrows, let origin = swipeOrigin, abs(t.x) > 80, abs(t.x) > abs(t.y) * 2 {
                onInfoArrow?(origin, t.x < 0 ? .leading : .trailing)
            } else if !isScrubbing() {
                onSwipe?(t.x, t.y)
            }
            swipeOrigin = nil
            lastPan = .zero
        default:
            lastPan = .zero
        }
    }
}

struct RemoteInputLayer: UIViewRepresentable {
    @ObservedObject var vm: PlayerViewModel
    let focus: FocusState<PlayerFocus?>.Binding

    func makeUIView(context: Context) -> RemoteInputView {
        let v = RemoteInputView()
        v.onPress = { [weak vm] p in vm?.handle(p) }
        v.onSwipe = { [weak vm] dx, dy in vm?.handleSwipe(dx: dx, dy: dy) }
        v.onPanDelta = { [weak vm] dx in vm?.scrubPan(dx: dx) }
        v.onLightTap = { [weak vm] in vm?.handleLightTap() }
        v.onWheel = { [weak vm] a in vm?.scrubWheel(angleDelta: a) }
        v.onWheelEnd = { [weak vm] in vm?.endWheel() }
        v.isScrubbing = { [weak vm] in vm?.scrub != nil }
        return v
    }

    func updateUIView(_ v: RemoteInputView, context: Context) {
        v.infoFocus = { [focus] in focus.wrappedValue }
        v.onInfoArrow = { [weak vm] origin, edge in vm?.infoArrow.send((origin, edge)) }
        v.capturesInfoArrows = vm.overlay == .info && !vm.infoPickerOpen
        v.capturesSelect = vm.capturesSelect
        v.capturesArrows = vm.capturesArrows
    }

    static func dismantleUIView(_ v: RemoteInputView, coordinator: ()) {
        v.detach()
    }
}
