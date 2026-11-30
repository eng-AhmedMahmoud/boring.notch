//
//  DevianView.swift
//  boringNotch
//
//  Devian in the notch. One TimelineView drives the sprite frames, the music
//  bob and the little glyphs at the clip's own frame rate (12-24 fps), and
//  pauses when the displays sleep or the screen locks. Hops, tilts and turns
//  are SwiftUI springs that only run for the moment they play.
//

import AppKit
import SwiftUI

/// Devya silver (#D6DCE4), the accent devya.dev uses for Devian.
extension Color {
    static let devianSilver = Color(red: 214 / 255, green: 220 / 255, blue: 228 / 255)
}

/// Frames resolved once from the asset catalog, then reused every tick.
@MainActor
enum DevianFrames {
    /// Point size of every frame: the 78x96 px @3x crop.
    static let aspectRatio: CGFloat = 26.0 / 32.0

    private static var cache: [String: NSImage] = [:]

    static func image(_ clip: DevianClip, frame: Int) -> NSImage {
        let name = clip.imageName(frame: frame)
        if let cached = cache[name] { return cached }
        let image = NSImage(named: name) ?? NSImage(size: NSSize(width: 26, height: 32))
        cache[name] = image
        return image
    }
}

/// The closed notch with Devian standing in the left ear and its glyph in the
/// right one, laid out like the existing face animation.
struct DevianClosedNotchView: View {
    @EnvironmentObject var vm: BoringViewModel
    var isHovering: Bool

    var body: some View {
        let height = vm.effectiveClosedNotchHeight
        let spriteHeight = max(16, height - 6)
        let slotWidth = max(0, height - 12) + 2
        DevianStage(
            placement: .closedNotch(gap: vm.closedNotchSize.width - 20, slotWidth: slotWidth),
            spriteHeight: spriteHeight,
            isHovering: isHovering
        )
        .frame(height: height, alignment: .center)
    }
}

/// Devian beside the notch in the open header: walks out from behind the notch
/// and waves, grooves to music, cheers when files land on the shelf.
struct DevianHeaderView: View {
    @EnvironmentObject var vm: BoringViewModel

    var body: some View {
        // Same height as in the closed notch, but never taller than the header row.
        let headerHeight = max(24, vm.effectiveClosedNotchHeight)
        DevianStage(placement: .openHeader, spriteHeight: min(26, headerHeight - 4), isHovering: false)
            .padding(.trailing, 8)
            // Clip only sideways, so Devian appears to step out of the notch
            // while hops and glyphs above it stay visible.
            .mask(Rectangle().padding(.vertical, -40))
    }
}

private struct DevianStage: View {
    enum Placement: Equatable {
        case closedNotch(gap: CGFloat, slotWidth: CGFloat)
        case openHeader
    }

    let placement: Placement
    let spriteHeight: CGFloat
    let isHovering: Bool

    @ObservedObject private var devian = DevianController.shared
    @ObservedObject private var music = MusicManager.shared
    @ObservedObject private var battery = BatteryStatusViewModel.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var restStartedAt = Date()
    /// In the open header Devian starts tucked behind the notch's edge; making
    /// that the initial state (not a write in onAppear) lets the stride animate.
    @State private var walkInOffset: CGFloat

    private let blinks = DevianBlinkSchedule()

    init(placement: Placement, spriteHeight: CGFloat, isHovering: Bool) {
        self.placement = placement
        self.spriteHeight = spriteHeight
        self.isHovering = isHovering
        let tucked = placement == .openHeader ? spriteHeight * DevianFrames.aspectRatio * 1.6 : 0
        _walkInOffset = State(initialValue: tucked)
    }

    private var isOpen: Bool { placement == .openHeader }
    private var spriteWidth: CGFloat { spriteHeight * DevianFrames.aspectRatio }

    private var pose: DevianPose {
        DevianBehavior.pose(for: DevianInputs(
            isNotchOpen: isOpen,
            isHovering: isHovering,
            isMusicPlaying: music.isPlaying,
            isCharging: battery.isCharging,
            isSleepy: devian.isSleepy,
            reaction: devian.reaction
        ))
    }

    var body: some View {
        let pose = pose
        TimelineView(.animation(minimumInterval: 1 / tickRate(for: pose), paused: devian.isPaused)) { context in
            content(pose: pose, date: context.date)
        }
        .onAppear {
            devian.viewAppeared()
            if isOpen { walkOut() }
        }
        .onDisappear {
            devian.viewDisappeared()
            if isOpen { devian.notchDidClose() }
        }
        .onChange(of: isHovering) { _, hovering in
            devian.hoverChanged(hovering)
        }
    }

    @ViewBuilder
    private func content(pose: DevianPose, date: Date) -> some View {
        switch placement {
        case let .closedNotch(gap, slotWidth):
            HStack {
                figure(pose: pose, date: date)
                    .frame(width: slotWidth, height: spriteHeight)
                Rectangle()
                    .fill(.black)
                    .frame(width: gap)
                DevianGlyphView(glyph: glyph(for: pose), date: date, reactionStartedAt: devian.reactionStartedAt, size: 9)
                    .frame(width: slotWidth, height: spriteHeight)
            }
        case .openHeader:
            HStack(alignment: .top, spacing: 1) {
                DevianGlyphView(glyph: glyph(for: pose), date: date, reactionStartedAt: devian.reactionStartedAt, size: 8)
                    .frame(width: 12, height: spriteHeight * 0.6)
                figure(pose: pose, date: date)
                    .frame(width: spriteWidth, height: spriteHeight)
            }
        }
    }

    // MARK: - The robot

    private func figure(pose: DevianPose, date: Date) -> some View {
        let start = devian.reaction == nil ? restStartedAt : devian.reactionStartedAt
        let sequencer = DevianFrameSequencer(clip: pose.clip, startedAt: start, speed: pose.speed)
        let frame = sequencer.frame(at: date)
        let eyesShut = pose.blinks && blinks.isBlinking(at: date.timeIntervalSince(restStartedAt))
        let clip: DevianClip = eyesShut ? .sleep : pose.clip
        let beat = pose.grooves && !reduceMotion ? grooveBeat(at: date) : (bob: 0, tilt: 0)
        let facing: CGFloat = isOpen && devian.reaction == .walkOut ? -1 : 1
        let lean: CGFloat = isHovering && !reduceMotion ? 2 : 0

        return Image(nsImage: DevianFrames.image(clip, frame: frame))
            .resizable()
            .interpolation(.high)
            .antialiased(true)
            .aspectRatio(DevianFrames.aspectRatio, contentMode: .fit)
            .frame(width: spriteWidth, height: spriteHeight)
            .scaleEffect(x: facing, y: 1, anchor: .center)
            .animation(.spring(response: 0.22, dampingFraction: 0.72), value: facing)
            .rotationEffect(.degrees(beat.tilt), anchor: .bottom)
            .offset(x: walkInOffset + lean, y: beat.bob - (isHovering && !reduceMotion ? 1 : 0))
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: isHovering)
            .keyframeAnimator(initialValue: DevianMotion(), trigger: devian.reactionID) { view, motion in
                view
                    .scaleEffect(x: motion.scaleX, y: motion.scaleY, anchor: .bottom)
                    .rotationEffect(motion.tilt, anchor: .bottom)
                    .offset(y: motion.lift)
            } keyframes: { _ in
                DevianMotion.keyframes(
                    for: reduceMotion ? nil : devian.reaction,
                    hop: isOpen ? 4 : 2.5
                )
            }
    }

    private func walkOut() {
        devian.notchDidOpen()
        guard !reduceMotion else {
            walkInOffset = 0
            return
        }
        withAnimation(.spring(response: 0.5, dampingFraction: 0.9)) {
            walkInOffset = 0
        }
    }

    // MARK: - Timing

    /// Ticks only as often as the sprite or glyph needs; the floor of 12 fps
    /// keeps drifting glyphs smooth while sleeping (6 fps sprite).
    private func tickRate(for pose: DevianPose) -> Double {
        var rate = pose.clip.framesPerSecond * pose.speed
        if glyph(for: pose) != nil { rate = max(rate, 12) }
        if pose.grooves { rate = max(rate, 24) }
        if pose.blinks { rate = max(rate, 12) }
        return min(rate, 30)
    }

    /// Two bounces a second with a gentle side-to-side sway.
    private func grooveBeat(at date: Date) -> (bob: CGFloat, tilt: Double) {
        let t = date.timeIntervalSinceReferenceDate
        let bounce = abs(sin(t * .pi * 2))
        return (bob: -CGFloat(bounce) * 1.5, tilt: sin(t * .pi) * 3)
    }

    private func glyph(for pose: DevianPose) -> DevianGlyph? {
        // The closed notch shows music through its own live activity.
        if pose.glyph == .music && !isOpen { return nil }
        return pose.glyph
    }
}

/// Spring motion layered over the sprite frames for one-shot reactions.
private struct DevianMotion {
    var lift: CGFloat = 0
    var scaleX: CGFloat = 1
    var scaleY: CGFloat = 1
    var tilt: Angle = .zero

    /// Every reaction animates the same four tracks; the branching lives inside
    /// each track because KeyframesBuilder can't switch between whole timelines.
    @KeyframesBuilder<DevianMotion>
    static func keyframes(for reaction: DevianReaction?, hop: CGFloat) -> some Keyframes<DevianMotion> {
        KeyframeTrack(\.lift) {
            switch reaction {
            case .celebrate:
                // Crouch, spring up, land.
                CubicKeyframe(0.6, duration: 0.12)
                SpringKeyframe(-hop, duration: 0.24, spring: .snappy)
                SpringKeyframe(0, duration: 0.3, spring: .bouncy)
            case .wake:
                SpringKeyframe(-hop * 0.8, duration: 0.14, spring: .snappy)
                SpringKeyframe(0, duration: 0.4, spring: .bouncy)
            case .wave, .walkOut, nil:
                LinearKeyframe(0, duration: 0.01)
            }
        }
        KeyframeTrack(\.scaleY) {
            switch reaction {
            case .celebrate:
                // Squash on the crouch, stretch in the air, squash on landing.
                CubicKeyframe(0.9, duration: 0.12)
                CubicKeyframe(1.06, duration: 0.16)
                CubicKeyframe(0.94, duration: 0.18)
                SpringKeyframe(1, duration: 0.4, spring: .bouncy)
            case .wake:
                CubicKeyframe(1.08, duration: 0.12)
                SpringKeyframe(1, duration: 0.4, spring: .bouncy)
            case .wave, .walkOut, nil:
                LinearKeyframe(1, duration: 0.01)
            }
        }
        KeyframeTrack(\.scaleX) {
            switch reaction {
            case .celebrate:
                CubicKeyframe(1.06, duration: 0.12)
                CubicKeyframe(0.96, duration: 0.16)
                CubicKeyframe(1.05, duration: 0.18)
                SpringKeyframe(1, duration: 0.4, spring: .bouncy)
            case .wake, .wave, .walkOut, nil:
                LinearKeyframe(1, duration: 0.01)
            }
        }
        KeyframeTrack(\.tilt) {
            switch reaction {
            case .celebrate:
                CubicKeyframe(.degrees(-6), duration: 0.3)
                CubicKeyframe(.degrees(5), duration: 0.25)
                SpringKeyframe(.zero, duration: 0.4, spring: .bouncy)
            case .wave:
                // The rock devya.dev uses for "wave".
                CubicKeyframe(.degrees(-8), duration: 0.16)
                CubicKeyframe(.degrees(7), duration: 0.18)
                CubicKeyframe(.degrees(-5), duration: 0.18)
                SpringKeyframe(.zero, duration: 0.3, spring: .smooth)
            case .wake, .walkOut, nil:
                LinearKeyframe(.zero, duration: 0.01)
            }
        }
    }
}

/// The small symbol beside Devian: drifting z's, a pulsing bolt, a floating
/// note, a sparkle burst, a startled "!". Positioned from the shared clock.
private struct DevianGlyphView: View {
    let glyph: DevianGlyph?
    let date: Date
    let reactionStartedAt: Date
    let size: CGFloat

    var body: some View {
        let t = date.timeIntervalSinceReferenceDate
        ZStack {
            switch glyph {
            case .sleep:
                ForEach(0..<2, id: \.self) { i in
                    let phase = (t / 2.4 + Double(i) * 0.5).truncatingRemainder(dividingBy: 1)
                    Text("z")
                        .font(.system(size: size * (0.75 + phase * 0.45), weight: .heavy, design: .rounded))
                        .offset(x: CGFloat(phase) * 4 - 2, y: size * 0.6 - CGFloat(phase) * size * 1.3)
                        .opacity(sin(phase * .pi))
                }
            case .charging:
                Image(systemName: "bolt.fill")
                    .font(.system(size: size, weight: .bold))
                    .opacity(0.55 + 0.45 * (0.5 + 0.5 * sin(t * .pi * 2 / 1.6)))
            case .music:
                let phase = (t / 1.8).truncatingRemainder(dividingBy: 1)
                Image(systemName: "music.note")
                    .font(.system(size: size, weight: .semibold))
                    .offset(x: CGFloat(sin(phase * .pi * 2)) * 1.5, y: size * 0.4 - CGFloat(phase) * size)
                    .opacity(sin(phase * .pi))
            case .sparkle:
                let e = max(0, date.timeIntervalSince(reactionStartedAt))
                let progress = min(1, e / 0.9)
                ForEach(0..<4, id: \.self) { i in
                    let angle = Angle.degrees(-150 + Double(i) * 40).radians
                    let distance = 2 + CGFloat(progress) * size * 1.1
                    Image(systemName: "sparkle")
                        .font(.system(size: size * (i.isMultiple(of: 2) ? 0.9 : 0.65), weight: .bold))
                        .offset(x: CGFloat(cos(angle)) * distance, y: CGFloat(sin(angle)) * distance + size * 0.3)
                        .opacity(1 - progress)
                        .scaleEffect(0.6 + 0.6 * (1 - progress))
                }
            case .alert:
                let e = max(0, date.timeIntervalSince(reactionStartedAt))
                Text("!")
                    .font(.system(size: size * 1.2, weight: .black, design: .rounded))
                    .scaleEffect(e < 0.15 ? 0.6 + e / 0.15 * 0.6 : 1.2 - min(0.2, (e - 0.15)))
                    .opacity(e < 0.45 ? 1 : max(0, 1 - (e - 0.45) / 0.15))
            case nil:
                EmptyView()
            }
        }
        .foregroundStyle(Color.devianSilver)
        .allowsHitTesting(false)
    }
}

#Preview("Closed notch") {
    DevianClosedNotchView(isHovering: false)
        .environmentObject(BoringViewModel())
        .padding()
        .background(.black)
}
