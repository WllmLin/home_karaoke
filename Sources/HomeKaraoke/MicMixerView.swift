import AppKit
import SwiftUI

/// Mic mixer panel: on/off, input device, live level meter, and
/// volume / echo / reverb controls. Works with or without a song loaded
/// so singers can sound-check before picking a track.
struct MicMixerView: View {
    @ObservedObject var mic: MicMixerEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            deviceRow
            MicLevelMeter(level: mic.level, peak: mic.peakLevel, active: mic.isRunning)
            sliders
            if let error = mic.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if mic.permissionState == .denied || mic.permissionState == .restricted {
                Button("Open Microphone Settings…") { openMicrophoneSettings() }
                    .font(.caption)
            }
            Text("Tip: use headphones, or keep the mic away from the speakers, to avoid feedback.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .onAppear {
            mic.refreshPermission()
            mic.refreshInputs()
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: micStatusIcon)
                .foregroundStyle(mic.isRunning && !mic.isMuted ? Color.red : Color.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Microphone").font(.headline)
                Text(micStatusText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { mic.toggleMute() } label: {
                Image(systemName: mic.isMuted ? "mic.slash.fill" : "mic.fill")
            }
            .help(mic.isMuted ? "Unmute mic (M)" : "Mute mic (M)")
            .disabled(!mic.isEnabled)
            Toggle("Mic on", isOn: Binding(
                get: { mic.isEnabled },
                set: { mic.setEnabled($0) }
            ))
            .toggleStyle(.switch)
        }
    }

    private var deviceRow: some View {
        HStack(spacing: 8) {
            Text("Input").font(.caption).foregroundStyle(.secondary)
            Picker("Input", selection: $mic.selectedInputID) {
                Text("System Default").tag(String?.none)
                ForEach(mic.availableInputs) { device in
                    Text(device.isDefault ? "\(device.name) (default)" : device.name)
                        .tag(String?.some(device.id))
                }
            }
            .labelsHidden()
            .frame(maxWidth: 280)
            Button { mic.refreshInputs() } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("Refresh input devices")
            if mic.availableInputs.isEmpty {
                Text("No input devices found")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var sliders: some View {
        HStack(alignment: .top, spacing: 18) {
            micSlider(
                title: "Mic volume \(Int((mic.gain * 100).rounded()))%",
                value: $mic.gain, range: 0...2
            )
            micSlider(
                title: "Echo \(Int((mic.echoWet * 100).rounded()))%",
                value: $mic.echoWet, range: 0...1
            )
            micSlider(
                title: "Reverb \(Int((mic.reverbWet * 100).rounded()))%",
                value: $mic.reverbWet, range: 0...1
            )
            micSlider(
                title: "Echo time \(String(format: "%.2f", mic.echoDelayTime))s",
                value: $mic.echoDelayTime, range: 0.05...0.6
            )
        }
    }

    private func micSlider(
        title: String, value: Binding<Double>, range: ClosedRange<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Slider(value: value, in: range).frame(minWidth: 110)
        }
    }

    private var micStatusIcon: String {
        if !mic.isEnabled { return "mic.slash" }
        if mic.isMuted { return "mic.slash.fill" }
        return mic.isRunning ? "mic.fill" : "mic"
    }

    private var micStatusText: String {
        if !mic.isEnabled { return "Off — turn on to sing over the backing track" }
        if mic.isMuted { return "Muted" }
        if mic.errorMessage != nil { return "Mic unavailable — see below" }
        return mic.isRunning ? "Live — your voice is mixed with the music" : "Starting…"
    }

    private func openMicrophoneSettings() {
        if let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        ) {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Horizontal level meter: green → yellow → red fill with a peak tick.
struct MicLevelMeter: View {
    var level: Double
    var peak: Double
    var active: Bool

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.secondary.opacity(0.2))
                RoundedRectangle(cornerRadius: 4)
                    .fill(meterGradient)
                    .frame(width: geo.size.width * CGFloat(min(max(level, 0), 1)))
                Rectangle()
                    .fill(Color.primary.opacity(active ? 0.8 : 0.3))
                    .frame(width: 2)
                    .offset(x: geo.size.width * CGFloat(min(max(peak, 0), 1)))
            }
        }
        .frame(height: 10)
        .opacity(active ? 1 : 0.45)
    }

    private var meterGradient: LinearGradient {
        LinearGradient(
            colors: [.green, .yellow, .red],
            startPoint: .leading, endPoint: .trailing
        )
    }
}

/// Compact mic control for stage (TV) mode: mute toggle, level, volume.
struct MicStageControlView: View {
    @ObservedObject var mic: MicMixerEngine

    var body: some View {
        HStack(spacing: 14) {
            Button { mic.isEnabled ? mic.toggleMute() : mic.setEnabled(true) } label: {
                Image(systemName: stageIcon).font(.title3)
            }
            .buttonStyle(.plain)
            .help(mic.isEnabled ? "Mute/unmute mic (M)" : "Turn mic on (M)")
            MicLevelMeter(level: mic.level, peak: mic.peakLevel, active: mic.isRunning)
                .frame(width: 160)
            HStack(spacing: 6) {
                Image(systemName: "mic.fill").foregroundStyle(.white.opacity(0.7))
                Slider(value: $mic.gain, in: 0...2).frame(width: 110)
            }
            Text(stageText)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))
        }
        .foregroundStyle(.white)
    }

    private var stageIcon: String {
        if !mic.isEnabled { return "mic.slash" }
        return mic.isMuted ? "mic.slash.fill" : "mic.fill"
    }

    private var stageText: String {
        if !mic.isEnabled { return "Mic off" }
        if mic.isMuted { return "Mic muted" }
        return mic.isRunning ? "Mic live" : "Mic unavailable"
    }
}
