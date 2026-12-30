import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct BagMappingView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var coordinator: RoundCoordinator
    @Query(sort: \ClubRecord.bagOrder) private var clubs: [ClubRecord]

    @State private var mappingClub: ClubRecord?
    @State private var showImporter = false
    @State private var exportURL: URL?
    @State private var statusAlert: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        VStack(alignment: .leading) {
                            Text("\(clubs.filter(\.isMapped).count) of \(clubs.count) Mapped")
                                .font(.headline)
                            Text("Shine a light on a grip sensor to map its 6-symbol ultrasonic ID.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let url = exportURL {
                            ShareLink(item: url) {
                                Label("Export", systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }

                Section("Clubs") {
                    ForEach(clubs) { club in
                        HStack(spacing: 12) {
                            Text(club.shortCode)
                                .font(.subheadline.bold())
                                .frame(width: 40, height: 40)
                                .background(club.isMapped ? Color.green.opacity(0.25) : Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 10))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(club.name).font(.body.weight(.semibold))
                                if club.isMapped {
                                    Text("\(club.formattedSymbols) · \(UltrasonicDecoder.formatKHz(club.restHz ?? 0))")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.green)
                                } else {
                                    Text(String(format: "Carry %.0f yd · Not mapped", club.nominalCarryYards))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Spacer()

                            Button(club.isMapped ? "Re-map" : "Map Tag") {
                                mappingClub = club
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }

                Section("OSSTagLab Codebook") {
                    Button {
                        showImporter = true
                    } label: {
                        Label("Import codebook.json", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        prepareExport()
                    } label: {
                        Label("Generate codebook.json for Export", systemImage: "doc.badge.gearshape")
                    }
                }
            }
            .navigationTitle("My Bag")
            .sheet(item: $mappingClub) { club in
                TagMapperSheet(club: club) {
                    try? modelContext.save()
                    coordinator.reloadClubs()
                }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
                if case .success(let url) = result {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url),
                       let count = try? CodebookIO.importJSON(data, into: clubs) {
                        try? modelContext.save()
                        coordinator.reloadClubs()
                        statusAlert = "Imported \(count) club tag signatures."
                    } else {
                        statusAlert = "Could not parse codebook.json."
                    }
                }
            }
            .alert("Codebook", isPresented: Binding(
                get: { statusAlert != nil },
                set: { if !$0 { statusAlert = nil } }
            )) {
                Button("OK") {}
            } message: {
                Text(statusAlert ?? "")
            }
            .onAppear { prepareExport() }
        }
    }

    private func prepareExport() {
        let data = CodebookIO.exportJSON(clubs: clubs)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("codebook.json")
        try? data.write(to: url, options: .atomic)
        exportURL = url
    }
}

private struct TagMapperSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var coordinator: RoundCoordinator
    @Bindable var club: ClubRecord
    let onSaved: () -> Void

    @State private var capturedReading: TagReading = .empty

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("Map \(club.name)")
                    .font(.title2.bold())
                Text("1. Shine a bright light on the grip sensor for 3s.\n2. Wait for Resting Frame to lock.\n3. Tap the club head to record the hit signal.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                VStack(alignment: .leading, spacing: 10) {
                    statusRow(
                        title: "Wake Tone",
                        value: capturedReading.tone.map { UltrasonicDecoder.formatKHz($0.hz) } ?? "Waiting...",
                        done: capturedReading.tone != nil
                    )
                    statusRow(
                        title: "Resting Frame",
                        value: capturedReading.frames.map { "\(UltrasonicDecoder.formatSymbols($0.symbols)) (\($0.repeats)/\($0.frames))" } ?? "Waiting...",
                        done: capturedReading.frames?.isSolid == true
                    )
                    statusRow(
                        title: club.id == "putter" ? "Putter Hit Frame" : "Hop Pattern",
                        value: hitStatusText,
                        done: capturedReading.hasHitSignal
                    )
                    statusRow(
                        title: "Live Peak",
                        value: coordinator.audioProvider.dominantFrequencyHz.isNaN ? "No tone" : UltrasonicDecoder.formatKHz(coordinator.audioProvider.dominantFrequencyHz),
                        done: false
                    )
                }
                .padding()
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal)

                Spacer()

                Button {
                    saveMapping()
                    dismiss()
                } label: {
                    Label("Save Tag to \(club.shortCode)", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding()
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .disabled(capturedReading.frames == nil)
                .padding(.horizontal)
            }
            .padding(.top)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .onAppear {
                coordinator.audioProvider.resetReading()
                coordinator.audioProvider.onReadingUpdated = { reading in
                    capturedReading = reading
                }
                if !coordinator.audioProvider.isActive {
                    coordinator.audioProvider.start()
                }
            }
            .onDisappear {
                coordinator.audioProvider.onReadingUpdated = nil
            }
        }
    }

    private var hitStatusText: String {
        if let hop = capturedReading.hop {
            return String(format: "+%.0f Hz / %.0f ms", hop.offsetHz, hop.periodMs)
        }
        if let hit = capturedReading.hitFrames {
            return UltrasonicDecoder.formatSymbols(hit.symbols)
        }
        return "Tap club head..."
    }

    private func statusRow(title: String, value: String, done: Bool) -> some View {
        HStack {
            Image(systemName: done ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(done ? .green : .secondary)
            Text(title).font(.subheadline)
            Spacer()
            Text(value)
                .font(.caption.monospaced())
                .foregroundStyle(done ? .green : .secondary)
        }
    }

    private func saveMapping() {
        guard let frames = capturedReading.frames else { return }
        club.restingSymbolsCSV = frames.symbols.map(String.init).joined(separator: ",")
        club.restHz = frames.restHz
        club.wakeToneHz = capturedReading.tone?.hz
        club.hopOffsetHz = capturedReading.hop?.offsetHz
        club.hopPeriodMs = capturedReading.hop?.periodMs
        if let hit = capturedReading.hitFrames {
            club.hitSymbolsCSV = hit.symbols.map(String.init).joined(separator: ",")
        }
        club.lastMappedAt = Date()
        onSaved()
    }
}
