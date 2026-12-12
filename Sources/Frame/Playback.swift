#if os(iOS)
import SwiftUI
import AVKit
import AVFoundation
import Combine
#if SWIFT_PACKAGE
import FrameCore
#endif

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
    @Published var playing = false
    @Published var speed: Float = 1
    private var readyToRecord = false
    private var rateObservation: NSKeyValueObservation?
    private var generation = 0
    private var lastSaved = -1
    private var captionCache: [String: [CaptionCue]] = [:]

    init(api: FrameAPI, request: PlayerRequest, household: Household? = nil) {
        self.api = api; self.request = request
        self.household = household
        progressKey = "playback.\(api.configuration.key).\(api.account?.id ?? "").\(api.selectedProfileID ?? "").\(request.movie.playbackKey)"
        player.allowsExternalPlayback = true
        rateObservation = player.observe(\.timeControlStatus, options:[.new]) { [weak self] player, _ in
            let paused = player.timeControlStatus == .paused
            Task { @MainActor in
                self?.playing = !paused
                if paused { self?.savePosition() }
            }
        }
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
        readyToRecord = false; loading = true; error = nil
        defer { if current == generation { loading = false } }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
            let asset: AVURLAsset
            if let download = request.download {
                guard !download.licenceExpired else { throw FrameError.server("Offline licence expired. Connect and renew this download.") }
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
        readyToRecord = false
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
            audioOptions = a.map { asset.assetCache?.mediaSelectionOptions(in:$0) ?? $0.options } ?? []
            subtitleOptions = s.map { asset.assetCache?.mediaSelectionOptions(in:$0) ?? $0.options } ?? []
            if let a {
                let preferred = household?.active?.raw["playback"]?.object?["audio"]?.string ?? "en"
                let option = audioOptions.first { $0.displayName == selectedAudio }
                    ?? audioOptions.first {selectedAudio.isEmpty && $0.extendedLanguageTag?.hasPrefix(preferred) == true}
                    ?? item.currentMediaSelection.selectedMediaOption(in: a)
                if let option { item.select(option, in: a); selectedAudio = option.displayName }
            }
            if selectedSubtitle == "off", let lang=household?.active?.raw["playback"]?.object?["subtitles"]?.string, lang != "off" {
                if let option=s?.options.first(where:{$0.extendedLanguageTag?.hasPrefix(lang) == true}) {selectedSubtitle="native:"+option.displayName}
            }
            restoreSubtitle(item)
            if position > 0 { _ = await player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
            guard current == generation, !Task.isCancelled else { return }
            readyToRecord = true
            if play { player.playImmediately(atRate: speed) }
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
        if let download = request.download, download.licenceExpired {
            if error == nil { player.pause(); error = "Offline licence expired. Renew the download while connected." }
            return
        }
        position = seconds
        let length = player.currentItem?.duration.seconds ?? 0
        if length.isFinite { duration = length }
        captionText = cues.filter { $0.start <= seconds && seconds < $0.end }.map(\.text).joined(separator: "\n")
        let bucket = Int(seconds / 10)
        if bucket != lastSaved { lastSaved = bucket; savePosition() }
    }
    func savePosition() {
        guard readyToRecord else { return }
        let position = player.currentTime().seconds
        let duration = player.currentItem?.duration.seconds ?? .nan
        if position.isFinite, position >= 0 {
            UserDefaults.standard.set(duration.isFinite && position >= duration - min(5, duration * 0.02) ? 0 : position, forKey: progressKey)
            if duration.isFinite { household?.record(request.movie,time:position,duration:duration) }
        }
    }
    func seek(_ seconds: Double) {
        guard duration > 0 else { return }
        player.seek(to: CMTime(seconds: min(duration,max(0,seconds)), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
    func toggle() {
        if playing { player.pause(); savePosition() }
        else { player.playImmediately(atRate:speed) }
    }
    func speed(_ rate: Float) { speed = rate; player.defaultRate = rate; if playing { player.rate = rate } }
    func stop() {
        savePosition(); readyToRecord = false; generation += 1
        operation?.cancel(); renewal?.cancel(); captionOperation?.cancel(); status = nil
        player.pause(); player.replaceCurrentItem(with: nil)
        if let observer { player.removeTimeObserver(observer); self.observer = nil }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

// AVPlayerLayer, PiP and the system route picker provide the native video and
// route surfaces. Transport, tracks, captions and settings are SwiftUI views.
final class VideoSurface: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var video: AVPlayerLayer { layer as! AVPlayerLayer }
}
@MainActor final class PictureController: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    private var controller: AVPictureInPictureController?
    private var observation: NSKeyValueObservation?
    @Published var possible = false
    func attach(_ layer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        controller = AVPictureInPictureController(playerLayer:layer)
        controller?.delegate = self
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
        observation = controller?.observe(\.isPictureInPicturePossible, options:[.initial,.new]) { [weak self] pip, _ in
            let value = pip.isPictureInPicturePossible
            Task { @MainActor in self?.possible = value }
        }
    }
    func toggle() {
        guard let controller else { return }
        if controller.isPictureInPictureActive { controller.stopPictureInPicture() }
        else { controller.startPictureInPicture() }
    }
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) { completionHandler(true) }
}
struct VideoCanvas: UIViewRepresentable {
    let player: AVPlayer
    let picture: PictureController
    func makeUIView(context: Context) -> VideoSurface {
        let surface = VideoSurface()
        surface.video.videoGravity = .resizeAspect
        surface.video.player = player
        picture.attach(surface.video)
        return surface
    }
    func updateUIView(_ view: VideoSurface, context: Context) { }
}
struct AirPlayPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .white; picker.activeTintColor = .systemMint; picker.prioritizesVideoDevices = true
        return picker
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
@MainActor struct PlayerScreen: View {
    let request: PlayerRequest
    let household: Household?
    @EnvironmentObject var model: AppState
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var phase
    @StateObject private var playback: Playback
    @StateObject private var picture = PictureController()
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var interaction = 0
    @State private var optionsOpen = false
    @State private var controls = true
    @State private var scrubbing: Double?
    @State private var advanced = false
    @AppStorage("captionSize") private var captionSize = 22.0
    @ScaledMetric(relativeTo:.body) private var captionScale: CGFloat = 1
    init(api: FrameAPI, request: PlayerRequest, household: Household? = nil) {
        self.request = request; self.household = household
        _playback = StateObject(wrappedValue: Playback(api:api, request:request, household:household))
    }
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoCanvas(player: playback.player, picture:picture).ignoresSafeArea().accessibilityHidden(true)
            Button { interaction += 1; controls.toggle() } label: { Color.clear.contentShape(Rectangle()) }
                .buttonStyle(.plain).accessibilityLabel(controls ? "Hide playback controls" : "Show playback controls")
            if controls {
                VStack(spacing:0) {
                    HStack(spacing:8) {
                        icon("chevron.down","Close player"){dismiss()}
                        VStack(alignment:.leading,spacing:2) {
                            Text(request.movie.title).font(.headline).lineLimit(2)
                            if request.movie.mediaType != "movie" {
                                Text("S\(request.movie.season) E\(request.movie.episode)" + (request.movie.episodeTitle.map { " · " + $0 } ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength:0)
                        if picture.possible { icon("pip.enter","Picture in Picture"){picture.toggle()} }
                        AirPlayPicker().frame(width:44,height:44).accessibilityLabel("AirPlay")
                    }.padding(.horizontal,12).padding(.bottom,12)
                    .background(LinearGradient(colors:[.black.opacity(0.92),.black.opacity(0.7),.clear],startPoint:.top,endPoint:.bottom).ignoresSafeArea(edges:.top))
                    Spacer(minLength:0)
                    GlassEffectContainer(spacing: 16) {
                    HStack(spacing: 24) {
                        icon("gobackward.10","Back 10 seconds") { playback.seek(playback.position - 10) }
                        Button { interaction += 1; playback.toggle() } label: {
                            Image(systemName:playback.playing ? "pause.fill" : "play.fill")
                                .font(.title2.bold()).foregroundStyle(.black).frame(width:68,height:68).background(.mint.gradient,in:Circle())
                        }.buttonStyle(.plain).accessibilityLabel(playback.playing ? "Pause" : "Play")
                        icon("goforward.10","Forward 10 seconds") { playback.seek(playback.position + 10) }
                    }.font(.title3.bold())
                    }.shadow(color: .black.opacity(0.5), radius: 6)
                    Spacer(minLength:0)
                    VStack(alignment:.leading,spacing:0) {
                        skips
                        Slider(value:Binding(get:{ min(playback.duration,max(0,scrubbing ?? playback.position)) },set:{scrubbing=$0}),in:0...max(1,playback.duration),onEditingChanged:{ editing in
                            interaction += 1
                            if !editing, let seconds=scrubbing {playback.seek(seconds);scrubbing=nil}
                        }).accessibilityLabel("Playback position").accessibilityIdentifier("scrubber").tint(.mint)
                        HStack(spacing:6) {
                            Text(clock(scrubbing ?? playback.position)).accessibilityIdentifier("elapsed")
                            Text("−" + clock(playback.duration - (scrubbing ?? playback.position))).foregroundStyle(.secondary)
                            Spacer()
                            Button { optionsOpen = true } label: { Label("Options",systemImage:"slider.horizontal.3").frame(minHeight:44) }
                                .buttonStyle(.glass).accessibilityLabel("Playback options")
                        }.font(.subheadline.monospacedDigit())
                    }.padding(.horizontal,20).padding(.top,18)
                    .background(LinearGradient(colors:[.clear,.black.opacity(0.8),.black],startPoint:.top,endPoint:.bottom).ignoresSafeArea(edges:.bottom))
                }
            }
            if !playback.captionText.isEmpty {
                VStack { Spacer(); Text(playback.captionText).font(.system(size:captionSize * captionScale,weight:.semibold))
                    .multilineTextAlignment(.center).padding(6).background(.black.opacity(0.85)).padding(.bottom,controls ? 116 : 24) }.allowsHitTesting(false)
            }
            if playback.loading { ProgressView().accessibilityLabel("Loading video") }
            if let error = playback.error {
                VStack { Text(error); Button("Retry"){playback.start()}; Button("Close"){dismiss()} }
                    .padding().background(.black,in:RoundedRectangle(cornerRadius:12))
            }
        }.foregroundStyle(.white)
        .sheet(isPresented:$optionsOpen) {
            NavigationStack { List {
                            Menu("Speed") { ForEach([0.5,0.75,1,1.25,1.5,2],id:\.self) { rate in Button(String(format:"%.2gx",rate)) { playback.speed(Float(rate)) } } }
                            Menu("Audio") {
                                if playback.audioOptions.isEmpty { Text("Original audio") }
                                ForEach(Array(playback.audioOptions.enumerated()),id:\.offset) { _,opt in Button(opt.displayName){playback.setAudio(opt)} }
                            }
                            Menu("Captions") {
                                Button("Off"){playback.setNativeSubtitle(nil)}
                                ForEach(Array(playback.subtitleOptions.enumerated()),id:\.offset) { _,opt in Button(opt.displayName){playback.setNativeSubtitle(opt)} }
                                ForEach(playback.externalCaptions,id:\.id) { opt in Button(opt.label){playback.setExternalSubtitle(opt.id)} }
                            }
                            if !playback.isOffline, let choices=playback.ticket?.sortedVariants, !choices.isEmpty {
                                    Menu("Quality"){Button("Auto"){playback.setQuality("auto")};ForEach(choices){v in Button(v.label){playback.setQuality(v.id)}}}
                            }

            }.navigationTitle("Playback options").navigationBarTitleDisplayMode(.inline)
             .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Done") { optionsOpen=false } } }
            }.presentationDetents([.medium,.large]).presentationDragIndicator(.visible)
        }
        .onChange(of:playback.playing) { _, playing in if !playing { controls=true }; interaction += 1 }
        .onChange(of:optionsOpen) { _,_ in interaction += 1 }
        .task(id:"\(interaction)-\(controls)-\(voiceOver)") {
            guard controls, playback.playing, !voiceOver, !optionsOpen, scrubbing == nil else {return}
            do { try await Task.sleep(for:.seconds(5)) } catch {return}
            guard playback.playing, scrubbing == nil, !optionsOpen else {return}
            withAnimation(reduceMotion ? nil : .easeOut(duration:0.18)) {controls=false}
        }
        .task { playback.start() }
        .onDisappear { playback.stop() }
        .onChange(of:phase) { _, phase in if phase != .active { playback.savePosition() } }
        .onReceive(NotificationCenter.default.publisher(for:.AVPlayerItemDidPlayToEndTime)) { note in
            guard let item = note.object as? AVPlayerItem, item === playback.player.currentItem else { return }
            playback.savePosition()
            if household?.active?.autoNext == true { playNext() }
        }
    }
    @ViewBuilder private var skips: some View {
        HStack {
            if let marker = playback.ticket?.recap ?? request.download?.savedRecap, marker.contains(playback.position) {
                Button("Skip recap"){playback.seek(marker.end)}
            }
            if let marker = playback.ticket?.intro ?? request.download?.savedIntro, marker.contains(playback.position) {
                Button("Skip intro"){playback.seek(marker.end)}
            } else if let marker = household?.intro(for:request.movie), playback.position >= marker.0 && playback.position < marker.1 {
                Button("Skip intro"){playback.seek(marker.1)}
            }
            if next != nil, playback.duration > 0, playback.duration - playback.position < 15 { Button("Next episode"){playNext()} }
        }
    }
    private var next: Movie? {
        var m = request.movie
        guard m.mediaType != "movie", m.episode < (m.episodeCount ?? 0) else {return nil}
        m.episode += 1; m.episodeTitle = nil
        if model.phase == .offline { return model.visibleDownloads.first { $0.movie.playbackKey == m.playbackKey && $0.status == .ready && !$0.licenceExpired }?.movie }
        return m
    }
    private func playNext() { if !advanced, let next { advanced=true; model.play(next) } }
    private func icon(_ symbol:String,_ name:String,action:@escaping ()->Void) -> some View {
        Button { interaction += 1; action() } label: { Image(systemName:symbol).frame(minWidth:44,minHeight:44) }.buttonStyle(.glass).buttonBorderShape(.circle).accessibilityLabel(name)
    }
    private func clock(_ seconds:Double) -> String {
        let value = Int(max(0, seconds.isFinite ? seconds : 0))
        return value >= 3600 ? String(format:"%d:%02d:%02d",value/3600,value/60%60,value%60) : String(format:"%d:%02d",value/60,value%60)
    }
}
#endif
