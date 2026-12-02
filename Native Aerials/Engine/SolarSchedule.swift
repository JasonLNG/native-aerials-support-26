import Darwin
import Foundation

nonisolated struct SolarCoordinates: Equatable, Sendable {
	static let fallbackLatitude = 37.7749
	static let zoneTabFile = URL(filePath: "/usr/share/zoneinfo/zone.tab")

	let latitude: Double
	let longitude: Double

	private static let cachedZoneTable: [String: SolarCoordinates] = loadZoneTab(from: zoneTabFile)

	static func parse(_ text: String) -> SolarCoordinates? {
		let parts = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
		guard parts.count == 2,
			let latitude = Double(parts[0]),
			let longitude = Double(parts[1]),
			latitude.isFinite, longitude.isFinite,
			(-90...90).contains(latitude),
			(-180...180).contains(longitude)
		else {
			return nil
		}
		return SolarCoordinates(latitude: latitude, longitude: longitude)
	}

	static func current(timeZone: TimeZone = .current, at date: Date = .now) -> SolarCoordinates {
		if let coordinates = cachedZoneTable[timeZone.identifier] {
			return coordinates
		}
		let longitude = min(max(Double(timeZone.secondsFromGMT(for: date)) / 240.0, -180.0), 180.0)
		return SolarCoordinates(latitude: fallbackLatitude, longitude: longitude)
	}

	static func fromZoneTab(identifier: String, file: URL = zoneTabFile) -> SolarCoordinates? {
		if file == zoneTabFile {
			return cachedZoneTable[identifier]
		}
		return loadZoneTab(from: file)[identifier]
	}

	static func parseISO6709(_ token: String) -> SolarCoordinates? {
		guard let firstSign = token.first, firstSign == "+" || firstSign == "-" else {
			return nil
		}
		let rest = token.dropFirst()
		guard let split = rest.firstIndex(where: { $0 == "+" || $0 == "-" }) else {
			return nil
		}
		let latPart = String(token[..<split])
		let lonPart = String(token[split...])
		guard let latitude = parseDMS(latPart, degreeDigits: 2),
			let longitude = parseDMS(lonPart, degreeDigits: 3),
			(-90...90).contains(latitude),
			(-180...180).contains(longitude)
		else {
			return nil
		}
		return SolarCoordinates(latitude: latitude, longitude: longitude)
	}

	private static func loadZoneTab(from file: URL) -> [String: SolarCoordinates] {
		guard let text = try? String(contentsOf: file, encoding: .utf8) else {
			return [:]
		}
		var result: [String: SolarCoordinates] = [:]
		for line in text.split(whereSeparator: \.isNewline) {
			guard !line.hasPrefix("#") else {
				continue
			}
			let columns = line.split(separator: "\t")
			guard columns.count >= 3, let coordinates = parseISO6709(String(columns[1])) else {
				continue
			}
			result[String(columns[2])] = coordinates
		}
		return result
	}

	private static func parseDMS(_ value: String, degreeDigits: Int) -> Double? {
		guard let signChar = value.first, signChar == "+" || signChar == "-" else {
			return nil
		}
		let digits = value.dropFirst()
		let count = digits.count
		guard count == degreeDigits + 2 || count == degreeDigits + 4 else {
			return nil
		}
		let degEnd = digits.index(digits.startIndex, offsetBy: degreeDigits)
		let minEnd = digits.index(degEnd, offsetBy: 2)
		guard let degrees = Double(digits[..<degEnd]), let minutes = Double(digits[degEnd..<minEnd]) else {
			return nil
		}
		let seconds: Double
		if count == degreeDigits + 4 {
			guard let parsed = Double(digits[minEnd...]) else {
				return nil
			}
			seconds = parsed
		} else {
			seconds = 0
		}
		let sign: Double = signChar == "-" ? -1 : 1
		return sign * (degrees + minutes / 60.0 + seconds / 3600.0)
	}
}

nonisolated struct SolarAngles: Equatable, Sendable {
	let altitude: Double
	let hourAngle: Double
	let noonAltitude: Double
}

nonisolated enum SolarSchedule {
	static let twilightAltitude: Double = -4.0
	static let dayAltitudeCeiling: Double = 14.0
	static let dayElevationFraction: Double = 0.55

	static func angles(at date: Date, coordinates: SolarCoordinates) -> SolarAngles {
		let unix = date.timeIntervalSince1970
		let julianDay = unix / 86400.0 + 2440587.5
		let century = (julianDay - 2451545.0) / 36525.0

		let meanLong = normalizedDegrees(280.46646 + century * (36000.76983 + 0.0003032 * century))
		let meanAnom = 357.52911 + century * (35999.05029 - 0.0001537 * century)
		let eccentricity = 0.016708634 - century * (0.000042037 + 0.0000001267 * century)

		let meanAnomRad = radians(meanAnom)
		let eqCenter = sin(meanAnomRad) * (1.914602 - century * (0.004817 + 0.000014 * century))
			+ sin(2 * meanAnomRad) * (0.019993 - 0.000101 * century)
			+ sin(3 * meanAnomRad) * 0.000289

		let trueLong = meanLong + eqCenter
		let omega = 125.04 - 1934.136 * century
		let apparentLong = trueLong - 0.00569 - 0.00478 * sin(radians(omega))

		let meanObliquity = 23.0 + (26.0 + (21.448 - century * (46.815 + century * (0.00059 - century * 0.001813))) / 60.0) / 60.0
		let obliquity = meanObliquity + 0.00256 * cos(radians(omega))

		let obliquityRad = radians(obliquity)
		let declination = asin(sin(obliquityRad) * sin(radians(apparentLong)))

		let tanHalf = tan(obliquityRad / 2.0)
		let y = tanHalf * tanHalf
		let meanLongRad = radians(meanLong)
		let equationOfTime = 4.0 * degrees(
			y * sin(2 * meanLongRad)
				- 2.0 * eccentricity * sin(meanAnomRad)
				+ 4.0 * eccentricity * y * sin(meanAnomRad) * cos(2 * meanLongRad)
				- 0.5 * y * y * sin(4 * meanLongRad)
				- 1.25 * eccentricity * eccentricity * sin(2 * meanAnomRad)
		)

		let daySeconds = (unix.truncatingRemainder(dividingBy: 86400.0) + 86400.0).truncatingRemainder(dividingBy: 86400.0)
		let utcMinutes = daySeconds / 60.0
		let solarTime = ((utcMinutes + equationOfTime + 4.0 * coordinates.longitude).truncatingRemainder(dividingBy: 1440.0) + 1440.0).truncatingRemainder(dividingBy: 1440.0)
		let hourAngle = solarTime / 4.0 - 180.0

		let latRad = radians(coordinates.latitude)
		let cosZenith = min(max(sin(latRad) * sin(declination) + cos(latRad) * cos(declination) * cos(radians(hourAngle)), -1.0), 1.0)
		let altitude = 90.0 - degrees(acos(cosZenith))
		let noonAltitude = 90.0 - abs(coordinates.latitude - degrees(declination))

		return SolarAngles(altitude: altitude, hourAngle: hourAngle, noonAltitude: noonAltitude)
	}

	static func role(at date: Date, coordinates: SolarCoordinates) -> SunRole {
		let current = angles(at: date, coordinates: coordinates)
		guard current.altitude >= twilightAltitude else {
			return .night
		}
		let dayThreshold = min(dayAltitudeCeiling, twilightAltitude + max(0, current.noonAltitude - twilightAltitude) * dayElevationFraction)
		if current.altitude >= dayThreshold {
			return .day
		}
		return current.hourAngle < 0 ? .morning : .evening
	}

	private static func radians(_ deg: Double) -> Double { deg * .pi / 180.0 }
	private static func degrees(_ rad: Double) -> Double { rad * 180.0 / .pi }
	private static func normalizedDegrees(_ deg: Double) -> Double {
		(deg.truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0)
	}
}

nonisolated struct ClockTime: Codable, Equatable, Hashable, Comparable, Sendable {
	var hour: Int
	var minute: Int

	var totalMinutes: Int { hour * 60 + minute }

	var isValid: Bool {
		(0..<24).contains(hour) && (0..<60).contains(minute)
	}

	var formatted: String {
		String(format: "%02d:%02d", hour, minute)
	}

	init(hour: Int, minute: Int = 0) {
		self.hour = hour
		self.minute = minute
	}

	static func parse(_ text: String) -> ClockTime? {
		let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
		let normalized = trimmed.replacing("：", with: ":")
		let parts = normalized.split(separator: ":", omittingEmptySubsequences: false)
		guard parts.count == 1 || parts.count == 2,
			!parts[0].isEmpty, parts[0].count <= 2,
			let hour = Int(parts[0]), (0..<24).contains(hour)
		else {
			return nil
		}
		let minute: Int
		if parts.count == 2 {
			guard !parts[1].isEmpty, parts[1].count <= 2,
				let parsed = Int(parts[1]), (0..<60).contains(parsed)
			else {
				return nil
			}
			minute = parsed
		} else {
			minute = 0
		}
		return ClockTime(hour: hour, minute: minute)
	}

	static func < (lhs: ClockTime, rhs: ClockTime) -> Bool {
		lhs.totalMinutes < rhs.totalMinutes
	}
}

nonisolated struct FixedSchedule: Codable, Equatable, Sendable {
	static let `default` = FixedSchedule(
		morning: ClockTime(hour: 6, minute: 0),
		day: ClockTime(hour: 12, minute: 0),
		evening: ClockTime(hour: 17, minute: 0),
		night: ClockTime(hour: 19, minute: 0)
	)

	var morning: ClockTime
	var day: ClockTime
	var evening: ClockTime
	var night: ClockTime

	subscript(role: SunRole) -> ClockTime {
		get {
			switch role {
			case .morning: morning
			case .day: day
			case .evening: evening
			case .night: night
			}
		}
		set {
			switch role {
			case .morning: morning = newValue
			case .day: day = newValue
			case .evening: evening = newValue
			case .night: night = newValue
			}
		}
	}

	var entries: [(role: SunRole, time: ClockTime)] {
		SunRole.allCases.map { ($0, self[$0]) }
	}

	var isValid: Bool {
		entries.allSatisfy(\.time.isValid) && Set(entries.map(\.time.totalMinutes)).count == entries.count
	}

	func role(at date: Date, timeZone: TimeZone = .current) -> SunRole {
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = timeZone
		let components = calendar.dateComponents([.hour, .minute], from: date)
		let nowMinutes = (components.hour ?? 0) * 60 + (components.minute ?? 0)
		let sorted = entries.sorted { $0.time.totalMinutes < $1.time.totalMinutes }
		guard let last = sorted.last else {
			return .day
		}
		return sorted.last { $0.time.totalMinutes <= nowMinutes }?.role ?? last.role
	}

	var cliSummary: String {
		entries.map(\.time.formatted).joined(separator: " ")
	}
}

nonisolated enum ScheduleKind: String, Codable, Equatable, Sendable {
	case sun
	case fixed
}

nonisolated struct ScheduleConfig: JSONFile, Equatable, Sendable {
	static let `default` = ScheduleConfig(kind: .sun, fixed: .default)

	var kind: ScheduleKind
	var fixed: FixedSchedule

	func role(at date: Date, coordinates: SolarCoordinates, timeZone: TimeZone = .current) -> SunRole {
		switch kind {
		case .sun: SolarSchedule.role(at: date, coordinates: coordinates)
		case .fixed: fixed.role(at: date, timeZone: timeZone)
		}
	}

	var cliSummary: String {
		switch kind {
		case .sun: "sun"
		case .fixed: "fixed \(fixed.cliSummary)"
		}
	}
}

nonisolated struct ScheduleState: JSONFile, Equatable, Sendable {
	var appVersion: String
	var osBuild: String
	var mergedSets: [String]
	var activeSetID: String?
	var activeVideoID: String?
	var lastRole: String?

	var sets: [AerialSet] {
		AerialSet.all.filter { mergedSets.contains($0.slug) }
	}

	func combines(subcategoryID: String) -> Bool {
		sets.contains { $0.subcategoryID == subcategoryID }
	}
}
