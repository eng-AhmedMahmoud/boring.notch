//
//  DevianChoreography.swift
//  boringNotch
//
//  What Devian does next and exactly how it moves, as plain data: the
//  director picks an action from the time of day and what the app is doing,
//  and the timeline turns it into keyframe tracks (sprite frames, position,
//  facing, body pose, glyphs, props) that Core Animation plays back. Pure,
//  deterministic for a seed, and unit-tested.
//

import CoreGraphics
import Foundation

// MARK: - Stage

/// Where Devian can be on a stage, in points from its left edge.
struct DevianStageGeometry: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case closedNotch, openHeader }

    struct Edge: Equatable, Sendable {
        /// x of the notch's edge.
        var x: CGFloat
        /// +1 when the notch lies to the right of the edge, -1 to the left.
        var notchSide: CGFloat
    }

    /// Width / height of every sprite frame (26x32 pt).
    static let aspectRatio: CGFloat = 26.0 / 32.0

    var kind: Kind
    var width: CGFloat
    var spriteSize: CGSize
    /// Resting spots (closed notch: one per ear).
    var homes: [CGFloat]
    /// Where he may wander while staying fully visible.
    var roam: ClosedRange<CGFloat>
    /// Notch edges he can hide behind and peek out from.
    var edges: [Edge]
    /// Visible stretches; everything else is behind the notch.
    var visible: [ClosedRange<CGFloat>]

    /// The closed notch: two ears either side of the physical notch.
    static func closedNotch(earWidth: CGFloat, gap: CGFloat, spriteHeight: CGFloat) -> DevianStageGeometry {
        let size = CGSize(width: spriteHeight * aspectRatio, height: spriteHeight)
        let ear = earWidth + 8  // the ear slot plus the spacing beside it
        let width = ear * 2 + max(0, gap)
        let home = max(size.width / 2, earWidth / 2 + 1)
        let roamHigh = max(home, ear - size.width / 2)
        return DevianStageGeometry(
            kind: .closedNotch,
            width: width,
            spriteSize: size,
            homes: [home, width - home],
            roam: home...roamHigh,
            edges: [Edge(x: ear, notchSide: 1), Edge(x: width - ear, notchSide: -1)],
            visible: [0...ear, (width - ear)...width]
        )
    }

    /// The open notch's header strip, with the notch beyond its right edge.
    static func openHeader(width: CGFloat, spriteHeight: CGFloat) -> DevianStageGeometry {
        let size = CGSize(width: spriteHeight * aspectRatio, height: spriteHeight)
        let low = size.width / 2 + 2
        let high = max(low, width - size.width / 2 - 6)
        return DevianStageGeometry(
            kind: .openHeader,
            width: width,
            spriteSize: size,
            homes: [min(high, max(low, width - size.width * 1.6))],
            roam: low...high,
            edges: [Edge(x: width, notchSide: 1)],
            visible: [-40...width]
        )
    }

    /// Fully tucked behind the notch, just past `edge`.
    func hiddenSpot(past edge: Edge) -> CGFloat {
        edge.x + edge.notchSide * (spriteSize.width / 2 + 2)
    }

    /// Just his face pokes out from behind `edge` (the frame has some padding).
    func peekSpot(at edge: Edge) -> CGFloat {
        edge.x + edge.notchSide * spriteSize.width * 0.08
    }

    func nearestEdge(to x: CGFloat) -> Edge? {
        edges.min { abs($0.x - x) < abs($1.x - x) }
    }

    func nearestHome(to x: CGFloat) -> CGFloat {
        homes.min { abs($0 - x) < abs($1 - x) } ?? x
    }

    func farthestHome(from x: CGFloat) -> CGFloat {
        homes.max { abs($0 - x) < abs($1 - x) } ?? x
    }

    /// True when no part of Devian centred at `x` is visible.
    func isHidden(_ x: CGFloat) -> Bool {
        let half = spriteSize.width / 2
        return !visible.contains { $0.overlaps((x - half)...(x + half)) }
    }

    /// Where he first stands when the stage appears.
    var startState: DevianState {
        switch kind {
        case .closedNotch:
            return DevianState(x: homes.first ?? width / 2, facing: 1)
        case .openHeader:
            let edge = edges.first ?? Edge(x: width, notchSide: 1)
            return DevianState(x: hiddenSpot(past: edge), facing: -edge.notchSide)
        }
    }
}

/// Where Devian is between performances.
struct DevianState: Equatable, Sendable {
    var x: CGFloat
    /// +1 faces right, -1 faces left (the sprite art itself faces left).
    var facing: CGFloat = 1
    var isAsleep = false
}

// MARK: - What he does

enum DevianAct: String, CaseIterable, Sendable {
    // Routine
    case stretch, coffee, typing, yawn, doze, lantern, shadesRest
    // Surprises
    case lookAround, wave, jump, spin, dance, sneeze, heart, trip, giggle
    // Reactions
    case celebrate, party, wake, greet, dizzy

    static let surprises: [DevianAct] = [.lookAround, .wave, .jump, .spin, .dance, .sneeze, .heart, .trip, .giggle]
    /// Surprises quiet enough for late evenings.
    static let calmSurprises: [DevianAct] = [.lookAround, .sneeze, .heart]
    /// What a click on Devian can get you.
    static let pokeReactions: [DevianAct] = [.giggle, .jump, .spin, .heart, .sneeze, .wave]
}

enum DevianAction: Equatable, Sendable {
    /// Stand and breathe.
    case rest(TimeInterval)
    /// Walk somewhere he stays visible.
    case wander(to: CGFloat)
    /// Closed notch: walk behind the notch to the other ear.
    case cross
    /// Hide behind the notch edge, then peek out.
    case peek
    /// Open notch: step out from behind the notch and wave.
    case walkOut
    case sleep(TimeInterval)
    case act(DevianAct)
}

/// What the app and the clock say right now.
struct DevianSituation: Equatable, Sendable {
    var day: DevianDay
    var isMusicPlaying = false
    var isCharging = false
    /// No keyboard or mouse input for a while.
    var isUserAway = false
    // Once-a-day moments still to come.
    var morningStretchDue = false
    var iftarDue = false
    var eidGreetingDue = false
}

// MARK: - Director

/// Chooses Devian's next action. Weighted by the time of day, days off,
/// Ramadan and Eid, with surprises mixed in and never the same twice in a row.
struct DevianDirector: Sendable {
    private(set) var random: DevianRandom
    private(set) var lastSurprise: DevianAct?
    private(set) var lastAction: DevianAction?

    /// No keyboard or mouse input for this long and Devian dozes off.
    static let awayAfter: TimeInterval = 180

    init(seed: UInt64) {
        random = DevianRandom(seed: seed)
    }

    mutating func next(after state: DevianState, on stage: DevianStageGeometry, in situation: DevianSituation) -> DevianAction {
        let action = choose(after: state, on: stage, in: situation)
        lastAction = action
        if case let .act(act) = action, DevianAct.surprises.contains(act) {
            lastSurprise = act
        }
        return action
    }

    private mutating func choose(after state: DevianState, on stage: DevianStageGeometry, in situation: DevianSituation) -> DevianAction {
        let day = situation.day

        if day.isBedtime || situation.isUserAway {
            return .sleep(random.range(18...36))
        }
        if situation.morningStretchDue && day.part == .morning { return .act(.stretch) }
        if situation.iftarDue && day.isIftarTime { return .act(.celebrate) }
        if situation.eidGreetingDue && day.holiday != nil { return .act(.party) }

        if situation.isMusicPlaying && stage.kind == .openHeader {
            return random.chance(0.8) ? .act(.dance) : .act(surprise(calm: false))
        }

        // A breather after moving around.
        if isMovement(lastAction), random.chance(0.55) {
            return .rest(random.range(1.5...3.5))
        }

        let coffee: Double = day.isFasting ? 0 : (day.isDayOff ? 1.5 : 1)
        let typing: Double = day.isDayOff ? 0.2 : 1
        let dance: Double = (day.isDayOff ? 2 : 1) * (day.holiday != nil ? 1.5 : 1)
        let yawn: Double = day.isFasting ? 1.6 : 1
        let shades: Double = day.isDayOff && [.lunch, .afternoon, .evening].contains(day.part) ? 3 : 0

        var options: [(DevianAction, Double)] = []
        let repeatSurprise = lastSurprise
        func add(_ action: DevianAction?, _ weight: Double) {
            guard let action, weight > 0 else { return }
            // Routine picks like dancing count as surprises too: no repeats.
            if case let .act(act) = action, act == repeatSurprise { return }
            options.append((action, weight))
        }
        let move = movement(from: state, on: stage)
        let peek: DevianAction? = stage.edges.isEmpty ? nil : .peek
        let surpriseWeight: Double

        add(.rest(random.range(2...5.5)), 3)
        switch day.part {
        case .night:  // only reached by Ramadan night owls
            add(.act(.lantern), 3)
            add(.act(.coffee), day.isSuhoor ? 3 : 0)
            add(move, 2)
            add(peek, 1)
            surpriseWeight = 1
        case .morning:
            add(.act(.coffee), 3 * coffee)
            add(move, 3)
            add(.act(.stretch), 0.8)
            add(.act(.lookAround), 1)
            add(.act(.shadesRest), day.isFriday ? 1 : 0)
            surpriseWeight = 1.2
        case .work:
            add(.act(.typing), 4 * typing)
            add(move, 2.5)
            add(peek, 1)
            add(.act(.lookAround), 1)
            add(.act(.coffee), 0.5 * coffee)
            surpriseWeight = 1.5
        case .lunch:
            add(move, 3)
            add(.act(.dance), 1 * dance)
            add(.act(.coffee), 1 * coffee)
            add(peek, 1)
            surpriseWeight = 1.5
        case .afternoon:
            add(.act(.typing), 3 * typing)
            add(.act(.coffee), 1.5 * coffee)
            add(move, 3)
            add(peek, 1)
            add(.act(.yawn), 0.5 * yawn)
            surpriseWeight = 1.5
        case .evening:
            add(move, 3)
            add(.act(.dance), 1 * dance)
            add(.act(.yawn), 1 * yawn)
            add(.act(.lookAround), 1)
            add(peek, 1)
            add(.act(.lantern), day.isRamadan ? 2.5 : 0)
            surpriseWeight = 2
        case .lateEvening:
            add(.act(.yawn), 2.5)
            add(.act(.doze), day.isRamadan ? 0.8 : 2.5)
            add(move, 1)
            add(.act(.lookAround), 1)
            add(.act(.lantern), day.isRamadan ? 2 : 0)
            surpriseWeight = 1
        }
        add(.act(.shadesRest), shades)
        add(.act(.party), day.holiday != nil ? 2 : 0)
        add(.act(.dance), day.holiday != nil ? 1 : 0)
        add(.act(surprise(calm: day.part == .lateEvening)), surpriseWeight)

        return pick(options) ?? .rest(3)
    }

    private func isMovement(_ action: DevianAction?) -> Bool {
        switch action {
        case .wander, .cross, .peek, .walkOut: return true
        default: return false
        }
    }

    private mutating func movement(from state: DevianState, on stage: DevianStageGeometry) -> DevianAction? {
        switch stage.kind {
        case .closedNotch:
            // Mostly hop over to the other ear; sometimes shuffle within this one.
            if random.chance(0.65) { return .cross }
            let home = stage.nearestHome(to: state.x)
            let isLeft = home < stage.width / 2
            let range = isLeft ? stage.roam : (stage.width - stage.roam.upperBound)...(stage.width - stage.roam.lowerBound)
            let target = random.range(Double(range.lowerBound)...Double(range.upperBound))
            return abs(CGFloat(target) - state.x) < 1.5 ? nil : .wander(to: CGFloat(target))
        case .openHeader:
            let span = stage.roam.upperBound - stage.roam.lowerBound
            guard span > 8 else { return nil }
            let minimum = min(14, span / 2)
            for _ in 0..<6 {
                let target = CGFloat(random.range(Double(stage.roam.lowerBound)...Double(stage.roam.upperBound)))
                if abs(target - state.x) >= minimum { return .wander(to: target) }
            }
            return nil
        }
    }

    private mutating func surprise(calm: Bool) -> DevianAct {
        let pool = (calm ? DevianAct.calmSurprises : DevianAct.surprises).filter { $0 != lastSurprise }
        let index = Int(random.unit() * Double(pool.count))
        return pool[min(index, pool.count - 1)]
    }

    private mutating func pick(_ options: [(DevianAction, Double)]) -> DevianAction? {
        let total = options.reduce(0) { $0 + $1.1 }
        guard total > 0 else { return nil }
        var roll = random.unit() * total
        for (action, weight) in options {
            roll -= weight
            if roll < 0 { return action }
        }
        return options.last?.0
    }
}

// MARK: - Motion data

struct DevianKeyframe<Value: Equatable & Sendable>: Equatable, Sendable {
    var time: TimeInterval
    var value: Value
}

/// Tilt, squash and hop applied around Devian's feet.
struct DevianBodyPose: Equatable, Sendable {
    /// Points upward.
    var lift: CGFloat = 0
    /// Degrees; positive leans forward (the way he faces).
    var tilt: CGFloat = 0
    var scaleX: CGFloat = 1
    var scaleY: CGFloat = 1
    /// Degrees; a whole-body spin around his middle (not his feet).
    var spin: CGFloat = 0

    static let rest = DevianBodyPose()
    /// Slumped asleep.
    static let asleep = DevianBodyPose(lift: -0.3, tilt: 4, scaleX: 1, scaleY: 0.97)

    func mixed(with other: DevianBodyPose, _ t: CGFloat) -> DevianBodyPose {
        if t <= 0 { return self }
        if t >= 1 { return other }
        return DevianBodyPose(
            lift: lift + (other.lift - lift) * t,
            tilt: tilt + (other.tilt - tilt) * t,
            scaleX: scaleX + (other.scaleX - scaleX) * t,
            scaleY: scaleY + (other.scaleY - scaleY) * t,
            spin: spin + (other.spin - spin) * t
        )
    }
}

enum DevianGlyph: String, CaseIterable, Sendable {
    case z, alert, question, ellipsis, asterisk, code, heart, sparkle, note, moon, sunrise, bolt, popper, steam, sun, star
}

/// A small symbol that floats up and fades, in stage coordinates
/// (x from the left, y up from the stage's baseline).
struct DevianGlyphEvent: Equatable, Sendable {
    var glyph: DevianGlyph
    var start: TimeInterval
    var duration: TimeInterval
    var from: CGPoint
    var to: CGPoint
    var size: CGFloat
    var scaleFrom: CGFloat = 0.6
    var scaleTo: CGFloat = 1
}

enum DevianProp: String, CaseIterable, Sendable {
    case coffee, keyboard, lantern
}

struct DevianPropSpan: Equatable, Sendable {
    var prop: DevianProp
    var start: TimeInterval
    var end: TimeInterval
}

/// One action, ready for Core Animation.
struct DevianPerformance: Equatable, Sendable {
    var action: DevianAction
    var duration: TimeInterval
    /// Discrete: each frame shows until the next keyframe.
    var frames: [DevianKeyframe<DevianFrameRef>]
    /// Linear tracks, all starting at 0 and ending at `duration`.
    var x: [DevianKeyframe<CGFloat>]
    var facing: [DevianKeyframe<CGFloat>]
    var body: [DevianKeyframe<DevianBodyPose>]
    /// The held prop's swing, degrees.
    var propTilt: [DevianKeyframe<CGFloat>]
    var glyphs: [DevianGlyphEvent]
    var props: [DevianPropSpan]
    var end: DevianState
    var endPose: DevianBodyPose
}

// MARK: - Gait

/// How Devian walks. The walk strip is a march in place, so the stage moves
/// him and the frame shown comes from the distance covered: his feet keep pace
/// through the ease in and out instead of sliding.
enum DevianGait {
    /// Distance covered by one 21-frame walk cycle (about four steps).
    static func strideLength(spriteHeight: CGFloat) -> CGFloat { spriteHeight * 0.8 }

    static func cruiseSpeed(spriteHeight: CGFloat) -> CGFloat {
        strideLength(spriteHeight: spriteHeight) / CGFloat(DevianClip.walk.duration)
    }

    /// Time to reach cruising speed from a standstill.
    static let rampTime: TimeInterval = 0.35

    /// Trapezoidal speed profile: accelerate, cruise, decelerate.
    struct Profile: Equatable, Sendable {
        let distance: CGFloat
        let peakSpeed: CGFloat
        let rampIn: TimeInterval
        let rampOut: TimeInterval
        let cruise: TimeInterval
        private let acceleration: CGFloat

        init(distance: CGFloat, speed: CGFloat, easeIn: Bool = true, easeOut: Bool = true) {
            let d = max(0, distance)
            let v = max(0.01, speed)
            let a = v / CGFloat(DevianGait.rampTime)
            let ramps = CGFloat((easeIn ? 1 : 0) + (easeOut ? 1 : 0))
            var peak = v
            if ramps > 0, ramps * v * v / (2 * a) > d {
                peak = (2 * a * d / ramps).squareRoot()
            }
            let rampDuration = TimeInterval(peak / a)
            let rampDistance = peak * peak / (2 * a)
            self.distance = d
            self.peakSpeed = max(peak, 0.01)
            self.acceleration = a
            self.rampIn = easeIn ? rampDuration : 0
            self.rampOut = easeOut ? rampDuration : 0
            let cruiseDistance = max(0, d - rampDistance * ramps)
            self.cruise = TimeInterval(cruiseDistance / self.peakSpeed)
        }

        var duration: TimeInterval { rampIn + cruise + rampOut }

        private var rampInDistance: CGFloat { rampIn > 0 ? peakSpeed * peakSpeed / (2 * acceleration) : 0 }
        private var rampOutDistance: CGFloat { rampOut > 0 ? peakSpeed * peakSpeed / (2 * acceleration) : 0 }

        /// Distance covered after `t` seconds.
        func distance(at t: TimeInterval) -> CGFloat {
            let t = min(max(0, t), duration)
            if t < rampIn {
                return 0.5 * acceleration * CGFloat(t * t)
            }
            if t <= rampIn + cruise {
                return rampInDistance + peakSpeed * CGFloat(t - rampIn)
            }
            let left = CGFloat(duration - t)
            return distance - 0.5 * acceleration * left * left
        }

        /// When `s` points have been covered.
        func time(at s: CGFloat) -> TimeInterval {
            let s = min(max(0, s), distance)
            if s < rampInDistance {
                return TimeInterval((2 * s / acceleration).squareRoot())
            }
            if s <= distance - rampOutDistance {
                return rampIn + TimeInterval((s - rampInDistance) / peakSpeed)
            }
            let left = distance - s
            return duration - TimeInterval((2 * left / acceleration).squareRoot())
        }
    }
}

// MARK: - Timeline

/// Builds a performance one beat at a time. Every beat advances all tracks
/// together, so frames, position, facing and pose stay in sync.
struct DevianTimeline {
    let stage: DevianStageGeometry
    let situation: DevianSituation
    private let blink = DevianBlinkSchedule()
    private let blinkOffset: TimeInterval

    private(set) var time: TimeInterval = 0
    private(set) var state: DevianState
    private(set) var pose: DevianBodyPose
    private var propAngle: CGFloat = 0
    private var walkPhase = 0

    private(set) var frames: [DevianKeyframe<DevianFrameRef>] = []
    private(set) var x: [DevianKeyframe<CGFloat>]
    private(set) var facing: [DevianKeyframe<CGFloat>]
    private(set) var body: [DevianKeyframe<DevianBodyPose>]
    private(set) var propTilt: [DevianKeyframe<CGFloat>]
    private(set) var glyphs: [DevianGlyphEvent] = []
    private(set) var props: [DevianPropSpan] = []

    /// Body motion is sampled at this rate; Core Animation interpolates between.
    static let sampleRate: Double = 30

    init(start: DevianState, stage: DevianStageGeometry, situation: DevianSituation, blinkOffset: TimeInterval = 0) {
        self.stage = stage
        self.situation = situation
        self.blinkOffset = blinkOffset
        self.state = start
        self.pose = start.isAsleep ? .asleep : .rest
        x = [DevianKeyframe(time: 0, value: start.x)]
        facing = [DevianKeyframe(time: 0, value: start.facing)]
        body = [DevianKeyframe(time: 0, value: pose)]
        propTilt = [DevianKeyframe(time: 0, value: 0)]
    }

    var spriteWidth: CGFloat { stage.spriteSize.width }
    var spriteHeight: CGFloat { stage.spriteSize.height }
    /// How high a hop goes: little room in the closed notch.
    var hop: CGFloat { stage.kind == .closedNotch ? 2.5 : 4 }
    var glyphSize: CGFloat { (spriteHeight * 0.32).rounded() }

    // MARK: Core

    private mutating func advance(
        _ duration: TimeInterval,
        frames list: [(TimeInterval, DevianFrameRef)],
        position: ((TimeInterval) -> CGFloat)? = nil,
        turning: ((TimeInterval) -> CGFloat)? = nil,
        motion: ((TimeInterval) -> DevianBodyPose)? = nil,
        swing: ((TimeInterval) -> CGFloat)? = nil
    ) {
        guard duration > 0 else { return }
        for (offset, ref) in list where frames.last?.value != ref {
            frames.append(DevianKeyframe(time: time + offset, value: ref))
        }
        let samples = max(1, Int((duration * Self.sampleRate).rounded(.up)))
        let driven = position != nil || turning != nil || motion != nil || swing != nil
        for i in 1...(driven ? samples : 1) {
            let s = driven ? duration * Double(i) / Double(samples) : duration
            let t = time + s
            x.append(DevianKeyframe(time: t, value: position?(s) ?? state.x))
            facing.append(DevianKeyframe(time: t, value: turning?(s) ?? state.facing))
            body.append(DevianKeyframe(time: t, value: motion?(s) ?? pose))
            propTilt.append(DevianKeyframe(time: t, value: swing?(s) ?? propAngle))
        }
        time += duration
        if let position { state.x = position(duration) }
        if let turning { state.facing = turning(duration) < 0 ? -1 : 1 }
        if let motion { pose = motion(duration) }
        if let swing { propAngle = swing(duration) }
    }

    private func clipFrames(_ clip: DevianClip, duration: TimeInterval, speed: Double, blinks: Bool) -> [(TimeInterval, DevianFrameRef)] {
        let fps = clip.framesPerSecond * max(0.05, speed)
        let count = max(1, Int((duration * fps).rounded(.up)))
        return (0..<count).map { k in
            let offset = Double(k) / fps
            let index = clip.loops ? k % clip.frameCount : min(k, clip.frameCount - 1)
            var ref = DevianFrameRef(clip: clip, index: index)
            if blinks, clip == .idle, blink.isBlinking(at: blinkOffset + time + offset) {
                ref.clip = .sleep
            }
            return (offset, ref)
        }
    }

    // MARK: Primitives

    /// Stay put playing `clip`, optionally moving the body or swinging the prop.
    mutating func hold(
        _ clip: DevianClip = .idle,
        for duration: TimeInterval,
        speed: Double = 1,
        blinks: Bool = true,
        motion: ((TimeInterval) -> DevianBodyPose)? = nil,
        swing: ((TimeInterval) -> CGFloat)? = nil
    ) {
        advance(duration, frames: clipFrames(clip, duration: duration, speed: speed, blinks: blinks), motion: motion, swing: swing)
    }

    /// Play a one-shot clip through once.
    mutating func play(_ clip: DevianClip, speed: Double = 1, motion: ((TimeInterval) -> DevianBodyPose)? = nil) {
        hold(clip, for: clip.duration / max(0.05, speed), speed: speed, blinks: false, motion: motion)
    }

    /// Turn round: the sprite narrows through edge-on, with a little bounce.
    mutating func turn(to direction: CGFloat, duration: TimeInterval = 0.24, clip: DevianClip = .idle) {
        let target: CGFloat = direction < 0 ? -1 : 1
        guard target != state.facing else { return }
        let from = state.facing
        let base = pose
        advance(
            duration,
            frames: clipFrames(clip, duration: duration, speed: 1, blinks: false),
            turning: { s in from * CGFloat(cos(Double.pi * s / duration)) },
            motion: { s in
                var p = base
                p.lift += 0.6 * CGFloat(sin(Double.pi * s / duration))
                return p
            }
        )
        state.facing = target
        pose = base
    }

    /// Walk to `target`, turning first if needed. Frames follow distance.
    mutating func walk(to target: CGFloat, speed: CGFloat = 1, easeIn: Bool = true, easeOut: Bool = true) {
        let dx = target - state.x
        guard abs(dx) > 0.25 else { return }
        let direction: CGFloat = dx > 0 ? 1 : -1
        turn(to: direction)
        let cruise = DevianGait.cruiseSpeed(spriteHeight: spriteHeight) * speed
        let profile = DevianGait.Profile(distance: abs(dx), speed: cruise, easeIn: easeIn, easeOut: easeOut)
        let perFrame = DevianGait.strideLength(spriteHeight: spriteHeight) / CGFloat(DevianClip.walk.frameCount)
        var list: [(TimeInterval, DevianFrameRef)] = []
        var k = 0
        while CGFloat(k) * perFrame < profile.distance {
            let index = (walkPhase + k) % DevianClip.walk.frameCount
            list.append((profile.time(at: CGFloat(k) * perFrame), DevianFrameRef(clip: .walk, index: index)))
            k += 1
        }
        walkPhase = (walkPhase + k) % DevianClip.walk.frameCount
        let start = state.x
        advance(profile.duration, frames: list, position: { s in start + direction * profile.distance(at: s) })
        state.x = target
        // Come to rest on a standing frame.
        advance(0.08, frames: [(0, DevianFrameRef(clip: .idle, index: 0))])
    }

    // MARK: Decorations (don't advance time)

    /// Where floating glyphs show: in the other ear in the closed notch (above
    /// Devian is off the top of the screen), beside his head in the header.
    func glyphOrigin() -> CGPoint {
        switch stage.kind {
        case .closedNotch:
            return CGPoint(x: stage.farthestHome(from: state.x), y: spriteHeight * 0.42)
        case .openHeader:
            let left = state.x - spriteWidth * 0.85
            let x = left > spriteWidth * 0.4 ? left : state.x + spriteWidth * 0.85
            return CGPoint(x: x, y: spriteHeight * 0.62)
        }
    }

    /// Where the hand holding a prop is, in stage coordinates.
    func handPoint() -> CGPoint {
        CGPoint(x: state.x + state.facing * spriteWidth * 0.36, y: spriteHeight * 0.42)
    }

    mutating func glyph(
        _ glyph: DevianGlyph,
        after delay: TimeInterval = 0,
        duration: TimeInterval = 1.2,
        at origin: CGPoint? = nil,
        drift: CGVector = CGVector(dx: 1.5, dy: 6),
        size: CGFloat? = nil,
        scale: (CGFloat, CGFloat) = (0.6, 1)
    ) {
        let from = origin ?? glyphOrigin()
        glyphs.append(DevianGlyphEvent(
            glyph: glyph,
            start: time + max(0, delay),
            duration: duration,
            from: from,
            to: CGPoint(x: from.x + drift.dx, y: from.y + drift.dy),
            size: size ?? glyphSize,
            scaleFrom: scale.0,
            scaleTo: scale.1
        ))
    }

    /// A ring of glyphs flying outward.
    mutating func burst(_ glyph: DevianGlyph = .sparkle, count: Int, after delay: TimeInterval = 0, radius: CGFloat? = nil) {
        let origin = stage.kind == .closedNotch ? glyphOrigin() : CGPoint(x: state.x, y: spriteHeight * 0.55)
        let r = radius ?? spriteHeight * 0.45
        for i in 0..<count {
            let angle = Double.pi * (0.15 + 0.7 * Double(i) / Double(max(1, count - 1)))
            let drift = CGVector(dx: CGFloat(cos(angle)) * r, dy: CGFloat(sin(angle)) * r * 0.55)
            self.glyph(glyph, after: delay + Double(i % 3) * 0.04, duration: 0.85, at: origin, drift: drift,
                       size: glyphSize * (i.isMultiple(of: 2) ? 0.9 : 0.65), scale: (1, 0.4))
        }
    }

    mutating func prop(_ prop: DevianProp, for duration: TimeInterval) {
        props.append(DevianPropSpan(prop: prop, start: time, end: time + duration))
    }

    func performance(for action: DevianAction) -> DevianPerformance {
        DevianPerformance(
            action: action,
            duration: max(time, 0.1),
            frames: frames.isEmpty ? [DevianKeyframe(time: 0, value: DevianFrameRef(clip: .idle, index: 0))] : frames,
            x: x,
            facing: facing,
            body: body,
            propTilt: propTilt,
            glyphs: glyphs,
            props: props,
            end: state,
            endPose: pose
        )
    }

    // MARK: State changes

    mutating func fallAsleep() { state.isAsleep = true }
    mutating func wakeUp() { state.isAsleep = false }
}

// MARK: - Choreographer

enum DevianChoreographer {
    /// Turns one action into a performance starting from `state`.
    static func performance(
        _ action: DevianAction,
        from state: DevianState,
        on stage: DevianStageGeometry,
        in situation: DevianSituation,
        random: inout DevianRandom,
        blinkOffset: TimeInterval = 0
    ) -> DevianPerformance {
        var line = DevianTimeline(start: state, stage: stage, situation: situation, blinkOffset: blinkOffset)

        // Waking for anything but a startle: a slow stretch out of the slump.
        let startled = action == .act(.wake) || action == .act(.greet)
        if state.isAsleep, !isSleep(action), !startled {
            line.play(.wave, speed: 0.7, motion: path([
                (0, .asleep), (0.5, DevianBodyPose(tilt: -4, scaleY: 1.08)), (1.2, .rest),
            ]))
            line.wakeUp()
        }

        switch action {
        case let .rest(seconds):
            if situation.isCharging, random.chance(0.6) {
                line.glyph(.bolt, after: 0.3, duration: 1.6, drift: CGVector(dx: 0, dy: 3), scale: (0.8, 1))
            }
            line.hold(.idle, for: seconds)

        case let .wander(target):
            let relaxed: CGFloat = situation.day.part == .lateEvening ? 0.75 : (situation.day.isDayOff ? 0.9 : 1)
            line.walk(to: target, speed: relaxed)
            line.hold(.idle, for: 0.2)

        case .cross:
            cross(&line)

        case .peek:
            peek(&line, random: &random)

        case .walkOut:
            let edge = stage.edges.first ?? DevianStageGeometry.Edge(x: stage.width, notchSide: 1)
            let spot = min(stage.roam.upperBound, max(stage.roam.lowerBound, edge.x - edge.notchSide * line.spriteWidth * 1.6))
            line.walk(to: spot, easeIn: false)
            line.hold(.idle, for: 0.25)
            line.turn(to: edge.notchSide)
            act(.wave, &line, random: &random)

        case let .sleep(seconds):
            if !line.state.isAsleep {
                line.hold(.sleep, for: 0.8, blinks: false, motion: path([(0, .rest), (0.8, .asleep)]))
                line.fallAsleep()
            }
            let remaining = max(2, seconds - 0.8)
            var t = 0.4
            while t < remaining - 0.5 {
                line.glyph(.z, after: t, duration: 1.8, drift: CGVector(dx: 2, dy: 7), scale: (0.5, 1.1))
                t += 1.7
            }
            if random.chance(0.3) {
                // Rolls over in his sleep.
                line.hold(.sleep, for: remaining / 2, blinks: false)
                line.turn(to: -line.state.facing, duration: 0.5, clip: .sleep)
                line.hold(.sleep, for: remaining / 2 - 0.5, blinks: false)
            } else {
                line.hold(.sleep, for: remaining, blinks: false)
            }

        case let .act(name):
            act(name, &line, random: &random)
        }

        return line.performance(for: action)
    }

    private static func isSleep(_ action: DevianAction) -> Bool {
        if case .sleep = action { return true }
        return action == .act(.doze)
    }

    // MARK: Movement

    private static func cross(_ line: inout DevianTimeline) {
        let stage = line.stage
        guard stage.kind == .closedNotch, stage.edges.count == 2 else {
            line.hold(.idle, for: 1)
            return
        }
        let fromLeft = line.state.x < stage.width / 2
        let leaving = fromLeft ? stage.edges[0] : stage.edges[1]
        let arriving = fromLeft ? stage.edges[1] : stage.edges[0]
        let home = stage.farthestHome(from: line.state.x)
        // Stroll in, dash while nobody can see, stroll out the other side.
        line.walk(to: stage.hiddenSpot(past: leaving), easeIn: true, easeOut: false)
        line.walk(to: stage.hiddenSpot(past: arriving), speed: 3, easeIn: false, easeOut: false)
        line.walk(to: home, easeIn: false, easeOut: true)
        line.hold(.idle, for: 0.35)
        line.turn(to: arriving.notchSide)
    }

    private static func peek(_ line: inout DevianTimeline, random: inout DevianRandom) {
        let stage = line.stage
        guard let edge = stage.nearestEdge(to: line.state.x) else {
            line.hold(.idle, for: 1)
            return
        }
        let hidden = stage.hiddenSpot(past: edge)
        let peeking = stage.peekSpot(at: edge)
        line.walk(to: hidden)
        line.hold(.idle, for: random.range(0.6...1.2), blinks: false)
        line.turn(to: -edge.notchSide)
        line.walk(to: peeking, speed: 0.55)
        if random.chance(0.45) { line.glyph(.question, after: 0.35, duration: 1.1) }
        line.hold(.idle, for: random.range(1.0...2.0))
        if random.chance(0.5) {
            // Duck back in, then come out for real.
            line.walk(to: hidden, speed: 1.3)
            line.hold(.idle, for: random.range(0.4...0.9), blinks: false)
        }
        let home: CGFloat
        switch stage.kind {
        case .closedNotch:
            home = stage.nearestHome(to: edge.x)
        case .openHeader:
            let away = CGFloat(random.range(1.4...3.0)) * line.spriteWidth
            home = min(stage.roam.upperBound, max(stage.roam.lowerBound, edge.x - edge.notchSide * away))
        }
        line.walk(to: home)
        line.hold(.idle, for: 0.2)
    }

    // MARK: Acts

    private static func act(_ name: DevianAct, _ line: inout DevianTimeline, random: inout DevianRandom) {
        let hop = line.hop
        let day = line.situation.day
        switch name {
        case .stretch:
            if day.part == .morning { line.glyph(.sunrise, after: 0.2, duration: 1.6, scale: (0.7, 1)) }
            line.play(.wave, speed: 0.7, motion: path([
                (0, .rest),
                (0.4, DevianBodyPose(tilt: -4, scaleY: 1.08)),
                (1.1, DevianBodyPose(tilt: -5, scaleX: 0.97, scaleY: 1.12)),
                (1.5, .rest),
            ]))
            line.hold(.idle, for: 0.6)

        case .coffee:
            line.prop(.coffee, for: 6.6)
            if day.isSuhoor { line.glyph(.moon, after: 0.3, duration: 1.8) }
            let cup = line.handPoint()
            for k in 0..<7 {
                line.glyph(.steam, after: 0.3 + Double(k) * 0.9, duration: 1.4,
                           at: CGPoint(x: cup.x, y: cup.y + 2), drift: CGVector(dx: 0.8, dy: 6),
                           size: (line.spriteHeight * 0.22).rounded(), scale: (0.5, 1))
            }
            let sip = path([
                (0, .rest), (0.3, DevianBodyPose(lift: 0.5, tilt: -7)), (0.7, DevianBodyPose(lift: 0.5, tilt: -7)), (1.0, .rest),
            ])
            line.hold(.idle, for: 1.4)
            line.hold(.idle, for: 1.0, motion: sip)
            line.hold(.idle, for: 1.6)
            line.hold(.idle, for: 1.0, motion: sip)
            line.hold(.idle, for: 1.6)

        case .typing:
            let duration = random.range(5...7.5)
            line.prop(.keyboard, for: duration)
            if random.chance(0.4) { line.glyph(.code, after: 2.2, duration: 1.4) }
            line.hold(.idle, for: duration, speed: 1.5, motion: { t in
                let ramp = envelope(t, total: duration, ramp: 0.3)
                let typing = t.truncatingRemainder(dividingBy: 1.7) < 1.25
                let tap = typing ? 0.35 * abs(sin(t * 2 * .pi * 3.5)) : 0
                return DevianBodyPose(lift: CGFloat(tap * ramp), tilt: CGFloat(3 * ramp))
            })

        case .yawn:
            line.glyph(.ellipsis, after: 0.5, duration: 1.4)
            line.play(.wave, speed: 0.55, motion: path([
                (0, .rest),
                (0.6, DevianBodyPose(tilt: -6, scaleY: 1.07)),
                (1.4, DevianBodyPose(tilt: -6, scaleY: 1.09)),
                (1.9, .rest),
            ]))
            line.hold(.idle, for: 0.5)

        case .doze:
            let slumped = DevianBodyPose(lift: -0.4, tilt: 5, scaleY: 0.97)
            line.glyph(.z, after: 0.6, duration: 1.6, drift: CGVector(dx: 2, dy: 7), scale: (0.5, 1.1))
            line.glyph(.z, after: 1.6, duration: 1.6, drift: CGVector(dx: 2, dy: 7), scale: (0.5, 1.1))
            line.hold(.sleep, for: 2.8, blinks: false, motion: path([(0, .rest), (0.6, slumped), (2.8, slumped)]))
            line.glyph(.alert, after: 0.05, duration: 0.8, drift: CGVector(dx: 0, dy: 3), scale: (0.6, 1.1))
            line.hold(.idle, for: 0.7, blinks: false, motion: path([
                (0, slumped), (0.12, DevianBodyPose(lift: hop * 0.7, tilt: -2, scaleY: 1.06)), (0.7, .rest),
            ]))
            line.hold(.idle, for: 0.8)

        case .lantern:
            let duration = 6.5
            line.prop(.lantern, for: duration)
            line.glyph(.moon, after: 0.8, duration: 1.8, scale: (0.7, 1))
            line.hold(.idle, for: duration, swing: { t in
                CGFloat(6 * sin(t * 2 * .pi * 0.8) * envelope(t, total: duration, ramp: 0.5))
            })

        case .shadesRest:
            if random.chance(0.35) { line.glyph(.sun, after: 0.4, duration: 1.6, scale: (0.7, 1)) }
            line.hold(.shades, for: random.range(5...8), blinks: false)

        case .lookAround:
            line.hold(.idle, for: 0.5)
            line.turn(to: -line.state.facing)
            if random.chance(0.35) { line.glyph(.question, after: 0.2, duration: 1.1) }
            line.hold(.idle, for: 0.9)
            line.turn(to: -line.state.facing)
            line.hold(.idle, for: 0.5)

        case .wave, .greet:
            if name == .greet {
                let center: CGFloat = line.stage.kind == .closedNotch
                    ? (line.state.x < line.stage.width / 2 ? 1 : -1)
                    : 1
                line.turn(to: center, duration: 0.18)
            }
            line.play(.wave, motion: path([
                (0, .rest),
                (0.16, DevianBodyPose(tilt: -8)),
                (0.34, DevianBodyPose(tilt: 7)),
                (0.52, DevianBodyPose(tilt: -5)),
                (0.82, .rest),
            ]))
            line.hold(.idle, for: 0.4)

        case .jump:
            line.play(.wave, motion: hopPath(hop))
            line.hold(.idle, for: 0.3)

        case .spin, .party:
            if name == .party { line.glyph(.popper, after: 0.05, duration: 1.4, scale: (0.6, 1.1)) }
            line.burst(count: name == .party ? 8 : 4, after: 0.5)
            line.hold(.idle, for: 0.9, blinks: false, motion: { t in
                let u = min(1, t / 0.8)
                return DevianBodyPose(lift: hop * CGFloat(sin(Double.pi * u)), spin: CGFloat(360 * smoothstep(u)))
            })
            line.hold(.idle, for: 0.4)

        case .dance:
            for k in 0..<4 {
                line.glyph(.note, after: 0.2 + Double(k) * 0.8, duration: 1.3, drift: CGVector(dx: 2, dy: 6))
            }
            let groove: (TimeInterval) -> DevianBodyPose = { t in
                let ramp = envelope(t, total: 1.6, ramp: 0.2)
                return DevianBodyPose(
                    lift: CGFloat(1.2 * abs(sin(t * 2 * .pi)) * ramp),
                    tilt: CGFloat(8 * sin(t * 2 * .pi) * ramp)
                )
            }
            line.hold(.idle, for: 1.6, speed: 1.6, motion: groove)
            line.turn(to: -line.state.facing)
            line.hold(.idle, for: 1.6, speed: 1.6, motion: groove)
            line.turn(to: -line.state.facing)

        case .sneeze:
            line.glyph(.asterisk, after: 0.62, duration: 0.7, drift: CGVector(dx: 3, dy: 2), scale: (0.5, 1.2))
            line.hold(.idle, for: 1.0, blinks: false, motion: path([
                (0, .rest),
                (0.55, DevianBodyPose(tilt: -7, scaleY: 1.04)),
                (0.64, DevianBodyPose(lift: 1, tilt: 10, scaleY: 0.95)),
                (1.0, .rest),
            ]))
            line.hold(.idle, for: 0.4)

        case .heart:
            line.glyph(.heart, after: 0.15, duration: 1.3, scale: (0.5, 1.1))
            line.hold(.idle, for: 0.6, motion: path([
                (0, .rest), (0.2, DevianBodyPose(lift: hop * 0.5, scaleY: 1.04)), (0.6, .rest),
            ]))
            line.hold(.idle, for: 0.8)

        case .trip:
            line.glyph(.alert, after: 0.35, duration: 0.8, drift: CGVector(dx: 0, dy: 3), scale: (0.6, 1.1))
            line.hold(.walk, for: 0.3, blinks: false)
            line.hold(.idle, for: 1.2, blinks: false, motion: path([
                (0, .rest),
                (0.15, DevianBodyPose(lift: -0.3, tilt: 24)),
                (0.55, DevianBodyPose(tilt: 20)),
                (0.85, DevianBodyPose(lift: 0.8, tilt: -4)),
                (1.2, .rest),
            ]))
            line.hold(.idle, for: 0.3)

        case .giggle:
            line.glyph(.sparkle, after: 0.1, duration: 0.9, size: line.glyphSize * 0.75)
            line.hold(.idle, for: 0.7, motion: path([
                (0, .rest),
                (0.12, DevianBodyPose(lift: hop * 0.5)),
                (0.24, .rest),
                (0.36, DevianBodyPose(lift: hop * 0.5)),
                (0.5, .rest),
            ]))
            line.hold(.idle, for: 0.3)

        case .celebrate:
            line.burst(count: 6, after: 0.3)
            line.play(.wave, motion: hopPath(hop * 1.2))
            line.hold(.idle, for: 0.4)

        case .wake:
            line.glyph(.alert, after: 0.05, duration: 0.9, drift: CGVector(dx: 0, dy: 3), scale: (0.6, 1.2))
            line.hold(.idle, for: 0.7, blinks: false, motion: path([
                (0, line.state.isAsleep ? .asleep : DevianBodyPose(scaleY: 0.95)),
                (0.12, DevianBodyPose(lift: hop * 0.8, scaleY: 1.08)),
                (0.5, .rest),
            ]))
            line.wakeUp()
            line.hold(.idle, for: 0.5)

        case .dizzy:
            for k in 0..<3 {
                let angle = Double(k) * 2 * .pi / 3
                let origin = CGPoint(x: line.state.x + CGFloat(cos(angle)) * line.spriteWidth * 0.5,
                                     y: line.spriteHeight * 0.85)
                line.glyph(.star, after: 0.2 + Double(k) * 0.15, duration: 1.6, at: origin,
                           drift: CGVector(dx: CGFloat(-sin(angle)) * 6, dy: 1), scale: (0.8, 0.5))
            }
            line.hold(.idle, for: 1.5, blinks: false, motion: { t in
                let u = min(1, t / 1.4)
                return DevianBodyPose(lift: hop * 0.6 * CGFloat(sin(Double.pi * u)), spin: CGFloat(720 * smoothstep(u)))
            })
            line.hold(.idle, for: 1.2, motion: { t in
                DevianBodyPose(tilt: CGFloat(10 * sin(t * 2 * .pi * 1.6) * max(0, 1 - t / 1.2)))
            })
        }
    }

    // MARK: Curves

    static func smoothstep(_ u: Double) -> Double {
        let u = min(1, max(0, u))
        return u * u * (3 - 2 * u)
    }

    /// 0 → 1 over `ramp` seconds at both ends of `total`.
    static func envelope(_ t: TimeInterval, total: TimeInterval, ramp: TimeInterval) -> Double {
        smoothstep(min(t / ramp, (total - t) / ramp, 1))
    }

    /// Eased path through body poses at given times.
    static func path(_ points: [(TimeInterval, DevianBodyPose)]) -> (TimeInterval) -> DevianBodyPose {
        { t in
            guard let first = points.first else { return .rest }
            if t <= first.0 { return first.1 }
            for (a, b) in zip(points, points.dropFirst()) where t <= b.0 {
                let u = (t - a.0) / max(1e-6, b.0 - a.0)
                return a.1.mixed(with: b.1, CGFloat(smoothstep(u)))
            }
            return points.last?.1 ?? .rest
        }
    }

    /// Crouch, spring up with a stretch, land with a squash, settle.
    static func hopPath(_ height: CGFloat) -> (TimeInterval) -> DevianBodyPose {
        path([
            (0, .rest),
            (0.12, DevianBodyPose(scaleX: 1.06, scaleY: 0.9)),
            (0.36, DevianBodyPose(lift: height, scaleX: 0.96, scaleY: 1.06)),
            (0.54, DevianBodyPose(scaleX: 1.05, scaleY: 0.93)),
            (0.68, DevianBodyPose(scaleY: 1.03)),
            (0.82, .rest),
        ])
    }
}
