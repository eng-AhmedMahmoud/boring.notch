//
//  DevianDay.swift
//  boringNotch
//
//  Where in the day (and the year) Devian is: it shapes his routine.
//  Pure: everything comes from a date and calendars, so it's unit-tested.
//

import Foundation

enum DevianDayPart: String, CaseIterable, Sendable {
    /// Asleep (Ramadan: lively until suhoor ends, see `isRamadanNightOwl`).
    case night
    /// Stretching and coffee.
    case morning
    /// Typing away.
    case work
    case lunch
    /// More work, an afternoon coffee.
    case afternoon
    /// Winding down, wandering, a little dancing.
    case evening
    /// Yawning and dozing off.
    case lateEvening
}

enum DevianHoliday: String, Equatable, Sendable {
    case eidAlFitr, eidAlAdha
}

struct DevianDay: Equatable, Sendable {
    var part: DevianDayPart
    /// Minutes since local midnight.
    var minute: Int
    var isFriday: Bool
    /// The region's weekend (Friday and Saturday in Egypt).
    var isWeekend: Bool
    var isRamadan: Bool
    var holiday: DevianHoliday?
    /// A number that changes once a day, for "once a day" moments.
    var dayKey: Int

    var isDayOff: Bool { isFriday || isWeekend || holiday != nil }

    /// Ramadan nights are lively: awake with a lantern until suhoor ends.
    var isRamadanNightOwl: Bool { isRamadan && minute < Self.suhoorEnds }
    /// Suhoor, the meal before dawn.
    var isSuhoor: Bool { isRamadan && (Self.suhoorStarts..<Self.suhoorEnds).contains(minute) }
    /// From the end of suhoor until iftar: no coffee.
    var isFasting: Bool { isRamadan && minute >= Self.suhoorEnds && minute < Self.iftar }
    /// The window after sunset when Devian breaks his fast.
    var isIftarTime: Bool { isRamadan && (Self.iftar..<(Self.iftar + 120)).contains(minute) }
    /// Devian should be asleep.
    var isBedtime: Bool { part == .night && !isRamadanNightOwl }

    // Fixed approximations: there is no location, so no real prayer times.
    static let suhoorStarts = 2 * 60 + 30
    static let suhoorEnds = 4 * 60 + 30
    static let iftar = 17 * 60 + 30

    static func at(_ date: Date, calendar: Calendar = .current) -> DevianDay {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        gregorian.locale = calendar.locale
        var hijri = Calendar(identifier: .islamicUmmAlQura)
        hijri.timeZone = calendar.timeZone

        let time = gregorian.dateComponents([.hour, .minute, .weekday, .year, .month, .day], from: date)
        let minute = (time.hour ?? 0) * 60 + (time.minute ?? 0)
        let isFriday = time.weekday == 6
        let isWeekend = gregorian.isDateInWeekend(date)

        let lunar = hijri.dateComponents([.month, .day], from: date)
        let isRamadan = lunar.month == 9
        var holiday: DevianHoliday?
        if lunar.month == 10, let day = lunar.day, (1...3).contains(day) { holiday = .eidAlFitr }
        if lunar.month == 12, let day = lunar.day, (10...13).contains(day) { holiday = .eidAlAdha }

        let dayOff = isFriday || isWeekend || holiday != nil
        let part = Self.part(minute: minute, dayOff: dayOff, ramadan: isRamadan)
        let dayKey = (time.year ?? 0) * 10_000 + (time.month ?? 0) * 100 + (time.day ?? 0)
        return DevianDay(
            part: part, minute: minute, isFriday: isFriday, isWeekend: isWeekend,
            isRamadan: isRamadan, holiday: holiday, dayKey: dayKey
        )
    }

    static func part(minute: Int, dayOff: Bool, ramadan: Bool) -> DevianDayPart {
        // Sleeping in on days off, and after fajr in Ramadan.
        let wakeUp = ramadan ? 8 * 60 : (dayOff ? 8 * 60 + 30 : 5 * 60 + 30)
        let workStarts = dayOff ? 10 * 60 + 30 : 9 * 60
        switch minute {
        case ..<wakeUp: return .night
        case ..<workStarts: return .morning
        case ..<(12 * 60 + 30): return .work
        case ..<(13 * 60 + 30): return .lunch
        case ..<(17 * 60 + 30): return .afternoon
        case ..<(21 * 60 + 30): return .evening
        default: return .lateEvening
        }
    }
}
