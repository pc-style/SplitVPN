import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        F.registerFonts()
    }

    // Closing the window quits the app. The tunnel keeps running until you switch it off.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

#if !SNAPSHOT
@main
struct SplitVPNApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = Model()

    var body: some Scene {
        Window("SplitVPN", id: "main") {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Choose an App File…") { model.chooseAppFile() }
                    .keyboardShortcut("o")
                    .disabled(model.showOnboarding)
            }
        }
    }
}

#endif

struct RootView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        Group {
            if model.showOnboarding {
                OnboardingView().frame(width: 560, height: 520)
            } else {
                MainView().frame(minWidth: 960, idealWidth: 960, minHeight: 640, idealHeight: 640)
            }
        }
        .background(C.ground)
        .ignoresSafeArea()
    }
}

// MARK: Menu anchoring

struct MenuAnchorKey: PreferenceKey {
    static var defaultValue: [OpenMenu: Anchor<CGRect>] = [:]
    static func reduce(value: inout [OpenMenu: Anchor<CGRect>], nextValue: () -> [OpenMenu: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

struct MainView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        HStack(spacing: 0) {
            SidebarView()
                .frame(width: 304)
                .overlay(alignment: .trailing) { C.border.frame(width: 1) }
            AppsPane()
        }
        .overlayPreferenceValue(MenuAnchorKey.self) { anchors in
            GeometryReader { geo in
                if let menu = model.openMenu, let anchor = anchors[menu] {
                    let rect = geo[anchor]
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(0.001)
                            .onTapGesture { model.openMenu = nil }
                        switch menu {
                        case .country:
                            CountryPicker()
                                .frame(width: 312)
                                .offset(x: rect.minX, y: rect.maxY + 6)
                        case .addApp:
                            AddAppMenu()
                                .frame(width: 340)
                                .offset(x: rect.maxX - 340, y: rect.maxY + 8)
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                }
            }
        }
        .onExitCommand { model.openMenu = nil }
    }
}

// MARK: Sidebar

struct SidebarView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        let status = model.status
        VStack(alignment: .leading, spacing: 0) {
            // Room for the window's traffic lights.
            Color.clear.frame(height: 12)

            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(status.title)
                            .font(F.title)
                            .foregroundStyle(status.isError ? C.error : C.text)
                            .lineLimit(2)
                        Text(status.detail)
                            .font(F.body)
                            .foregroundStyle(C.muted)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    SoftSwitch(state: model.switchState) { model.toggle() }
                }
                if !status.actions.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(status.actions, id: \.self) { ActionButton(action: $0) }
                    }
                }
            }
            .padding(.top, 26)
            .padding(.bottom, 24)
            .animation(.easeOut(duration: 0.15), value: status.title)

            VStack(spacing: 0) {
                Button { model.openMenu = model.openMenu == .country ? nil : .country } label: {
                    HStack {
                        Text("Country").foregroundStyle(C.muted)
                        Spacer()
                        Text(model.countryName ?? "Fastest").foregroundStyle(C.text)
                        UpDownChevron().stroke(C.muted, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                            .frame(width: 10, height: 14)
                    }
                    .font(F.body)
                    .padding(.horizontal, 16)
                    .frame(height: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.phase == .connecting)
                .anchorPreference(key: MenuAnchorKey.self, value: .bounds) { [.country: $0] }

                C.border.frame(height: 1)

                HStack {
                    Text("VPN IP").font(F.body).foregroundStyle(C.muted)
                    Spacer()
                    Text(model.phase == .connected ? (model.vpnIP ?? "…") : "—")
                        .font(F.mono)
                        .foregroundStyle(C.textSoft)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, 16)
                .frame(height: 48)
            }
            .surface(16)

            SpeedCard().padding(.top, 16)

            if let notice = model.notice {
                VStack(alignment: .leading, spacing: 2) {
                    Text(notice.title).font(F.body).foregroundStyle(C.text)
                    Text(notice.detail).font(F.body).foregroundStyle(C.muted)
                }
                .padding(.top, 16)
                .transition(.opacity)
            }

            Spacer(minLength: 0)

            HStack {
                Text("Nord account").font(F.body).foregroundStyle(C.muted)
                Spacer()
                Button("Change token") { model.beginTokenChange() }
                    .buttonStyle(SecondaryButton())
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 24)
    }
}

struct ActionButton: View {
    @EnvironmentObject var model: Model
    var action: Action

    var body: some View {
        switch action {
        case .pasteToken:
            Button("Paste new token") { model.perform(action) }.buttonStyle(PrimaryButton())
        case .cancel:
            Button("Cancel") { model.perform(action) }.buttonStyle(SecondaryButton())
        case .retry:
            Button("Try again") { model.perform(action) }.buttonStyle(SecondaryButton())
        case .useFastest:
            Button("Use fastest") { model.perform(action) }.buttonStyle(SecondaryButton())
        case .useNormalConnection:
            Button("Use normal connection") { model.perform(action) }.buttonStyle(SecondaryButton())
        }
    }
}

/// M2 5 l3-3 3 3 M2 9 l3 3 3-3 in a 10x14 box.
struct UpDownChevron: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let sx = r.width / 10, sy = r.height / 14
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * sx, y: r.minY + y * sy) }
        p.move(to: pt(2, 5)); p.addLine(to: pt(5, 2)); p.addLine(to: pt(8, 5))
        p.move(to: pt(2, 9)); p.addLine(to: pt(5, 12)); p.addLine(to: pt(8, 9))
        return p
    }
}

// MARK: Apps pane

struct AppsPane: View {
    @EnvironmentObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                ModePicker()
                Spacer()
                Text(model.onVPNLabel).font(F.body).foregroundStyle(C.muted)
            }
            .padding(.bottom, 16)

            HStack(spacing: 8) {
                SearchField(placeholder: "Search apps", text: $model.appSearch)
                Button { model.openMenu = model.openMenu == .addApp ? nil : .addApp } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                        Text("Add app")
                    }
                    .font(F.body)
                    .foregroundStyle(C.textSoft)
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .surface(8, fill: model.openMenu == .addApp ? C.raised : C.surface,
                             stroke: model.openMenu == .addApp ? C.borderStrong : C.border)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .anchorPreference(key: MenuAnchorKey.self, value: .bounds) { [.addApp: $0] }
            }
            .padding(.bottom, 16)

            AppList()
        }
        .padding(.horizontal, 32)
        .padding(.top, 56)
        .padding(.bottom, 24)
    }
}

struct ModePicker: View {
    @EnvironmentObject var model: Model

    var body: some View {
        HStack(spacing: 0) {
            ForEach(RouteMode.allCases, id: \.self) { mode in
                let selected = model.settings.mode == mode
                Button { model.setMode(mode) } label: {
                    Text(mode.label)
                        .font(selected ? F.bodyMedium : F.body)
                        .foregroundStyle(selected ? C.text : C.muted)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(C.raised)
                                    .shadow(color: .black.opacity(0.4), radius: 1, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .surface(10)
        .animation(.easeOut(duration: 0.15), value: model.settings.mode)
    }
}

struct AppList: View {
    @EnvironmentObject var model: Model

    var body: some View {
        let apps = model.visibleApps
        Group {
            if apps.isEmpty {
                VStack(spacing: 4) {
                    Text(model.settings.apps.isEmpty ? "No apps yet" : "No matches")
                        .font(F.body).foregroundStyle(C.text)
                    Text(model.settings.apps.isEmpty ? "Add the apps you want to route." : "Try a different name.")
                        .font(F.body).foregroundStyle(C.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(apps.enumerated()), id: \.element.path) { index, entry in
                            AppRow(entry: entry, isLast: index == apps.count - 1)
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .surface(16)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct AppRow: View {
    @EnvironmentObject var model: Model
    var entry: AppEntry
    var isLast: Bool

    var body: some View {
        HStack(spacing: 14) {
            Checkbox(checked: entry.enabled)
            Image(nsImage: model.icon(entry.path))
                .resizable()
                .frame(width: 28, height: 28)
            Text(model.appName(entry.path))
                .font(F.body)
                .foregroundStyle(C.text)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(model.running.contains(entry.path) ? "Running" : "")
                .font(F.body)
                .foregroundStyle(C.muted)
                .frame(width: 72, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .overlay(alignment: .bottom) { if !isLast { C.rowLine.frame(height: 1) } }
        .contentShape(Rectangle())
        .onTapGesture { model.toggleApp(entry.path) }
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.selectFile(entry.path, inFileViewerRootedAtPath: "") }
            Button("Remove from List") { model.removeApp(entry.path) }
        }
    }
}

// MARK: Speed test

struct SpeedCard: View {
    @EnvironmentObject var model: Model

    var body: some View {
        let speed = model.speed
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                row("Download", value: mbps(speed.download), live: speed.stage == .download)
                C.border.frame(height: 1)
                row("Upload", value: mbps(speed.upload), live: speed.stage == .upload)
                C.border.frame(height: 1)
                row("Ping", value: speed.ping.map { "\($0) ms" }, live: speed.stage == .ping)
            }
            .surface(16)

            HStack(spacing: 10) {
                Button(model.speedTesting ? "Testing…" : speed.stage == .idle ? "Test speed" : "Test again") {
                    model.runSpeedTest()
                }
                .buttonStyle(SecondaryButton())
                .disabled(model.phase != .connected || model.dropped || model.speedTesting)
                .opacity(model.phase == .connected ? 1 : 0.5)

                Text(hint)
                    .font(F.caption)
                    .foregroundStyle(speed.stage == .failed ? C.error : C.muted)
                    .lineLimit(2)
            }
        }
    }

    private var hint: String {
        if model.phase != .connected { return "Connect to test the VPN" }
        switch model.speed.stage {
        case .failed: return "Couldn't reach the test server"
        case .ping, .download, .upload: return "Through the VPN"
        default: return "Through the VPN"
        }
    }

    private func mbps(_ value: Double?) -> String? {
        guard let value else { return nil }
        return value >= 100 ? String(format: "%.0f Mbps", value) : String(format: "%.1f Mbps", value)
    }

    private func row(_ label: String, value: String?, live: Bool) -> some View {
        HStack {
            Text(label).font(F.body).foregroundStyle(C.muted)
            Spacer()
            if live && value == nil {
                ProgressView().controlSize(.small)
            } else {
                Text(value ?? "—")
                    .font(F.mono)
                    .foregroundStyle(live ? C.accent : C.textSoft)
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.2), value: value)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
    }
}
