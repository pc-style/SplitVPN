import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Closing the window quits the app. The tunnel keeps running until you switch it off.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct SplitVPNApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = Model()

    var body: some Scene {
        Window("SplitVPN", id: "main") {
            ContentView().environmentObject(model)
        }
        .windowResizability(.contentSize)
    }
}

struct ContentView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            if model.hasKey {
                serverSection
                Divider()
                appsSection
            } else {
                setupSection
            }
            if let error = model.error {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
            if model.connected || model.error != nil, !model.log.isEmpty {
                Text(model.log)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(6)
                    .textSelection(.enabled)
            }
            Divider()
            footer
        }
        .padding(20)
        .frame(width: 440)
    }

    private var header: some View {
        HStack {
            Circle()
                .fill(model.connected ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.connected ? "Connected" : "Disconnected").font(.headline)
                if let s = model.settings.server {
                    Text("\(s.hostname) · \(s.country) · load \(s.load)%")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if model.busy { ProgressView().controlSize(.small) }
            Toggle("", isOn: Binding(get: { model.connected }, set: { _ in Task { await model.toggle() } }))
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(model.busy || !model.hasKey)
        }
    }

    private var setupSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Setup").font(.subheadline.bold())
            Text("In your Nord account: NordVPN → Manual setup → generate an access token, then paste it here. Only the derived WireGuard key is saved; the token is not stored.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Link("Open Nord dashboard", destination: URL(string: "https://my.nordaccount.com/dashboard/nordvpn/manual-configuration/")!)
                .font(.caption)
            HStack {
                SecureField("Access token", text: $model.token)
                Button("Save") {
                    Task {
                        await model.saveToken(model.token)
                        if model.hasKey { model.token = "" }
                    }
                }
                .disabled(model.token.isEmpty || model.busy)
            }
        }
    }

    private var serverSection: some View {
        HStack {
            Picker("Country", selection: Binding(
                get: { model.settings.countryId ?? 0 },
                set: { model.settings.countryId = $0 == 0 ? nil : $0; Task { await model.pickServer() } }
            )) {
                Text("Fastest").tag(0)
                ForEach(model.countries) { c in Text(c.name).tag(c.id) }
            }
            Button {
                Task { await model.pickServer() }
            } label: { Image(systemName: "arrow.clockwise") }
                .help("Pick a new recommended server")
                .disabled(model.busy)
        }
    }

    private var appsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: Binding(get: { model.settings.mode }, set: { model.setMode($0) })) {
                ForEach(RouteMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.radioGroup)

            if model.settings.apps.isEmpty {
                Text("No apps yet.").font(.caption).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(model.settings.apps, id: \.self) { path in
                            HStack {
                                Image(nsImage: model.icon(path)).resizable().frame(width: 20, height: 20)
                                Text(model.appName(path))
                                Spacer()
                                Button {
                                    model.removeApp(path)
                                } label: { Image(systemName: "minus.circle") }
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                }
                .frame(minHeight: 120, maxHeight: 360)
            }
            HStack {
                Menu("Add running app") {
                    let running = model.runningApps()
                    if running.isEmpty {
                        Text("No other apps running")
                    }
                    ForEach(running, id: \.self) { path in
                        Button {
                            model.add(paths: [path])
                        } label: {
                            Label {
                                Text(model.appName(path))
                            } icon: {
                                Image(nsImage: model.menuIcon(path))
                            }
                        }
                    }
                }
                .fixedSize()
                Button("Choose from Applications…") { model.addApps() }
            }
        }
    }

    private var footer: some View {
        HStack {
            if model.hasKey {
                Button("Forget key") { model.forgetKey() }
                    .buttonStyle(.borderless).font(.caption)
                    .disabled(model.connected)
            }
            Spacer()
        }
    }
}
