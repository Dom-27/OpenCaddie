import SwiftUI
import SwiftData
import MapKit

struct ActiveRoundView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var coordinator: RoundCoordinator
    @Query(sort: \ClubRecord.bagOrder) private var clubs: [ClubRecord]
    @Query(sort: \RoundRecord.startedAt, order: .reverse) private var rounds: [RoundRecord]

    @State private var cameraPosition: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var showManualShotSheet = false
    @State private var editingShot: RecordedShotRecord?
    @State private var quickCourseName = "Local Practice Round"

    private var clubStats: [ClubDistanceStats] {
        AnalyticsEngine.clubDistances(clubs: clubs, rounds: rounds)
    }

    private var holeShots: [RecordedShotRecord] {
        (coordinator.activeRound?.shots ?? [])
            .filter { $0.holeNumber == coordinator.currentHole }
            .sorted { $0.timestamp < $1.timestamp }
    }

    var body: some View {
        NavigationStack {
            if let round = coordinator.activeRound {
                ScrollView {
                    VStack(spacing: 12) {
                        headerControls(round: round)
                        playsLikeCard
                        mapCard
                        hardwareStatusStrip
                        quickActionRow
                        holeShotsSection
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 24)
                }
                .navigationTitle(round.courseName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Finish") {
                            coordinator.finishRound()
                        }
                        .foregroundStyle(.red)
                    }
                }
                .sheet(isPresented: $showManualShotSheet) {
                    ManualShotSheet(clubs: clubs) { clubId, lie, type in
                        coordinator.addManualShot(clubId: clubId, lie: lie, eventType: type)
                    }
                }
                .sheet(item: $editingShot) { shot in
                    EditShotSheet(shot: shot, clubs: clubs) {
                        AnalyticsEngine.recomputeMetrics(for: round)
                        try? modelContext.save()
                    }
                }
            } else {
                startRoundLanding
            }
        }
    }

    private var startRoundLanding: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "flag.and.flag.filled.crossed")
                .font(.system(size: 56))
                .foregroundStyle(.green)

            Text("OpenCaddie")
                .font(.largeTitle.bold())

            Text("Subscription-free shot tracking with iPhone Mic ultrasonic decoding or Arccos Link Gen 2 BLE.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

            VStack(alignment: .leading, spacing: 10) {
                Text("Shot Detection Mode")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("Mode", selection: $coordinator.hardwareMode) {
                    ForEach(HardwareMode.allCases) { mode in
                        Text(mode.shortName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                TextField("Course name", text: $quickCourseName)
                    .textFieldStyle(.roundedBorder)
                    .padding(.top, 4)
            }
            .padding()
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal)

            Button {
                coordinator.startRound(courseName: quickCourseName.isEmpty ? "Practice Round" : quickCourseName)
            } label: {
                Label("Start Quick Round", systemImage: "play.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding()
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .padding(.horizontal)

            Text("Tip: Download full hole polygons offline in the Courses tab before teeing off.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .navigationTitle("Play")
    }

    private func headerControls(round: RoundRecord) -> some View {
        HStack {
            Button {
                coordinator.selectHole(coordinator.currentHole - 1)
            } label: {
                Image(systemName: "chevron.left.circle.fill").font(.title2)
            }
            .disabled(coordinator.currentHole <= 1)

            Spacer()

            VStack(spacing: 2) {
                Text("HOLE \(coordinator.currentHole)")
                    .font(.headline.bold())
                Text("Par \(round.par(forHole: coordinator.currentHole)) · \(holeShots.count) strokes")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                coordinator.selectHole(coordinator.currentHole + 1)
            } label: {
                Image(systemName: "chevron.right.circle.fill").font(.title2)
            }
            .disabled(coordinator.currentHole >= 18)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var playsLikeCard: some View {
        let pl = coordinator.currentPlaysLike
        let rec = pl.flatMap { AnalyticsEngine.recommendClub(forEffectiveYards: $0.playsLikeYards, stats: clubStats) }

        return VStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("PLAYS LIKE")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.green)
                    Text(pl.map { String(format: "%.0f", $0.playsLikeYards) } ?? "—")
                        .font(.system(size: 48, weight: .heavy, design: .rounded))
                    Text(pl.map { String(format: "Raw %.0f yd", $0.rawYards) } ?? "Tap map to set target")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 6) {
                    if let rec {
                        Text(rec.shortCode)
                            .font(.title2.bold())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.green.opacity(0.2), in: Capsule())
                        Text(String(format: "Avg %.0f yd", rec.smartYards))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        Task { await coordinator.refreshEnvironment(force: true) }
                    } label: {
                        Label("Weather", systemImage: "wind")
                            .font(.caption2)
                    }
                    .buttonStyle(.bordered)
                }
            }

            if let pl {
                HStack(spacing: 12) {
                    badge("Slope", value: String(format: "%+.0f yd", pl.slopeAdjustmentYards))
                    badge("Wind", value: String(format: "%+.0f yd", pl.windAdjustmentYards))
                    badge("Air", value: String(format: "%+.0f yd", pl.airAdjustmentYards))
                }
            }
            if let weather = coordinator.weather {
                Text(weather.summary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func badge(_ label: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.bold())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    private var mapCard: some View {
        MapReader { proxy in
            Map(position: $cameraPosition) {
                UserAnnotation()

                // Cached OSM course geometry overlays
                if let course = coordinator.activeCourseData {
                    ForEach(course.features.filter { $0.isPolygon && $0.coordinates.count >= 3 }) { feat in
                        MapPolygon(coordinates: feat.coordinates.map(\.clLocationCoordinate2D))
                            .foregroundStyle(featureColor(feat.kind).opacity(0.35))
                            .stroke(featureColor(feat.kind), lineWidth: 1.5)
                    }
                    if let hole = course.hole(coordinator.currentHole), let green = hole.greenCenter {
                        Marker("Pin", systemImage: "flag.fill", coordinate: green.clLocationCoordinate2D)
                            .tint(.red)
                    }
                }

                // Target marker
                if let target = coordinator.targetCoordinate {
                    Marker("Target", systemImage: "scope", coordinate: target.clLocationCoordinate2D)
                        .tint(.yellow)
                }

                // Recorded shot markers & connecting polyline
                let validShots = holeShots.filter { $0.latitude != 0 || $0.longitude != 0 }
                if validShots.count >= 2 {
                    MapPolyline(coordinates: validShots.map {
                        CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                    })
                    .stroke(.white, lineWidth: 2.5)
                }
                ForEach(Array(validShots.enumerated()), id: \.element.id) { idx, shot in
                    let label = shot.clubId.flatMap { cid in clubs.first(where: { $0.id == cid })?.shortCode } ?? "\(idx + 1)"
                    Marker(label, coordinate: CLLocationCoordinate2D(latitude: shot.latitude, longitude: shot.longitude))
                        .tint(shot.eventType == .penalty ? .red : .green)
                }
            }
            .mapStyle(.hybrid(elevation: .realistic))
            .frame(height: 280)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .onTapGesture { screenPoint in
                if let coord = proxy.convert(screenPoint, from: .local) {
                    coordinator.setTarget(GeoCoordinate(latitude: coord.latitude, longitude: coord.longitude))
                }
            }
        }
    }

    private func featureColor(_ kind: GolfFeatureKind) -> Color {
        switch kind {
        case .green: return .green
        case .fairway: return .mint
        case .bunker: return .yellow
        case .waterHazard: return .blue
        case .tee: return .white
        default: return .gray
        }
    }

    private var hardwareStatusStrip: some View {
        VStack(spacing: 8) {
            Picker("Hardware Mode", selection: Binding(
                get: { coordinator.hardwareMode },
                set: { coordinator.switchHardwareMode($0) }
            )) {
                ForEach(HardwareMode.allCases) { mode in
                    Text(mode.shortName).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            HStack {
                Circle()
                    .fill(activeHardwareOnline ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(activeHardwareStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if let acc = coordinator.locationService.currentLocation?.horizontalAccuracy {
                    Text(String(format: "±%.0fm GPS", acc))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if let banner = coordinator.lastShotBanner {
                Text(banner)
                    .font(.caption.bold())
                    .foregroundStyle(.green)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var activeHardwareOnline: Bool {
        switch coordinator.hardwareMode {
        case .phoneMic: return coordinator.audioProvider.isActive
        case .linkGen2: return coordinator.bleProvider.isConnected
        case .manual: return true
        }
    }

    private var activeHardwareStatus: String {
        switch coordinator.hardwareMode {
        case .phoneMic: return coordinator.audioProvider.statusMessage
        case .linkGen2: return coordinator.bleProvider.statusMessage
        case .manual: return "Manual shot logging active"
        }
    }

    private var quickActionRow: some View {
        HStack(spacing: 10) {
            Button {
                showManualShotSheet = true
            } label: {
                Label("+ Shot", systemImage: "plus.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)

            Button {
                coordinator.addPinMarkHere()
            } label: {
                Label("Pin", systemImage: "flag.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button {
                coordinator.addManualShot(clubId: nil, lie: .recovery, eventType: .penalty)
            } label: {
                Label("Penalty", systemImage: "exclamationmark.triangle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.red)
        }
    }

    private var holeShotsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Hole \(coordinator.currentHole) Shots")
                .font(.headline)

            if holeShots.isEmpty {
                Text("No shots recorded on this hole yet. Swing with an Arccos tag, press Link Pin, or tap + Shot.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            } else {
                ForEach(Array(holeShots.enumerated()), id: \.element.id) { idx, shot in
                    Button {
                        editingShot = shot
                    } label: {
                        HStack {
                            Text("\(idx + 1)")
                                .font(.caption.bold())
                                .frame(width: 24, height: 24)
                                .background(Color.green.opacity(0.25), in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                let name = shot.clubId.flatMap { cid in clubs.first(where: { $0.id == cid })?.name } ?? shot.eventType.displayName
                                Text(name).font(.subheadline.bold()).foregroundStyle(.primary)
                                Text("\(shot.lie.displayName) · \(shot.source.displayName)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(shot.distanceYards.map { String(format: "%.0f yd", $0) } ?? "—")
                                    .font(.subheadline.monospacedDigit().bold())
                                if let sg = shot.strokesGained {
                                    Text(String(format: "SG %+.2f", sg))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(sg >= 0 ? .green : .orange)
                                }
                            }
                        }
                        .padding(10)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private struct ManualShotSheet: View {
    @Environment(\.dismiss) private var dismiss
    let clubs: [ClubRecord]
    let onAdd: (String?, LieType, ShotEventType) -> Void

    @State private var selectedClubId: String = "driver"
    @State private var selectedLie: LieType = .tee

    var body: some View {
        NavigationStack {
            Form {
                Picker("Club", selection: $selectedClubId) {
                    ForEach(clubs) { club in
                        Text("\(club.shortCode) — \(club.name)").tag(club.id)
                    }
                }
                Picker("Lie", selection: $selectedLie) {
                    ForEach(LieType.allCases) { lie in
                        Text(lie.displayName).tag(lie)
                    }
                }
            }
            .navigationTitle("Log Manual Shot")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        onAdd(selectedClubId, selectedLie, .shot)
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct EditShotSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var coordinator: RoundCoordinator
    @Bindable var shot: RecordedShotRecord
    let clubs: [ClubRecord]
    let onSave: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Stepper("Hole \(shot.holeNumber)", value: $shot.holeNumber, in: 1...18)
                Picker("Club", selection: Binding(
                    get: { shot.clubId ?? "" },
                    set: { shot.clubId = $0.isEmpty ? nil : $0 }
                )) {
                    Text("Unassigned").tag("")
                    ForEach(clubs) { club in
                        Text("\(club.shortCode) — \(club.name)").tag(club.id)
                    }
                }
                Picker("Lie", selection: Binding(
                    get: { shot.lie },
                    set: { shot.lie = $0 }
                )) {
                    ForEach(LieType.allCases) { lie in
                        Text(lie.displayName).tag(lie)
                    }
                }
                if let frame = shot.rawSensorFrame {
                    LabeledContent("Raw Frame", value: frame)
                }
                Button(role: .destructive) {
                    coordinator.deleteShot(shot)
                    dismiss()
                } label: {
                    Label("Delete Shot", systemImage: "trash")
                }
            }
            .navigationTitle("Edit Shot")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onSave()
                        dismiss()
                    }
                }
            }
        }
    }
}
