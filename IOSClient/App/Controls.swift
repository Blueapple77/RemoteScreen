import SwiftUI
import RSCore

/// macOS virtual key codes
enum KVK {
    static let returnKey: UInt16 = 0x24
    static let tab: UInt16 = 0x30
    static let space: UInt16 = 0x31
    static let delete: UInt16 = 0x33
    static let escape: UInt16 = 0x35
    static let command: UInt16 = 0x37
    static let shift: UInt16 = 0x38
    static let option: UInt16 = 0x3A
    static let control: UInt16 = 0x3B
    static let left: UInt16 = 0x7B
    static let right: UInt16 = 0x7C
    static let down: UInt16 = 0x7D
    static let up: UInt16 = 0x7E
    static let home: UInt16 = 0x73
    static let end: UInt16 = 0x77
}

/// Řádek s textovým vstupem a speciálními klávesami.
struct KeyboardBar: View {
    @ObservedObject var engine: ScreenEngine
    @State private var text = ""
    @State private var heldMods: Set<UInt16> = []
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                modButton("⌘", KVK.command)
                modButton("⌥", KVK.option)
                modButton("⌃", KVK.control)
                modButton("⇧", KVK.shift)
                Divider().frame(height: 24)
                keyButton("esc") { tap(KVK.escape) }
                keyButton("⇤tab") { tap(KVK.tab) }
                keyButton("⌫") { tap(KVK.delete) }
                keyButton("↩") { tap(KVK.returnKey) }
            }
            HStack(spacing: 6) {
                keyButton("◀") { tap(KVK.left) }
                keyButton("▲") { tap(KVK.up) }
                keyButton("▼") { tap(KVK.down) }
                keyButton("▶") { tap(KVK.right) }
                keyButton("home") { tap(KVK.home) }
                keyButton("end") { tap(KVK.end) }
                Spacer(minLength: 4)
                TextField("Text na Mac…", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .frame(minWidth: 120)
                    .onSubmit(sendText)
                Button("Odeslat", action: sendText)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .onAppear { focused = true }
    }

    private func sendText() {
        guard !text.isEmpty else { return }
        engine.session.type(text)
        text = ""
    }

    private func tap(_ code: UInt16) {
        engine.session.key(code, down: true)
        engine.session.key(code, down: false)
    }

    private func keyButton(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(.body, design: .monospaced))
                .frame(minWidth: 34, minHeight: 30)
                .background(Color(white: 0.22))
                .cornerRadius(6)
        }
        .buttonStyle(.plain)
    }

    /// přepínací modifikátor: zapnutý = držený down
    private func modButton(_ label: String, _ code: UInt16) -> some View {
        let active = heldMods.contains(code)
        return Button {
            if active {
                engine.session.key(code, down: false)
                heldMods.remove(code)
            } else {
                engine.session.key(code, down: true)
                heldMods.insert(code)
            }
        } label: {
            Text(label)
                .font(.system(.title3, design: .monospaced))
                .frame(minWidth: 34, minHeight: 30)
                .background(active ? Color.orange : Color(white: 0.22))
                .foregroundStyle(active ? .black : .white)
                .cornerRadius(6)
        }
        .buttonStyle(.plain)
    }
}

/// Spodní lišta ovládání.
struct Toolbar: View {
    @ObservedObject var engine: ScreenEngine
    var onDisconnect: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Button {
                engine.showKeyboard.toggle()
            } label: {
                Image(systemName: "keyboard")
            }
            .foregroundStyle(engine.showKeyboard ? Color.orange : .white)

            Menu {
                Button("Trackpad (relativní)") { engine.directTouch = false }
                Button("Přímý dotek") { engine.directTouch = true }
                Divider()
                Button(engine.dragMode ? "✓ Režim tažení" : "Režim tažení") { engine.dragMode.toggle() }
                Button(engine.showCursor ? "✓ Skrýt kurzor" : "Zobrazit kurzor") { engine.showCursor.toggle() }
            } label: {
                Image(systemName: "hand.draw")
            }

            Menu {
                Picker("Kvalita", selection: $engine.quality) {
                    Text("Nízká (40)").tag(40)
                    Text("Střední (70)").tag(70)
                    Text("Vysoká (90)").tag(90)
                }
                Picker("FPS", selection: $engine.fps) {
                    Text("10 fps").tag(10)
                    Text("15 fps").tag(15)
                    Text("24 fps").tag(24)
                    Text("30 fps").tag(30)
                }
                Picker("Rozlišení", selection: $engine.maxWidthMode) {
                    Text("960 px").tag(0)
                    Text("1280 px").tag(1)
                    Text("1920 px").tag(2)
                    Text("Plné").tag(3)
                }
                if engine.displays.count > 1 {
                    Picker("Monitor", selection: $engine.displayIndex) {
                        ForEach(engine.displays, id: \.index) { d in
                            Text("Monitor \(d.index + 1)").tag(d.index)
                        }
                    }
                }
                Divider()
                Toggle("Sdílet schránku automaticky", isOn: $engine.clipboardAuto)
            } label: {
                Image(systemName: "slider.horizontal.3")
            }

            Menu {
                Button("Mac → iPhone") { engine.pullClipboardFromMac() }
                Button("iPhone → Mac") { engine.sendClipboardFromPhone() }
            } label: {
                Image(systemName: "doc.on.clipboard")
            }

            Menu {
                Button("Přehrát / pauza") { engine.action("media_playpause") }
                Button("Další stopa") { engine.action("media_next") }
                Divider()
                Button("Hlasitost +") { engine.action("volume_up") }
                Button("Hlasitost −") { engine.action("volume_down") }
                Button("Ztlumit") { engine.action("volume_mute") }
                Divider()
                Button("Mission Control") { engine.action("mission_control") }
                Button("Zamknout") { engine.action("lock") }
                Button("Zhasnout displej") { engine.action("display_sleep") }
            } label: {
                Image(systemName: "light.switch.on")
            }

            Spacer()

            Button(role: .destructive, action: onDisconnect) {
                Image(systemName: "power")
                    .foregroundStyle(.red)
            }
        }
        .font(.system(.title3))
        .labelStyle(.iconOnly)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .overlay(alignment: .top) {
            if let toast = engine.toast {
                Text(toast)
                    .font(.caption)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                    .offset(y: -28)
            }
        }
    }
}

/// Stav nahoře: název stroje, fps, odezva.
struct StatusBar: View {
    @ObservedObject var engine: ScreenEngine

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.caption2)
            Text(engine.session.auth.hostName ?? engine.session.host)
                .font(.caption.weight(.medium))
            Text("·")
            Text("\(engine.fpsValue) fps")
                .font(.caption.monospacedDigit())
            if let ms = engine.latencyMs {
                Text("·")
                Text("\(ms) ms")
                    .font(.caption.monospacedDigit())
            }
        }
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 10).padding(.vertical, 3)
        .background(.black.opacity(0.45), in: Capsule())
    }
}
