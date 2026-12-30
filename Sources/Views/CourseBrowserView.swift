import SwiftUI
import SwiftData

struct CourseBrowserView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var coordinator: RoundCoordinator
    @Query(sort: \CourseRecord.updatedAt, order: .reverse) private var cachedCourses: [CourseRecord]

    @State private var searchResults: [OverpassCourseService.CourseSearchResult] = []
    @State private var isSearching = false
    @State private var downloadingId: String?
    @State private var statusMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section("Offline Cached Courses") {
                    if cachedCourses.isEmpty {
                        Text("No courses cached yet. Search nearby courses via OpenStreetMap Overpass API to play fully offline.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(cachedCourses) { course in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(course.name).font(.body.weight(.semibold))
                                    Text("\(course.holeCount) holes · \(course.featureCount) GeoJSON features")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Play") {
                                    let data = OverpassCourseService.shared.loadFromCache(courseId: course.id)
                                    coordinator.startRound(courseName: course.name, courseData: data)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.green)
                                .controlSize(.small)
                            }
                            .swipeActions {
                                Button("Delete", role: .destructive) {
                                    OverpassCourseService.shared.deleteCachedCourse(courseId: course.id)
                                    modelContext.delete(course)
                                    try? modelContext.save()
                                }
                            }
                        }
                    }
                }

                Section("Find Nearby Courses (Free OSM Overpass)") {
                    Button {
                        Task { await searchNearby() }
                    } label: {
                        HStack {
                            Label("Search Within 20 km of GPS", systemImage: "location.magnifyingglass")
                            Spacer()
                            if isSearching { ProgressView() }
                        }
                    }
                    .disabled(isSearching)

                    if let statusMessage {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(searchResults) { result in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(result.name).font(.subheadline.weight(.medium))
                                Text(String(format: "%.1f km away", result.distanceMeters / 1000.0))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if downloadingId == result.id {
                                ProgressView()
                            } else {
                                Button("Download") {
                                    Task { await download(result) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Courses")
            .onAppear {
                coordinator.locationService.requestPermission()
                coordinator.locationService.startTracking()
            }
        }
    }

    private func searchNearby() async {
        guard let coord = coordinator.locationService.currentCoordinate else {
            statusMessage = "Waiting for GPS fix — enable Location permission in Settings."
            return
        }
        isSearching = true
        statusMessage = nil
        defer { isSearching = false }
        do {
            let results = try await OverpassCourseService.shared.searchNearbyCourses(center: coord)
            searchResults = results
            statusMessage = results.isEmpty ? "No golf courses found within 20 km." : "Found \(results.count) courses."
        } catch {
            statusMessage = "Overpass error: \(error.localizedDescription)"
        }
    }

    private func download(_ result: OverpassCourseService.CourseSearchResult) async {
        downloadingId = result.id
        defer { downloadingId = nil }
        do {
            let courseData = try await OverpassCourseService.shared.fetchAndCacheCourse(
                id: result.id,
                name: result.name,
                center: result.center
            )
            let record = CourseRecord(
                id: result.id,
                name: result.name,
                latitude: result.center.latitude,
                longitude: result.center.longitude,
                holeCount: courseData.holes.count,
                featureCount: courseData.features.count,
                geoJSONFileName: OverpassCourseService.shared.geoJSONFileName(for: result.id)
            )
            modelContext.insert(record)
            try? modelContext.save()
            statusMessage = "Cached \(result.name) (\(courseData.features.count) features) for offline play."
        } catch {
            statusMessage = "Download failed: \(error.localizedDescription)"
        }
    }
}
