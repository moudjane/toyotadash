import SwiftUI

/// Full-screen landscape cockpit, shown when the phone is turned sideways while connected:
///   speed + power   |   battery + flow
///   ───────── metrics + energy chart ─────────
struct CockpitView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let v = model.values ?? DashValues()
        ZStack {
            DriveBackground(state: v.state)
            GlassEffectContainer(spacing: 12) {
                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        GlassCard(tint: v.state.color) {
                            VStack(alignment: .leading, spacing: 10) {
                                Label(v.state.label, systemImage: v.state.symbol)
                                    .font(.subheadline.weight(.semibold)).textCase(.uppercase)
                                    .foregroundStyle(v.state.color)
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(v.speed.map(Fmt.int) ?? "—")
                                        .font(.system(size: 120, weight: .thin, design: .rounded))
                                        .monospacedDigit()
                                        .contentTransition(.numericText(value: v.speed ?? 0))
                                        .animation(.snappy(duration: 0.15), value: v.speed)
                                        .minimumScaleFactor(0.5)
                                    Text("km/h").font(.title3.weight(.medium)).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                PowerMeter(kw: v.kw)
                            }
                        }
                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(alignment: .firstTextBaseline) {
                                    CardLabel(text: "Batterie", symbol: "minus.plus.batteryblock.fill")
                                    Spacer()
                                    BigValue(value: v.soc, unit: "%", size: 44)
                                }
                                BlockStrip(blocks: v.blocks).frame(height: 22)
                                Spacer(minLength: 0)
                                FlowView(flows: v.flows)
                            }
                        }
                    }
                    HStack(spacing: 12) {
                        compact("Moteur", "thermometer.medium", v.coolant, "°C")
                        compact("Essence", "fuelpump.fill", v.fuel, "%")
                        compact("Pédale", "pedal.accelerator.fill", v.pedal, "%")
                        compact("Courant", "bolt.fill", v.hvAmp, "A")
                        GlassCard(padding: 12) {
                            EnergyChart(history: model.kwHistory).frame(height: 44)
                        }
                        .frame(maxWidth: .infinity)
                        .layoutPriority(1)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
    }

    private func compact(_ label: String, _ symbol: String, _ value: Double?, _ unit: String) -> some View {
        GlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 4) {
                CardLabel(text: label, symbol: symbol)
                BigValue(value: value, unit: unit, size: 24, weight: .regular)
            }
        }
        .frame(maxWidth: 150)
    }
}
