import Charts
import SwiftData
import SwiftUI

/// Trips tab: overview (totals, km per day, consumption per trip, records) above the list of
/// trips grouped by day.
struct TripsView: View {
    @Query(sort: \Trip.start, order: .reverse) private var trips: [Trip]
    @Environment(AppModel.self) private var model
    @Environment(\.modelContext) private var context
    @State private var path: [Trip] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let live = model.recorder.current {
                    Section { LiveTripRow(trip: live) }
                }
                if trips.isEmpty {
                    ContentUnavailableView("Aucun trajet pour l'instant", systemImage: "road.lanes",
                                           description: Text("Chaque trajet s'enregistre tout seul, de la connexion du dongle à sa déconnexion."))
                        .listRowBackground(Color.clear)
                } else {
                    Section { Overview(trips: trips.map(\.stats), records: records) }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    ForEach(days, id: \.0) { day, list in
                        Section(Fmt.dayTitle(day)) {
                            ForEach(list) { trip in
                                NavigationLink(value: trip) { TripRow(stats: trip.stats) }
                            }
                            .onDelete { offsets in
                                for i in offsets { context.delete(list[i]) }
                                try? context.save()
                            }
                        }
                    }
                }
            }
            .navigationTitle("Trajets")
            .navigationDestination(for: Trip.self) { TripDetailView(trip: $0) }
            .task(id: trips.count) {
                // `-openTrip` launch argument: open the latest trip (screenshots on the simulator).
                if UserDefaults.standard.bool(forKey: "openTrip"), path.isEmpty, let first = trips.first { path = [first] }
            }
        }
    }

    private var days: [(Date, [Trip])] {
        let cal = Calendar.current
        var out: [(Date, [Trip])] = []
        for t in trips {
            let d = cal.startOfDay(for: t.start)
            if let i = out.firstIndex(where: { $0.0 == d }) { out[i].1.append(t) } else { out.append((d, [t])) }
        }
        return out
    }

    private var records: [Record] {
        var r: [Record] = []
        if let t = trips.max(by: { $0.distanceKm < $1.distanceKm }) {
            r.append(Record(title: "Plus long", value: "\(Fmt.km(t.distanceKm)) km", symbol: "road.lanes", color: .blue, trip: t))
        }
        if let t = trips.filter({ $0.distanceKm >= 3 && $0.stats.consumption != nil })
            .min(by: { $0.stats.consumption! < $1.stats.consumption! }) {
            r.append(Record(title: "Plus sobre", value: "\(Fmt.dec(t.stats.consumption)) L/100", symbol: "drop.fill", color: .green, trip: t))
        }
        if let t = trips.filter({ $0.distanceKm >= 2 }).max(by: { ($0.stats.evDistancePct ?? 0) < ($1.stats.evDistancePct ?? 0) }),
           let pct = t.stats.evDistancePct {
            r.append(Record(title: "Plus électrique", value: "\(Fmt.int(pct)) % EV", symbol: "leaf.fill", color: .mint, trip: t))
        }
        return r
    }
}

struct Record: Identifiable {
    let title: String
    let value: String
    let symbol: String
    let color: Color
    let trip: Trip
    var id: String { title }
}

// MARK: - Rows

private struct TripRow: View {
    let stats: TripStats

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 4)
                Circle().trim(from: 0, to: (stats.evDistancePct ?? 0) / 100)
                    .stroke(.green, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "leaf.fill").font(.caption2).foregroundStyle(.green)
            }
            .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(Fmt.time(stats.start)) → \(Fmt.time(stats.end))").font(.subheadline.weight(.medium))
                HStack(spacing: 6) {
                    Text(Fmt.duration(stats.durationS))
                    if let c = stats.consumption { Text("· \(Fmt.dec(c)) L/100") }
                    if let ev = stats.evDistancePct { Text("· \(Fmt.int(ev)) % EV").foregroundStyle(.green) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(Fmt.km(stats.distanceKm)).font(.title3.weight(.medium)).monospacedDigit()
                Text("km").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct LiveTripRow: View {
    let trip: TripStats
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "record.circle").foregroundStyle(.red).symbolEffect(.pulse)
            VStack(alignment: .leading) {
                Text("Trajet en cours").font(.subheadline.weight(.semibold))
                Text("Depuis \(Fmt.time(trip.start)) · \(Fmt.duration(trip.durationS))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(Fmt.km(trip.distanceKm)) km").font(.title3.weight(.medium)).monospacedDigit()
        }
    }
}

// MARK: - Overview

private struct Overview: View {
    let trips: [TripStats]
    let records: [Record]

    var body: some View {
        let totals = TripTotals(trips)
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 12) {
                GlassCard {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(alignment: .top) {
                            total("Distance", Fmt.km(totals.distanceKm), "km")
                            total("Au volant", Fmt.duration(totals.durationS), nil)
                        }
                        HStack(alignment: .top) {
                            total("Consommation", Fmt.dec(totals.consumption), "L/100")
                            HStack(spacing: 10) {
                                Gauge(value: (totals.evPct ?? 0) / 100) {
                                    EmptyView()
                                } currentValueLabel: {
                                    Text(Fmt.int(totals.evPct)).font(.caption.weight(.semibold))
                                }
                                .gaugeStyle(.accessoryCircularCapacity)
                                .tint(.green)
                                VStack(alignment: .leading) {
                                    Text("Électrique").font(.caption).foregroundStyle(.secondary)
                                    Text("\(Fmt.km(totals.evKm)) km").font(.subheadline.weight(.medium))
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Divider()
                        HStack {
                            small("Trajets", "\(totals.count)")
                            small("Essence", "\(Fmt.dec(totals.fuelL)) L")
                            small("Récupéré", "\(Fmt.dec(totals.kwhRegen)) kWh", color: .green)
                        }
                    }
                }
                GlassCard { KmPerDayChart(trips: trips) }
                GlassCard { ConsumptionChart(trips: trips, average: totals.consumption) }
                if !records.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 12) {
                            ForEach(records) { r in
                                NavigationLink(value: r.trip) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Label(r.title, systemImage: r.symbol)
                                            .font(.caption.weight(.semibold)).foregroundStyle(r.color)
                                        Text(r.value).font(.title3.weight(.semibold)).monospacedDigit()
                                        Text("\(Fmt.shortDate(r.trip.start)) · \(Fmt.time(r.trip.start))")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    .padding(14)
                                    .frame(width: 170, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 20))
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func total(_ label: String, _ value: String, _ unit: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.system(size: 32, weight: .light, design: .rounded)).monospacedDigit()
                if let unit { Text(unit).font(.caption.weight(.medium)).foregroundStyle(.secondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func small(_ label: String, _ value: String, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct KmPerDayChart: View {
    let trips: [TripStats]

    var body: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let days = (0..<14).reversed().compactMap { cal.date(byAdding: .day, value: -$0, to: today) }
        let perDay = days.map { day in
            (day, trips.filter { cal.isDate($0.start, inSameDayAs: day) }.reduce(0) { $0 + $1.distanceKm })
        }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                CardLabel(text: "14 derniers jours", symbol: "calendar")
                Spacer()
                Text("\(Fmt.km(perDay.reduce(0) { $0 + $1.1 })) km").font(.subheadline.weight(.semibold))
            }
            Chart(perDay, id: \.0) { day, km in
                BarMark(x: .value("Jour", day, unit: .day), y: .value("km", km))
                    .foregroundStyle(cal.isDateInToday(day) ? Color.green : Color.secondary.opacity(0.6))
                    .clipShape(.rect(cornerRadius: 4))
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 2)) { _ in
                    AxisValueLabel(format: .dateTime.day(), centered: true)
                }
            }
            .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine(); AxisValueLabel() } }
            .frame(height: 130)
        }
    }
}

private struct ConsumptionChart: View {
    let trips: [TripStats]
    let average: Double?

    var body: some View {
        let list = Array(trips.filter { $0.consumption != nil }.prefix(20).reversed())
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                CardLabel(text: "Consommation par trajet", symbol: "drop.fill")
                Spacer()
                if let average { Text("moy. \(Fmt.dec(average)) L/100").font(.subheadline.weight(.semibold)) }
            }
            Chart {
                ForEach(Array(list.enumerated()), id: \.offset) { i, t in
                    BarMark(x: .value("Trajet", i), y: .value("L/100", t.consumption ?? 0))
                        .foregroundStyle((t.consumption ?? 0) > (average ?? .infinity) ? Color.orange : Color.green)
                        .clipShape(.rect(cornerRadius: 4))
                }
                if let average {
                    RuleMark(y: .value("Moyenne", average))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        .foregroundStyle(.primary)
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine(); AxisValueLabel() } }
            .frame(height: 120)
        }
    }
}
