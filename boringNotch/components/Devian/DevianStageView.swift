//
//  DevianStageView.swift
//  boringNotch
//
//  Devian on screen. Each action is turned into keyframe tracks up front
//  (DevianChoreography) and handed to Core Animation, which plays the sprite
//  frames, walking, turns, hops, glyphs and props in the render server. The
//  app itself only wakes once per action (every few seconds) to pick the next
//  one, instead of re-rendering SwiftUI 12-24 times a second.
//

import AppKit
import QuartzCore
import SwiftUI

/// What the app tells the stage.
struct DevianLive: Equatable {
    var isHovering = false
    var isMusicPlaying = false
    var isCharging = false
    var isUserAway = false
    var isPaused = false
    var celebrationID = 0
}

enum DevianStageLayout: Equatable {
    /// The closed notch: ears of `earWidth` either side of a `gap`-wide notch.
    case closedNotch(earWidth: CGFloat, gap: CGFloat)
    /// The open notch's header strip, notch beyond the right edge.
    case openHeader
}

@MainActor
final class DevianStageView: NSView {
    private var stageLayout: DevianStageLayout = .openHeader
    private var spriteHeight: CGFloat = 26
    private var live = DevianLive()
    private var isConfigured = false

    // Layer tree: stage (masked by the notch) › mover (x) › facing (flip) ›
    // body (tilt, squash, hop) › sprite + prop. Glyphs float on their own layer.
    private let stage = CALayer()
    private let mover = CALayer()
    private let facingLayer = CALayer()
    private let bodyLayer = CALayer()
    private let sprite = CALayer()
    private let propLayer = CALayer()
    private let glyphHost = CALayer()
    private let notchMask = CAShapeLayer()

    private var geometry: DevianStageGeometry?
    private var state: DevianState?
    private var current: DevianPerformance?
    private var director = DevianDirector(seed: UInt64.random(in: 1...UInt64.max))
    private var random = DevianRandom(seed: UInt64.random(in: 1...UInt64.max))
    private var nextAction: Timer?
    private var isRunning = false
    private var pokes: [Date] = []

    /// Stages on screen, for the verification capture.
    static let onScreen = NSHashTable<DevianStageView>.weakObjects()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        guard let root = layer else { return }
        root.masksToBounds = false
        root.addSublayer(stage)
        stage.mask = notchMask
        stage.addSublayer(mover)
        stage.addSublayer(glyphHost)
        mover.addSublayer(facingLayer)
        facingLayer.addSublayer(bodyLayer)
        bodyLayer.addSublayer(sprite)
        bodyLayer.addSublayer(propLayer)
        mover.anchorPoint = CGPoint(x: 0.5, y: 0)
        bodyLayer.anchorPoint = CGPoint(x: 0.5, y: 0)
        sprite.contentsGravity = .resizeAspect
        propLayer.contentsGravity = .resizeAspect
        propLayer.opacity = 0
    }

    // MARK: Input from SwiftUI

    func configure(layout: DevianStageLayout, spriteHeight: CGFloat, live newLive: DevianLive) {
        let layoutChanged = layout != stageLayout || abs(spriteHeight - self.spriteHeight) > 0.5
        let old = live
        stageLayout = layout
        self.spriteHeight = spriteHeight
        live = newLive
        guard isConfigured, !layoutChanged else {
            isConfigured = true
            needsLayout = true
            return
        }
        react(from: old, to: newLive)
    }

    private func react(from old: DevianLive, to new: DevianLive) {
        if new.isPaused != old.isPaused {
            new.isPaused ? pause() : resume()
            return
        }
        guard !new.isPaused else { return }
        if new.celebrationID != old.celebrationID {
            interrupt(with: .act(.celebrate))
        } else if new.isHovering && !old.isHovering {
            interrupt(with: (state?.isAsleep ?? false) ? .act(.wake) : .act(.greet))
        } else if new.isMusicPlaying && !old.isMusicPlaying, case .openHeader = stageLayout {
            interrupt(with: .act(.dance))
        } else if !new.isUserAway && old.isUserAway, presentState()?.isAsleep == true {
            interrupt(with: .act(.wake))
        }
    }

    func stop() {
        isRunning = false
        nextAction?.invalidate()
        nextAction = nil
        freeze()
    }

    // MARK: Lifecycle

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            Self.onScreen.remove(self)
            stop()
        } else {
            Self.onScreen.add(self)
            restart()
        }
    }

    /// Devian as he looks right now, mid-animation (the presentation tree).
    func captureLiveFrame() -> NSBitmapImageRep? {
        let scale = scale
        let width = Int(bounds.width * scale), height = Int(bounds.height * scale)
        guard width > 0, height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext
        else { return nil }
        context.setFillColor(NSColor.black.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        (stage.presentation() ?? stage).render(in: context)
        return rep
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        restart()
    }

    override func layout() {
        super.layout()
        let height = spriteHeight
        withoutAnimation {
            stage.frame = bounds
            glyphHost.frame = bounds
            notchMask.frame = bounds
            mover.bounds = CGRect(x: 0, y: 0, width: height * DevianStageGeometry.aspectRatio, height: height)
            facingLayer.frame = mover.bounds
            bodyLayer.bounds = mover.bounds
            bodyLayer.position = CGPoint(x: mover.bounds.midX, y: 0)
            sprite.frame = bodyLayer.bounds
        }
        let fresh = makeGeometry()
        if fresh != geometry {
            geometry = fresh
            updateMask(fresh)
            restart()
        }
    }

    private func makeGeometry() -> DevianStageGeometry {
        switch stageLayout {
        case let .closedNotch(earWidth, gap):
            return .closedNotch(earWidth: earWidth, gap: gap, spriteHeight: spriteHeight)
        case .openHeader:
            return .openHeader(width: bounds.width, spriteHeight: spriteHeight)
        }
    }

    private var baseline: CGFloat { max(0, (bounds.height - spriteHeight) / 2) }
    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    private func updateMask(_ geometry: DevianStageGeometry) {
        let path = CGMutablePath()
        for range in geometry.visible {
            path.addRect(CGRect(x: range.lowerBound, y: -60, width: range.upperBound - range.lowerBound, height: bounds.height + 120))
        }
        withoutAnimation { notchMask.path = path }
    }

    private func restart() {
        stop()
        state = nil
        guard isConfigured, window != nil, let geometry, geometry.width > 0, bounds.height > 0 else { return }
        for layer in [sprite, propLayer] { layer.contentsScale = scale }
        isRunning = true
        state = geometry.startState
        if live.isPaused { return }
        if let requested = Self.requestedAction, geometry.kind == .closedNotch {
            perform(requested)
            return
        }
        switch geometry.kind {
        case .openHeader: perform(.walkOut)
        case .closedNotch: perform(.rest(random.range(1...2.5)))
        }
    }

    /// `--devian-act <name>` starts the closed-notch Devian on one move (cross,
    /// peek, sleep, or any act such as spin or coffee), to preview it.
    private static let requestedAction: DevianAction? = {
        let args = ProcessInfo.processInfo.arguments
        guard let flag = args.firstIndex(of: "--devian-act"), args.indices.contains(flag + 1) else { return nil }
        switch args[flag + 1] {
        case "cross": return .cross
        case "peek": return .peek
        case "sleep": return .sleep(12)
        case let name: return DevianAct(rawValue: name).map { .act($0) }
        }
    }()

    private func pause() {
        nextAction?.invalidate()
        nextAction = nil
        state = presentState() ?? state
        freeze()
    }

    private func resume() {
        guard isRunning else { return restart() }
        runNext()
    }

    // MARK: Playing actions

    private func runNext() {
        guard isRunning, !live.isPaused, let geometry, let state else { return }
        let action = director.next(after: state, on: geometry, in: situation())
        perform(action)
    }

    private func interrupt(with action: DevianAction) {
        guard isRunning, !live.isPaused else { return }
        nextAction?.invalidate()
        state = presentState() ?? state
        freeze()
        perform(action)
    }

    private func perform(_ action: DevianAction) {
        guard let geometry, let state else { return }
        let situation = situation()
        let performance = DevianChoreographer.performance(
            action, from: state, on: geometry, in: situation,
            random: &random, blinkOffset: random.range(0...60)
        )
        markMoments(for: action, in: situation)
        apply(performance)
        current = performance
        self.state = performance.end
        nextAction?.invalidate()
        let timer = Timer(timeInterval: performance.duration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.runNext() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        nextAction = timer
    }

    /// `--devian-clock HH:MM` starts Devian's day at that time (it then runs on
    /// normally) and ignores "away", to preview the routine at any hour.
    /// Inert unless passed.
    private static let isPreviewing = ProcessInfo.processInfo.arguments.contains("--devian-clock")
    private static let clockOffset: TimeInterval = {
        let args = ProcessInfo.processInfo.arguments
        guard let flag = args.firstIndex(of: "--devian-clock"), args.indices.contains(flag + 1) else { return 0 }
        let parts = args[flag + 1].split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else { return 0 }
        let now = Date()
        let calendar = Calendar.current
        guard let target = calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: now) else { return 0 }
        return target.timeIntervalSince(now)
    }()

    private func situation() -> DevianSituation {
        let day = DevianDay.at(Date().addingTimeInterval(Self.clockOffset))
        let devian = DevianController.shared
        return DevianSituation(
            day: day,
            isMusicPlaying: live.isMusicPlaying,
            isCharging: live.isCharging,
            isUserAway: live.isUserAway && !Self.isPreviewing,
            morningStretchDue: day.part == .morning && devian.isMomentDue("stretch-\(day.dayKey)"),
            iftarDue: day.isIftarTime && devian.isMomentDue("iftar-\(day.dayKey)"),
            eidGreetingDue: day.holiday != nil && devian.isMomentDue("eid-\(day.dayKey)")
        )
    }

    private func markMoments(for action: DevianAction, in situation: DevianSituation) {
        let devian = DevianController.shared
        let key = situation.day.dayKey
        if action == .act(.stretch), situation.morningStretchDue { devian.markMoment("stretch-\(key)") }
        if action == .act(.celebrate), situation.iftarDue { devian.markMoment("iftar-\(key)") }
        if action == .act(.party), situation.eidGreetingDue { devian.markMoment("eid-\(key)") }
    }

    /// Where Devian actually is mid-animation.
    private func presentState() -> DevianState? {
        guard var state else { return nil }
        if let x = mover.presentation()?.position.x { state.x = x }
        // The art faces left, so the layer is flipped when he faces right.
        if let flip = facingLayer.presentation()?.transform.m11, abs(flip) > 0.01 { state.facing = flip < 0 ? 1 : -1 }
        if let current, case .sleep = current.action { state.isAsleep = true }
        return state
    }

    /// Stop every animation where it is.
    private func freeze() {
        let x = mover.presentation()?.position.x
        let facing = facingLayer.presentation()?.transform
        withoutAnimation {
            for layer in [mover, facingLayer, bodyLayer, sprite, propLayer] { layer.removeAllAnimations() }
            glyphHost.sublayers?.forEach { $0.removeFromSuperlayer() }
            propLayer.opacity = 0
            bodyLayer.transform = CATransform3DIdentity
            if let x { mover.position.x = x }
            if let facing { facingLayer.transform = CATransform3DMakeScale(facing.m11 < 0 ? -1 : 1, 1, 1) }
        }
    }

    // MARK: Core Animation

    private func apply(_ p: DevianPerformance) {
        let begin = stage.convertTime(CACurrentMediaTime(), from: nil)
        let duration = p.duration
        let scale = scale
        withoutAnimation {
            for layer in [mover, facingLayer, bodyLayer, sprite, propLayer] { layer.removeAllAnimations() }
            glyphHost.sublayers?.forEach { $0.removeFromSuperlayer() }

            // Model values are the end state; the animations play up to it.
            mover.position = CGPoint(x: p.end.x, y: baseline)
            facingLayer.transform = CATransform3DMakeScale(-p.end.facing, 1, 1)
            bodyLayer.transform = Self.transform(p.endPose, height: spriteHeight)
            sprite.contents = p.frames.last.flatMap { DevianArt.frame($0.value, scale: scale) }
            propLayer.opacity = 0

            mover.add(Self.linear("position.x", p.x.map { ($0.time, NSNumber(value: Double($0.value))) }, duration, begin), forKey: "x")
            facingLayer.add(Self.linear("transform.scale.x", p.facing.map { ($0.time, NSNumber(value: Double(-$0.value))) }, duration, begin), forKey: "facing")
            let height = spriteHeight
            bodyLayer.add(Self.linear("transform", p.body.map { ($0.time, NSValue(caTransform3D: Self.transform($0.value, height: height))) }, duration, begin), forKey: "body")
            let frames = p.frames.compactMap { key in DevianArt.frame(key.value, scale: scale).map { (key.time, $0 as Any) } }
            sprite.add(Self.discrete("contents", frames, duration, begin), forKey: "frames")

            if let span = p.props.first {
                showProp(span, tilt: p.propTilt, duration: duration, begin: begin, scale: scale)
            }
            for event in p.glyphs {
                addGlyph(event, begin: begin, scale: scale)
            }
        }
    }

    private func showProp(_ span: DevianPropSpan, tilt: [DevianKeyframe<CGFloat>], duration: TimeInterval, begin: CFTimeInterval, scale: CGFloat) {
        guard let art = DevianArt.prop(span.prop, scale: scale) else { return }
        let k = spriteHeight / 26
        let w = mover.bounds.width
        let h = mover.bounds.height
        propLayer.contents = art.image
        propLayer.bounds = CGRect(x: 0, y: 0, width: art.size.width * k, height: art.size.height * k)
        switch span.prop {
        // Positions in the art's own frame, which faces left: his front is on the left.
        case .coffee:
            propLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            propLayer.position = CGPoint(x: w * 0.16, y: h * 0.40)
        case .keyboard:
            propLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            propLayer.position = CGPoint(x: w * 0.38, y: h * 0.16)
        case .lantern:
            propLayer.anchorPoint = CGPoint(x: 0.5, y: 1)  // hangs from the hand
            propLayer.position = CGPoint(x: w * 0.12, y: h * 0.44)
        }
        let start = min(1, max(0, span.start / duration))
        let end = min(1, max(start, span.end / duration))
        let visibility = CAKeyframeAnimation(keyPath: "opacity")
        visibility.values = [0, 1, 0]
        visibility.keyTimes = [0, NSNumber(value: start), NSNumber(value: end), 1]
        visibility.calculationMode = .discrete
        visibility.duration = duration
        visibility.beginTime = begin
        propLayer.add(visibility, forKey: "visible")
        propLayer.add(Self.linear("transform.rotation.z", tilt.map { ($0.time, NSNumber(value: Double(-$0.value * .pi / 180))) }, duration, begin), forKey: "swing")
    }

    private func addGlyph(_ event: DevianGlyphEvent, begin: CFTimeInterval, scale: CGFloat) {
        guard let image = DevianArt.glyph(event.glyph, size: event.size, scale: scale) else { return }
        let size = DevianArt.glyphSize(event.glyph, size: event.size)
        let layer = CALayer()
        layer.contents = image
        layer.contentsScale = scale
        layer.bounds = CGRect(origin: .zero, size: size)
        layer.position = CGPoint(x: event.to.x, y: baseline + event.to.y)
        layer.opacity = 0

        let move = CABasicAnimation(keyPath: "position")
        move.fromValue = NSValue(point: CGPoint(x: event.from.x, y: baseline + event.from.y))
        move.toValue = NSValue(point: layer.position)
        move.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.15, 0.7, 1]
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = event.scaleFrom
        grow.toValue = event.scaleTo
        let group = CAAnimationGroup()
        group.animations = [move, fade, grow]
        group.duration = event.duration
        group.beginTime = begin + event.start
        layer.add(group, forKey: "float")
        glyphHost.addSublayer(layer)
    }

    /// Squash, then lean on the feet, then spin round the middle, then hop.
    /// The layer is anchored at the feet; the art faces left, so a forward
    /// lean is a counter-clockwise turn in its own frame.
    private static func transform(_ pose: DevianBodyPose, height: CGFloat) -> CATransform3D {
        var t = CATransform3DMakeScale(pose.scaleX, pose.scaleY, 1)
        t = CATransform3DConcat(t, CATransform3DMakeRotation(pose.tilt * .pi / 180, 0, 0, 1))
        if pose.spin != 0 {
            let middle = height / 2
            t = CATransform3DConcat(t, CATransform3DMakeTranslation(0, -middle, 0))
            t = CATransform3DConcat(t, CATransform3DMakeRotation(pose.spin * .pi / 180, 0, 0, 1))
            t = CATransform3DConcat(t, CATransform3DMakeTranslation(0, middle, 0))
        }
        return CATransform3DConcat(t, CATransform3DMakeTranslation(0, pose.lift, 0))
    }

    private static func linear(_ keyPath: String, _ keys: [(TimeInterval, Any)], _ duration: TimeInterval, _ begin: CFTimeInterval) -> CAKeyframeAnimation {
        var keys = keys
        if keys.count == 1, let only = keys.first { keys.append((duration, only.1)) }
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = keys.map(\.1)
        animation.keyTimes = keys.map { NSNumber(value: min(1, max(0, $0.0 / duration))) }
        animation.calculationMode = .linear
        animation.duration = duration
        animation.beginTime = begin
        return animation
    }

    /// Each value shows until the next key time (one more key time than values).
    private static func discrete(_ keyPath: String, _ keys: [(TimeInterval, Any)], _ duration: TimeInterval, _ begin: CFTimeInterval) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = keys.map(\.1)
        animation.keyTimes = keys.map { NSNumber(value: min(1, max(0, $0.0 / duration))) } + [1]
        animation.calculationMode = .discrete
        animation.duration = duration
        animation.beginTime = begin
        return animation
    }

    private func withoutAnimation(_ changes: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        changes()
        CATransaction.commit()
    }

    // MARK: Clicking Devian (open notch)

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard case .openHeader = stageLayout, isRunning else { return nil }
        let local = convert(point, from: superview)
        let x = mover.presentation()?.position.x ?? mover.position.x
        let width = mover.bounds.width
        let figure = CGRect(x: x - width / 2, y: baseline, width: width, height: spriteHeight)
        return figure.insetBy(dx: -2, dy: -2).contains(local) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let now = Date()
        pokes = pokes.filter { now.timeIntervalSince($0) < 3 } + [now]
        if pokes.count >= 7 {
            pokes.removeAll()
            interrupt(with: .act(.dizzy))
        } else {
            let options = DevianAct.pokeReactions
            interrupt(with: .act(options[Int(random.unit() * Double(options.count)) % options.count]))
        }
    }
}

// MARK: - SwiftUI

struct DevianStage: NSViewRepresentable {
    var layout: DevianStageLayout
    var spriteHeight: CGFloat
    var live: DevianLive

    func makeNSView(context: Context) -> DevianStageView {
        DevianStageView(frame: .zero)
    }

    func updateNSView(_ view: DevianStageView, context: Context) {
        view.configure(layout: layout, spriteHeight: spriteHeight, live: live)
    }

    static func dismantleNSView(_ view: DevianStageView, coordinator: ()) {
        view.stop()
    }
}

/// The closed notch: Devian lives in the ears, walking from one to the other
/// behind the notch and peeking round its edges. Same width as the face.
struct DevianClosedNotchView: View {
    @EnvironmentObject var vm: BoringViewModel
    var isHovering: Bool

    @ObservedObject private var devian = DevianController.shared
    @ObservedObject private var battery = BatteryStatusViewModel.shared

    var body: some View {
        let height = vm.effectiveClosedNotchHeight
        let ear = max(0, height - 12) + 2
        let gap = max(0, vm.closedNotchSize.width - 20)
        DevianStage(
            layout: .closedNotch(earWidth: ear, gap: gap),
            spriteHeight: max(16, height - 6),
            live: DevianLive(
                isHovering: isHovering,
                isCharging: battery.isCharging,
                isUserAway: devian.isUserAway,
                isPaused: devian.isPaused,
                celebrationID: devian.celebrationID
            )
        )
        .frame(width: (ear + 8) * 2 + gap, height: height)
        .onAppear { devian.viewAppeared() }
        .onDisappear { devian.viewDisappeared() }
    }
}

/// Devian beside the notch in the open header: walks out from behind it,
/// wanders, dances to music, cheers when files land on the shelf. Click him.
struct DevianHeaderView: View {
    @EnvironmentObject var vm: BoringViewModel

    @ObservedObject private var devian = DevianController.shared
    @ObservedObject private var music = MusicManager.shared
    @ObservedObject private var battery = BatteryStatusViewModel.shared

    var body: some View {
        let headerHeight = max(24, vm.effectiveClosedNotchHeight)
        DevianStage(
            layout: .openHeader,
            spriteHeight: min(26, headerHeight - 4),
            live: DevianLive(
                isMusicPlaying: music.isPlaying,
                isCharging: battery.isCharging,
                isUserAway: devian.isUserAway,
                isPaused: devian.isPaused,
                celebrationID: devian.celebrationID
            )
        )
        .frame(maxWidth: .infinity, minHeight: headerHeight, maxHeight: headerHeight)
        .onAppear { devian.viewAppeared() }
        .onDisappear { devian.viewDisappeared() }
    }
}
