import SwiftData
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.modelContext) private var context
    @Query private var trips: [Trip]
    @State private var confirmWipe = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Dongle OBD2") {
                    LabeledContent("État") {
                        switch model.phase {
                        case .idle: Text("Non connecté")
                        case .connecting: Text("Connexion…")
                        case .live: Text("Connecté").foregroundStyle(.green)
                        case .demo: Text("Démo").foregroundStyle(.orange)
                        }
                    }
                    if let last = model.lastDongle {
                        LabeledContent("Dernier dongle", value: last.name)
                    }
                    if let hz = model.refreshHz, model.isConnected {
                        LabeledContent("Rafraîchissement", value: "\(Fmt.dec(hz)) Hz")
                    }
                    if model.isConnected {
                        NavigationLink("Données brutes") { RawDataList() }
                        Button("Déconnecter", role: .destructive) { model.disconnect() }
                    } else if model.lastDongle != nil {
                        Button("Oublier ce dongle", role: .destructive) { model.forgetDongle() }
                    }
                }

                Section {
                    Toggle("Mode démo", isOn: Binding(get: { model.phase == .demo }, set: { _ in model.toggleDemo() }))
                        .disabled(model.phase == .live)
                } footer: {
                    Text("Une conduite simulée, pour voir le tableau de bord sans voiture. Elle n'est pas enregistrée dans les trajets.")
                }

                Section("Véhicule") {
                    LabeledContent("Modèle", value: "Yaris III Hybride 100h")
                    LabeledContent("Réservoir", value: "\(Fmt.int(ToyotaPIDs.tankLitres)) L")
                    LabeledContent("Batterie hybride", value: "NiMH, 10 blocs")
                }

                Section {
                    LabeledContent("Trajets enregistrés", value: "\(trips.count)")
                    Button("Supprimer tous les trajets", role: .destructive) { confirmWipe = true }
                        .disabled(trips.isEmpty)
                } header: {
                    Text("Trajets")
                } footer: {
                    Text("Chaque trajet s'enregistre de la connexion du dongle à sa déconnexion. Les trajets de moins de 200 m et de moins de 5 min ne sont pas gardés.")
                }

                Section("À propos") {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
                    Text("ToyotaDash n'est pas affilié à Toyota. Les données viennent d'un dongle ELM327 Bluetooth LE.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Réglages")
            .confirmationDialog("Supprimer les \(trips.count) trajets ?", isPresented: $confirmWipe, titleVisibility: .visible) {
                Button("Tout supprimer", role: .destructive) {
                    try? context.delete(model: Trip.self)
                    try? context.save()
                }
            }
        }
    }
}

/// Raw PID values (standard + Toyota) with their raw answer, for checking formulas.
struct RawDataList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section("Standard (mode 01)") { ForEach(model.standardReadings) { row($0) } }
            Section("Toyota (mode 21)") { ForEach(model.toyotaReadings, id: \.name) { row($0) } }
        }
        .navigationTitle("Données brutes")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ r: PidReading) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(r.name)
                Spacer()
                Text(r.value.map { "\(Fmt.dec($0)) \(r.unit)" } ?? "—")
                    .monospacedDigit()
                    .foregroundStyle(r.value == nil ? .secondary : .primary)
            }
            Text("\(r.id)  ·  \(r.raw.replacingOccurrences(of: "\n", with: " "))")
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }
}

/// Sheet version of the raw data, opened from the dashboard toolbar.
struct RawDataView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            RawDataList()
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Fermer", systemImage: "xmark") { dismiss() }
                    }
                }
        }
    }
}
