import SwiftUI
import SwiftData
import Charts

struct AnalyticsDashboardView: View {
    @Query(sort: \ClubRecord.bagOrder) private var clubs: [ClubRecord]
    @Query(sort: \RoundRecord.startedAt, order: .reverse) private var rounds: [RoundRecord]

    private var clubStats: [ClubDistanceStats] {
        AnalyticsEngine.clubDistances(clubs: clubs, rounds: rounds)
    }

    private var latestSummary: RoundAnalyticsSummary? {
        guard let latest = rounds.first else { return nil }
        return AnalyticsEngine.summarize(round: latest)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let summary = latestSummary {
                        summaryGrid(summary)
                        strokesGainedChart(summary.strokesGained)
                    } else {
                        ContentUnavailableView(
                            "No Rounds Yet",
                            systemImage: "chart.bar.xaxis",
                            description: Text("Complete a round to unlock Strokes Gained, Smart Distances, FIR, GIR, and trend charts.")
                        )
                    }

                    clubDistanceChart
                    roundHistorySection
                }
                .padding()
            }
            .navigationTitle("Stats & Analytics")
        }
    }

    private func summaryGrid(_ s: RoundAnalyticsSummary) -> some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            statCard("Score", "\(s.totalScore)", s.scoreToPar == 0 ? "E" : String(format: "%+d", s.scoreToPar))
            statCard("GIR", String(format: "%.0f%%", s.girPercent), "\(s.greensInRegulation)/\(s.holesPlayed)")
            statCard("FIR", String(format: "%.0f%%", s.firPercent), "\(s.fairwaysHit)/\(s.fairwaysPossible)")
            statCard("Putts", "\(s.totalPutts)", s.holesPlayed > 0 ? String(format: "%.1f/hole", Double(s.totalPutts) / Double(s.holesPlayed)) : "-")
            statCard("SG Total", String(format: "%+.2f", s.strokesGained.total), "vs scratch")
            statCard("Penalties", "\(s.penalties)", "latest")
        }
    }

    private func statCard(_ title: String, _ value: String, _ sub: String) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.title3.bold().monospacedDigit())
            Text(sub).font(.caption2).foregroundStyle(.green)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func strokesGainedChart(_ sg: StrokesGainedBreakdown) -> some View {
        let items: [(String, Double)] = [
            ("OTT", sg.offTheTee),
            ("APP", sg.approach),
            ("ARG", sg.shortGame),
            ("PUTT", sg.putting)
        ]

        return VStack(alignment: .leading, spacing: 8) {
            Text("Strokes Gained (Latest Round)")
                .font(.headline)
            Chart {
                ForEach(items, id: \.0) { label, value in
                    BarMark(
                        x: .value("Category", label),
                        y: .value("SG", value)
                    )
                    .foregroundStyle(value >= 0 ? Color.green : Color.orange)
                    .annotation(position: value >= 0 ? .top : .bottom) {
                        Text(String(format: "%+.2f", value))
                            .font(.caption2.monospacedDigit())
                    }
                }
                RuleMark(y: .value("Zero", 0)).foregroundStyle(.gray.opacity(0.6))
            }
            .frame(height: 190)
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var clubDistanceChart: some View {
        let visible = clubStats.filter { $0.smartYards > 0 }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Smart Distances (yd)")
                .font(.headline)
            Chart(visible) { stat in
                BarMark(
                    xStart: .value("Min", stat.minYards),
                    xEnd: .value("Max", max(stat.maxYards, stat.minYards + 2)),
                    y: .value("Club", stat.shortCode)
                )
                .foregroundStyle(Color.green.opacity(0.35))
                PointMark(
                    x: .value("Smart", stat.smartYards),
                    y: .value("Club", stat.shortCode)
                )
                .foregroundStyle(.green)
            }
            .frame(height: CGFloat(max(200, visible.count * 26)))
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var roundHistorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Round History")
                .font(.headline)
            ForEach(rounds) { round in
                NavigationLink {
                    RoundDetailView(round: round)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(round.courseName).font(.subheadline.bold())
                            Text(round.startedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(round.shots.count) shots")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.green)
                    }
                    .padding(12)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct RoundDetailView: View {
    let round: RoundRecord
    @State private var csvURL: URL?
    @State private var jsonURL: URL?

    var body: some View {
        List {
            Section("Export") {
                if let csvURL {
                    ShareLink(item: csvURL) { Label("Export Round CSV", systemImage: "tablecells") }
                }
                if let jsonURL {
                    ShareLink(item: jsonURL) { Label("Export Round JSON", systemImage: "curlybraces") }
                }
            }
            Section("Shots (\(round.shots.count))") {
                ForEach(round.shots.sorted(by: { $0.timestamp < $1.timestamp })) { shot in
                    HStack {
                        VStack(alignment: .leading) {
                            Text("H\(shot.holeNumber) · \(shot.clubId ?? shot.eventType.displayName)")
                                .font(.subheadline.bold())
                            Text("\(shot.lie.displayName) · \(shot.source.displayName)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(shot.distanceYards.map { String(format: "%.0f yd", $0) } ?? "—")
                            .font(.subheadline.monospacedDigit())
                    }
                }
            }
        }
        .navigationTitle(round.courseName)
        .onAppear {
            let csv = RoundExportIO.exportCSV(round: round)
            let cURL = FileManager.default.temporaryDirectory.appendingPathComponent("opencaddie_round.csv")
            try? csv.write(to: cURL, atomically: true, encoding: .utf8)
            csvURL = cURL

            let json = RoundExportIO.exportJSON(round: round)
            let jURL = FileManager.default.temporaryDirectory.appendingPathComponent("opencaddie_round.json")
            try? json.write(to: jURL, options: .atomic)
            jsonURL = jURL
        }
    }
}
