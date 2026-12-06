#if os(iOS)
import SwiftUI
import UIKit
import FrameCore

@MainActor
final class AppState: ObservableObject {
    enum Phase { case welcome, login, online, offline }
    @Published var phase: Phase = .welcome
    @Published var api = FrameAPI(configuration: .saved)
    @Published var challenge: AccessChallenge?
    @Published var busy = false
    @Published var error: String?
    @Published var player: PlayerRequest?
    let downloads = Downloads()
    let household = Household()
    private var generation = 0
    var owner: String? { api.account.map { api.configuration.key + ":" + $0.id } }
    init() {
        AppDelegate.downloads = downloads
        do { try api.restore() } catch { self.error = error.localizedDescription }
    }
    func connect(allowChallenge: Bool = true) async {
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
        do {
            try await api.checkRelayAccess()
            guard generation == expected else { return }
            await household.attach(api, online: true)
            guard generation == expected else { return }
            phase = .online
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
        if let owner { await downloads.stop(owner: owner) }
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
    static weak var downloads: Downloads?
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void) {
        if let downloads = Self.downloads { downloads.backgroundCompletions[identifier] = completionHandler }
        else { completionHandler() }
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
                .tint(.red)
                .onAppear { AppDelegate.downloads = model.downloads }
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
            if model.api.account != nil { await model.connect() }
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
                    if model.busy { ProgressView("Connecting…") }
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

@MainActor struct LibraryScreen: View {
    @EnvironmentObject private var model: AppState
    @State private var tab = 0
    var body: some View {
        TabView(selection: $tab) {
            Group {
                if model.phase == .online { CatalogueScreen() }
                else {
                    NavigationStack {
                        ContentUnavailableView {
                            Label("You’re offline", systemImage: "wifi.slash")
                        } description: { Text("Your downloaded movies are ready in Downloads.") }
                        actions: { Button("Connect") { Task { await model.connect() } }.disabled(model.busy) }
                    }
                }
            }.tabItem { Label("Discover", systemImage: "sparkles.tv") }.tag(0)
            DownloadsScreen(downloads: model.downloads).tabItem { Label("Downloads", systemImage: "arrow.down.circle") }.tag(1)
            NavigationStack {
                Form {
                    Section("Account") {
                        LabeledContent("Signed in as", value: model.api.account?.username ?? "")
                        Button("Reconnect / renew authentication") { Task { await model.connect() } }.disabled(model.busy)
                        Button("Use offline mode") { model.offline(); tab = 1 }
                        Button("Sign out", role: .destructive) { Task { await model.signOut() } }.disabled(model.busy)
                    }
                    Section("Connection") {
                        Text(model.api.configuration.origin.absoluteString).font(.footnote)
                        Text(model.api.configuration.relay.absoluteString).font(.footnote)
                    }
                    Text("Signing out hides this account’s saved movies. Signing in to the same account restores access to them. iOS may remove downloaded media when storage is low.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.navigationTitle("Settings")
            }.tabItem { Label("Settings", systemImage: "gearshape") }.tag(2)
        }
        .onAppear { if model.phase == .offline { tab = 1 } }
        .onChange(of: model.phase) { _, phase in if phase == .offline { tab = 1 } }
    }
}

@MainActor struct CatalogueScreen: View {
    @EnvironmentObject private var model: AppState
    @State private var query = ""
    @State private var movies: [Movie] = []
    @State private var error: String?
    @State private var loading = false
    @State private var page = 1
    @State private var hasMore = false
    @State private var generation = 0
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 16)], spacing: 24) {
                    ForEach(movies) { movie in
                        NavigationLink { MovieScreen(movie: movie) } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                Poster(movie: movie, api: model.api).aspectRatio(2.0 / 3.0, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 12))
                                Text(movie.title).font(.headline).lineLimit(2).foregroundStyle(.primary)
                                Text(movie.year).font(.caption).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                    }
                }.padding()
                if loading { ProgressView().padding() }
                if let error {
                    Text(error).foregroundStyle(.orange).padding()
                    Button("Retry") { Task { await load(reset: true) } }
                    Button("Reconnect") { Task { await model.connect() } }
                } else if movies.isEmpty && !loading { ContentUnavailableView.search(text: query) }
                if hasMore && !loading { Button("Load more") { Task { await load(reset: false) } }.padding() }
            }
            .navigationTitle("Discover")
            .searchable(text: $query, prompt: "Search movies")
            .task(id: query) {
                do { try await Task.sleep(nanoseconds: 350_000_000); try Task.checkCancellation(); await load(reset: true) } catch { }
            }
            .refreshable { await load(reset: true) }
        }
    }
    private func load(reset: Bool) async {
        generation += 1; let current = generation
        loading = true; error = nil
        let next = reset ? 1 : page + 1
        defer { if current == generation { loading = false } }
        do {
            let result = try await model.api.movies(query: query, page: next)
            try Task.checkCancellation()
            guard current == generation else { return }
            let old = reset ? [] : movies
            var seen = Set(old.map(\.id))
            movies = old + result.results.filter { seen.insert($0.id).inserted }
            page = next; hasMore = next < min(result.total_pages ?? next, 500)
        } catch is CancellationError { }
        catch { if current == generation { self.error = error.localizedDescription } }
    }
}

@MainActor struct Poster: View {
    let movie: Movie
    let api: FrameAPI
    var fills = false
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            Rectangle().fill(Color.white.opacity(0.08))
            if let image { Image(uiImage: image).resizable().aspectRatio(contentMode:fills ? .fill : .fit) }
            else { Image(systemName: "film").font(.largeTitle).foregroundStyle(.secondary) }
        }
        .accessibilityLabel(movie.title)
        .task(id: movie.poster_path) {
            guard let path = movie.poster_path else { return }
            if let bytes = try? await api.image(path) { image = UIImage(data: bytes) }
        }
    }
}

@MainActor struct MovieScreen: View {
    let movie: Movie
    @EnvironmentObject private var model: AppState
    @State private var ticket: PlaybackTicket?
    @State private var qualityMenu = false
    @State private var busy = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Poster(movie: movie, api: model.api).frame(height: 320).clipShape(RoundedRectangle(cornerRadius: 16))
                Text(movie.title).font(.largeTitle.bold())
                HStack { Text(movie.year); if let rating = movie.vote_average { Label(String(format: "%.1f", rating), systemImage: "star.fill") } }.foregroundStyle(.secondary)
                HStack {
                    Button { model.player = PlayerRequest(movie: movie, download: nil) } label: { Label("Watch", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                    Button {
                        busy = true
                        Task {
                            defer { busy = false }
                            do { ticket = try await model.api.ticket(for: movie); qualityMenu = true }
                            catch { model.error = error.localizedDescription }
                        }
                    } label: { Label("Download", systemImage: "arrow.down") }.buttonStyle(.bordered).disabled(busy)
                    if busy { ProgressView() }
                }
                Text(movie.overview ?? "").font(.body).foregroundStyle(.secondary)
                Text("Audio and subtitle choices depend on the source. Downloads include available HLS audio tracks and subtitles. Large movies may take several gigabytes.")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding().frame(maxWidth: 700).frame(maxWidth: .infinity)
        }
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Download quality", isPresented: $qualityMenu, titleVisibility: .visible) {
            Button("Auto") { model.downloads.begin(movie: movie, api: model.api, variantID: nil) }
            ForEach(ticket?.sortedVariants ?? []) { variant in
                Button(variant.label) { model.downloads.begin(movie: movie, api: model.api, variantID: variant.id) }
            }
            Button("Cancel", role: .cancel) { }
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
                let items = model.owner.map(downloads.forOwner) ?? []
                if items.isEmpty { ContentUnavailableView("No downloads yet", systemImage: "arrow.down.circle", description: Text("Find a movie in Discover and choose Download.")) }
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment:.top) {
                            if let filename=item.artworkFilename, let image=UIImage(contentsOfFile:Downloads.directory.appendingPathComponent(filename).path) {
                                Image(uiImage:image).resizable().scaledToFit().frame(width:64,height:96).clipShape(RoundedRectangle(cornerRadius:6))
                            }
                            VStack(alignment:.leading,spacing:6) {
                                Text(item.movie.displayTitle).font(.headline)
                                Text(item.movie.overview ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(3)
                            }
                        }
                        Text("\(item.movie.year) · \(item.quality)").font(.caption).foregroundStyle(.secondary)
                        switch item.status {
                        case .ready:
                            Button { model.player = PlayerRequest(movie: item.movie, download: item) } label: { Label("Watch offline", systemImage: "play.fill") }
                        case .preparing: ProgressView("Preparing download…")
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
                        if item.status == .ready, let warning = item.error { Text(warning).font(.caption).foregroundStyle(.orange) }
                    }.padding(.vertical, 8)
                    .swipeActions { Button("Delete", role: .destructive) { deleting = item } }
                    .contextMenu { Button("Delete download", role: .destructive) { deleting = item } }
                }
            }
            .navigationTitle("Downloads")
            .confirmationDialog("Delete this downloaded movie?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Delete download", role: .destructive) { if let item = deleting { Task { await downloads.remove(item) } }; deleting = nil }
                Button("Cancel", role: .cancel) { deleting = nil }
            }
            .alert("Downloads", isPresented: Binding(get: { downloads.storageError != nil }, set: { if !$0 { downloads.storageError = nil } })) {
                Button("OK") { downloads.storageError = nil }
            } message: { Text(downloads.storageError ?? "") }
        }
    }
}

#endif
