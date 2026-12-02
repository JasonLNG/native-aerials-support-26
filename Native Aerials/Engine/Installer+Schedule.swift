import Foundation

nonisolated extension Installer {
	var isScheduledMode: Bool {
		locations.mode == .scheduledSwitch
	}

	var scheduleState: ScheduleState? {
		ScheduleState.load(from: locations.scheduleStateFile)
	}

	var scheduleConfig: ScheduleConfig {
		ScheduleConfig.load(from: locations.scheduleConfigFile) ?? .default
	}

	func scheduledInstallation() -> Installation {
		if scheduleState != nil {
			return .enabled
		}
		if FileManager.default.fileExists(atPath: locations.scheduleStateFile.path) {
			return .partial
		}
		return .off
	}

	func currentSunRole() -> SunRole {
		scheduleConfig.role(at: locations.now, coordinates: locations.solarCoordinates, timeZone: locations.timeZone)
	}

	func updateScheduleConfig(_ config: ScheduleConfig) throws {
		guard config.fixed.isValid else {
			throw InstallerError(
				"invalid fixed schedule: each switch time must be a valid unique HH:MM value",
				summary: "Each switch time must be a valid unique 24-hour time (HH:MM)."
			)
		}
		let previousConfig = scheduleConfig
		let previousMode = locations.mode
		let wasOn = installation() == .enabled
		if config == previousConfig && FileManager.default.fileExists(atPath: locations.scheduleConfigFile.path) {
			return
		}
		let switchedEngine = wasOn && locations.environment["NATIVE_AERIALS_MODE"] == nil
			&& ((previousMode == .nativeCatalog && config.kind == .fixed) || (previousMode == .scheduledSwitch && config.kind == .sun && SystemInfo.missingHook == nil))
		if switchedEngine {
			try disable(remembering: true)
		}
		try saveScheduleConfig(config)
		if switchedEngine {
			_ = try enable(opensSettings: false)
		} else if isScheduledMode && wasOn {
			_ = try syncScheduled()
			installAgentReporting()
		}
	}

	func saveScheduleConfig(_ config: ScheduleConfig) throws {
		try FileManager.default.createDirectory(at: locations.supportDirectory, withIntermediateDirectories: true)
		try config.save(to: locations.scheduleConfigFile)
	}

	func enableScheduled(opensSettings _: Bool = true) throws -> EnableOutcome {
		guard !needsMoveToApplications else {
			let folders = locations.applicationFolders?.joined(separator: " or ") ?? "the Applications folder"
			throw InstallerError(
				"Native Aerials runs from \(executablePath); it turns on only from \(folders), so move it there and open it again. Nothing was changed.",
				summary: Self.moveNotice
			)
		}
		try preflight()
		try ensureNoDownloadInFlight()
		let plan = mergePlan()
		guard plan.source != nil, !plan.readySets.isEmpty else {
			throw nothingToMerge(plan)
		}

		let existing = scheduleState
		let liveDesktop = liveDesktopState()
		let activeSet = scheduledActiveSet(existing: existing, readySets: plan.readySets, liveDesktop: liveDesktop)
		let role = currentSunRole()
		let targetVideo = activeSet?.video(role)

		var desktopChanged = false
		var recordedVideoID = targetVideo?.assetID
		var recordedRole = targetVideo != nil ? role.slug : nil
		if let targetVideo, store.hasIndex {
			if let staged = try stageChoices(restoring: [], selecting: .video(targetVideo.assetID)) {
				try commitRestarting(staged)
				logReplacements(staged)
				if verifyChoices(restoring: [], selecting: .video(targetVideo.assetID)) {
					desktopChanged = true
				} else {
					let after = liveDesktopState()
					if case .aerial(let currentID) = after, activeSet?.assetIDs.contains(currentID) == true {
						recordedVideoID = currentID
						recordedRole = existing?.lastRole
					} else {
						recordedVideoID = existing?.activeVideoID
						recordedRole = existing?.lastRole
					}
					log.warn("initial scheduled switch to \(targetVideo.name) did not settle; keeping tracking active to retry on next check")
				}
			}
		}

		let updated = ScheduleState(
			appVersion: SystemInfo.appVersion,
			osBuild: SystemInfo.buildVersion,
			mergedSets: plan.readySets.map(\.slug),
			activeSetID: activeSet?.subcategoryID,
			activeVideoID: recordedVideoID,
			lastRole: recordedRole
		)
		let stateChanged = existing != updated
		if stateChanged {
			try saveScheduleState(updated)
		}
		forgetAutomatic()
		refreshPreloginCacheIfEnabled(for: plan.readySets)
		installAgentReporting()

		let changed = stateChanged || desktopChanged
		log.note("")
		log.note("Combined: \(plan.readySets.map(\.slug).joined(separator: " "))")
		reportVideos(of: plan.listedSets)
		log.note("")
		if !changed {
			log.note("Already enabled; nothing changed.")
		} else if let activeSet, let targetVideo {
			let label = scheduleConfig.kind == .fixed ? "Fixed-time" : "Scheduled solar"
			log.note("\(label) switching is active for \(activeSet.displayName) (\(role.slug): \(targetVideo.name)).", persistent: true)
		} else {
			let label = scheduleConfig.kind == .fixed ? "Fixed-time" : "Scheduled solar"
			log.note("\(label) switching is ready (\(plan.readySets.map(\.displayName).joined(separator: ", "))). Pick a combined set in Native Aerials to enable automatic switching.", persistent: true)
		}
		return EnableOutcome(changed: changed, missingAssetIDs: plan.missingAssetIDs)
	}

	func disableScheduled(remembering: Bool = false) throws {
		try ensureNoDownloadInFlight()
		let existed = FileManager.default.fileExists(atPath: locations.scheduleStateFile.path)
		guard existed else {
			log.note("Native Aerials is not installed; nothing to do")
			return
		}
		if remembering,
			let activeSetID = scheduleState?.activeSetID,
			case .aerial(let desktopID) = liveDesktopState(),
			desktopID == scheduleState?.activeVideoID
		{
			rememberAutomatic([ChoiceSlot(path: [], automatic: activeSetID, video: desktopID)])
		}
		try FileManager.default.removeItem(at: locations.scheduleStateFile)
		rmdir(locations.supportDirectory.path)
		log.note("Disabled. Scheduled solar wallpaper switching is off.", persistent: true)
	}

	func selectScheduled(_ choice: AerialChoice) throws -> SelectOutcome {
		switch choice {
		case .video:
			let outcome = try selectNative(choice)
			if var state = scheduleState, state.activeSetID != nil {
				state.activeSetID = nil
				state.activeVideoID = nil
				state.lastRole = nil
				try saveScheduleState(state)
			}
			return outcome
		case .automatic(let id):
			guard let set = AerialSet.set(forSubcategoryID: id) else {
				throw InstallerError("\(id) is not an aerial set Native Aerials knows", summary: InstallerError.selectionSummary)
			}
			guard let state = scheduleState, state.combines(subcategoryID: id) else {
				throw InstallerError(
					"\(set.displayName) is not combined right now, so it has no Automatic item",
					summary: "\(set.displayName) isn’t combined right now. Turn Native Aerials on first."
				)
			}
			guard missingVideos(of: set).isEmpty else {
				throw InstallerError(
					"\(set.displayName) does not have all four videos on disk",
					summary: "Download every video of \(set.displayName) first."
				)
			}
			try ensureNoDownloadInFlight()
			guard store.hasIndex else {
				throw InstallerError("no saved wallpaper settings at \(locations.indexSource.path)", summary: InstallerError.selectionSummary)
			}
			let role = currentSunRole()
			let target = set.video(role)
			let staged = try stageChoices(restoring: [], selecting: .video(target.assetID))
			forgetAutomatic()
			if let staged {
				try commitRestarting(staged)
				logReplacements(staged)
				guard verifyChoices(restoring: [], selecting: .video(target.assetID)) else {
					throw InstallerError("WallpaperAgent did not take \(target.name)", summary: InstallerError.selectionSummary)
				}
			}
			let updated = ScheduleState(
				appVersion: SystemInfo.appVersion,
				osBuild: SystemInfo.buildVersion,
				mergedSets: state.mergedSets,
				activeSetID: id,
				activeVideoID: target.assetID,
				lastRole: role.slug
			)
			let stateChanged = updated != state
			if stateChanged {
				try saveScheduleState(updated)
			}
			let changed = staged != nil || stateChanged
			if !changed {
				log.note("\(choice) is already the wallpaper everywhere; nothing changed")
			} else {
				log.note("scheduled \(set.displayName) (\(role.slug): \(target.name))", persistent: true)
			}
			return SelectOutcome(changed: changed, downloadFollows: false)
		}
	}

	func syncScheduled(selecting choice: AerialChoice? = nil) throws -> SyncOutcome {
		guard installation() == .enabled, let existing = scheduleState else {
			return SyncOutcome(result: .notOn)
		}
		guard (try? preflight()) != nil else {
			return SyncOutcome(result: .unavailable)
		}
		let plan = mergePlan()
		guard plan.source != nil else {
			throw InstallerError("could not read \(plan.sourceURL.path)", summary: InstallerError.unexpectedCatalogSummary)
		}
		if isDownloadInFlight() {
			log.note("a video is downloading; syncing after it finishes so the download isn't interrupted", persistent: true)
			return SyncOutcome(result: .deferred, missingAssetIDs: plan.missingAssetIDs)
		}

		let previouslyMerged = existing.sets
		if let broken = previouslyMerged.first(where: { plan.readiness[$0] == .unexpectedLayout }) {
			log.warn("\(broken.displayName) is no longer where this version expects it. Turning Native Aerials off.")
			try disableScheduled(remembering: false)
			return SyncOutcome(result: .turnedOff)
		}

		let unmerging = previouslyMerged.filter { !plan.readySets.contains($0) }
		let liveDesktop = liveDesktopState()
		var nextActiveSet: AerialSet?

		if case .automatic(let id)? = choice, let requested = plan.readySets.first(where: { $0.subcategoryID == id }) {
			nextActiveSet = requested
		} else if let currentActiveID = existing.activeSetID,
			let currentActiveSet = plan.readySets.first(where: { $0.subcategoryID == currentActiveID })
		{
			switch liveDesktop {
			case .unreadable:
				nextActiveSet = currentActiveSet
			case .aerial(let desktopID) where desktopID == existing.activeVideoID:
				nextActiveSet = currentActiveSet
			case .aerial, .nonAerial:
				log.note("wallpaper was changed outside Native Aerials; pausing scheduled switching for \(currentActiveSet.displayName)", persistent: true)
			}
		}

		var desktopChanged = false
		var nextVideoID: String?
		var nextRole: String?

		if let activeSet = nextActiveSet {
			let role = currentSunRole()
			let target = activeSet.video(role)
			if store.hasIndex, let staged = try stageChoices(restoring: [], selecting: .video(target.assetID)) {
				if isDownloadInFlight(probeSystemLog: true) {
					store.discard(staged)
					log.note("a video is downloading; syncing after it finishes so the download isn't interrupted", persistent: true)
					return SyncOutcome(result: .deferred, missingAssetIDs: plan.missingAssetIDs)
				}
				try commitRestarting(staged)
				logReplacements(staged)
				let settled = verifyChoices(restoring: [], selecting: .video(target.assetID))
				let outcome = Self.scheduledStateAfterSwitch(settled: settled, target: target, role: role, activeSet: activeSet, existing: existing)
				nextActiveSet = outcome.activeSet
				nextVideoID = outcome.videoID
				nextRole = outcome.role
				desktopChanged = settled
				if !settled {
					log.warn("scheduled switch to \(target.name) did not settle; keeping tracking active to retry on next check")
				}
			} else {
				nextVideoID = target.assetID
				nextRole = role.slug
			}
		} else if let previousActiveID = existing.activeSetID,
			unmerging.contains(where: { $0.subcategoryID == previousActiveID }),
			case .aerial(let desktopID) = liveDesktop,
			!locations.isDownloaded(assetID: desktopID),
			store.hasIndex
		{
			if case .aerial(let replacementID) = store.replacement(forSubcategoryID: previousActiveID),
				let staged = try stageChoices(restoring: [], selecting: .video(replacementID))
			{
				if isDownloadInFlight(probeSystemLog: true) {
					store.discard(staged)
					log.note("a video is downloading; syncing after it finishes so the download isn't interrupted", persistent: true)
					return SyncOutcome(result: .deferred, missingAssetIDs: plan.missingAssetIDs)
				}
				try commitRestarting(staged)
				logReplacements(staged)
				verifyChoices(restoring: [], selecting: .video(replacementID))
				desktopChanged = true
			}
		}

		let updated = ScheduleState(
			appVersion: SystemInfo.appVersion,
			osBuild: SystemInfo.buildVersion,
			mergedSets: plan.readySets.map(\.slug),
			activeSetID: nextActiveSet?.subcategoryID,
			activeVideoID: nextVideoID,
			lastRole: nextRole
		)
		let stateChanged = updated != existing
		if stateChanged {
			try saveScheduleState(updated)
		}
		refreshPreloginCacheIfEnabled(for: plan.readySets)
		for set in unmerging {
			log.note("split \(set.displayName): \(plan.readiness[set] == .notInCatalog ? "Apple's catalog no longer lists it" : "not every video is on disk")", persistent: true)
		}
		return SyncOutcome(result: stateChanged || desktopChanged ? .updated : .unchanged, missingAssetIDs: plan.missingAssetIDs)
	}

	static func scheduledStateAfterSwitch(
		settled: Bool,
		target: AerialVideo,
		role: SunRole,
		activeSet: AerialSet,
		existing: ScheduleState
	) -> (activeSet: AerialSet?, videoID: String?, role: String?) {
		if settled {
			return (activeSet, target.assetID, role.slug)
		}
		if existing.activeSetID == activeSet.subcategoryID {
			return (activeSet, existing.activeVideoID, existing.lastRole)
		}
		return (nil, nil, nil)
	}

	func saveScheduleState(_ state: ScheduleState) throws {
		try FileManager.default.createDirectory(at: locations.supportDirectory, withIntermediateDirectories: true)
		try state.save(to: locations.scheduleStateFile)
	}

	private func refreshPreloginCacheIfEnabled(for readySets: [AerialSet]) {
		guard locations.dryRun == nil,
			!readySets.isEmpty,
			FileManager.default.fileExists(atPath: locations.preloginCacheDirectory.path)
		else {
			return
		}
		do {
			_ = try PreloginSnapshotCache.refresh(sets: readySets, locations: locations, log: log)
		} catch {
			log.warn("prelogin-cache: \(error.localizedDescription)")
		}
	}

	private func liveDesktopState() -> DesktopChoiceState {
		guard store.hasIndex, let index = try? store.readIndex() else {
			return .unreadable
		}
		return index.inUse(spaces: locations.desktopSpaceIDs, includingRecent: false).currentDesktopState
	}

	private func scheduledActiveSet(existing: ScheduleState?, readySets: [AerialSet], liveDesktop: DesktopChoiceState) -> AerialSet? {
		if let existingID = existing?.activeSetID,
			let set = readySets.first(where: { $0.subcategoryID == existingID })
		{
			switch liveDesktop {
			case .unreadable:
				return set
			case .aerial(let desktopID) where desktopID == existing?.activeVideoID:
				return set
			case .aerial, .nonAerial:
				break
			}
		}
		guard case .aerial(let desktopID) = liveDesktop,
			let desktopSet = AerialSet.set(containingAssetID: desktopID),
			readySets.contains(desktopSet)
		else {
			return nil
		}
		if let slots = automaticRecord?.slots,
			slots.contains(where: { $0.automatic == desktopSet.subcategoryID })
		{
			return desktopSet
		}
		return desktopSet
	}
}
