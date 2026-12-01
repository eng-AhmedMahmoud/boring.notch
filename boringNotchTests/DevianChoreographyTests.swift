//
//  DevianChoreographyTests.swift
//  boringNotchTests
//

import CoreGraphics
import XCTest

final class DevianChoreographyTests: XCTestCase {
    // A 14" MacBook notch: 32 pt tall, ~185 pt wide.
    private let closed = DevianStageGeometry.closedNotch(earWidth: 22, gap: 165, spriteHeight: 26)
    private let open = DevianStageGeometry.openHeader(width: 160, spriteHeight: 26)

    private func situation(_ part: DevianDayPart, dayOff: Bool = false, ramadan: Bool = false, minute: Int? = nil) -> DevianSituation {
        let defaults: [DevianDayPart: Int] = [
            .night: 120, .morning: 7 * 60, .work: 10 * 60, .lunch: 13 * 60,
            .afternoon: 15 * 60, .evening: 19 * 60, .lateEvening: 23 * 60,
        ]
        let day = DevianDay(part: part, minute: minute ?? defaults[part]!, isFriday: dayOff, isWeekend: dayOff,
                            isRamadan: ramadan, holiday: nil, dayKey: 20261201)
        return DevianSituation(day: day)
    }

    // MARK: Stage

    func testClosedNotchStage() {
        XCTAssertEqual(closed.width, 30 * 2 + 165)
        XCTAssertEqual(closed.homes.count, 2)
        XCTAssertFalse(closed.isHidden(closed.homes[0]))
        XCTAssertFalse(closed.isHidden(closed.homes[1]))
        XCTAssertTrue(closed.isHidden(closed.width / 2), "the middle is behind the notch")
        for edge in closed.edges {
            XCTAssertTrue(closed.isHidden(closed.hiddenSpot(past: edge)))
            XCTAssertFalse(closed.isHidden(closed.peekSpot(at: edge)), "a sliver shows while peeking")
        }
    }

    func testOpenHeaderStartsBehindTheNotch() {
        let start = open.startState
        XCTAssertTrue(open.isHidden(start.x))
        XCTAssertEqual(start.facing, -1, "walks out leftwards")
    }

    // MARK: Gait

    func testWalkProfileEasesInCruisesAndEasesOut() {
        let profile = DevianGait.Profile(distance: 60, speed: 16)
        XCTAssertEqual(profile.distance(at: 0), 0)
        XCTAssertEqual(profile.distance(at: profile.duration), 60, accuracy: 1e-6)
        XCTAssertEqual(profile.peakSpeed, 16, accuracy: 1e-6)
        // Slow at both ends, cruising in the middle.
        let early = profile.distance(at: 0.1) - profile.distance(at: 0)
        let mid = profile.distance(at: profile.duration / 2 + 0.05) - profile.distance(at: profile.duration / 2 - 0.05)
        let late = profile.distance(at: profile.duration) - profile.distance(at: profile.duration - 0.1)
        XCTAssertLessThan(early, mid)
        XCTAssertLessThan(late, mid)
        // time(at:) inverts distance(at:).
        for s in stride(from: CGFloat(0), through: 60, by: 7.5) {
            XCTAssertEqual(profile.distance(at: profile.time(at: s)), s, accuracy: 1e-4)
        }
    }

    func testShortWalkNeverReachesCruise() {
        let profile = DevianGait.Profile(distance: 2, speed: 16)
        XCTAssertLessThan(profile.peakSpeed, 16)
        XCTAssertEqual(profile.cruise, 0, accuracy: 1e-9)
        XCTAssertEqual(profile.distance(at: profile.duration), 2, accuracy: 1e-6)
    }

    func testWalkWithoutEasingIsSteady() {
        let profile = DevianGait.Profile(distance: 32, speed: 16, easeIn: false, easeOut: false)
        XCTAssertEqual(profile.duration, 2, accuracy: 1e-9)
        XCTAssertEqual(profile.distance(at: 1), 16, accuracy: 1e-9)
    }

    func testWalkFramesFollowDistanceSoFeetDontSlide() throws {
        var random = DevianRandom(seed: 1)
        let start = DevianState(x: 20, facing: 1)
        let p = DevianChoreographer.performance(.wander(to: 120), from: start, on: open, in: situation(.work), random: &random)
        let walkFrames = p.frames.filter { $0.value.clip == .walk }
        let stride = DevianGait.strideLength(spriteHeight: 26) / 21
        XCTAssertEqual(Double(walkFrames.count), Double(100 / stride), accuracy: 1.5)
        // Steps come further apart while speeding up and slowing down.
        let gaps = zip(walkFrames, walkFrames.dropFirst()).map { $1.time - $0.time }
        let first = try XCTUnwrap(gaps.first)
        let middle = gaps[gaps.count / 2]
        let last = try XCTUnwrap(gaps.last)
        XCTAssertGreaterThan(first, middle)
        XCTAssertGreaterThan(last, middle)
        XCTAssertEqual(p.end.x, 120, accuracy: 1e-6)
        XCTAssertEqual(p.end.facing, 1)
    }

    func testWalkingBackwardsTurnsFirst() {
        var random = DevianRandom(seed: 2)
        let start = DevianState(x: 120, facing: 1)
        let p = DevianChoreographer.performance(.wander(to: 40), from: start, on: open, in: situation(.work), random: &random)
        XCTAssertEqual(p.end.facing, -1)
        // The turn passes through edge-on (scale 0) before any step is taken.
        let firstStep = p.frames.first { $0.value.clip == .walk }!.time
        let turnSamples = p.facing.filter { $0.time <= firstStep }.map(\.value)
        XCTAssertTrue(turnSamples.contains { abs($0) < 0.2 })
        XCTAssertEqual(turnSamples.last ?? 0, -1, accuracy: 1e-6)
    }

    // MARK: Performances

    func testEveryActionBuildsAWellFormedPerformance() {
        var random = DevianRandom(seed: 3)
        var actions: [DevianAction] = [.rest(3), .cross, .peek, .walkOut, .sleep(20), .wander(to: 60)]
        actions += DevianAct.allCases.map { .act($0) }
        for stage in [closed, open] {
            for action in actions {
                let start = action == .walkOut ? stage.startState : DevianState(x: stage.homes[0], facing: 1)
                let p = DevianChoreographer.performance(action, from: start, on: stage, in: situation(.work), random: &random)
                let label = "\(action) on \(stage.kind)"
                XCTAssertGreaterThan(p.duration, 0.1, label)
                XCTAssertEqual(p.frames.first?.time, 0, label)
                for track in [p.x.map(\.time), p.facing.map(\.time), p.body.map(\.time), p.propTilt.map(\.time), p.frames.map(\.time)] {
                    XCTAssertEqual(track, track.sorted(), "\(label): keyframes out of order")
                    XCTAssertLessThanOrEqual(track.last ?? 0, p.duration + 1e-9, label)
                }
                XCTAssertEqual(p.x.last?.time ?? 0, p.duration, accuracy: 1e-9, label)
                XCTAssertEqual(p.x.last?.value ?? 0, p.end.x, accuracy: 1e-6, label)
                for glyph in p.glyphs {
                    XCTAssertGreaterThanOrEqual(glyph.start, 0, label)
                    XCTAssertLessThanOrEqual(glyph.start, p.duration, label)
                }
                for span in p.props {
                    XCTAssertLessThanOrEqual(span.end, p.duration + 1e-9, label)
                }
                // Devian never wanders off the stage.
                for key in p.x {
                    XCTAssertGreaterThan(key.value, -stage.spriteSize.width, label)
                    XCTAssertLessThan(key.value, stage.width + stage.spriteSize.width * 2, label)
                }
            }
        }
    }

    func testCrossingGoesBehindTheNotchToTheOtherEar() {
        var random = DevianRandom(seed: 4)
        let start = DevianState(x: closed.homes[0], facing: 1)
        let p = DevianChoreographer.performance(.cross, from: start, on: closed, in: situation(.work), random: &random)
        XCTAssertEqual(p.end.x, closed.homes[1], accuracy: 1e-6)
        XCTAssertTrue(p.x.contains { closed.isHidden($0.value) }, "passes behind the notch")
        XCTAssertEqual(p.end.facing, -1, "turns to face the middle on arrival")
    }

    func testPeekShowsOnlyASliverThenComesBackOut() {
        var random = DevianRandom(seed: 5)
        let start = DevianState(x: closed.homes[0], facing: 1)
        let p = DevianChoreographer.performance(.peek, from: start, on: closed, in: situation(.work), random: &random)
        let edge = closed.edges[0]
        XCTAssertTrue(p.x.contains { closed.isHidden($0.value) }, "hides first")
        XCTAssertTrue(p.x.contains { abs($0.value - closed.peekSpot(at: edge)) < 0.01 }, "then peeks")
        XCTAssertEqual(p.end.x, closed.homes[0], accuracy: 1e-6)
        XCTAssertFalse(closed.isHidden(p.end.x))
    }

    func testSleepLeavesHimAsleepAndWakeWakesHim() {
        var random = DevianRandom(seed: 6)
        let asleep = DevianChoreographer.performance(.sleep(20), from: DevianState(x: 12), on: closed, in: situation(.night), random: &random)
        XCTAssertTrue(asleep.end.isAsleep)
        XCTAssertEqual(asleep.endPose, .asleep)
        XCTAssertTrue(asleep.glyphs.contains { $0.glyph == .z })
        XCTAssertTrue(asleep.frames.allSatisfy { $0.value.clip == .sleep })
        let woken = DevianChoreographer.performance(.act(.wake), from: asleep.end, on: closed, in: situation(.morning), random: &random)
        XCTAssertFalse(woken.end.isAsleep)
        XCTAssertTrue(woken.glyphs.contains { $0.glyph == .alert })
    }

    func testRoutineActsCarryTheirProps() {
        var random = DevianRandom(seed: 7)
        let start = DevianState(x: 60, facing: 1)
        let props: [(DevianAct, DevianProp)] = [(.coffee, .coffee), (.typing, .keyboard), (.lantern, .lantern)]
        for (act, prop) in props {
            let p = DevianChoreographer.performance(.act(act), from: start, on: open, in: situation(.work), random: &random)
            XCTAssertEqual(p.props.map(\.prop), [prop], "\(act)")
        }
        let shades = DevianChoreographer.performance(.act(.shadesRest), from: start, on: open, in: situation(.afternoon, dayOff: true), random: &random)
        XCTAssertTrue(shades.frames.allSatisfy { $0.value.clip == .shades })
    }

    func testIdleBlinksUseTheClosedEyeFrames() {
        var random = DevianRandom(seed: 8)
        let p = DevianChoreographer.performance(.rest(20), from: DevianState(x: 60), on: open, in: situation(.work), random: &random)
        XCTAssertTrue(p.frames.contains { $0.value.clip == .sleep }, "blinks within 20 s")
        XCTAssertTrue(p.frames.contains { $0.value.clip == .idle })
    }

    func testClosedNotchGlyphsShowInTheOtherEar() {
        var random = DevianRandom(seed: 9)
        let p = DevianChoreographer.performance(.act(.heart), from: DevianState(x: closed.homes[0]), on: closed, in: situation(.work), random: &random)
        let heart = try? XCTUnwrap(p.glyphs.first { $0.glyph == .heart })
        XCTAssertEqual(heart?.from.x ?? 0, closed.homes[1], accuracy: 1e-6)
        XCTAssertLessThan((heart?.to.y ?? 99), closed.spriteSize.height + 6, "stays inside the notch's height")
    }

    // MARK: Director

    private func run(_ director: inout DevianDirector, _ stage: DevianStageGeometry, _ situation: DevianSituation, count: Int = 400) -> [DevianAction] {
        var state = DevianState(x: stage.homes[0], facing: 1)
        var random = DevianRandom(seed: 99)
        return (0..<count).map { _ in
            let action = director.next(after: state, on: stage, in: situation)
            state = DevianChoreographer.performance(action, from: state, on: stage, in: situation, random: &random).end
            return action
        }
    }

    func testDirectorIsDeterministicForASeed() {
        var a = DevianDirector(seed: 7)
        var b = DevianDirector(seed: 7)
        XCTAssertEqual(run(&a, open, situation(.work), count: 60), run(&b, open, situation(.work), count: 60))
    }

    func testNightMeansSleep() {
        var director = DevianDirector(seed: 1)
        let actions = run(&director, closed, situation(.night), count: 50)
        XCTAssertTrue(actions.allSatisfy { if case .sleep = $0 { return true }; return false })
    }

    func testAwayMeansSleepEvenAtMidday() {
        var director = DevianDirector(seed: 2)
        var s = situation(.work)
        s.isUserAway = true
        XCTAssertTrue(run(&director, open, s, count: 30).allSatisfy { if case .sleep = $0 { return true }; return false })
    }

    func testWorkdaysTypeAndMorningsDrinkCoffee() {
        var director = DevianDirector(seed: 3)
        let work = run(&director, open, situation(.work))
        XCTAssertGreaterThan(work.filter { $0 == .act(.typing) }.count, 40)
        let morning = run(&director, open, situation(.morning))
        XCTAssertGreaterThan(morning.filter { $0 == .act(.coffee) }.count, 30)
    }

    func testSurprisesAreFrequentAndNeverRepeatBackToBack() {
        var director = DevianDirector(seed: 4)
        let actions = run(&director, open, situation(.evening), count: 600)
        let surprises = actions.compactMap { action -> DevianAct? in
            if case let .act(act) = action, DevianAct.surprises.contains(act) { return act }
            return nil
        }
        XCTAssertGreaterThan(surprises.count, 50)
        XCTAssertGreaterThan(Set(surprises).count, 6, "a good mix")
        XCTAssertTrue(zip(surprises, surprises.dropFirst()).allSatisfy { $0 != $1 })
    }

    func testRamadanFastingMeansNoCoffeeAndEveningsBringTheLantern() {
        var director = DevianDirector(seed: 5)
        let fasting = run(&director, open, situation(.work, ramadan: true, minute: 10 * 60))
        XCTAssertFalse(fasting.contains(.act(.coffee)))
        let evening = run(&director, open, situation(.evening, ramadan: true, minute: 20 * 60))
        XCTAssertGreaterThan(evening.filter { $0 == .act(.lantern) }.count, 30)
        let nightOwl = run(&director, open, situation(.night, ramadan: true, minute: 60), count: 100)
        XCTAssertFalse(nightOwl.contains { if case .sleep = $0 { return true }; return false }, "awake on Ramadan nights")
    }

    func testDaysOffBringShadesInsteadOfTyping() {
        var director = DevianDirector(seed: 6)
        let actions = run(&director, open, situation(.afternoon, dayOff: true))
        let shades = actions.filter { $0 == .act(.shadesRest) }.count
        let typing = actions.filter { $0 == .act(.typing) }.count
        XCTAssertGreaterThan(shades, 40)
        XCTAssertLessThan(typing * 3, shades, "typing is rare on days off")
    }

    func testDailyMomentsComeFirst() {
        var director = DevianDirector(seed: 7)
        var morning = situation(.morning)
        morning.morningStretchDue = true
        XCTAssertEqual(director.next(after: DevianState(x: 40), on: open, in: morning), .act(.stretch))

        var iftar = situation(.evening, ramadan: true, minute: 17 * 60 + 45)
        iftar.iftarDue = true
        XCTAssertEqual(director.next(after: DevianState(x: 40), on: open, in: iftar), .act(.celebrate))
    }

    func testMusicMakesHimDanceInTheOpenNotch() {
        var director = DevianDirector(seed: 8)
        var s = situation(.work)
        s.isMusicPlaying = true
        let dances = run(&director, open, s, count: 100).filter { $0 == .act(.dance) }.count
        XCTAssertGreaterThan(dances, 65)
    }

    func testClosedNotchMovementStaysInTheEars() {
        var director = DevianDirector(seed: 9)
        let actions = run(&director, closed, situation(.evening), count: 300)
        XCTAssertTrue(actions.contains(.cross))
        XCTAssertTrue(actions.contains(.peek))
        for case let .wander(target) in actions {
            XCTAssertFalse(closed.isHidden(target), "shuffles stay visible")
        }
    }
}
