//
//  DevianSpriteTests.swift
//  boringNotchTests
//

import AppKit
import ImageIO
import XCTest

// Logic tests: DevianSprite.swift is compiled straight into this bundle, so
// the sandboxed app never has to launch.

final class DevianSpriteTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)

    private func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    // MARK: - Frame sequencing

    func testLoopingClipAdvancesOneFramePerFrameTime() {
        let sequencer = DevianFrameSequencer(clip: .idle, startedAt: start)
        let frameTime = 1 / DevianClip.idle.framesPerSecond

        XCTAssertEqual(sequencer.frame(at: at(0)), 0)
        XCTAssertEqual(sequencer.frame(at: at(frameTime * 0.5)), 0)
        XCTAssertEqual(sequencer.frame(at: at(frameTime)), 1, "exact frame boundary must not round down")
        XCTAssertEqual(sequencer.frame(at: at(frameTime * 5.5)), 5)
        XCTAssertEqual(sequencer.frame(at: at(frameTime * 20.5)), 20)
    }

    func testLoopingClipWrapsToFirstFrame() {
        let sequencer = DevianFrameSequencer(clip: .walk, startedAt: start)
        let frameTime = 1 / DevianClip.walk.framesPerSecond

        XCTAssertEqual(sequencer.frame(at: at(frameTime * 21)), 0)
        XCTAssertEqual(sequencer.frame(at: at(frameTime * 23.5)), 2)
        XCTAssertFalse(sequencer.position(at: at(3600)).isFinished, "loops never finish")
    }

    func testSequenceIsDrivenByTimeNotTicks() {
        // A late tick skips ahead instead of playing every frame in turn.
        let sequencer = DevianFrameSequencer(clip: .idle, startedAt: start)
        let frames = [0.0, 0.05, 0.5, 0.51, 1.2].map { sequencer.frame(at: at($0)) }
        XCTAssertEqual(frames, [0, 0, 6, 6, 14])
    }

    func testOneShotHoldsLastFrameThenFinishes() {
        let sequencer = DevianFrameSequencer(clip: .wave, startedAt: start)
        let frameTime = 1 / DevianClip.wave.framesPerSecond

        XCTAssertEqual(sequencer.position(at: at(frameTime * 20.5)), .init(frame: 20, isFinished: false))
        XCTAssertEqual(sequencer.position(at: at(DevianClip.wave.duration + 0.01)), .init(frame: 20, isFinished: true))
        XCTAssertEqual(sequencer.position(at: at(60)), .init(frame: 20, isFinished: true))
    }

    func testSpeedScalesPlayback() {
        let fast = DevianFrameSequencer(clip: .idle, startedAt: start, speed: 1.5)
        let frameTime = 1 / DevianClip.idle.framesPerSecond
        XCTAssertEqual(fast.frame(at: at(frameTime * 4)), 6)
    }

    func testTimeBeforeStartShowsFirstFrame() {
        let sequencer = DevianFrameSequencer(clip: .idle, startedAt: start)
        XCTAssertEqual(sequencer.frame(at: at(-5)), 0)
    }

    func testClipRatesMatchTheSite() {
        XCTAssertEqual(DevianClip.idle.framesPerSecond, 12)
        XCTAssertEqual(DevianClip.walk.framesPerSecond, 16)
        XCTAssertEqual(DevianClip.wave.framesPerSecond, 20)
        XCTAssertEqual(DevianClip.sleep.framesPerSecond, 6)
        XCTAssertEqual(DevianClip.wave.duration, 21.0 / 20.0, accuracy: 1e-9)
        XCTAssertFalse(DevianClip.wave.loops)
    }

    func testImageNamesAreZeroPaddedInTheDevianNamespace() {
        XCTAssertEqual(DevianClip.idle.imageName(frame: 0), "Devian/idle_00")
        XCTAssertEqual(DevianClip.wave.imageName(frame: 20), "Devian/wave_20")
    }

    /// Every frame the sequencer can ask for is in the asset catalog, at
    /// 26x32 pt with @1x/@2x/@3x pixels, so switching clips never shifts Devian.
    func testEveryFrameIsInTheAssetCatalog() throws {
        let catalog = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("boringNotch/Assets.xcassets")
        for clip in DevianClip.allCases {
            for frame in 0..<clip.frameCount {
                let name = clip.imageName(frame: frame)
                let folder = catalog.appendingPathComponent("\(name).imageset")
                let leaf = folder.lastPathComponent.replacingOccurrences(of: ".imageset", with: "")
                for scale in 1...3 {
                    let png = folder.appendingPathComponent("\(leaf)@\(scale)x.png")
                    guard let source = CGImageSourceCreateWithURL(png as CFURL, nil),
                          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                    else {
                        XCTFail("missing \(png.path)")
                        continue
                    }
                    XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 26 * scale, png.lastPathComponent)
                    XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 32 * scale, png.lastPathComponent)
                }
            }
        }
    }

    // MARK: - Blinking

    func testBlinksAreShortAndRegular() {
        let schedule = DevianBlinkSchedule()
        let step = 0.01
        var blinkingSamples = 0
        var blinkStarts = 0
        var wasBlinking = false
        let span = 600.0
        for i in 0..<Int(span / step) {
            let blinking = schedule.isBlinking(at: Double(i) * step)
            if blinking { blinkingSamples += 1 }
            if blinking && !wasBlinking { blinkStarts += 1 }
            wasBlinking = blinking
        }
        let cycles = span / schedule.period
        // One blink per cycle, plus an occasional double blink.
        XCTAssertGreaterThanOrEqual(Double(blinkStarts), cycles * 0.95)
        XCTAssertLessThanOrEqual(Double(blinkStarts), cycles * 1.6)
        // Eyes are open the vast majority of the time.
        XCTAssertLessThan(Double(blinkingSamples) * step / span, 0.07)
    }

    func testBlinkScheduleIsDeterministic() {
        let a = DevianBlinkSchedule()
        let b = DevianBlinkSchedule()
        for t in stride(from: 0.0, to: 30, by: 0.05) {
            XCTAssertEqual(a.isBlinking(at: t), b.isBlinking(at: t))
        }
        XCTAssertFalse(a.isBlinking(at: -1))
    }

    // MARK: - Behaviour

    func testRestingDevianIdlesAndBlinks() {
        let pose = DevianBehavior.pose(for: DevianInputs())
        XCTAssertEqual(pose.clip, .idle)
        XCTAssertTrue(pose.blinks)
        XCTAssertNil(pose.glyph)
    }

    func testHoverOnClosedNotchWalks() {
        let pose = DevianBehavior.pose(for: DevianInputs(isHovering: true))
        XCTAssertEqual(pose.clip, .walk)
    }

    func testSleepyOnlyWhileClosed() {
        XCTAssertEqual(DevianBehavior.pose(for: DevianInputs(isSleepy: true)).clip, .sleep)
        XCTAssertEqual(DevianBehavior.pose(for: DevianInputs(isSleepy: true)).glyph, .sleep)
        XCTAssertEqual(DevianBehavior.pose(for: DevianInputs(isNotchOpen: true, isSleepy: true)).clip, .idle)
    }

    func testHoverWinsOverSleep() {
        XCTAssertEqual(DevianBehavior.pose(for: DevianInputs(isHovering: true, isSleepy: true)).clip, .walk)
    }

    func testMusicMakesTheOpenNotchDevianGroove() {
        let pose = DevianBehavior.pose(for: DevianInputs(isNotchOpen: true, isMusicPlaying: true))
        XCTAssertTrue(pose.grooves)
        XCTAssertEqual(pose.glyph, .music)
        XCTAssertGreaterThan(pose.speed, 1)
    }

    func testChargingShowsTheBolt() {
        XCTAssertEqual(DevianBehavior.pose(for: DevianInputs(isCharging: true)).glyph, .charging)
    }

    func testReactionsOverrideEverything() {
        let busy = DevianInputs(isNotchOpen: true, isHovering: true, isMusicPlaying: true, isCharging: true, isSleepy: true)
        var inputs = busy
        inputs.reaction = .celebrate
        XCTAssertEqual(DevianBehavior.pose(for: inputs), DevianPose(clip: .wave, glyph: .sparkle))
        inputs.reaction = .walkOut
        XCTAssertEqual(DevianBehavior.pose(for: inputs).clip, .walk)
        inputs.reaction = .wake
        XCTAssertEqual(DevianBehavior.pose(for: inputs).glyph, .alert)
    }

    func testOpeningPlaysWalkOutThenWave() {
        XCTAssertEqual(DevianReaction.walkOut.next, .wave)
        XCTAssertNil(DevianReaction.wave.next)
        XCTAssertEqual(DevianReaction.wave.duration, DevianClip.wave.duration, accuracy: 1e-9)
    }
}
