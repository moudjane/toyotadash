import Charts
import SwiftUI

// Building blocks of the dashboard, shared by the portrait and the landscape layouts.

/// Liquid Glass card.
struct GlassCard<Content: View>: View {
    var padding: CGFloat = 18
    var tint: Color?
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular.tint(tint?.opacity(0.18)), in: .rect(cornerRadius: 28))
    }
}

/// Small caps label over a value.
struct CardLabel: View {
    let text: String
    var symbol: String?
    var body: some View {
        Label {
            Text(text)
        } icon: {
            if let symbol { Image(systemName: symbol) }
        }
        .font(.caption.weight(.semibold))
        .textCase(.uppercase)
        .foregroundStyle(.secondary)
        .labelStyle(.titleAndIcon)
    }
}

/// Big rounded number with its unit.
struct BigValue: View {
    let value: Double?
    let unit: String
    var digits = 0
    var size: CGFloat = 44
    var weight: Font.Weight = .light
    var color: Color = .primary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value.map { digits == 0 ? Fmt.int($0) : Fmt.dec($0, digits) } ?? "—")
                .font(.system(size: size, weight: weight, design: .rounded))
                .monospacedDigit() // no rolling digits: values change several times a second, they must stay sharp
                .foregroundStyle(value == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(color))
            Text(unit)
                .font(.system(size: max(size * 0.32, 13), weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
        }
    }
}

/// Background of the dashboard: a slow mesh gradient tinted by what the powertrain does,
/// so the glass has something to refract.
struct DriveBackground: View {
    let state: HybridState?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let tint: Color = switch state {
        case .ev?, .regen?: .green
        case .hybrid?: .orange
        default: .teal
        }
        let base: Color = scheme == .dark ? .black : Color(.systemGroupedBackground)
        TimelineView(.animation(minimumInterval: 1 / 15)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let w = Float(sin(t / 4) * 0.12)
            MeshGradient(
                width: 3, height: 3,
                points: [[0, 0], [0.5, 0], [1, 0],
                         [0, 0.5], [0.5 + w, 0.45 - w], [1, 0.5],
                         [0, 1], [0.5, 1], [1, 1]],
                colors: [tint.opacity(0.55), base, tint.opacity(0.25),
                         base, tint.opacity(0.18), base,
                         tint.opacity(0.2), base, tint.opacity(0.45)]
            )
        }
        .background(base)
        .animation(.easeInOut(duration: 1.2), value: state)
        .ignoresSafeArea()
    }
}

/// Power meter: zero at 30 %, drawn power to the right (primary), recovered to the left (green).
struct PowerMeter: View {
    let kw: Double?
    var maxPower = 25.0
    var maxRegen = 15.0

    var body: some View {
        let k = kw ?? 0
        let regen = k < -0.1
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                CardLabel(text: regen ? "Recharge" : "Puissance", symbol: regen ? "arrow.down.circle.fill" : "bolt.fill")
                    .foregroundStyle(regen ? .green : .secondary)
                Spacer()
                BigValue(value: kw.map { abs($0) }, unit: "kW", digits: 1, size: 24, weight: .regular,
                         color: regen ? .green : .primary)
            }
            GeometryReader { geo in
                let w = geo.size.width
                let zero = w * 0.3
                let fill = k >= 0 ? min(k / maxPower, 1) * (w - zero) : min(-k / maxRegen, 1) * zero
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(regen ? AnyShapeStyle(.green) : AnyShapeStyle(.primary))
                        .frame(width: max(fill, 0))
                        .offset(x: k >= 0 ? zero : zero - fill)
                    Rectangle().fill(.secondary).frame(width: 2).offset(x: zero - 1)
                }
                .animation(.spring(duration: 0.4), value: k)
            }
            .frame(height: 10)
        }
    }
}

/// The 10 NiMH blocks: bar height = block voltage between the weakest and the strongest.
struct BlockStrip: View {
    let blocks: [Double?]

    var body: some View {
        let known = blocks.compactMap { $0 }
        let lo = known.min() ?? 0
        let hi = known.max() ?? 0
        HStack(alignment: .bottom, spacing: 5) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, v in
                let f = v.map { hi - lo < 0.001 ? 0.6 : 0.35 + 0.65 * ($0 - lo) / (hi - lo) } ?? 0.6
                let weak = v != nil && v == lo && hi - lo > 0.06
                RoundedRectangle(cornerRadius: 3)
                    .fill(v == nil ? AnyShapeStyle(.quaternary) : weak ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .scaleEffect(y: f, anchor: .bottom)
            }
        }
        .animation(.smooth, value: blocks.map { $0 ?? 0 })
    }
}

/// Energy flow: a sentence, then engine — wheels — battery with chevrons running the way the
/// energy goes. Orange = petrol, primary = electric drive, green = into the battery.
struct FlowView: View {
    let flows: EnergyFlows

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardLabel(text: "Flux d'énergie", symbol: "arrow.left.arrow.right")
            Text(flows.sentence)
                .font(.subheadline.weight(.medium))
                .contentTransition(.opacity)
                .animation(.smooth, value: flows)
            HStack(spacing: 0) {
                node("engine.combustion.fill", "Moteur", on: flows.engineToWheels || flows.engineToBattery, color: .orange)
                ZStack {
                    if flows.engineToWheels { Chevrons(color: .orange, forward: true) }
                }
                .frame(maxWidth: .infinity)
                node("car.side.fill", "Roues", on: flows.engineToWheels || flows.batteryToWheels || flows.wheelsToBattery, color: .primary)
                ZStack {
                    if flows.batteryToWheels { Chevrons(color: .primary, forward: false) }
                    else if flows.wheelsToBattery || flows.engineToBattery { Chevrons(color: .green, forward: true) }
                }
                .frame(maxWidth: .infinity)
                node("minus.plus.batteryblock.fill", "Batterie",
                     on: flows.batteryToWheels || flows.wheelsToBattery || flows.engineToBattery,
                     color: flows.wheelsToBattery || flows.engineToBattery ? .green : .primary)
            }
        }
    }

    private func node(_ symbol: String, _ label: String, on: Bool, color: Color) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(on ? AnyShapeStyle(color) : AnyShapeStyle(.tertiary))
                .frame(width: 46, height: 46)
                .glassEffect(.regular.tint(on ? color.opacity(0.25) : nil), in: .circle)
                .symbolEffect(.bounce, value: on)
            Text(label).font(.caption2.weight(.medium)).foregroundStyle(on ? .primary : .tertiary)
        }
    }
}

/// Three chevrons lighting up in turn, in the direction of the flow.
private struct Chevrons: View {
    let color: Color
    let forward: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20)) { ctx in
            let phase = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
            HStack(spacing: 2) {
                ForEach(0..<3) { i in
                    let k = Double(forward ? i : 2 - i) / 3
                    let d = abs(phase - k)
                    Image(systemName: forward ? "chevron.forward" : "chevron.backward")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(color.opacity(0.25 + 0.75 * max(0, 1 - d * 3)))
                }
            }
        }
        .padding(.bottom, 18)
    }
}

/// Battery power over the last minute: bars up (drawn) / down (recovered).
struct EnergyChart: View {
    let history: [Double]

    var body: some View {
        Chart(Array(history.enumerated()), id: \.offset) { i, kw in
            BarMark(x: .value("t", i), y: .value("kW", kw), width: .ratio(0.6))
                .foregroundStyle(kw < 0 ? Color.green : Color.secondary)
        }
        .chartXScale(domain: 0...AppModel.historySize)
        .chartYScale(domain: -15...20)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(values: [0]) { _ in AxisGridLine().foregroundStyle(.quaternary) }
        }
    }
}

/// One small value tile of the metrics grid.
struct MetricTile: View {
    let label: String
    let symbol: String
    let value: Double?
    let unit: String
    var digits = 0
    var color: Color = .primary

    var body: some View {
        GlassCard(padding: 14) {
            VStack(alignment: .leading, spacing: 6) {
                CardLabel(text: label, symbol: symbol)
                BigValue(value: value, unit: unit, digits: digits, size: 26, weight: .regular, color: color)
            }
        }
    }
}
