import SwiftUI

struct AddAppMenu: View {
    @EnvironmentObject var model: Model

    var body: some View {
        let apps = model.runningApps()
        VStack(alignment: .leading, spacing: 0) {
            Text("Running now")
                .font(F.body).foregroundStyle(C.muted)
                .padding(.horizontal, 10).padding(.vertical, 8)

            ForEach(apps, id: \.self) { path in
                let inList = model.isInList(path)
                let location = model.appLocation(path)
                HoverRow(highlight: inList ? .clear : C.raised) { _ in
                    HStack(spacing: 12) {
                        Image(nsImage: model.icon(path)).resizable().frame(width: 24, height: 24)
                            .opacity(inList ? 0.45 : 1)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(model.appName(path))
                                .font(F.body)
                                .foregroundStyle(inList ? C.muted : C.text)
                            if let location, !inList {
                                Text(location).font(F.caption).foregroundStyle(C.muted).lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if inList { Text("In list").font(F.body).foregroundStyle(C.muted) }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: location != nil && !inList ? 48 : 44)
                }
                .onTapGesture { if !inList { model.add(path: path) } }
            }

            C.border.frame(height: 1).padding(.vertical, 6)

            HoverRow { _ in
                HStack(spacing: 12) {
                    Image(systemName: "folder")
                        .font(.system(size: 13))
                        .foregroundStyle(C.muted)
                        .frame(width: 24)
                    Text("Choose an app file…").font(F.body).foregroundStyle(C.textSoft)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("⌘O").font(F.body).foregroundStyle(C.muted)
                }
                .padding(.horizontal, 10)
                .frame(height: 44)
            }
            .onTapGesture { model.chooseAppFile() }
        }
        .modifier(MenuPanel())
    }
}

struct CountryPicker: View {
    @EnvironmentObject var model: Model
    private let focus = FocusState<Bool>()

    var body: some View {
        VStack(spacing: 0) {
            SearchField(placeholder: "Search countries", text: $model.countrySearch, fill: C.ground,
                        focus: focus.projectedValue)
                .padding(.bottom, 6)

            ScrollView {
                VStack(spacing: 0) {
                    if model.countrySearch.isEmpty {
                        countryRow(name: "Fastest", id: nil, selected: model.settings.countryId == nil, emphasized: true)
                        divider
                    }
                    let recents = model.recentCountries
                    if !recents.isEmpty {
                        ForEach(recents) { c in countryRow(name: c.name, id: c.id, selected: model.settings.countryId == c.id) }
                        divider
                    }
                    LazyVStack(spacing: 0) {
                        ForEach(model.filteredCountries) { c in
                            countryRow(name: c.name, id: c.id, selected: model.settings.countryId == c.id)
                        }
                    }
                    if model.countries.isEmpty {
                        Text("Loading countries…").font(F.body).foregroundStyle(C.muted).padding(12)
                    }
                }
            }
            .scrollIndicators(.never)
            .frame(maxHeight: 340)
        }
        .modifier(MenuPanel())
        .onAppear { focus.wrappedValue = true }
    }

    private var divider: some View { C.border.frame(height: 1).padding(.vertical, 6) }

    private func countryRow(name: String, id: Int?, selected: Bool, emphasized: Bool = false) -> some View {
        HoverRow(highlight: C.raised.opacity(0.6), forceHighlight: selected) { _ in
            HStack(spacing: 12) {
                Text(name)
                    .font(emphasized || selected ? F.bodyMedium : F.body)
                    .foregroundStyle(selected ? C.text : C.textSoft)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let id, let ms = model.latency[id] {
                    Text("\(ms) ms").font(F.body).foregroundStyle(C.muted)
                }
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(C.text)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: emphasized ? 44 : 40)
        }
        .onTapGesture { model.chooseCountry(id) }
        .onAppear { if let id { model.loadLatency(id) } }
    }
}

// MARK: First run

struct OnboardingView: View {
    @EnvironmentObject var model: Model
    private let focus = FocusState<Bool>()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 56)

            Text("Link your Nord account")
                .font(F.title).foregroundStyle(C.text)
                .padding(.bottom, 20)

            VStack(spacing: 0) {
                step(1, Text("Sign in at ") + Text("my.nordaccount.com").fontWeight(.medium).foregroundColor(C.text) + Text(" and open NordVPN"),
                     link: URL(string: "https://my.nordaccount.com/dashboard/nordvpn/"))
                C.rowLine.frame(height: 1)
                step(2, Text("Under ") + Text("Manual setup").fontWeight(.medium).foregroundColor(C.text) + Text(", choose ") + Text("Generate new token").fontWeight(.medium).foregroundColor(C.text))
                C.rowLine.frame(height: 1)
                step(3, Text("Paste it below"))
            }
            .surface(16)
            .padding(.bottom, 32)

            Text("Access token").font(F.body).foregroundStyle(C.textSoft).padding(.bottom, 10)

            tokenField

            if model.tokenCheck == .invalid {
                Text("Nord didn't accept this token. Generate a new one and paste it again.")
                    .font(F.body).foregroundStyle(C.error)
                    .padding(.top, 10)
            }

            Spacer(minLength: 0)

            HStack {
                Text("Saved in Keychain").font(F.body).foregroundStyle(C.muted)
                Spacer()
                if model.privateKey != nil {
                    Button("Cancel") { model.cancelTokenChange() }
                        .buttonStyle(SecondaryButton())
                        .padding(.trailing, 4)
                }
                Button("Continue") { model.finishOnboarding() }
                    .buttonStyle(PrimaryButton(height: 40, radius: 10))
                    .disabled(!isValid)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 48)
        .padding(.bottom, 48)
        .onAppear { focus.wrappedValue = true }
    }

    private var isValid: Bool {
        if case .valid = model.tokenCheck { return true }
        return false
    }

    private var tokenField: some View {
        let focused = focus.wrappedValue
        return HStack(spacing: 10) {
            ZStack(alignment: .leading) {
                SecureField("", text: $model.token, prompt: Text("Paste your token").foregroundColor(C.muted))
                    .textFieldStyle(.plain)
                    .font(F.mono)
                    .foregroundStyle(C.text)
                    .focused(focus.projectedValue)
                    .opacity(focused || model.token.isEmpty ? 1 : 0)
                if !focused && !model.token.isEmpty {
                    Text(model.maskedToken)
                        .font(F.mono).foregroundStyle(C.text)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                }
            }
            switch model.tokenCheck {
            case .checking: ProgressView().controlSize(.small)
            case .valid: Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(C.accent)
            case .invalid: Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(C.error)
            case .idle: EmptyView()
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .surface(8, stroke: model.tokenCheck == .invalid ? C.error.opacity(0.6) : C.borderStrong)
        .contentShape(Rectangle())
        .onTapGesture { focus.wrappedValue = true }
    }

    private func step(_ n: Int, _ text: Text, link: URL? = nil) -> some View {
        HStack(spacing: 18) {
            Text("\(n)").font(F.body).foregroundStyle(C.muted).frame(width: 10, alignment: .leading)
            text.font(F.body).foregroundStyle(C.textSoft)
            Spacer()
            if link != nil {
                Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .medium)).foregroundStyle(C.muted)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .contentShape(Rectangle())
        .onTapGesture { if let link { NSWorkspace.shared.open(link) } }
    }
}
