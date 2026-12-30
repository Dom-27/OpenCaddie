import SwiftUI
import SwiftData

@main
struct OpenCaddieApp: App {
    @StateObject private var coordinator = RoundCoordinator()

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(coordinator)
                .preferredColorScheme(.dark)
        }
        .modelContainer(for: [
            ClubRecord.self,
            CourseRecord.self,
            RoundRecord.self,
            RecordedShotRecord.self,
            PinMarkRecord.self
        ])
    }
}

struct RootTabView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var coordinator: RoundCoordinator

    var body: some View {
        TabView {
            ActiveRoundView()
                .tabItem { Label("Play", systemImage: "flag.fill") }

            BagMappingView()
                .tabItem { Label("Bag", systemImage: "sportscourt.fill") }

            CourseBrowserView()
                .tabItem { Label("Courses", systemImage: "map.fill") }

            AnalyticsDashboardView()
                .tabItem { Label("Stats", systemImage: "chart.bar.fill") }

            DevicesAndInspectorView()
                .tabItem { Label("Devices", systemImage: "antenna.radiowaves.left.and.right") }
        }
        .tint(Color(red: 0.15, green: 0.79, blue: 0.49))
        .onAppear {
            coordinator.attach(modelContext: modelContext)
        }
    }
}
