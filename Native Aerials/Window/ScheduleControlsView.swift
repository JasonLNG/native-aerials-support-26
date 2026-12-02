import SwiftUI

struct ScheduleControlsView: View {
	let config: ScheduleConfig
	let isDisabled: Bool
	let update: (ScheduleConfig) -> Void

	@State private var morningText = FixedSchedule.default.morning.formatted
	@State private var dayText = FixedSchedule.default.day.formatted
	@State private var eveningText = FixedSchedule.default.evening.formatted
	@State private var nightText = FixedSchedule.default.night.formatted

	private var kindBinding: Binding<ScheduleKind> {
		Binding {
			config.kind
		} set: { newKind in
			guard newKind != config.kind else {
				return
			}
			switch newKind {
			case .sun:
				update(ScheduleConfig(kind: .sun, fixed: config.fixed))
			case .fixed:
				let fixed = validFixed ?? config.fixed
				syncFields(from: fixed)
				update(ScheduleConfig(kind: .fixed, fixed: fixed))
			}
		}
	}

	private var parsedTimes: [ClockTime?] {
		[
			ClockTime.parse(morningText),
			ClockTime.parse(dayText),
			ClockTime.parse(eveningText),
			ClockTime.parse(nightText),
		]
	}

	private var validFixed: FixedSchedule? {
		let times = parsedTimes.compactMap { $0 }
		guard times.count == 4 else {
			return nil
		}
		let schedule = FixedSchedule(morning: times[0], day: times[1], evening: times[2], night: times[3])
		return schedule.isValid ? schedule : nil
	}

	private var validationError: String? {
		let times = parsedTimes
		if times.contains(where: { $0 == nil }) {
			return "Use 24-hour HH:MM (e.g. 06:00, 12:00, 17:00, 19:00)."
		}
		let minutes = times.compactMap { $0?.totalMinutes }
		if Set(minutes).count != minutes.count {
			return "Each switch time must be different."
		}
		return nil
	}

	private var hasPendingChanges: Bool {
		guard let validFixed else {
			return false
		}
		return validFixed != config.fixed || config.kind != .fixed
	}

	var body: some View {
		VStack(spacing: 10) {
			Divider()
				.opacity(0.45)
			HStack(spacing: 8) {
				Text("Switch by")
					.font(.callout)
					.foregroundStyle(.secondary)
				Spacer()
				Picker("Switch by", selection: kindBinding) {
					Text("Sun").tag(ScheduleKind.sun)
					Text("Fixed Times").tag(ScheduleKind.fixed)
				}
				.labelsHidden()
				.pickerStyle(.segmented)
				.controlSize(.small)
				.fixedSize()
				.disabled(isDisabled)
			}
			if config.kind == .fixed {
				VStack(spacing: 8) {
					HStack(spacing: TileMetrics.columnSpacing) {
						timeField("Morning", placeholder: "06:00", text: $morningText, isValid: parsedTimes[0] != nil)
						timeField("Day", placeholder: "12:00", text: $dayText, isValid: parsedTimes[1] != nil)
						timeField("Evening", placeholder: "17:00", text: $eveningText, isValid: parsedTimes[2] != nil)
						timeField("Night", placeholder: "19:00", text: $nightText, isValid: parsedTimes[3] != nil)
					}
					HStack(spacing: 8) {
						if let validationError {
							Text(validationError)
								.font(.caption)
								.foregroundStyle(.red)
								.lineLimit(2)
						} else {
							Text("24-hour local time (HH:MM)")
								.font(.caption)
								.foregroundStyle(.secondary)
						}
						Spacer()
						Button("Apply", action: applyTimes)
							.controlSize(.small)
							.disabled(isDisabled || !hasPendingChanges)
					}
				}
				.transition(.opacity)
			}
		}
		.animation(.easeOut(duration: 0.18), value: config.kind)
		.onChange(of: config.fixed, initial: true) { _, fixed in
			syncFields(from: fixed)
		}
	}

	private func timeField(_ title: String, placeholder: String, text: Binding<String>, isValid: Bool) -> some View {
		VStack(spacing: 3) {
			Text(title)
				.font(.caption)
				.foregroundStyle(.secondary)
			TextField(placeholder, text: text)
				.textFieldStyle(.roundedBorder)
				.controlSize(.small)
				.font(.callout.monospacedDigit())
				.multilineTextAlignment(.center)
				.disabled(isDisabled)
				.overlay {
					if !isValid {
						RoundedRectangle(cornerRadius: 5, style: .continuous)
							.stroke(.red.opacity(0.8), lineWidth: 1)
							.allowsHitTesting(false)
					}
				}
				.onSubmit(applyTimes)
				.accessibilityLabel("\(title) switch time")
		}
		.frame(width: TileMetrics.size.width)
	}

	private func applyTimes() {
		guard !isDisabled, let fixed = validFixed else {
			return
		}
		syncFields(from: fixed)
		update(ScheduleConfig(kind: .fixed, fixed: fixed))
	}

	private func syncFields(from fixed: FixedSchedule) {
		morningText = fixed.morning.formatted
		dayText = fixed.day.formatted
		eveningText = fixed.evening.formatted
		nightText = fixed.night.formatted
	}
}
