#if os(iOS)
import SwiftUI
import UIKit
import Network
#if SWIFT_PACKAGE
import FrameCore
#endif

@MainActor
final class AppState: ObservableObject {
    enum Phase { case welcome, login, online, offline }
    @Published var phase: Phase = .welcome
    @Published var api = FrameAPI(configuration: .saved)
    @Published var challenge: AccessChallenge?
    @Published var busy = false
    @Published var error: String?
    @Published var player: PlayerRequest?
    let downloads = Downloads.shared
    let household = Household()
    private let monitor = NWPathMonitor()
    private var reachable: Bool?
    private var booted = false
    private var generation = 0
    var visibleDownloads: [SavedMovie] {
        guard let owner, let profile = household.activeID else { return [] }
        return downloads.forOwner(owner).filter { $0.profileID == profile }
    }
    func play(_ movie: Movie) {
        let saved = visibleDownloads.first { $0.movie.playbackKey == movie.playbackKey && $0.status == .ready }
        if let saved, saved.licenceExpired { error = "Your offline licence expired. Connect and renew the download."; return }
        if phase == .offline && saved == nil { error = "Download this episode while connected to watch it offline."; return }
        player = PlayerRequest(movie: saved?.movie ?? movie, download: saved)
    }
    func startDemo() async {
        generation += 1
        api = FrameAPI(configuration: .demo)
        UserDefaults.standard.set(true, forKey: "frame.demo")
        await restoreDemo()
    }
    private func restoreDemo() async {
        do {
            try api.createDemoAccount()
            await household.attach(api, online: false)
            if household.activeID == nil, let profile = household.profiles.first, profile.pinHash == nil { try await household.select(profile, pin: "") }
            phase = reachable == false ? .offline : .online
        } catch { self.error = error.localizedDescription }
    }
    func boot() async {
        if UserDefaults.standard.bool(forKey: "frame.demo") { await startDemo() }
        else if api.account != nil {
            await household.attach(api, online: false)
            phase = .offline
        }
        booted = true
        #if DEBUG
        if let forced = ProcessInfo.processInfo.environment["FRAME_DEMO_NETWORK"], api.isDemo {
            await connectionChanged(forced == "online")
            return
        }
        #endif
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in await self?.connectionChanged(online) }
        }
        monitor.start(queue: DispatchQueue(label: "Frame.connectivity"))
    }
    private func connectionChanged(_ online: Bool) async {
        guard booted, reachable != online else { return }
        reachable = online
        guard api.account != nil else { return }
        if api.isDemo { phase = online ? .online : .offline; return }
        if online { await connect(allowChallenge: false) }
        else { offline() }
    }
    var owner: String? { api.account.map { api.configuration.key + ":" + $0.id } }
    init() {
        do { try api.restore() } catch { self.error = error.localizedDescription }
    }
    func connect(allowChallenge: Bool = true) async {
        if api.isDemo { phase = reachable == false ? .offline : .online; return }
        generation += 1; let current = generation
        busy = true; error = nil
        defer { if current == generation { busy = false } }
        do {
            _ = try await api.checkSession()
            guard current == generation else { return }
            await openOnline(allowChallenge: allowChallenge, expected: current)
        } catch FrameError.loginRequired { if current == generation { phase = .login } }
        catch FrameError.accessRequired {
            if current == generation {
                if allowChallenge { challenge = AccessChallenge(url: api.configuration.origin.appendingPathComponent("api/session"), relay: false) }
                else { error = FrameError.accessRequired.localizedDescription }
            }
        } catch { if current == generation { self.error = error.localizedDescription } }
    }
    private func openOnline(allowChallenge: Bool, expected: Int) async {
        guard generation == expected else { return }
        await household.attach(api, online: true)
        guard generation == expected else { return }
        phase = .online
        do {
            try await api.checkRelayAccess()
        }
        catch FrameError.accessRequired {
            guard generation == expected else { return }
            if allowChallenge { challenge = AccessChallenge(url: api.configuration.relay.appendingPathComponent("healthz"), relay: true) }
            else { error = "Cloudflare Access could not authorize the relay. Connect again to retry sign-in." }
        } catch { if generation == expected { self.error = error.localizedDescription } }
    }
    func acceptedAccess(_ cookies: [HTTPCookie], challenge: AccessChallenge) async {
        self.challenge = nil; busy = true; error = nil
        do {
            try api.importAccessCookies(cookies, for: challenge.url)
            if challenge.relay { await openOnline(allowChallenge: false, expected: generation) }
            else { await connect(allowChallenge: false) }
        } catch { self.error = error.localizedDescription }
        busy = false
    }
    func login(username: String, password: String) async {
        generation += 1; let current = generation
        busy = true; error = nil
        defer { if generation == current { busy = false } }
        do {
            _ = try await api.login(username: username, password: password)
            guard generation == current else { return }
            await openOnline(allowChallenge: true, expected: current)
        }
        catch FrameError.accessRequired { if generation == current { challenge = AccessChallenge(url: api.configuration.origin.appendingPathComponent("api/session"), relay: false) } }
        catch { if generation == current { self.error = error.localizedDescription } }
    }
    func offline() {
        guard api.account != nil else { return }
        generation += 1; busy = false; challenge = nil; error = nil; phase = .offline
        Task { await household.attach(api,online:false) }
    }
    func configure(origin: String, relay: String) throws {
        let config = try ServerConfiguration(origin: origin, relay: relay)
        generation += 1; phase = .welcome; challenge = nil; busy = false
        api = FrameAPI(configuration: config)
        try api.restore()
        UserDefaults.standard.set(config.origin.absoluteString, forKey: "frameOrigin")
        UserDefaults.standard.set(config.relay.absoluteString, forKey: "relayOrigin")
    }
    func signOut() async {
        busy = true
        household.lock()
        generation += 1
        if let owner { await downloads.stop(owner: owner) }
        if api.isDemo {
            UserDefaults.standard.set(false, forKey: "frame.demo")
            api = FrameAPI(configuration: .saved)
            try? api.restore()
            phase = .welcome; busy = false
            return
        }
        var remoteError: String?
        struct Reply: Decodable { let ok: Bool }
        do { let _: Reply = try await api.request("api/logout", method: "POST", body: [:]) }
        catch { remoteError = "Signed out on this device. The server could not be reached to revoke the old session; it will expire automatically." }
        do { try api.clearLocalSession(); phase = .welcome; error = remoteError }
        catch { self.error = error.localizedDescription }
        busy = false
    }
}

@MainActor final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void) {
        Downloads.shared.finishBackgroundEvents(for:identifier, completion:completionHandler)
    }
}

@main
@MainActor struct FrameApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppState()
    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(model)
                .environmentObject(model.household)
                .preferredColorScheme(.dark)
                .tint(Color(red: 0.49, green: 0.90, blue: 0.78))
        }
    }
}

@MainActor struct RootView: View {
    @EnvironmentObject private var model: AppState
    @EnvironmentObject private var household: Household
    @State private var restored = false
    var body: some View {
        Group {
            switch model.phase {
            case .welcome, .login: SignInScreen()
            case .online, .offline:
                if household.activeID == nil { ProfilePicker() }
                else { CinemaTabs() }
            }
        }
        .sheet(item: $model.challenge) { challenge in
            AccessLoginView(challenge: challenge, api: model.api, completion: { cookies in
                Task { await model.acceptedAccess(cookies, challenge: challenge) }
            }, cancel: { model.challenge = nil; model.busy = false })
        }
        .fullScreenCover(item: $model.player) { request in PlayerScreen(api: model.api, request: request, household: model.household).id(request.id) }
        .task {
            guard !restored else { return }
            restored = true
            await model.boot()
        }
        .alert("Frame", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }
}

@MainActor struct SignInScreen: View {
    @EnvironmentObject private var model: AppState
    @State private var username = ""
    @State private var password = ""
    @State private var settings = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Image(systemName: "play.rectangle.fill").font(.system(size: 58)).foregroundStyle(.orange)
                    Text("Frame").font(.system(size: 48, weight: .bold, design: .rounded))
                    Text("Your cinema. Anywhere.").font(.title2).foregroundStyle(.secondary)
                    if model.phase == .login {
                        Text("Sign in with your Frame account.")
                        TextField("Username", text: $username).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("Password", text: $password).textContentType(.password)
                        Button {
                            let input = password; password = ""
                            Task { await model.login(username: username, password: input) }
                        } label: { Text("Sign in").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent).disabled(model.busy || username.isEmpty || password.isEmpty)
                    } else {
                        Text("Connect securely through Cloudflare Access, then sign in to Frame.").foregroundStyle(.secondary)
                        Button { Task { await model.connect() } } label: {
                            Label("Connect to Frame", systemImage: "lock.shield").frame(maxWidth: .infinity)
                        }.buttonStyle(.borderedProminent).disabled(model.busy)
                    }
                    Button("Explore the demo") { Task { await model.startDemo() } }
                        .buttonStyle(.bordered).disabled(model.busy)
                    if model.busy { ProgressView("Connecting.") }
                    if let user = model.api.account {
                        Button { model.offline() } label: { Label("Watch downloads as \(user.username)", systemImage: "arrow.down.circle") }
                        Text("Saved movies stay available without internet. Sessions are retained securely; Frame may ask you to sign in again after seven days.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .padding(28).frame(maxWidth: 520).frame(maxWidth: .infinity)
            }
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { settings = true } label: { Image(systemName: "gearshape") } } }
            .sheet(isPresented: $settings) { ConfigurationScreen() }
        }
    }
}

@MainActor struct ConfigurationScreen: View {
    @EnvironmentObject private var model: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var origin = ""
    @State private var relay = ""
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                Section("Server addresses") {
                    TextField("Frame HTTPS origin", text: $origin)
                    TextField("Relay HTTPS origin", text: $relay)
                }.textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                Text("All catalogue requests use Frame. Playback and downloads use the relay exclusively. Each server keeps its own secure authentication cookies.")
                    .font(.footnote).foregroundStyle(.secondary)
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Connection")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") {
                    do { try model.configure(origin: origin, relay: relay); dismiss() }
                    catch { self.error = error.localizedDescription }
                } }
            }
            .onAppear { origin = model.api.configuration.origin.absoluteString; relay = model.api.configuration.relay.absoluteString }
        }
    }
}

@MainActor struct Poster: View {
    let movie: Movie
    let api: FrameAPI
    @EnvironmentObject private var model: AppState
    var fills = false
    @State private var image: UIImage?
    var body: some View {
        Rectangle().fill(Color(red:0.07,green:0.14,blue:0.15))
            .overlay {
                if let image { Image(uiImage:image).resizable().aspectRatio(contentMode:fills ? .fill : .fit) }
                else {
                    LinearGradient(colors:[.mint.opacity(0.19),.black.opacity(0.4)],startPoint:.topLeading,endPoint:.bottomTrailing)
                        .overlay { Image(systemName:movie.mediaType == "movie" ? "film.stack" : "tv").font(.title).foregroundStyle(.mint.opacity(0.72)) }
                }
            }.clipped()
        .accessibilityLabel(movie.title)
        .task(id: movie.poster_path) {
            image = nil
            if let cached = model.visibleDownloads.first(where: { $0.movie.key == movie.key && $0.artworkFilename != nil })?.artworkFilename,
               let local = UIImage(contentsOfFile:Downloads.directory.appendingPathComponent(cached).path) {
                image = local; return
            }
            guard model.phase != .offline else { return }
            for path in [movie.poster_path,movie.backdrop_path].compactMap({$0}).filter({!$0.isEmpty}) {
                if let bytes=try? await api.image(path), let loaded=UIImage(data:bytes), !Task.isCancelled { image=loaded; return }
                if Task.isCancelled { return }
            }
        }
    }
}

@MainActor struct DownloadsScreen: View {
    @ObservedObject var downloads: Downloads
    @EnvironmentObject private var model: AppState
    @State private var deleting: SavedMovie?
    var body: some View {
        NavigationStack {
            List {
                let items = model.visibleDownloads
                if !items.isEmpty {
                    let bytes = items.reduce(Int64.zero) { $0 + ($1.storedBytes ?? 0) }
                    let ready = items.filter { $0.status == .ready && !$0.licenceExpired }.count
                    HStack(spacing: 14) {
                        Image(systemName: "internaldrive.fill").font(.title).foregroundStyle(.mint)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(ready) ready to watch").font(.headline)
                            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) + " used")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 8).listRowBackground(Color.mint.opacity(0.1))
                }
                if items.isEmpty { ContentUnavailableView("No downloads yet", systemImage: "arrow.down.circle", description: Text("Choose a movie or episode on Home, then tap Download.")) }
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment:.top) {
                            if let filename=item.artworkFilename, let image=UIImage(contentsOfFile:Downloads.directory.appendingPathComponent(filename).path) {
                                Image(uiImage:image).resizable().scaledToFit().frame(width:64,height:96).clipShape(RoundedRectangle(cornerRadius:6))
                            }
                            VStack(alignment:.leading,spacing:6) {
                                Text(item.movie.episodeTitle.map { item.movie.displayTitle + " · " + $0 } ?? item.movie.displayTitle).font(.headline)
                                Text(item.movie.overview ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(3)
                            }
                        }
                        Text("\(item.movie.year) · \(item.quality)").font(.caption).foregroundStyle(.secondary)
                        switch item.status {
                        case .ready:
                            if item.licenceExpired {
                                Text("Offline licence expired").foregroundStyle(.orange)
                                Button("Renew download") { retry(item) }.disabled(model.phase != .online)
                            } else { Button { model.play(item.movie) } label: { Label("Watch offline", systemImage: "play.fill") }.buttonStyle(.borderedProminent).foregroundStyle(.black).accessibilityIdentifier("offline-" + item.movie.playbackKey) }
                        case .preparing: ProgressView("Queued")
                        case .downloading, .paused:
                            ProgressView(value: item.progress)
                            HStack {
                                Text("\(Int(item.progress * 100))%")
                                Spacer()
                                Button(item.status == .paused ? "Resume" : "Pause") {
                                    Task { if item.status == .paused { await downloads.resume(item) } else { await downloads.pause(item) } }
                                }
                            }.font(.callout)
                        case .failed:
                            Text(item.error ?? "Download failed.").font(.caption).foregroundStyle(.orange)
                            Button("Retry download") {
                                Task {
                                    await downloads.remove(item)
                                    downloads.begin(movie: item.movie, api: model.api, variantID: item.variantID)
                                }
                            }.disabled(model.phase != .online)
                        }
                        if [.preparing, .downloading, .paused].contains(item.status) {
                            Button("Cancel download", role: .destructive) { Task { await downloads.remove(item) } }
                        }
                        if item.status == .ready, let warning = item.error { Text(warning).font(.caption).foregroundStyle(.orange) }
                    }.padding(.vertical, 8)
                    .swipeActions { Button("Delete", role: .destructive) { deleting = item } }
                    .contextMenu { Button("Delete download", role: .destructive) { deleting = item } }
                }
            }
            .navigationTitle("Downloads")
            .toolbar { ProfileToolbar() }
            .confirmationDialog("Delete this downloaded movie?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Delete download", role: .destructive) { if let item = deleting { Task { await downloads.remove(item) } }; deleting = nil }
                Button("Cancel", role: .cancel) { deleting = nil }
            }
            .alert("Downloads", isPresented: Binding(get: { downloads.storageError != nil }, set: { if !$0 { downloads.storageError = nil } })) {
                Button("OK") { downloads.storageError = nil }
            } message: { Text(downloads.storageError ?? "") }
        }
    }
    private func retry(_ item: SavedMovie) {
        Task {
            await downloads.remove(item)
            downloads.begin(movie: item.movie, api: model.api, variantID: item.variantID)
        }
    }
}
#endif
