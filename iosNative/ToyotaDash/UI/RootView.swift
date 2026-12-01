import SwiftUI

/// Liquid Glass tab bar (Dashboard / Trips / Settings) with a live status accessory while
/// connected. Turning the phone sideways while connected shows the full-screen cockpit.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var tab = RootView.launchTab

    enum Tab: Hashable { case dashboard, trips, settings }

    /// `-tab trips` / `-tab settings` launch argument (screenshots on the simulator).
    private static var launchTab: Tab {
        switch UserDefaults.standard.string(forKey: "tab") {
        case "trips": .trips
        case "settings": .settings
        default: .dashboard
        }
    }

    var body: some View {
        if verticalSizeClass == .compact && model.isConnected {
            CockpitView()
        } else {
            TabView(selection: $tab) {
                SwiftUI.Tab("Tableau de bord", systemImage: "gauge.with.dots.needle.67percent", value: Tab.dashboard) {
                    DashboardView()
                }
                SwiftUI.Tab("Trajets", systemImage: "road.lanes", value: Tab.trips) {
                    TripsView()
                }
                SwiftUI.Tab("Réglages", systemImage: "gearshape", value: Tab.settings) {
                    SettingsView()
                }
            }
            .tabBarMinimizeBehavior(.onScrollDown)
            .tabViewBottomAccessory(isEnabled: model.isConnected) {
                LiveAccessory { tab = .trips }
            }
        }
    }
}

/// Bottom accessory: connection, refresh rate, trip in progress.
private struct LiveAccessory: View {
    @Environment(AppModel.self) private var model
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let openTrips: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: model.phase == .demo ? "play.circle.fill" : "dot.radiowaves.left.and.right")
                .foregroundStyle(.green)
                .symbolEffect(.variableColor.iterative, isActive: model.phase == .live)
            VStack(alignment: .leading, spacing: 0) {
                Text(model.deviceName).font(.subheadline.weight(.semibold)).lineLimit(1)
                if placement != .inline, let hz = model.refreshHz {
                    Text("\(Fmt.dec(hz)) Hz").font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Spacer()
            if let trip = model.recorder.current {
                Button(action: openTrips) {
                    Label("\(Fmt.km(trip.distanceKm)) km · \(Fmt.duration(trip.durationS))", systemImage: "road.lanes")
                        .font(.subheadline.monospacedDigit())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
    }
}
