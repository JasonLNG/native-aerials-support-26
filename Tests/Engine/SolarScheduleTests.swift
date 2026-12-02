import Foundation
import Testing

nonisolated struct SolarScheduleTests {
	private static func utcDate(year: Int, month: Int, day: Int, hour: Int, minute: Int = 0) -> Date {
		var components = DateComponents()
		components.calendar = Calendar(identifier: .gregorian)
		components.timeZone = TimeZone(secondsFromGMT: 0)
		components.year = year
		components.month = month
		components.day = day
		components.hour = hour
		components.minute = minute
		return components.date!
	}

	@Test func parsesISO6709AndZoneTabCoordinates() throws {
		let shanghai = try #require(SolarCoordinates.parseISO6709("+3114+12128"))
		#expect(abs(shanghai.latitude - (31 + 14.0 / 60)) < 0.001)
		#expect(abs(shanghai.longitude - (121 + 28.0 / 60)) < 0.001)

		let losAngeles = try #require(SolarCoordinates.parseISO6709("+340308-1181434"))
		#expect(abs(losAngeles.latitude - 34.0522) < 0.001)
		#expect(abs(losAngeles.longitude - (-118.2428)) < 0.001)

		let sydney = try #require(SolarCoordinates.parseISO6709("-3352+15113"))
		#expect(sydney.latitude < -33 && sydney.longitude > 151)

		#expect(SolarCoordinates.parseISO6709("invalid") == nil)
		#expect(SolarCoordinates.parse("31.23, 121.47") == SolarCoordinates(latitude: 31.23, longitude: 121.47))
		#expect(SolarCoordinates.parse("95, 10") == nil && SolarCoordinates.parse("10, 200") == nil)

		if FileManager.default.fileExists(atPath: SolarCoordinates.zoneTabFile.path) {
			let lookedUp = try #require(SolarCoordinates.fromZoneTab(identifier: "Asia/Shanghai"))
			#expect(abs(lookedUp.latitude - 31.233) < 0.05 && abs(lookedUp.longitude - 121.467) < 0.05)
			let london = try #require(SolarCoordinates.fromZoneTab(identifier: "Europe/London"))
			#expect(abs(london.latitude - 51.5) < 0.1 && abs(london.longitude) < 0.5)
		}
	}

	@Test func transitionsThroughAllFourRolesInMidLatitudes() {
		let shanghai = SolarCoordinates(latitude: 31.233, longitude: 121.467)
		// 2026-11-26 in UTC+8:
		// 02:00 CST = 18:00 UTC (prev day) -> night
		// 07:00 CST = 23:00 UTC (prev day) -> morning
		// 12:00 CST = 04:00 UTC -> day
		// 16:30 CST = 08:30 UTC -> evening
		// 21:00 CST = 13:00 UTC -> night
		#expect(SolarSchedule.role(at: Self.utcDate(year: 2026, month: 11, day: 25, hour: 18), coordinates: shanghai) == .night)
		#expect(SolarSchedule.role(at: Self.utcDate(year: 2026, month: 11, day: 25, hour: 23), coordinates: shanghai) == .morning)
		#expect(SolarSchedule.role(at: Self.utcDate(year: 2026, month: 11, day: 26, hour: 4), coordinates: shanghai) == .day)
		#expect(SolarSchedule.role(at: Self.utcDate(year: 2026, month: 11, day: 26, hour: 8, minute: 30), coordinates: shanghai) == .evening)
		#expect(SolarSchedule.role(at: Self.utcDate(year: 2026, month: 11, day: 26, hour: 13), coordinates: shanghai) == .night)

		// Southern hemisphere summer (Sydney, UTC+11 in December)
		let sydney = SolarCoordinates(latitude: -33.867, longitude: 151.217)
		#expect(SolarSchedule.role(at: Self.utcDate(year: 2026, month: 12, day: 21, hour: 15), coordinates: sydney) == .night)
		#expect(SolarSchedule.role(at: Self.utcDate(year: 2026, month: 12, day: 21, hour: 19), coordinates: sydney) == .morning)
		#expect(SolarSchedule.role(at: Self.utcDate(year: 2026, month: 12, day: 22, hour: 2), coordinates: sydney) == .day)
		#expect(SolarSchedule.role(at: Self.utcDate(year: 2026, month: 12, day: 22, hour: 8, minute: 30), coordinates: sydney) == .evening)
	}

	@Test func handlesPolarAndHighLatitudeExtremes() {
		let arctic = SolarCoordinates(latitude: 78.22, longitude: 15.65)
		// Polar night in December
		#expect(SolarSchedule.role(at: Self.utcDate(year: 2026, month: 12, day: 21, hour: 11), coordinates: arctic) == .night)
		// Midnight sun in June
		#expect(SolarSchedule.role(at: Self.utcDate(year: 2026, month: 6, day: 21, hour: 11), coordinates: arctic) == .day)
		// High-latitude winter with low solar noon (~8 deg in Stockholm) still reaches .day near noon
		let stockholm = SolarCoordinates(latitude: 59.33, longitude: 18.07)
		#expect(SolarSchedule.role(at: Self.utcDate(year: 2026, month: 12, day: 21, hour: 11), coordinates: stockholm) == .day)
	}

	@Test func parsesClockTimesAndResolvesFixedSchedule() throws {
		#expect(ClockTime.parse("06:00") == ClockTime(hour: 6, minute: 0))
		#expect(ClockTime.parse("6:5") == ClockTime(hour: 6, minute: 5))
		#expect(ClockTime.parse("17：30") == ClockTime(hour: 17, minute: 30))
		#expect(ClockTime.parse("19") == ClockTime(hour: 19, minute: 0))
		#expect(ClockTime.parse("24:00") == nil && ClockTime.parse("12:60") == nil && ClockTime.parse("abc") == nil && ClockTime.parse("12:") == nil)

		let shanghai = try #require(TimeZone(identifier: "Asia/Shanghai"))
		let schedule = FixedSchedule(
			morning: ClockTime(hour: 6, minute: 0),
			day: ClockTime(hour: 12, minute: 0),
			evening: ClockTime(hour: 17, minute: 0),
			night: ClockTime(hour: 19, minute: 0)
		)
		#expect(schedule.isValid)
		// Test in UTC+8 (subtract 8h for UTC)
		#expect(schedule.role(at: Self.utcDate(year: 2026, month: 11, day: 25, hour: 21, minute: 59), timeZone: shanghai) == .night)   // 05:59
		#expect(schedule.role(at: Self.utcDate(year: 2026, month: 11, day: 25, hour: 22, minute: 0), timeZone: shanghai) == .morning)  // 06:00
		#expect(schedule.role(at: Self.utcDate(year: 2026, month: 11, day: 26, hour: 3, minute: 59), timeZone: shanghai) == .morning)  // 11:59
		#expect(schedule.role(at: Self.utcDate(year: 2026, month: 11, day: 26, hour: 4, minute: 0), timeZone: shanghai) == .day)       // 12:00
		#expect(schedule.role(at: Self.utcDate(year: 2026, month: 11, day: 26, hour: 8, minute: 59), timeZone: shanghai) == .day)      // 16:59
		#expect(schedule.role(at: Self.utcDate(year: 2026, month: 11, day: 26, hour: 9, minute: 0), timeZone: shanghai) == .evening)   // 17:00
		#expect(schedule.role(at: Self.utcDate(year: 2026, month: 11, day: 26, hour: 10, minute: 59), timeZone: shanghai) == .evening) // 18:59
		#expect(schedule.role(at: Self.utcDate(year: 2026, month: 11, day: 26, hour: 11, minute: 0), timeZone: shanghai) == .night)    // 19:00

		// Past-midnight night switch wraps cleanly
		let lateNight = FixedSchedule(
			morning: ClockTime(hour: 6, minute: 0),
			day: ClockTime(hour: 12, minute: 0),
			evening: ClockTime(hour: 17, minute: 0),
			night: ClockTime(hour: 0, minute: 30)
		)
		#expect(lateNight.isValid)
		#expect(lateNight.role(at: Self.utcDate(year: 2026, month: 11, day: 25, hour: 16, minute: 15), timeZone: shanghai) == .evening) // 00:15
		#expect(lateNight.role(at: Self.utcDate(year: 2026, month: 11, day: 25, hour: 16, minute: 30), timeZone: shanghai) == .night)   // 00:30

		// Duplicate switch times are rejected
		let duplicate = FixedSchedule(
			morning: ClockTime(hour: 6, minute: 0),
			day: ClockTime(hour: 12, minute: 0),
			evening: ClockTime(hour: 17, minute: 0),
			night: ClockTime(hour: 17, minute: 0)
		)
		#expect(!duplicate.isValid)
	}
}
