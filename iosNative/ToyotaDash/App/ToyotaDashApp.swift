import SwiftData
import SwiftUI

@main
struct ToyotaDashApp: App {
    let container: ModelContainer
    @State private var model: AppModel

    init() {
        // Unit tests run inside the app: keep their trips in memory, never in the real store.
        let underTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let container = try! ModelContainer(for: Trip.self,
                                            configurations: ModelConfiguration(isStoredInMemoryOnly: underTests))
        self.container = container
        let model = AppModel(context: container.mainContext)
        _model = State(initialValue: model)

        // Simulator helpers: `-demo` starts the simulated drive, `-fakeTrips` fills the history,
        // `-tab trips|settings` opens a tab, `-openTrip` opens the latest trip.
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-fakeTrips") { FakeTrips.generate(into: container) }
        if args.contains("-demo") { model.toggleDemo() }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
        .modelContainer(container)
    }
}
