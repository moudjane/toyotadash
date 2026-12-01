import SwiftUI

/// Shown while no dongle is connected: one-tap reconnect, scan results, demo mode.
struct ConnectView: View {
    @Environment(AppModel.self) private var model
    @State private var autoConnectDone = false

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                header
                actions
                if let error = model.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
                dongleList
            }
            .padding()
        }
        .task {
            guard !autoConnectDone else { return }
            autoConnectDone = true
            model.autoConnect()
            if model.lastDongle == nil { model.scan() }
        }
    }

    private var connectingStep: String? {
        if case let .connecting(step) = model.phase { return step }
        return nil
    }

    private var header: some View {
        VStack(spacing: 14) {
            Image(systemName: "bolt.car.fill")
                .font(.system(size: 54))
                .foregroundStyle(.green)
                .symbolEffect(.pulse, isActive: connectingStep != nil)
                .frame(width: 110, height: 110)
                .glassEffect(.regular.tint(.green.opacity(0.15)), in: .circle)
            Text(connectingStep != nil ? "Connexion…" : "Prêt à partir")
                .font(.largeTitle.weight(.semibold))
                .contentTransition(.opacity)
            Text(connectingStep ?? "Branche le dongle OBD2, mets la voiture en READY, puis connecte-toi.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if connectingStep != nil { ProgressView().padding(.top, 4) }
        }
        .padding(.top, 12)
        .animation(.smooth, value: connectingStep)
    }

    private var actions: some View {
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 12) {
                if let last = model.lastDongle {
                    Button {
                        model.connect(id: last.id, name: last.name)
                    } label: {
                        Label("Reconnecter \(last.name)", systemImage: "antenna.radiowaves.left.and.right")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.green)
                    .disabled(connectingStep != nil)
                }
                HStack(spacing: 12) {
                    Button {
                        model.scan()
                    } label: {
                        Label(model.isScanning ? "Recherche…" : "Rechercher", systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.glass)
                    .disabled(model.isScanning || connectingStep != nil)
                    Button {
                        model.toggleDemo()
                    } label: {
                        Label("Mode démo", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.glass)
                    .disabled(connectingStep != nil)
                }
            }
        }
    }

    @ViewBuilder private var dongleList: some View {
        if !model.dongles.isEmpty || model.isScanning {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Dongles à proximité").font(.headline)
                    Spacer()
                    if model.isScanning { ProgressView() }
                }
                .padding(.horizontal, 4)
                ForEach(model.dongles) { d in
                    Button {
                        model.connect(id: d.id, name: d.name)
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: d.looksLikeOBD ? "car.side.fill" : "dot.radiowaves.left.and.right")
                                .foregroundStyle(d.looksLikeOBD ? .green : .secondary)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(d.name).font(.body.weight(d.looksLikeOBD ? .semibold : .regular))
                                Text(d.id == model.lastDongle?.id ? "Dernier utilisé" : d.looksLikeOBD ? "Dongle OBD" : "Bluetooth LE")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "cellularbars", variableValue: Double(d.bars) / 4)
                                .foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 20))
                    .disabled(connectingStep != nil)
                }
            }
        } else if !model.isScanning, model.lastDongle == nil {
            ContentUnavailableView("Aucun dongle trouvé", systemImage: "antenna.radiowaves.left.and.right.slash",
                                   description: Text("Voiture allumée ? Dongle bien branché ? Ferme Car Scanner : un ELM327 n'accepte qu'une connexion."))
        }
    }
}
