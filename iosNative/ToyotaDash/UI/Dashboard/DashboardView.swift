import SwiftUI

/// Dashboard tab: the live cockpit when connected (or in demo), the dongle picker otherwise.
struct DashboardView: View {
    @Environment(AppModel.self) private var model
    @State private var showRaw = false

    var body: some View {
        NavigationStack {
            ZStack {
                DriveBackground(state: model.isConnected ? model.values?.state : nil)
                if model.isConnected {
                    LiveDashboard(values: model.values ?? DashValues(), history: model.kwHistory)
                } else {
                    ConnectView()
                }
            }
            .navigationTitle(model.isConnected ? "Yaris" : "ToyotaDash")
            .toolbar {
                if model.isConnected {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Données brutes", systemImage: "list.bullet.rectangle") { showRaw = true }
                    }
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Déconnecter", systemImage: "xmark", role: .destructive) { model.disconnect() }
                    }
                }
            }
            .sheet(isPresented: $showRaw) { RawDataView() }
        }
    }
}

/// Portrait cockpit: a scrolling stack of glass cards.
private struct LiveDashboard: View {
    let values: DashValues
    let history: [Double]
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            GlassEffectContainer(spacing: 14) {
                VStack(spacing: 14) {
                    hero
                    battery
                    GlassCard { FlowView(flows: values.flows) }
                    metrics
                    GlassCard {
                        VStack(alignment: .leading, spacing: 10) {
                            CardLabel(text: "Énergie · dernière minute", symbol: "chart.bar.fill")
                            EnergyChart(history: history).frame(height: 70)
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
        }
        .scrollIndicators(.hidden)
    }

    /// Speed, drive state and the power meter.
    private var hero: some View {
        GlassCard(tint: values.state.color) {
            VStack(alignment: .leading, spacing: 14) {
                Label(values.state.label, systemImage: values.state.symbol)
                    .font(.subheadline.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(values.state.color)
                    .contentTransition(.symbolEffect(.replace))
                    .animation(.smooth, value: values.state)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(values.speed.map(Fmt.int) ?? "—")
                        .font(.system(size: 110, weight: .thin, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: values.speed ?? 0))
                        .animation(.snappy(duration: 0.15), value: values.speed)
                        .minimumScaleFactor(0.6)
                    Text("km/h").font(.title3.weight(.medium)).foregroundStyle(.secondary)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Moteur").font(.caption).foregroundStyle(.secondary)
                        Text(values.rpm.map { $0 > 200 ? Fmt.int($0) : "arrêté" } ?? "—")
                            .font(.headline.monospacedDigit())
                            .foregroundStyle((values.rpm ?? 0) > 200 ? .orange : .secondary)
                            .contentTransition(.numericText())
                    }
                }
                PowerMeter(kw: values.kw)
            }
        }
    }

    private var battery: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    CardLabel(text: "Batterie hybride", symbol: "minus.plus.batteryblock.fill")
                    Spacer()
                    BigValue(value: values.soc, unit: "%", size: 40)
                }
                Gauge(value: min(max(values.soc ?? 0, 0), 100), in: 0...100) { EmptyView() }
                    .gaugeStyle(.linearCapacity)
                    .tint(socColor)
                BlockStrip(blocks: values.blocks).frame(height: 26)
                HStack {
                    stat("Tension", values.hvVolt, "V")
                    Divider().frame(height: 30)
                    stat((values.hvAmp ?? 0) < -0.5 ? "Recharge" : "Courant", values.hvAmp.map(abs), "A",
                         color: (values.hvAmp ?? 0) < -0.5 ? .green : .primary)
                    Divider().frame(height: 30)
                    stat("Temp.", values.hvTemp, "°C", color: (values.hvTemp ?? 0) >= 45 ? .orange : .primary)
                }
            }
        }
    }

    private var socColor: Color {
        guard let s = values.soc else { return .secondary }
        return s < 30 ? .red : s < 40 ? .orange : .green
    }

    private func stat(_ label: String, _ v: Double?, _ unit: String, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            BigValue(value: v, unit: unit, size: 22, weight: .regular, color: color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var metrics: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
            MetricTile(label: "Essence", symbol: "fuelpump.fill", value: values.fuel, unit: "%",
                       color: (values.fuel ?? 100) < 12 ? .red : (values.fuel ?? 100) < 25 ? .orange : .primary)
            MetricTile(label: "Conso. inst.", symbol: "drop.fill", value: values.fuelRate, unit: "L/h", digits: 1,
                       color: (values.fuelRate ?? 0) > 0 ? .orange : .green)
            MetricTile(label: "Moteur", symbol: "thermometer.medium", value: values.coolant, unit: "°C",
                       color: (values.coolant ?? 0) >= 100 ? .orange : .primary)
            MetricTile(label: "Pédale", symbol: "pedal.accelerator.fill", value: values.pedal, unit: "%")
            MetricTile(label: "Extérieur", symbol: "thermometer.sun.fill", value: values.ambient, unit: "°C")
            MetricTile(label: "Batterie 12 V", symbol: "minus.plus.batteryblock", value: values.volts12, unit: "V", digits: 1,
                       color: (values.volts12 ?? 13) < 12.2 ? .orange : .primary)
        }
    }
}
