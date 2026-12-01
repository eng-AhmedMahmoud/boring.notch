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
    /// The idle frames with the eyes shut: blinks, dozing, nights.
    case sleep
    /// The idle frames in sunglasses: Friday and weekend afternoons.
    case shades
    /// Stepping loop (a march in place: the stage moves him).
    case walk
    /// One-shot crouch and arm swing (the source pack's "jump").
    case wave

    var frameCount: Int { 21 }

    /// Playback rate. idle/walk/wave match devya.dev (12/16/20 fps); sleep runs
    /// at half the idle rate so the breathing reads as drowsy.
    var framesPerSecond: Double {
        switch self {
        case .idle, .shades: 12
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

/// One frame of one clip.
struct DevianFrameRef: Hashable, Sendable {
    var clip: DevianClip
    var index: Int

    var imageName: String { clip.imageName(frame: index) }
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
    /// Playback multiplier.
    var speed: Double = 1

    func position(at date: Date) -> Position {
        position(after: date.timeIntervalSince(startedAt))
    }

    func position(after elapsed: TimeInterval) -> Position {
        let scaled = max(0, elapsed) * max(0, speed)
        // The epsilon keeps exact frame boundaries from rounding down a frame.
        let raw = Int((scaled * clip.framesPerSecond + 1e-6).rounded(.down))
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
        let hash = DevianRandom.mix(seed &+ cycle)
        // Leave room for a double blink at the end of the cycle.
        let window = max(0, period - 2 * blinkDuration - doubleBlinkGap)
        let offset = window * Double(hash & 0xFFFF) / Double(0xFFFF)
        if local >= offset && local < offset + blinkDuration { return true }
        let isDouble = (hash >> 16) % 4 == 0
        let second = offset + blinkDuration + doubleBlinkGap
        return isDouble && local >= second && local < second + blinkDuration
    }
}

/// Small deterministic random source (SplitMix64), so choreography is
/// reproducible in tests and varied in the app.
struct DevianRandom: Sendable {
    private(set) var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        return Self.mix(state)
    }

    /// Uniform in [0, 1).
    mutating func unit() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }

    mutating func range(_ bounds: ClosedRange<Double>) -> Double {
        bounds.lowerBound + unit() * (bounds.upperBound - bounds.lowerBound)
    }

    mutating func chance(_ probability: Double) -> Bool {
        unit() < probability
    }

    /// SplitMix64 finaliser.
    static func mix(_ value: UInt64) -> UInt64 {
        var z = value &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
