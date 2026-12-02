import Foundation

nonisolated struct AgentRecord: JSONFile, Equatable {
	var appPath: String
	var appBookmark: Data?
	var sourceDigest: String
	var appVersion: String?
	var loadedJobDigest: String?
	var bundleIdentifier: String?
	var sourceInode: UInt64?
	var sourceSize: Int64?
	var sourceModifiedNsec: Int64?
}

nonisolated struct AgentHelper {
	static let executableName = "Native Aerials"
	static let signingIdentifier = AgentJob.label
	static let recordName = "agent.json"
	private static let installSummary = "The background helper couldn’t be installed. Try again."

	private struct FileStamp: Equatable {
		let inode: UInt64
		let size: Int64
		let modifiedNsec: Int64

		init?(_ url: URL) {
			var info = stat()
			guard stat(url.path, &info) == 0 else {
				return nil
			}
			inode = info.st_ino
			size = info.st_size
			modifiedNsec = Int64(info.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(info.st_mtimespec.tv_nsec)
		}
	}

	let directory: URL

	var executable: URL { directory.appending(path: Self.executableName) }
	private var recordFile: URL { directory.appending(path: Self.recordName) }
	var record: AgentRecord? { AgentRecord.load(from: recordFile) }
	private var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: executable.path) }

	func install(from source: URL, app: URL, verifyDigest: Bool = true) throws {
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		let current = record
		let stamp = FileStamp(source)
		let stampMatches = stamp != nil
			&& current?.sourceInode == stamp?.inode
			&& current?.sourceSize == stamp?.size
			&& current?.sourceModifiedNsec == stamp?.modifiedNsec
		if !verifyDigest, isInstalled, stampMatches,
			current?.appPath == app.path,
			current?.appVersion == SystemInfo.appVersion,
			current?.bundleIdentifier == AgentJob.bundleIdentifier
		{
			return
		}
		let digest = SystemInfo.sha256(of: source)
		let replaces = current?.sourceDigest != digest || !isInstalled
		if replaces {
			try place(source, at: executable)
		}
		if replaces || !stampMatches || current?.appPath != app.path || current?.appVersion != SystemInfo.appVersion || current?.bundleIdentifier != AgentJob.bundleIdentifier {
			let updated = AgentRecord(
				appPath: app.path,
				appBookmark: try? app.bookmarkData(),
				sourceDigest: digest,
				appVersion: SystemInfo.appVersion,
				loadedJobDigest: current?.loadedJobDigest,
				bundleIdentifier: AgentJob.bundleIdentifier,
				sourceInode: stamp?.inode,
				sourceSize: stamp?.size,
				sourceModifiedNsec: stamp?.modifiedNsec
			)
			try updated.save(to: recordFile)
		}
	}

	func recordLoadedJob(_ digest: String) throws {
		guard var updated = record, updated.loadedJobDigest != digest else {
			return
		}
		updated.loadedJobDigest = digest
		try updated.save(to: recordFile)
	}

	func remove() {
		for file in [executable, recordFile] {
			try? FileManager.default.removeItem(at: file)
		}
		rmdir(directory.path)
	}

	private func place(_ source: URL, at target: URL) throws {
		let staging = directory.appending(path: ".\(target.lastPathComponent).new")
		try? FileManager.default.removeItem(at: staging)
		try Data(contentsOf: source).write(to: staging)
		try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staging.path)
		let signing = Subprocess.run("/usr/bin/codesign", [
			"--force", "--sign", "-", "--preserve-metadata=flags,entitlements",
			"--identifier", Self.signingIdentifier, staging.path,
		])
		guard signing.status == 0 else {
			try? FileManager.default.removeItem(at: staging)
			throw InstallerError("could not sign \(target.path): codesign exited with \(signing.status)", summary: Self.installSummary)
		}
		guard rename(staging.path, target.path) == 0 else {
			try? FileManager.default.removeItem(at: staging)
			throw InstallerError("could not write \(target.path): \(String(cString: strerror(errno)))", summary: Self.installSummary)
		}
	}
}
