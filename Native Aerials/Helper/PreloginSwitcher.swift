import AVFoundation
import CoreGraphics
import CoreMedia
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

nonisolated enum PreloginResult: String, Sendable {
	case sessionActive = "session-active"
	case notOn = "not-on"
	case externalWallpaper = "external-wallpaper"
	case missingVideos = "missing-videos"
	case unchanged
	case updated
}

nonisolated struct PreloginJob: Sendable {
	static let installedExecutable = URL(filePath: "/Library/Application Support/Native Aerials/Native Aerials Prelogin")
	static let launchDaemonsDirectory = URL(filePath: "/Library/LaunchDaemons", directoryHint: .isDirectory)

	let label: String
	let executable: URL
	let username: String
	let userUUID: String

	var file: URL {
		Self.launchDaemonsDirectory.appending(path: "\(label).plist")
	}

	func contents() throws -> Data {
		let plist: [String: Any] = [
			"Label": label,
			"ProgramArguments": [
				executable.path,
				AgentJob.preloginArgument,
				"--user", username,
				"--user-uuid", userUUID,
			],
			"RunAtLoad": true,
			"ProcessType": "Standard",
		]
		return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
	}
}

nonisolated enum PreloginSnapshotCache {
	private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

	static func cacheFile(forAssetID id: String, in directory: URL) -> URL {
		directory.appending(path: "\(id).png")
	}

	static func isValidPNG(_ url: URL) -> Bool {
		var info = stat()
		guard lstat(url.path, &info) == 0,
			(info.st_mode & S_IFMT) == S_IFREG,
			info.st_size >= pngSignature.count,
			let handle = try? FileHandle(forReadingFrom: url)
		else {
			return false
		}
		defer { try? handle.close() }
		guard let header = try? handle.read(upToCount: pngSignature.count) else {
			return false
		}
		return header == pngSignature
	}

	@discardableResult
	static func refresh(sets: [AerialSet], locations: Locations, log: Log) throws -> Int {
		let cacheDir = locations.preloginCacheDirectory
		try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
		var generated = 0
		for video in sets.flatMap(\.videos) where locations.isDownloaded(assetID: video.assetID) {
			let source = sourceMovie(for: video.assetID, locations: locations)
			let target = cacheFile(forAssetID: video.assetID, in: cacheDir)
			if isFreshPNG(target, comparedTo: source) {
				continue
			}
			try renderSnapshot(from: source, to: target)
			log.note("prelogin-cache: generated \(video.name) -> \(target.path)", persistent: true)
			generated += 1
		}
		return generated
	}

	private static func sourceMovie(for assetID: String, locations: Locations) -> URL {
		let downloaded = locations.videoFile(forAssetID: assetID)
		if FileManager.default.fileExists(atPath: downloaded.path) {
			return downloaded
		}
		return locations.defaultVideo
	}

	private static func isFreshPNG(_ target: URL, comparedTo source: URL) -> Bool {
		guard isValidPNG(target) else {
			return false
		}
		var targetInfo = stat()
		var sourceInfo = stat()
		guard lstat(target.path, &targetInfo) == 0, stat(source.path, &sourceInfo) == 0 else {
			return false
		}
		return targetInfo.st_mtimespec.tv_sec >= sourceInfo.st_mtimespec.tv_sec
	}

	private static func renderSnapshot(from movie: URL, to target: URL) throws {
		let asset = AVURLAsset(url: movie)
		let generator = AVAssetImageGenerator(asset: asset)
		generator.appliesPreferredTrackTransform = true
		generator.requestedTimeToleranceBefore = .zero
		generator.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)

		let semaphore = DispatchSemaphore(value: 0)
		let box = OSAllocatedUnfairLock<Result<CGImage, Error>?>(initialState: nil)
		generator.generateCGImageAsynchronously(for: .zero) { image, _, error in
			let result: Result<CGImage, Error> = if let image {
				.success(image)
			} else {
				.failure(error ?? InstallerError("could not decode frame from \(movie.path)"))
			}
			box.withLock { $0 = result }
			semaphore.signal()
		}
		if semaphore.wait(timeout: .now() + 20) == .timedOut {
			generator.cancelAllCGImageGeneration()
			throw InstallerError("timed out decoding snapshot from \(movie.path)")
		}
		guard let result = box.withLock({ $0 }) else {
			throw InstallerError("no snapshot result from \(movie.path)")
		}
		let image = try result.get()
		let directory = target.deletingLastPathComponent()
		let staging = directory.appending(path: ".\(target.lastPathComponent).\(getpid()).native-aerials")
		try? FileManager.default.removeItem(at: staging)
		guard let destination = CGImageDestinationCreateWithURL(staging as CFURL, UTType.png.identifier as CFString, 1, nil) else {
			throw InstallerError("could not create PNG destination at \(staging.path)")
		}
		CGImageDestinationAddImage(destination, image, nil)
		guard CGImageDestinationFinalize(destination) else {
			try? FileManager.default.removeItem(at: staging)
			throw InstallerError("could not encode PNG snapshot for \(movie.path)")
		}
		_ = chmod(staging.path, 0o644)
		guard rename(staging.path, target.path) == 0 else {
			let reason = String(cString: strerror(errno))
			try? FileManager.default.removeItem(at: staging)
			throw InstallerError("could not place \(target.path): \(reason)")
		}
	}
}

nonisolated struct PreloginTarget: Sendable {
	let username: String
	let userUUID: String
	let uid: uid_t
	let gid: gid_t
	let home: URL
	let wallpapersDirectory: URL
	let dryRun: DryRun?
	let environment: [String: String]
	let checkActiveSession: Bool

	static func resolve(
		username: String,
		userUUID: String?,
		dryRun: DryRun?,
		environment: [String: String] = ProcessInfo.processInfo.environment
	) throws -> PreloginTarget {
		let env = dryRun == nil ? [:] : environment
		let uid: uid_t
		let gid: gid_t
		let home: URL
		if let passwd = getpwnam(username) {
			uid = passwd.pointee.pw_uid
			gid = passwd.pointee.pw_gid
			home = URL(filePath: String(cString: passwd.pointee.pw_dir), directoryHint: .isDirectory)
		} else if dryRun != nil {
			uid = getuid()
			gid = getgid()
			home = FileManager.default.homeDirectoryForCurrentUser
		} else {
			throw InstallerError("unknown user \(username)")
		}

		let resolvedUUID: String
		if let userUUID, !userUUID.isEmpty {
			guard let valid = UUID(uuidString: userUUID) else {
				throw InstallerError("invalid user UUID \(userUUID)")
			}
			resolvedUUID = valid.uuidString.uppercased()
		} else if let discovered = discoverUserUUID(username: username) {
			resolvedUUID = discovered
		} else {
			throw InstallerError("could not determine GeneratedUID for user \(username); pass --user-uuid")
		}

		let wallpapersDirectory = dryRun?.directory.appending(path: "var-db-Wallpapers", directoryHint: .isDirectory)
			?? URL(filePath: "/var/db/Wallpapers", directoryHint: .isDirectory)

		return PreloginTarget(
			username: username,
			userUUID: resolvedUUID,
			uid: uid,
			gid: gid,
			home: home,
			wallpapersDirectory: wallpapersDirectory,
			dryRun: dryRun,
			environment: env,
			checkActiveSession: dryRun == nil
		)
	}

	static func discoverUserUUID(username: String) -> String? {
		let result = Subprocess.run("/usr/bin/dscl", [".", "-read", "/Users/\(username)", "GeneratedUID"])
		guard result.status == 0 else {
			return nil
		}
		for token in result.output.split(whereSeparator: \.isWhitespace) {
			if let uuid = UUID(uuidString: String(token)) {
				return uuid.uuidString.uppercased()
			}
		}
		return nil
	}

	var supportDirectory: URL {
		dryRun?.supportDirectory ?? home.appending(path: "Library/Application Support/Native Aerials", directoryHint: .isDirectory)
	}

	var scheduleStateFile: URL { supportDirectory.appending(path: "schedule.json") }
	var scheduleConfigFile: URL { supportDirectory.appending(path: "schedule-config.json") }
	var preloginCacheDirectory: URL { supportDirectory.appending(path: "prelogin-cache", directoryHint: .isDirectory) }

	var wallpaperRoot: URL {
		dryRun?.root ?? home.appending(path: "Library/Application Support/com.apple.wallpaper", directoryHint: .isDirectory)
	}

	var indexFile: URL { wallpaperRoot.appending(path: "Store/Index.plist") }

	var videosDirectory: URL {
		if let override = environment["NATIVE_AERIALS_VIDEOS"], !override.isEmpty {
			return URL(filePath: SystemInfo.resolvedPath(override) ?? override, directoryHint: .isDirectory)
		}
		return wallpaperRoot.appending(path: "aerials/videos", directoryHint: .isDirectory)
	}

	var now: Date {
		environment["NATIVE_AERIALS_NOW"].flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:)) ?? .now
	}

	var timeZone: TimeZone {
		if let value = environment["NATIVE_AERIALS_TIMEZONE"], !value.isEmpty {
			if let named = TimeZone(identifier: value) {
				return named
			}
			if let seconds = Int(value), let offset = TimeZone(secondsFromGMT: seconds) {
				return offset
			}
		}
		return .current
	}

	var solarCoordinates: SolarCoordinates {
		environment["NATIVE_AERIALS_COORDINATES"].flatMap(SolarCoordinates.parse) ?? SolarCoordinates.current(timeZone: timeZone, at: now)
	}
}

nonisolated struct PreloginSwitcher: Sendable {
	let target: PreloginTarget
	let log: Log

	func run() throws -> PreloginResult {
		if target.checkActiveSession && isWallpaperAgentRunning(uid: target.uid) {
			log.note("prelogin: WallpaperAgent is already running for \(target.username); skipping")
			return .sessionActive
		}

		guard Self.isRegularFile(target.scheduleStateFile),
			var state = ScheduleState.load(from: target.scheduleStateFile),
			let activeSetID = state.activeSetID,
			let activeSet = AerialSet.set(forSubcategoryID: activeSetID),
			state.combines(subcategoryID: activeSetID)
		else {
			return .notOn
		}

		guard activeSet.assetIDs.allSatisfy({
			Self.isNonEmptyRegularFile(target.videosDirectory.appending(path: "\($0).mov"))
				|| ($0 == AerialSet.systemDefaultAssetID && Self.isNonEmptyRegularFile(AerialSet.systemDefaultVideo))
		}) else {
			log.note("prelogin: \(activeSet.displayName) does not have all videos on disk; skipping", persistent: true)
			return .missingVideos
		}

		guard Self.isRegularFile(target.indexFile) else {
			return .notOn
		}

		var index = try WallpaperIndex(data: Data(contentsOf: target.indexFile))
		guard case .aerial(let currentID) = index.currentDesktopState, currentID == state.activeVideoID else {
			log.note("prelogin: wallpaper was changed outside Native Aerials; leaving login screen untouched", persistent: true)
			return .externalWallpaper
		}

		let config = ScheduleConfig.load(from: target.scheduleConfigFile) ?? .default
		let now = target.now
		let role = config.role(at: now, coordinates: target.solarCoordinates, timeZone: target.timeZone)
		let targetVideo = activeSet.video(role)

		let userWallpapersDir = target.wallpapersDirectory.appending(path: target.userUUID, directoryHint: .isDirectory)
		let exportedPNG = userWallpapersDir.appending(path: "Wallpaper.png")
		let exportedMetadata = userWallpapersDir.appending(path: "Metadata.plist")
		let exportedID = Self.exportedAssetID(from: exportedMetadata)

		let needsExportUpdate = exportedID != targetVideo.assetID || !PreloginSnapshotCache.isValidPNG(exportedPNG)
		let needsIndexUpdate = !index.showsEverywhere(.video(targetVideo.assetID))
			|| state.activeVideoID != targetVideo.assetID
			|| state.lastRole != role.slug

		guard needsExportUpdate || needsIndexUpdate else {
			log.note("prelogin: already up to date (\(role.slug): \(targetVideo.name))")
			return .unchanged
		}

		var changed = false

		if needsExportUpdate {
			let cachedPNG = PreloginSnapshotCache.cacheFile(forAssetID: targetVideo.assetID, in: target.preloginCacheDirectory)
			if PreloginSnapshotCache.isValidPNG(cachedPNG) {
				let pngData = try Data(contentsOf: cachedPNG)
				let metadataData = try Self.metadataData(
					forAssetID: targetVideo.assetID,
					linked: index.usesLinkedDesktopAndScreenSaver
				)
				try Self.ensureRootDirectory(target.wallpapersDirectory)
				try Self.ensureRootDirectory(userWallpapersDir)
				try Self.writeAtomically(pngData, to: exportedPNG, owner: (0, 0))
				try Self.writeAtomically(metadataData, to: exportedMetadata, owner: (0, 0))
				target.dryRun?.record("prelogin-export \(targetVideo.assetID)")
				log.note("prelogin: updated login wallpaper to \(targetVideo.name) (\(role.slug))", persistent: true)
				changed = true
			} else {
				log.warn("prelogin: missing cached snapshot at \(cachedPNG.path); run prelogin-cache as \(target.username)")
			}
		}

		if needsIndexUpdate {
			guard index.hasExpectedLayout else {
				throw InstallerError("\(target.indexFile.path) has an unexpected layout; not modifying it")
			}
			let painted = index.paint(.video(targetVideo.assetID), at: now)
			if painted > 0 {
				try Self.writeAtomically(try index.data(), to: target.indexFile, owner: (target.uid, target.gid))
				target.dryRun?.record("prelogin-index \(targetVideo.assetID)")
				changed = true
			}
			state.activeVideoID = targetVideo.assetID
			state.lastRole = role.slug
			let encoder = JSONEncoder()
			encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
			try Self.writeAtomically(try encoder.encode(state), to: target.scheduleStateFile, owner: (target.uid, target.gid))
			log.note("prelogin: pre-switched desktop index to \(targetVideo.name) (\(role.slug))", persistent: true)
			changed = true
		}

		return changed ? .updated : .unchanged
	}

	static func exportedAssetID(from metadataURL: URL) -> String? {
		guard isRegularFile(metadataURL),
			let data = try? Data(contentsOf: metadataURL),
			let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
			let content = root["Content"] as? [String: Any],
			let choices = content["Choices"] as? [[String: Any]],
			let first = choices.first
		else {
			return nil
		}
		return WallpaperIndex.assetID(ofChoice: first)
	}

	static func metadataData(forAssetID assetID: String, linked: Bool) throws -> Data {
		guard let configuration = WallpaperIndex.configuration(for: assetID) else {
			throw InstallerError("could not encode configuration for \(assetID)")
		}
		let metadata: [String: Any] = [
			"Content": [
				"Choices": [[
					"Configuration": configuration,
					"Files": [Any](),
					"Provider": WallpaperIndex.aerialsProvider,
				]],
				"OptionValues": ["values": [String: Any]()],
				"Shuffle": WallpaperIndex.nullValue,
				"UseAsDesktopWallpaperAndScreenSaverWallpaper": linked,
			],
		]
		return try PropertyListSerialization.data(fromPropertyList: metadata, format: .binary, options: 0)
	}

	private func isWallpaperAgentRunning(uid: uid_t) -> Bool {
		Subprocess.run("/usr/bin/pgrep", ["-x", "-u", String(uid), "WallpaperAgent"]).status == 0
	}

	private static func isRegularFile(_ url: URL) -> Bool {
		var info = stat()
		return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
	}

	private static func isNonEmptyRegularFile(_ url: URL) -> Bool {
		var info = stat()
		return stat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG && info.st_size > 0
	}

	private static func ensureRootDirectory(_ directory: URL) throws {
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		_ = chmod(directory.path, 0o755)
		if SystemInfo.isRoot {
			_ = chown(directory.path, 0, 0)
		}
	}

	private static func writeAtomically(_ data: Data, to target: URL, owner: (uid: uid_t, gid: gid_t)?, permissions: mode_t = 0o644) throws {
		let directory = target.deletingLastPathComponent()
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		let staging = directory.appending(path: ".\(target.lastPathComponent).\(getpid()).native-aerials")
		try? FileManager.default.removeItem(at: staging)
		try data.write(to: staging)
		guard chmod(staging.path, permissions) == 0 else {
			let reason = String(cString: strerror(errno))
			try? FileManager.default.removeItem(at: staging)
			throw InstallerError("could not chmod \(staging.path): \(reason)")
		}
		if let owner, SystemInfo.isRoot {
			guard chown(staging.path, owner.uid, owner.gid) == 0 else {
				let reason = String(cString: strerror(errno))
				try? FileManager.default.removeItem(at: staging)
				throw InstallerError("could not chown \(staging.path): \(reason)")
			}
		}
		guard rename(staging.path, target.path) == 0 else {
			let reason = String(cString: strerror(errno))
			try? FileManager.default.removeItem(at: staging)
			throw InstallerError("could not replace \(target.path): \(reason)")
		}
	}
}
