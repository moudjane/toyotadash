import SwiftUI

/// French number / duration formatting used across the app.
enum Fmt {
    static let fr = Locale(identifier: "fr_FR")

    static func dec(_ v: Double?, _ digits: Int = 1) -> String {
        guard let v else { return "—" }
        return v.formatted(.number.precision(.fractionLength(digits)).locale(fr))
    }

    static func int(_ v: Double?) -> String {
        guard let v else { return "—" }
        return Int(v.rounded()).formatted(.number.locale(fr))
    }

    /// 3,4 km under 100 km, then whole kilometres.
    static func km(_ v: Double) -> String { v < 100 ? dec(v) : int(v) }

    /// "45 s", "12 min", "1 h 05".
    static func duration(_ seconds: Double) -> String {
        let m = Int((seconds / 60).rounded())
        if seconds < 60 { return "\(Int(seconds.rounded())) s" }
        if m < 60 { return "\(m) min" }
        return "\(m / 60) h " + String(format: "%02d", m % 60)
    }

    static func time(_ d: Date) -> String { d.formatted(.dateTime.hour().minute().locale(fr)) }
    static func shortDate(_ d: Date) -> String { d.formatted(.dateTime.day().month(.abbreviated).locale(fr)) }

    static func dayTitle(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Aujourd'hui" }
        if cal.isDateInYesterday(d) { return "Hier" }
        return d.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(fr)).capitalized(with: fr)
    }
}

extension HybridState {
    var color: Color {
        switch self {
        case .ev, .regen: .green
        case .hybrid: .orange
        case .ready: .secondary
        }
    }

    var symbol: String {
        switch self {
        case .ev: "leaf.fill"
        case .hybrid: "engine.combustion.fill"
        case .regen: "arrow.triangle.2.circlepath"
        case .ready: "bolt.car.fill"
        }
    }
}
