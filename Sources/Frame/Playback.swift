#if os(iOS)
import SwiftUI
import AVKit
import AVFoundation
import Combine
import FrameCore

struct PlayerRequest: Identifiable {
    let id = UUID()
    let movie: Movie
    let download: SavedMovie?
}

@MainActor
final class Playback: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var ticket: PlaybackTicket?
    @Published private(set) var audioOptions: [AVMediaSelectionOption] = []
    @Published private(set) var subtitleOptions: [AVMediaSelectionOption] = []
    @Published private(set) var externalCaptions: [(id: String, label: String)] = []
    @Published var selectedAudio = ""
    @Published var selectedSubtitle = "off"
    @Published var selectedQuality = "auto"
    @Published var captionText = ""
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var error: String?
    @Published private(set) var loading = false
    private var audioGroup: AVMediaSelectionGroup?
    private var subtitleGroup: AVMediaSelectionGroup?
    private var cues: [CaptionCue] = []
    private var observer: Any?
    private var status: NSKeyValueObservation?
    private var renewal: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var captionOperation: Task<Void, Never>?
    private let api: FrameAPI
    private let request: PlayerRequest
    private let progressKey: String
    private let household: Household?
    private var generation = 0
    private var lastSaved = -1
    private var captionCache: [String: [CaptionCue]] = [:]

    init(api: FrameAPI, request: PlayerRequest, household: Household? = nil) {
        self.api = api; self.request = request
        self.household = household
        progressKey = "playback.\(api.configuration.key).\(api.account?.id ?? "").\(api.selectedProfileID ?? "").\(request.movie.playbackKey)"
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor in self?.tick(time.seconds) }
        }
    }
    var isOffline: Bool { request.download != nil }
    func start() {
        operation?.cancel()
        operation = Task { await connect() }
    }
    private func connect(autoplay: Bool = true) async {
        generation += 1; let current = generation
        loading = true; error = nil
        defer { if current == generation { loading = false } }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
            let asset: AVURLAsset
            if let download = request.download {
                guard download.status == .ready, let url = download.localURL, FileManager.default.fileExists(atPath: url.path) else { throw FrameError.missingDownload }
                asset = AVURLAsset(url: url)
                if url.pathExtension == "movpkg", asset.assetCache?.isPlayableOffline != true { throw FrameError.missingDownload }
                externalCaptions = download.captions.map { ($0.id, $0.label) }
                for caption in download.captions {
                    if let data = try? String(contentsOf: Downloads.directory.appendingPathComponent(caption.filename), encoding: .utf8) {
                        captionCache[caption.id] = WebVTT.parse(data)
                    }
                }
            } else {
                let fresh = try await api.ticket(for: request.movie)
                try Task.checkCancellation()
                guard current == generation else { return }
                ticket = fresh
                externalCaptions = fresh.subtitles.map { ($0.id, $0.label) }
                let url = fresh.variants.first { $0.id == selectedQuality }?.proxyUrl ?? fresh.proxyUrl
                asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: api.relayAssetCookies()])
                scheduleRenewal(fresh)
            }
            let position = player.currentTime().seconds
            let saved = household?.historyPosition(request.movie) ?? UserDefaults.standard.double(forKey: progressKey)
            await replace(asset, position: position.isFinite && position > 0 ? position : saved, play: autoplay, generation: current)
        } catch is CancellationError { }
        catch { if current == generation { self.error = error.localizedDescription } }
    }
    private func replace(_ asset: AVURLAsset, position: Double, play: Bool, generation current: Int) async {
        let item = AVPlayerItem(asset: asset)
        guard current == generation, !Task.isCancelled else { return }
        player.replaceCurrentItem(with: item)
        status = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in self?.error = "This stream could not play. Retry, or reconnect if your secure session has expired." }
        }
        do {
            let a = try await asset.loadMediaSelectionGroup(for: .audible)
            let s = try await asset.loadMediaSelectionGroup(for: .legible)
            guard current == generation, !Task.isCancelled else { return }
            audioGroup = a; subtitleGroup = s
            audioOptions = a?.options ?? []; subtitleOptions = s?.options ?? []
            if let a {
                let preferred = household?.active?.raw["playback"]?.object?["audio"]?.string ?? "en"
                let option = a.options.first { $0.displayName == selectedAudio }
                    ?? a.options.first {selectedAudio.isEmpty && $0.extendedLanguageTag?.hasPrefix(preferred) == true}
                    ?? item.currentMediaSelection.selectedMediaOption(in: a)
                if let option { item.select(option, in: a); selectedAudio = option.displayName }
            }
            if selectedSubtitle == "off", let lang=household?.active?.raw["playback"]?.object?["subtitles"]?.string, lang != "off" {
                if let option=s?.options.first(where:{$0.extendedLanguageTag?.hasPrefix(lang) == true}) {selectedSubtitle="native:"+option.displayName}
            }
            restoreSubtitle(item)
            if position > 0 { _ = await player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
            guard current == generation, !Task.isCancelled else { return }
            if play { player.play() }
        } catch { if current == generation { self.error = "The stream's audio or subtitle information could not load. Retry playback." } }
    }
    func setQuality(_ id: String) {
        guard !isOffline, let ticket else { return }
        guard id == "auto" || ticket.variants.contains(where: { $0.id == id }) else { return }
        selectedQuality = id; error = nil
        let time = player.currentTime().seconds, playing = player.timeControlStatus != .paused
        generation += 1; let current = generation
        operation?.cancel()
        operation = Task {
            loading = true
            defer { if current == generation { loading = false } }
            let url = ticket.variants.first { $0.id == id }?.proxyUrl ?? ticket.proxyUrl
            let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: api.relayAssetCookies()])
            await replace(asset, position: time.isFinite ? time : 0, play: playing, generation: current)
        }
    }
    func setAudio(_ option: AVMediaSelectionOption) {
        guard let group = audioGroup else { return }
        player.currentItem?.select(option, in: group); selectedAudio = option.displayName
    }
    func setNativeSubtitle(_ option: AVMediaSelectionOption?) {
        captionOperation?.cancel(); cues = []; captionText = ""
        if let group = subtitleGroup { player.currentItem?.select(option, in: group) }
        selectedSubtitle = option.map { "native:" + $0.displayName } ?? "off"
    }
    private func restoreSubtitle(_ item: AVPlayerItem) {
        if let group = subtitleGroup {
            let name = selectedSubtitle.hasPrefix("native:") ? String(selectedSubtitle.dropFirst(7)) : ""
            item.select(group.options.first { $0.displayName == name }, in: group)
        }
    }
    func setExternalSubtitle(_ id: String) {
        captionOperation?.cancel()
        if let group = subtitleGroup { player.currentItem?.select(nil, in: group) }
        selectedSubtitle = id; captionText = ""; cues = []
        captionOperation = Task {
            do {
                if let cached = captionCache[id] { cues = cached; return }
                guard !isOffline, let track = ticket?.subtitles.first(where: { $0.id == id }) else { throw FrameError.missingDownload }
                let data = try await api.relayData(track.url)
                try Task.checkCancellation()
                guard selectedSubtitle == id, let text = String(data: data, encoding: .utf8) else { return }
                let parsed = WebVTT.parse(text); captionCache[id] = parsed; cues = parsed
            } catch is CancellationError { }
            catch { self.error = "These subtitles could not load. \(error.localizedDescription)" }
        }
    }
    private func scheduleRenewal(_ ticket: PlaybackTicket) {
        renewal?.cancel()
        let delay = max(30, ticket.expiresAt - Date().timeIntervalSince1970 - 120)
        renewal = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
            guard let self else { return }
            self.renewal = nil
            let paused = self.player.timeControlStatus == .paused
            // Renew the title-scoped relay URLs before they expire, preserving position and settings.
            await self.connect(autoplay: !paused)
        }
    }
    private func tick(_ seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        position = seconds
        let length = player.currentItem?.duration.seconds ?? 0
        if length.isFinite { duration = length }
        captionText = cues.filter { $0.start <= seconds && seconds < $0.end }.map(\.text).joined(separator: "\n")
        let bucket = Int(seconds / 10)
        if bucket != lastSaved { lastSaved = bucket; savePosition() }
    }
    private func savePosition() {
        let position = player.currentTime().seconds
        let duration = player.currentItem?.duration.seconds ?? .nan
        if position.isFinite, position >= 0 {
            UserDefaults.standard.set(duration.isFinite && duration - position < 20 ? 0 : position, forKey: progressKey)
            if duration.isFinite { household?.record(request.movie,time:position,duration:duration) }
        }
    }
    func stop() {
        savePosition(); generation += 1
        operation?.cancel(); renewal?.cancel(); captionOperation?.cancel(); status = nil
        player.pause(); player.replaceCurrentItem(with: nil)
        if let observer { player.removeTimeObserver(observer); self.observer = nil }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

@MainActor struct NativePlayer: UIViewControllerRepresentable {
    let player: AVPlayer
    let caption: String
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        let label = context.coordinator.label
        if let overlay = controller.contentOverlayView {
            overlay.addSubview(label); label.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
                label.leadingAnchor.constraint(greaterThanOrEqualTo: overlay.leadingAnchor, constant: 24),
                label.trailingAnchor.constraint(lessThanOrEqualTo: overlay.trailingAnchor, constant: -24),
                label.bottomAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.bottomAnchor, constant: -64)
            ])
        }
        return controller
    }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        context.coordinator.label.text = caption
        let size=UserDefaults.standard.double(forKey:"captionSize")
        context.coordinator.label.font = .systemFont(ofSize: size > 0 ? min(40,max(16,size)) : 22,weight:.semibold)
        context.coordinator.label.isHidden = caption.isEmpty
    }
    final class Coordinator {
        let label: UILabel = {
            let label = UILabel(); label.numberOfLines = 0; label.textAlignment = .center
            label.textColor = .white; label.font = .preferredFont(forTextStyle: .title3)
            label.adjustsFontForContentSizeCategory = true
            label.backgroundColor = UIColor.black.withAlphaComponent(0.75); label.layer.cornerRadius = 5
            label.clipsToBounds = true; label.isAccessibilityElement = true
            return label
        }()
    }
}

@MainActor struct PlayerScreen: View {
    let request: PlayerRequest
    @StateObject private var playback: Playback
    let household: Household?
    @EnvironmentObject private var model: AppState
    @State private var advanced = false
    @Environment(\.dismiss) private var dismiss
    init(api: FrameAPI, request: PlayerRequest, household: Household? = nil) {
        self.request = request
        self.household = household
        _playback = StateObject(wrappedValue: Playback(api: api, request: request, household: household))
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                NativePlayer(player: playback.player, caption: playback.captionText)
                    .overlay { if playback.loading { ProgressView().tint(.white) } }
                if let error = playback.error {
                    Text(error).font(.callout).foregroundStyle(.orange).padding(.horizontal)
                    Button("Retry playback") { playback.start() }
                }
                if let marker = household?.intro(for: request.movie), playback.position >= marker.0, playback.position < marker.1 {
                    Button("Skip intro") { playback.player.seek(to:CMTime(seconds:marker.1,preferredTimescale:600)) }
                }
                if nextMovie != nil, playback.duration > 0, playback.duration-playback.position <= 15 {
                    HStack {
                        Text("Next episode in \(max(0,Int(playback.duration-playback.position)))s").font(.callout)
                        Spacer()
                        Button("Play next") {playNext()}.buttonStyle(.borderedProminent)
                    }.padding(.horizontal)
                }
                HStack {
                    Menu {
                        if playback.isOffline { Text("Downloaded quality") }
                        else {
                            Button("Auto" + (playback.selectedQuality == "auto" ? " ✓" : "")) { playback.setQuality("auto") }
                            ForEach(playback.ticket?.sortedVariants ?? []) { variant in
                                Button(variant.label + (playback.selectedQuality == variant.id ? " ✓" : "")) { playback.setQuality(variant.id) }
                            }
                        }
                    } label: { Label("Quality", systemImage: "slider.horizontal.3") }
                    Spacer()
                    Menu {
                        if playback.audioOptions.isEmpty { Text("Original audio") }
                        ForEach(Array(playback.audioOptions.enumerated()), id: \.offset) { _, option in
                            Button(option.displayName + (playback.selectedAudio == option.displayName ? " ✓" : "")) { playback.setAudio(option) }
                        }
                    } label: { Label("Audio", systemImage: "waveform") }
                    Spacer()
                    Menu {
                        Button("Off" + (playback.selectedSubtitle == "off" ? " ✓" : "")) { playback.setNativeSubtitle(nil) }
                        ForEach(Array(playback.subtitleOptions.enumerated()), id: \.offset) { _, option in
                            Button(option.displayName + (playback.selectedSubtitle == "native:" + option.displayName ? " ✓" : "")) { playback.setNativeSubtitle(option) }
                        }
                        ForEach(playback.externalCaptions, id: \.id) { caption in
                            Button(caption.label + (playback.selectedSubtitle == caption.id ? " ✓" : "")) { playback.setExternalSubtitle(caption.id) }
                        }
                    } label: { Label("Subtitles", systemImage: "captions.bubble") }
                }.font(.callout).padding(.horizontal).padding(.bottom)
                Menu("Playback speed") {
                    ForEach([0.5,0.75,1,1.25,1.5,2],id:\.self) { speed in
                        Button(String(format:"%.2g×",speed)) { playback.player.rate = Float(speed) }
                    }
                }.padding(.bottom,8)
            }
            .background(.black)
            .navigationTitle(request.movie.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
        .task { playback.start() }
        .onChange(of:playback.position) {_,position in
            if household?.active?.autoNext == true, playback.duration > 1, position >= playback.duration-0.5 {playNext()}
        }
        .onDisappear { playback.stop() }
        .preferredColorScheme(.dark)
    }
    private var nextMovie:Movie? {
        guard request.movie.mediaType != "movie",request.movie.episode < (request.movie.episodeCount ?? 0) else{return nil}
        var m=request.movie;m.episode += 1
        if request.download != nil {
            guard let owner=model.owner,model.downloads.forOwner(owner).contains(where:{$0.movie.playbackKey == m.playbackKey && $0.status == .ready}) else{return nil}
        }
        return m
    }
    private func playNext() {
        guard !advanced,let next=nextMovie else{return};advanced=true
        let saved=request.download == nil ? nil : model.owner.flatMap {owner in model.downloads.forOwner(owner).first{$0.movie.playbackKey == next.playbackKey && $0.status == .ready}}
        model.player=PlayerRequest(movie:next,download:saved)
    }
}

#endif
