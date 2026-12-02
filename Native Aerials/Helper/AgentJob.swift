import Foundation

nonisolated struct AgentJob {
	static let defaultBundleIdentifier = "dev.hloth.native-aerials"
	static let bundleIdentifier: String = resolveBundleIdentifier()
	static var label: String { "\(bundleIdentifier).agent" }
	static var preloginLabel: String { "\(bundleIdentifier).prelogin" }
	static let argument = "--agent"
	static let handedOffArgument = "--handed-off"
	static let reloadArgument = "--reload-agent"
	static let preloginArgument = "--prelogin"
	static let preloginCacheCommand = "prelogin-cache"
	static let throttleInterval = 5
	static let scheduleCheckInterval = 300
	static let fixedScheduleCheckInterval = 900

	private static func resolveBundleIdentifier() -> String {
		if Bundle.main.bundleURL.pathExtension == "app", let id = Bundle.main.bundleIdentifier, !id.isEmpty {
			return id
		}
		let recordURL = URL(filePath: SystemInfo.executablePath).deletingLastPathComponent().appending(path: AgentHelper.recordName)
		if let record = AgentRecord.load(from: recordURL) {
			if let id = record.bundleIdentifier, !id.isEmpty {
				return id
			}
			if let id = bundleIdentifier(ofApp: URL(filePath: record.appPath, directoryHint: .isDirectory)) {
				return id
			}
		}
		if let service = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"],
			service.contains("native-aerials"),
			let id = bundleIdentifier(fromServiceName: service)
		{
			return id
		}
		for bundle in Bundle.allBundles where bundle.bundleURL.pathExtension == "xctest" {
			let siblingApp = bundle.bundleURL.deletingLastPathComponent().appending(path: "Native Aerials.app", directoryHint: .isDirectory)
			if let id = bundleIdentifier(ofApp: siblingApp) {
				return id
			}
		}
		return defaultBundleIdentifier
	}

	static func bundleIdentifier(fromServiceName service: String) -> String? {
		for suffix in [".agent", ".prelogin"] where service.hasSuffix(suffix) {
			let stripped = String(service.dropLast(suffix.count))
			if !stripped.isEmpty {
				return stripped
			}
		}
		return nil
	}

	private static func bundleIdentifier(ofApp app: URL) -> String? {
		guard let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")),
			let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
			let id = info["CFBundleIdentifier"] as? String, !id.isEmpty
		else {
			return nil
		}
		return id
	}

	let directory: URL
	let helper: URL
	let watchedPaths: [String]
	var startInterval: Int?
	var calendarTimes: [ClockTime] = []

	var file: URL { Self.file(in: directory) }

	static func file(in directory: URL) -> URL {
		file(in: directory, label: label)
	}

	static func file(in directory: URL, label: String) -> URL {
		directory.appending(path: "\(label).plist")
	}

	func contents() throws -> Data {
		var plist: [String: Any] = [
			"Label": Self.label,
			"ProgramArguments": [helper.path, Self.argument],
			"RunAtLoad": true,
			"WatchPaths": watchedPaths,
			"ThrottleInterval": Self.throttleInterval,
			"ProcessType": "Background",
			"LowPriorityIO": true,
			"AbandonProcessGroup": true,
			"AssociatedBundleIdentifiers": [Self.bundleIdentifier],
		]
		if let startInterval {
			plist["StartInterval"] = startInterval
		}
		if !calendarTimes.isEmpty {
			plist["StartCalendarInterval"] = calendarTimes.map { ["Hour": $0.hour, "Minute": $0.minute] }
		}
		return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
	}

	func digest() throws -> String {
		SystemInfo.sha256(of: try contents())
	}

	func write() throws -> Bool {
		let data = try contents()
		if (try? Data(contentsOf: file)) == data {
			return false
		}
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		try data.write(to: file, options: .atomic)
		return true
	}
}
