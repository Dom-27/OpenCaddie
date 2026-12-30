import SwiftUI
import Charts

struct DevicesAndInspectorView: View {
    @EnvironmentObject private var coordinator: RoundCoordinator

    var body: some View {
        DevicesAndInspectorContent(
            coordinator: coordinator,
            audioProvider: coordinator.audioProvider,
            bleProvider: coordinator.bleProvider
        )
    }
}

private struct DevicesAndInspectorContent: View {
    @ObservedObject var coordinator: RoundCoordinator
    @ObservedObject var audioProvider: AudioShotProvider
    @ObservedObject var bleProvider: BleLinkProvider

    var body: some View {
        NavigationStack {
            List {
                Section("Shot Detection Mode") {
                    Picker("Active Mode", selection: Binding(
                        get: { coordinator.hardwareMode },
                        set: { coordinator.switchHardwareMode($0) }
                    )) {
                        ForEach(HardwareMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    VStack(alignment: .leading) {
                        HStack {
                            Text("Shot Debounce Cooldown")
                            Spacer()
                            Text(String(format: "%.0f s", audioProvider.cooldownSeconds))
                                .monospacedDigit()
                                .foregroundStyle(.green)
                        }
                        Slider(value: $audioProvider.cooldownSeconds, in: 2...15, step: 1)
                    }
                }

                Section("iPhone Microphone (17–20 kHz)") {
                    HStack {
                        Circle()
                            .fill(audioProvider.isActive ? Color.green : Color.secondary)
                            .frame(width: 10, height: 10)
                        Text(audioProvider.statusMessage)
                            .font(.subheadline)
                        Spacer()
                        Button(audioProvider.isActive ? "Stop" : "Start") {
                            if audioProvider.isActive {
                                audioProvider.stop()
                            } else {
                                audioProvider.start()
                            }
                        }
                        .buttonStyle(.bordered)
                    }

                    LabeledContent("Sample Rate", value: String(format: "%.0f Hz mono", audioProvider.activeSampleRate))
                    LabeledContent("Dominant Tone", value: audioProvider.dominantFrequencyHz.isNaN ? "—" : UltrasonicDecoder.formatKHz(audioProvider.dominantFrequencyHz))
                    LabeledContent("Impact Band (2–8 kHz)", value: String(format: "%.0f dB", audioProvider.impactLevelDb))

                    if !audioProvider.frequencyHistory.isEmpty {
                        Chart(Array(audioProvider.frequencyHistory.enumerated()), id: \.offset) { idx, hz in
                            PointMark(x: .value("T", idx), y: .value("kHz", hz > 0 ? hz / 1000.0 : 16.5))
                                .foregroundStyle(hz > 0 ? .green : .clear)
                                .symbolSize(16)
                        }
                        .chartYScale(domain: 16.5...21.0)
                        .frame(height: 110)
                    }

                    Button {
                        runSyntheticTest()
                    } label: {
                        Label("Run Synthetic 9-Iron Decoder Test", systemImage: "waveform.path.ecg")
                    }

                    ForEach(audioProvider.recentEvents, id: \.self) { line in
                        Text(line).font(.caption2.monospaced())
                    }
                }

                Section("Arccos Link Gen 2 (BLE)") {
                    LabeledContent("Status", value: bleProvider.statusMessage)
                    LabeledContent("Protocol Config", value: bleProvider.protocolConfig.status)
                    if let batt = bleProvider.batteryPercent {
                        LabeledContent("Battery", value: "\(batt)%")
                    }
                    if let fw = bleProvider.firmwareRevision {
                        LabeledContent("Firmware", value: fw)
                    }
                    NavigationLink {
                        BleInspectorView(inspector: coordinator.bleInspector)
                    } label: {
                        Label("Open Link Gen 2 GATT Inspector & Logger", systemImage: "magnifyingglass.circle.fill")
                            .foregroundStyle(.green)
                    }
                }
            }
            .navigationTitle("Devices & Lab")
        }
    }

    private func runSyntheticTest() {
        let sr = 48_000.0
        let wake = TagSynthesizer.synthTone(sampleRate: sr, hz: 18_804, ms: 375)
        let gap = TagSynthesizer.silence(sampleRate: sr, ms: 450)
        let frames = TagSynthesizer.synthFrames(sampleRate: sr, restHz: 17_910, symbols: [4, -1, -2, 1, -4, -3], repeats: 8)
        let hop = TagSynthesizer.synthHop(sampleRate: sr, restHz: 18_910, offsetHz: 405, periodMs: 61, hops: 10)
        let signal = TagSynthesizer.addNoise(gap + wake + gap + frames + hop + gap, rms: 0.0005)
        audioProvider.injectDiagnosticSamples(signal, sampleRate: sr)
    }
}

struct BleInspectorView: View {
    @ObservedObject var inspector: BleGattInspector
    @State private var hexWriteInput = "01"
    @State private var targetCharUUID = ""
    @State private var reportURL: URL?

    var body: some View {
        List {
            Section("Scanner") {
                HStack {
                    Text(inspector.statusMessage).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if inspector.isConnected {
                        Button("Disconnect", role: .destructive) { inspector.disconnect() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    } else {
                        Button(inspector.isScanning ? "Stop Scan" : "Scan BLE") {
                            if inspector.isScanning { inspector.stopScan() } else { inspector.startScan() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .controlSize(.small)
                    }
                }

                if !inspector.isConnected {
                    ForEach(inspector.peripherals) { p in
                        Button {
                            inspector.connect(to: p)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(p.name).font(.subheadline.bold())
                                        if p.isLikelyArccos {
                                            Text("MATCH")
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.green.opacity(0.25), in: Capsule())
                                                .foregroundStyle(.green)
                                        }
                                    }
                                    Text("Services: \(p.serviceUUIDs.joined(separator: ", "))")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text("\(p.rssi) dBm").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if inspector.isConnected {
                Section("Quick Actions & Markers") {
                    Button {
                        inspector.subscribeAllNotify()
                    } label: {
                        Label("Subscribe All Notify/Indicate", systemImage: "bell.badge.fill")
                    }
                    HStack {
                        Button("Mark Pin Press") { inspector.addMarker("Pressed Pin Button") }
                            .buttonStyle(.bordered)
                        Button("Mark Club Tap") { inspector.addMarker("Tapped Club Sensor") }
                            .buttonStyle(.bordered)
                    }
                    HStack {
                        Button("Generate JSON Report") {
                            reportURL = inspector.exportReportURL()
                        }
                        .buttonStyle(.bordered)
                        if let reportURL {
                            ShareLink(item: reportURL) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                        }
                    }
                }

                Section("GATT Services (\(inspector.services.count))") {
                    ForEach(inspector.services) { svc in
                        DisclosureGroup("\(svc.label) — \(svc.uuid)") {
                            ForEach(svc.characteristics) { ch in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(ch.uuid).font(.caption.monospaced().bold())
                                    Text("Props: \(ch.properties.joined(separator: ", "))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    if let hex = ch.lastValueHex {
                                        Text("Val: \(hex)").font(.caption2.monospaced()).foregroundStyle(.green)
                                    }
                                    HStack {
                                        if ch.properties.contains("read") {
                                            Button("Read") { inspector.read(characteristicUUID: ch.uuid) }
                                                .buttonStyle(.bordered).controlSize(.mini)
                                        }
                                        if ch.properties.contains("notify") || ch.properties.contains("indicate") {
                                            Button(ch.isNotifying ? "Unsub" : "Notify") {
                                                inspector.setNotify(!ch.isNotifying, characteristicUUID: ch.uuid)
                                            }
                                            .buttonStyle(.bordered).controlSize(.mini)
                                        }
                                        if ch.properties.contains("write") || ch.properties.contains("writeWithoutResponse") {
                                            Button("Select Write") {
                                                targetCharUUID = ch.uuid
                                            }
                                            .buttonStyle(.bordered).controlSize(.mini)
                                        }
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                }

                Section("Write Test Hex Payload") {
                    TextField("Characteristic UUID", text: $targetCharUUID)
                        .font(.caption.monospaced())
                    TextField("Hex (e.g. 01 A0 FF)", text: $hexWriteInput)
                        .font(.caption.monospaced())
                    Button("Send Hex") {
                        inspector.writeHex(hexWriteInput, to: targetCharUUID)
                    }
                    .disabled(targetCharUUID.isEmpty)
                }

                Section("Packet Log (\(inspector.packets.count))") {
                    Button("Clear Log", role: .destructive) { inspector.clearLog() }
                    ForEach(inspector.packets.prefix(60)) { pkt in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(pkt.direction)
                                    .font(.caption2.bold())
                                    .foregroundStyle(pkt.direction == "TX" ? .orange : (pkt.direction == "MARK" ? .yellow : .green))
                                Text(pkt.characteristicUUID)
                                    .font(.caption2.monospaced())
                                    .lineLimit(1)
                                Spacer()
                                Text(pkt.timestamp.formatted(date: .omitted, time: .standard))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Text(pkt.hex).font(.caption2.monospaced())
                            if !pkt.note.isEmpty {
                                Text(pkt.note).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Link Gen 2 Inspector")
    }
}
