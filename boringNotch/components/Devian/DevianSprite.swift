//
//  DevianSprite.swift
//  boringNotch
//
//  Devian is Devya's little silver robot. The frames live in
//  Assets.xcassets/Devian and are cut from the strips devya.dev ships
//  (Foozle "Cute Robot", CC0) by scripts/devian/cut_sprites.py.
//  Everything in this file is pure timing logic so it can be unit-tested.
//

import Foundation

/// A run of frames in the asset catalog named `Devian/<clip>_NN`.
enum DevianClip: String, CaseIterable, Sendable {
    /// Standing and breathing.
    case idle
    /// The idle frames with the eyes shut: blinks and the sleepy state.
    case sleep
    /// Stepping loop.
    case walk
    /// One-shot arm swing with a crouch (the source pack's "jump").
    case wave

    var frameCount: Int { 21 }

    /// Playback rate. idle/walk/wave match devya.dev (12/16/20 fps); sleep runs
    /// at half the idle rate so the breathing reads as drowsy.
    var framesPerSecond: Double {
        switch self {
        case .idle: 12
        case .sleep: 6
        case .walk: 16
        case .wave: 20
        }
    }

    var loops: Bool { self != .wave }

    /// Length of one pass through the clip.
    var duration: TimeInterval { Double(frameCount) / framesPerSecond }

    func imageName(frame: Int) -> String {
        String(format: "Devian/%@_%02d", rawValue, frame)
    }
}

/// Picks the frame to show from elapsed time, never from a tick count, so a
/// late or dropped display tick skips a frame instead of slowing Devian down.
struct DevianFrameSequencer: Equatable, Sendable {
    struct Position: Equatable, Sendable {
        let frame: Int
        /// True once a one-shot clip has shown its last frame for a full frame time.
        let isFinished: Bool
    }

    let clip: DevianClip
    let startedAt: Date
    /// Playback multiplier (music makes Devian breathe faster).
    var speed: Double = 1

    func position(at date: Date) -> Position {
        let elapsed = max(0, date.timeIntervalSince(startedAt)) * max(0, speed)
        // The epsilon keeps exact frame boundaries from rounding down a frame.
        let raw = Int((elapsed * clip.framesPerSecond + 1e-6).rounded(.down))
        if clip.loops {
            return Position(frame: raw % clip.frameCount, isFinished: false)
        }
        let last = clip.frameCount - 1
        return Position(frame: min(raw, last), isFinished: raw > last)
    }

    func frame(at date: Date) -> Int { position(at: date).frame }
}

/// When Devian blinks while idle. One blink per `period`, at an offset that
/// varies per cycle (and sometimes doubles up), so it never looks metronomic.
/// Deterministic for a given seed, and O(1) per lookup.
struct DevianBlinkSchedule: Sendable {
    var period: TimeInterval = 4.2
    var blinkDuration: TimeInterval = 0.14
    var doubleBlinkGap: TimeInterval = 0.12
    var seed: UInt64 = 0xDE71A

    func isBlinking(at elapsed: TimeInterval) -> Bool {
        guard elapsed >= 0, period > 0 else { return false }
        let cycle = UInt64(elapsed / period)
        let local = elapsed - Double(cycle) * period
        let hash = Self.mix(seed &+ cycle)
        // Leave room for a double blink at the end of the cycle.
        let window = max(0, period - 2 * blinkDuration - doubleBlinkGap)
        let offset = window * Double(hash & 0xFFFF) / Double(0xFFFF)
        if local >= offset && local < offset + blinkDuration { return true }
        let isDouble = (hash >> 16) % 4 == 0
        let second = offset + blinkDuration + doubleBlinkGap
        return isDouble && local >= second && local < second + blinkDuration
    }

    /// SplitMix64 finaliser.
    private static func mix(_ value: UInt64) -> UInt64 {
        var z = value &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A short scripted moment that plays over Devian's resting state.
enum DevianReaction: Equatable, Sendable {
    /// Steps out from behind the notch when it opens.
    case walkOut
    /// Waves hello.
    case wave
    /// Hops and sparkles: charger plugged in, files dropped on the shelf.
    case celebrate
    /// Startled awake from a nap.
    case wake

    var clip: DevianClip {
        switch self {
        case .walkOut: .walk
        case .wave, .celebrate: .wave
        case .wake: .idle
        }
    }

    var duration: TimeInterval {
        switch self {
        case .walkOut: 0.55
        case .wave, .celebrate: DevianClip.wave.duration
        case .wake: 0.6
        }
    }

    /// What plays straight after, if anything.
    var next: DevianReaction? {
        switch self {
        case .walkOut: .wave
        default: nil
        }
    }

    var glyph: DevianGlyph? {
        switch self {
        case .celebrate: .sparkle
        case .wake: .alert
        default: nil
        }
    }
}

/// Small symbol drawn beside Devian to say what it is reacting to.
enum DevianGlyph: Equatable, Sendable {
    case sleep, charging, music, sparkle, alert
}

/// What Devian is doing right now, resolved from what the app is doing.
struct DevianPose: Equatable, Sendable {
    var clip: DevianClip
    var speed: Double = 1
    var glyph: DevianGlyph?
    /// Bob in time with music.
    var grooves: Bool = false
    /// Blinks happen only while resting with eyes open.
    var blinks: Bool = false
}

struct DevianInputs: Equatable, Sendable {
    var isNotchOpen = false
    var isHovering = false
    var isMusicPlaying = false
    var isCharging = false
    var isSleepy = false
    var reaction: DevianReaction?
}

enum DevianBehavior {
    /// No keyboard or mouse input for this long and Devian dozes off.
    static let sleepyAfter: TimeInterval = 180

    static func pose(for inputs: DevianInputs) -> DevianPose {
        if let reaction = inputs.reaction {
            return DevianPose(clip: reaction.clip, glyph: reaction.glyph)
        }
        if inputs.isHovering && !inputs.isNotchOpen {
            return DevianPose(clip: .walk)
        }
        if inputs.isSleepy && !inputs.isNotchOpen {
            return DevianPose(clip: .sleep, glyph: .sleep)
        }
        if inputs.isMusicPlaying && inputs.isNotchOpen {
            return DevianPose(clip: .idle, speed: 1.5, glyph: .music, grooves: true, blinks: true)
        }
        if inputs.isCharging {
            return DevianPose(clip: .idle, glyph: .charging, blinks: true)
        }
        return DevianPose(clip: .idle, blinks: true)
    }
}
