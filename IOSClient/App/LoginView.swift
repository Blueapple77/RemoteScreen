import SwiftUI
import RSCore

struct LoginView: View {
    @ObservedObject var model: AppModel
    @State private var manualIP = ""
    @State private var manualName = ""
    @State private var showManual = false

    var body: some View {
        NavigationStack {
            List {
                if !model.discovered.isEmpty {
                    Section("Nalezené počítače") {
                        ForEach(model.discovered, id: \.id) { d in
                            row(name: d.name, subtitle: "\(d.ip) · \(d.platform == "windows" ? "Windows" : "macOS")",
                                host: d.ip, autoName: d.name, fingerprint: d.fingerprint)
                        }
                    }
                }
                Section("Uložené počítače") {
                    if model.savedHosts.isEmpty {
                        Text("Zatím žádné – připoj se poprvé nebo zadej IP ručně.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.savedHosts) { h in
                        row(name: h.name, subtitle: h.host + (h.fingerprint == nil ? "" : " · uložený otisk"),
                            host: h.host, autoName: h.name,
                            fingerprint: h.fingerprint)
                            .swipeActions {
                                Button("Zapomenout", role: .destructive) { model.forget(h) }
                                Button("Nový otisk") { model.resetFingerprint(h) }
                                    .tint(.orange)
                            }
                    }
                }
                Section {
                    Button {
                        showManual.toggle()
                    } label: {
                        Label("Přidat pomocí IP adresy", systemImage: "plus.circle")
                    }
                    if showManual {
                        TextField("IP adresa Macu", text: $manualIP)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                        TextField("Jméno (nepovinné)", text: $manualName)
                    }
                } header: {
                    Text("Ručně")
                }
            }
            .navigationTitle("RemoteScreen")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        model.discover()
                    } label: {
                        if model.busy && model.discovered.isEmpty {
                            ProgressView()
                        } else {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                        }
                    }
                    .disabled(model.busy)
                }
            }
            .refreshable { model.discover() }
            .onAppear { if model.discovered.isEmpty { model.discover() } }
            .sheet(item: $model.connectError) { err in
                VStack(alignment: .leading, spacing: 16) {
                    Text("Připojení se nezdařilo").font(.headline)
                    Text(err.message)
                        .foregroundStyle(.secondary)
                    Button("Zavřít", action: { model.connectError = nil })
                        .frame(maxWidth: .infinity)
                }
                .padding()
                .presentationDetents([.medium])
            }
        }
    }

    @ViewBuilder
    private func row(name: String, subtitle: String, host: String, autoName: String, fingerprint: String?) -> some View {
        NavigationLink {
            ConnectDetailView(model: model, host: host, name: name, savedFingerprint: fingerprint)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.body.weight(.medium))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct ConnectDetailView: View {
    @ObservedObject var model: AppModel
    let host: String
    let name: String
    let savedFingerprint: String?
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var remember = true

    var body: some View {
        List {
            Section {
                LabeledContent("Počítač", value: name)
                LabeledContent("Adresa", value: host)
                if let fp = savedFingerprint {
                    LabeledContent("Otisk", value: String(fp.prefix(17)) + "…")
                }
            }
            Section("Heslo (nastavené na Macu)") {
                SecureField("Heslo", text: $password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Toggle("Uložit heslo do Keychainu", isOn: $remember)
            }
            Section {
                Button {
                    if remember { Keychain.set(password, account: host) }
                    // host může být „ip“ nebo „ip:port“
                    var h = host, port = RSProtocolInfo.defaultPort
                    if let r = host.lastIndex(of: ":"), host.index(after: r) < host.endIndex,
                       let n = UInt16(host[host.index(after: r)...]), !host.contains("]") {
                        h = String(host[..<r]); port = n
                    }
                    model.connect(host: h, port: port, name: name,
                                  password: password, expectedFingerprint: savedFingerprint)
                } label: {
                    if model.busy {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Text("Připojit").frame(maxWidth: .infinity)
                    }
                }
                .disabled(model.busy || password.isEmpty)
            }
        }
        .navigationTitle("Připojit")
        .onAppear {
            let saved = model.password(for: host)
            if !saved.isEmpty { password = saved }
        }
        .onChange(of: model.isConnected) { connected in
            if connected { dismiss() }
        }
        .alert("Chyba", isPresented: Binding(
            get: { model.connectError != nil }, set: { if !$0 { model.connectError = nil } })) {
            Button("OK", action: { model.connectError = nil })
        } message: {
            Text(model.connectError?.message ?? "")
        }
        .alert("Ověření počítače", isPresented: Binding(
            get: { model.pendingFingerprint != nil },
            set: { if !$0 { model.confirmFingerprint(allow: false, password: "") } }
        )) {
            Button("Připojit a důvěřovat", role: .destructive) {
                model.confirmFingerprint(allow: true, password: password)
            }
            Button("Zrušit", role: .cancel) {
                model.confirmFingerprint(allow: false, password: "")
            }
        } message: {
            if let p = model.pendingFingerprint {
                Text("""
                První připojení k \(p.host).
                Otisk certifikátu serveru:
                \(p.fingerprint)
                Ověř si ho v menu ikony RemoteScreen na Macu. Až bude souhlasit, potvrď důvěru – teprve pak se pošle heslo.
                """)
            }
        }
    }
}
