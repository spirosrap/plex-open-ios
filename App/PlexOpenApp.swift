import SwiftUI

@main
struct PlexOpenApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = Store()
    @AppStorage("appearance") private var theme = "Dark"

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .preferredColorScheme(theme == "System" ? nil : theme == "Dark" ? .dark : .light)
                .task { await store.start() }
        }
    }
}

struct RootView: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        @Bindable var model = store
        Group {
            switch store.phase {
            case .starting:
                ZStack {
                    Color.paper(scheme).ignoresSafeArea()
                    VStack(spacing: 24) { Brand(); ProgressView() }
                }
            case .login: LoginView()
            case .signedIn, .offline:
                NavigationStack(path: $model.path) {
                    Group {
                        if store.online { HomeView() }
                        else { DownloadsView() }
                    }
                    .navigationDestination(for: Route.self) { route in
                        switch route {
                        case .settings: SettingsView()
                        case .downloads: DownloadsView()
                        case .search: SearchView()
                        case .title(let media):
                            if media.playable { DetailView(initial: media) }
                            else { ChildrenView(parent: media) }
                        }
                    }
                }
            }
        }
        .tint(Color.accentInk(scheme))
        .fullScreenCover(item: $model.player) { request in
            PlayerScreen(request: request)
        }
        .alert("Plex Open", isPresented: Binding(get: { store.error != nil || store.downloads.error != nil },
            set: { if !$0 { store.error = nil; store.downloads.error = nil } })) {
            Button("OK") {}
        } message: { Text(store.error ?? store.downloads.error ?? "") }
    }
}

extension Color {
    static let gold = Color(red: 1, green: 0.73, blue: 0.19)
    static func paper(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.063, green: 0.067, blue: 0.076) : Color(white: 0.977)
    }
    static func accentInk(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .gold : Color(red: 0.51, green: 0.29, blue: 0)
    }
}

struct Brand: View {
    var large = false
    var body: some View {
        HStack(spacing: large ? 12 : 8) {
            Image(systemName: "chevron.right")
                .font(.system(size: large ? 34 : 24, weight: .black)).foregroundStyle(Color.gold)
                .accessibilityHidden(true)
            Text("Plex Open").font(large ? .largeTitle.bold() : .title2.bold())
                .lineLimit(1).minimumScaleFactor(0.75)
        }
    }
}

struct ThemeMenu: View {
    @AppStorage("appearance") private var appearance = "Dark"
    var body: some View {
        Picker("Appearance", selection: $appearance) {
            ForEach(["System", "Light", "Dark"], id: \.self) { Text($0) }
        }
    }
}

struct LoginView: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    @State private var address = ""
    @State private var password = ""
    @State private var revealed = false
    @FocusState private var field: Input?
    private enum Input { case url, password }

    var body: some View {
        GeometryReader { geo in
            let paper = Color.paper(scheme)
            ZStack(alignment: .top) {
                paper.ignoresSafeArea()
                Image("Cinema").resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height * 0.62, alignment: .trailing)
                    .clipped()
                    .overlay(LinearGradient(stops: [
                        .init(color: .clear, location: 0.34), .init(color: paper, location: 0.96)
                    ], startPoint: .top, endPoint: .bottom))
                    .opacity(geo.size.height < 630 ? 0.24 : 1)
                    .ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Spacer()
                            ThemeMenu().pickerStyle(.menu)
                                .background(.regularMaterial, in: Capsule())
                        }
                        Spacer(minLength: 30)
                        Brand(large: true).padding(.bottom, 28)
                        Text("Server URL").font(.subheadline.weight(.semibold))
                        TextField("https://", text: $address)
                            .keyboardType(.URL).textContentType(.URL).submitLabel(.next)
                            .focused($field, equals: .url)
                            .onSubmit { field = .password }
                            .modifier(LoginField())
                            .padding(.bottom, 14)
                        Text("Password").font(.subheadline.weight(.semibold))
                        HStack {
                            Group {
                                if revealed { TextField("Enter password", text: $password) }
                                else { SecureField("Enter password", text: $password) }
                            }
                            .focused($field, equals: .password)
                            .textContentType(.password).submitLabel(.go).onSubmit(signIn)
                            Button {
                                revealed.toggle()
                                field = .password
                            } label: {
                                Image(systemName: revealed ? "eye.slash" : "eye")
                                    .foregroundStyle(.secondary).frame(width: 40, height: 44)
                            }.accessibilityLabel(revealed ? "Hide password" : "Show password")
                        }
                        .modifier(LoginField())
                        if !store.loginMessage.isEmpty {
                            Text(store.loginMessage).font(.footnote.weight(.medium))
                                .foregroundStyle(.red).padding(.top, 10)
                            if store.tailnet { TailscaleButton().font(.footnote).padding(.top, 8) }
                        }
                        Button(action: signIn) {
                            HStack {
                                if store.loginBusy { ProgressView().tint(.black) }
                                else { Text("Sign in"); Image(systemName: "arrow.right") }
                            }.frame(maxWidth: .infinity, minHeight: 52)
                        }.buttonStyle(Primary()).padding(.top, 20)
                            .disabled(address.isEmpty || store.loginBusy)
                        Text("Plex Open for iOS   \u{00b7}   \(appVersion)")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.top, 22)
                    }
                    .frame(maxWidth: 414, minHeight: max(0, geo.size.height - 32))
                    .padding(.horizontal, 24).padding(.vertical, 16)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .onAppear { address = store.serverURL }
    }

    private func signIn() {
        field = nil
        revealed = false
        Task { await store.connect(address: address, password: password) }
    }
}

private struct LoginField: ViewModifier {
    func body(content: Content) -> some View {
        content.textInputAutocapitalization(.never).autocorrectionDisabled()
            .padding(.horizontal, 14).frame(minHeight: 52)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.secondary.opacity(0.32)))
            .padding(.top, 7)
    }
}

struct Primary: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).foregroundStyle(.black)
            .background(Color.gold, in: RoundedRectangle(cornerRadius: 8))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"

struct SettingsView: View {
    @Environment(Store.self) private var store
    @AppStorage("autoplay") private var auto = true
    @AppStorage("language") private var language = "el"
    @State private var signingOut = false
    var body: some View {
        @Bindable var model = store
        Form {
            Section("Library") {
                ThemeMenu()
                Toggle("Continue watching row", isOn: $model.showResume)
                NavigationLink(value: Route.downloads) {
                    Label("Downloads", systemImage: "arrow.down.circle")
                    Spacer()
                    Text(store.downloads.used).foregroundStyle(.secondary)
                }
            }
            Section("Playback") {
                Toggle("Autoplay next title", isOn: $auto)
                Picker("Subtitle search language", selection: $language) {
                    Text("All languages").tag("all")
                    ForEach(languages, id: \.self) { code in
                        Text(Locale.current.localizedString(forLanguageCode: code) ?? code).tag(code)
                    }
                }
            }
            Section("Server") {
                LabeledContent("Name", value: store.serverName)
                LabeledContent("Address", value: store.client?.endpoint.base.host ?? "")
                LabeledContent("Plex Open Web", value: store.version)
                LabeledContent("Plex Open for iOS", value: appVersion)
                if store.tailnet { TailscaleButton() }
            }
            Button("Sign out", role: .destructive) { signingOut = true }
        }
        .navigationTitle("Settings")
        .confirmationDialog("Sign out of Plex Open?", isPresented: $signingOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { store.signOut() }
        } message: { Text("Saved videos stay on this device. Active downloads will stop.") }
    }
}

let languages = ["el", "en", "fr", "de", "es", "it", "pt", "nl", "pl", "tr", "ro", "ar", "ja", "ko", "zh"]

struct TailscaleButton: View {
    @Environment(Store.self) private var store
    var body: some View {
        Button("Open Tailscale", systemImage: "arrow.up.right.square") {
            guard let url = URL(string: "tailscale://") else { return }
            UIApplication.shared.open(url) { opened in
                if !opened { store.error = "Open Tailscale from your Home Screen, then reconnect." }
            }
        }
    }
}
