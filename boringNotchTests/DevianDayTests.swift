//
//  DevianDayTests.swift
//  boringNotchTests
//

import XCTest

final class DevianDayTests: XCTestCase {
    private var cairo: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Africa/Cairo")!
        calendar.locale = Locale(identifier: "en_EG")  // Friday-Saturday weekend
        return calendar
    }

    private func day(_ y: Int, _ m: Int, _ d: Int, _ hour: Int, _ minute: Int = 0) -> DevianDay {
        let date = cairo.date(from: DateComponents(year: y, month: m, day: d, hour: hour, minute: minute))!
        return DevianDay.at(date, calendar: cairo)
    }

    // 2026-12-01 is a Tuesday, outside Ramadan.
    func testWorkdayRoutine() {
        XCTAssertEqual(day(2026, 12, 1, 3).part, .night)
        XCTAssertEqual(day(2026, 12, 1, 6).part, .morning)
        XCTAssertEqual(day(2026, 12, 1, 10).part, .work)
        XCTAssertEqual(day(2026, 12, 1, 13).part, .lunch)
        XCTAssertEqual(day(2026, 12, 1, 15).part, .afternoon)
        XCTAssertEqual(day(2026, 12, 1, 19).part, .evening)
        XCTAssertEqual(day(2026, 12, 1, 23).part, .lateEvening)
        XCTAssertFalse(day(2026, 12, 1, 10).isDayOff)
        XCTAssertTrue(day(2026, 12, 1, 3).isBedtime)
    }

    func testFridaySleepsInAndIsADayOff() {
        let friday = day(2026, 12, 4, 7)
        XCTAssertTrue(friday.isFriday)
        XCTAssertTrue(friday.isWeekend)
        XCTAssertTrue(friday.isDayOff)
        XCTAssertEqual(friday.part, .night, "sleeps in until 08:30 on days off")
        XCTAssertEqual(day(2026, 12, 4, 9).part, .morning)
        XCTAssertEqual(day(2026, 12, 4, 11).part, .work)
    }

    func testSaturdayIsWeekendButNotFriday() {
        let saturday = day(2026, 12, 5, 15)
        XCTAssertFalse(saturday.isFriday)
        XCTAssertTrue(saturday.isWeekend)
        XCTAssertTrue(saturday.isDayOff)
    }

    // Ramadan 1448 runs 2027-02-08 ... 2027-03-08 (Umm al-Qura).
    func testRamadan() {
        XCTAssertFalse(day(2027, 2, 7, 12).isRamadan)
        let fasting = day(2027, 2, 20, 13)
        XCTAssertTrue(fasting.isRamadan)
        XCTAssertTrue(fasting.isFasting)
        XCTAssertFalse(fasting.isIftarTime)

        let iftar = day(2027, 2, 20, 18)
        XCTAssertTrue(iftar.isIftarTime)
        XCTAssertFalse(iftar.isFasting)

        let lateNight = day(2027, 2, 20, 1)
        XCTAssertTrue(lateNight.isRamadanNightOwl)
        XCTAssertFalse(lateNight.isBedtime, "Ramadan nights are lively")

        let suhoor = day(2027, 2, 20, 3)
        XCTAssertTrue(suhoor.isSuhoor)

        let afterFajr = day(2027, 2, 20, 6)
        XCTAssertEqual(afterFajr.part, .night)
        XCTAssertTrue(afterFajr.isBedtime, "asleep after fajr until 08:00")
    }

    func testEids() {
        XCTAssertEqual(day(2027, 3, 9, 12).holiday, .eidAlFitr)
        XCTAssertEqual(day(2027, 3, 11, 12).holiday, .eidAlFitr)
        XCTAssertNil(day(2027, 3, 12, 12).holiday)
        XCTAssertEqual(day(2027, 5, 16, 12).holiday, .eidAlAdha)
        XCTAssertTrue(day(2027, 5, 16, 12).isDayOff)
    }

    func testDayKeyChangesDaily() {
        XCTAssertEqual(day(2026, 12, 1, 1).dayKey, day(2026, 12, 1, 23).dayKey)
        XCTAssertNotEqual(day(2026, 12, 1, 23).dayKey, day(2026, 12, 2, 1).dayKey)
    }
}
