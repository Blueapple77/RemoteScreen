import SwiftUI
import RSCore

@main
struct RemoteScreenApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            Group {
                if let session = model.session {
                    RemoteScreenView(model: model, session: session)
                } else {
                    LoginView(model: model)
                }
            }
            .preferredColorScheme(.dark)
            .tint(.orange)
        }
    }
}

struct SavedHost: Codable, Identifiable, Hashable {
    var id: String { host }
    var host: String
    var name: String
    var fingerprint: String?
    var platform: String?
}

@MainActor
final class AppModel: ObservableObject {
    @Published var discovered: [DiscoveredHost] = []
    @Published var savedHosts: [SavedHost] = []
    @Published var session: RemoteSession?
    @Published var isConnected = false
    @Published var sessionInfo: AuthResultDTO?
    @Published var busy = false
    @Published var errorMessage: String?
    /// Fingerprint prvního připojení čekající na potvrzení uživatele (TOFU).
    @Published var pendingFingerprint: (host: String, port: UInt16, fingerprint: String)?
    @Published var connectError: ConnectError?

    struct ConnectError: Identifiable {
        let id = UUID()
        let message: String
    }

    private let hostsKey = "savedHosts"

    init() {
        if let data = UserDefaults.standard.data(forKey: hostsKey),
           let hosts = try? JSONDecoder().decode([SavedHost].self, from: data) {
            savedHosts = hosts
        }
        #if DEBUG
        // testovací auto-připojení z launch argumentů (simulátor): -AutoConnectHost 127.0.0.1 -AutoConnectPort … -AutoConnectPassword …
        if let h = UserDefaults.standard.string(forKey: "AutoConnectHost") {
            let rawPort = UInt16(truncatingIfNeeded: UserDefaults.standard.integer(forKey: "AutoConnectPort"))
            let port = rawPort > 0 ? rawPort : RSProtocolInfo.defaultPort
            let pw = UserDefaults.standard.string(forKey: "AutoConnectPassword") ?? ""
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(4))   // až doběhne úvodní hledání (busy)
                self?.busy = false
                self?.connect(host: h, port: port, name: "TestMac", password: pw, expectedFingerprint: nil)
            }
        }
        #endif
    }

    private func persistHosts() {
        if let data = try? JSONEncoder().encode(savedHosts) {
            UserDefaults.standard.set(data, forKey: hostsKey)
        }
    }

    func discover() {
        guard !busy else { return }
        busy = true
        Task.detached(priority: .userInitiated) {
            let hosts = rsDiscover(timeout: 2.5)
            await MainActor.run { [weak self] in
                self?.discovered = hosts
                self?.busy = false
            }
        }
    }

    func password(for host: String) -> String {
        Keychain.get(account: host) ?? ""
    }

    func forget(_ host: SavedHost) {
        savedHosts.removeAll { $0.id == host.id }
        Keychain.delete(account: host.id)
        persistHosts()
    }

    /// Připojení: TLS → ověření/uložení otisku (TOFU) → teprve pak heslo.
    func connect(host: String, port: UInt16, name: String, password: String, expectedFingerprint: String?) {
        guard !busy, session == nil else { return }
        busy = true
        Task {
            do {
                let pending = try await rsTLSConnect(host: host, port: port, expectedFingerprint: expectedFingerprint)
                let fp = pending.peerFingerprint
                #if DEBUG
                let skipTofu = UserDefaults.standard.bool(forKey: "AutoConnectSkipTofu")
                #else
                let skipTofu = false
                #endif
                if expectedFingerprint == nil && !skipTofu {
                    // první setkání – nechat uživatele ověřit otisk, než pošleme heslo
                    await MainActor.run { [weak self] in
                        self?.pendingFingerprint = (host, port, fp)
                        self?.busy = false
                    }
                    // uložíme si pending pro potvrzení
                    self.pendingAuth = pending
                    self.pendingDetails = (host, port, name)
                    return
                }
                await self.authenticate(pending, password: password, host: host, port: port, name: name, fingerprint: fp)
            } catch let e as RSError {
                await MainActor.run { [weak self] in
                    self?.busy = false
                    self?.connectError = ConnectError(message: Self.describe(e))
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.busy = false
                    self?.connectError = ConnectError(message: error.localizedDescription)
                }
            }
        }
    }

    private var pendingAuth: PendingConnection?
    private var pendingDetails: (host: String, port: UInt16, name: String)?

    func confirmFingerprint(allow: Bool, password: String) {
        guard allow, let pending = pendingAuth, let d = pendingDetails else {
            pendingAuth?.abort()
            pendingAuth = nil
            pendingFingerprint = nil
            return
        }
        let host = d.host, port = d.port, name = d.name
        let fp = pendingFingerprint?.fingerprint
        pendingFingerprint = nil
        busy = true
        Task {
            // uložit otisk + zařízení, heslo do Keychainu
            var saved = savedHosts.first(where: { $0.host == host })
                ?? SavedHost(host: host, name: name.isEmpty ? host : name, fingerprint: fp)
            saved.fingerprint = fp
            if !savedHosts.contains(where: { $0.id == host }) { savedHosts.append(saved) } else {
                savedHosts[savedHosts.firstIndex(where: { $0.id == host })!] = saved
            }
            persistHosts()
            if !password.isEmpty { Keychain.set(password, account: host) }
            await authenticate(pending, password: password, host: host, port: port, name: name, fingerprint: fp ?? "")
        }
    }

    private func authenticate(_ pending: PendingConnection, password: String, host: String, port: UInt16, name: String, fingerprint: String) async {
        do {
            let s = try await pending.authenticate(password: password, clientName: UIDevice.current.name)
            session = s
            isConnected = true
            sessionInfo = s.auth
            busy = false
            // upravit záznam, pokud jsme ho ještě neměli
            if !savedHosts.contains(where: { $0.id == host }) {
                savedHosts.append(SavedHost(host: host, name: name.isEmpty ? host : name,
                                            fingerprint: fingerprint, platform: s.auth.platform))
                persistHosts()
            }
            if !password.isEmpty { Keychain.set(password, account: host) }
        } catch let e as RSError {
            busy = false
            connectError = ConnectError(message: Self.describe(e))
        } catch {
            busy = false
            connectError = ConnectError(message: error.localizedDescription)
        }
    }

    static func describe(_ e: RSError) -> String {
        switch e {
        case .wrongFingerprint(let exp, let got):
            return """
            POZOR: Certifikát serveru se změnil!
            Uložený otisk:  \(exp.prefix(23))…
            Nyní dostáváme: \(got.prefix(23))…
            Může jít o aktualizaci serveru (tím se certifikát mění) nebo o útok uprostřed. Ověř otisk v menu ikony RemoteScreen na Macu.
            """
        case .authFailed:
            return "Špatné heslo."
        case .timeout:
            return "Server neodpovídá (timeout). Jste ve stejné Wi-Fi?"
        default:
            return e.errorDescription ?? "Chyba spojení."
        }
    }

    func disconnect() {
        Task { [weak self] in
            guard let s = self?.session else { return }
            s.disconnect()
            await MainActor.run { [weak self] in
                self?.session = nil
                self?.isConnected = false
                self?.sessionInfo = nil
            }
        }
    }

    /// Smaže uložený otisk, aby se při dalším připojení ptal znovu (po aktualizaci serveru).
    func resetFingerprint(_ host: SavedHost) {
        if let i = savedHosts.firstIndex(where: { $0.id == host.id }) {
            savedHosts[i].fingerprint = nil
            persistHosts()
        }
    }
}
