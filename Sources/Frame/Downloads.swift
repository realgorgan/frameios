#if os(iOS)
import Foundation
import AVFoundation
import Combine
#if SWIFT_PACKAGE
import FrameCore
#endif

struct LocalCaption: Codable, Identifiable {
    let id: String
    let label: String
    let lang: String
    let filename: String
}

struct SavedMovie: Codable, Identifiable {
    enum Status: String, Codable { case preparing, downloading, paused, ready, failed }
    let id: UUID
    let owner: String
    let movie: Movie
    var quality: String
    let variantID: String?
    var profileID: String? = nil
    var artworkFilename: String? = nil
    var status: Status = .preparing
    var progress: Double = 0
    var relativePath: String?
    var captions: [LocalCaption] = []
    var error: String?
    var selectionCount = 1
    var completedSelections = 0
    var offlineGrant: Bool?
    var licenceExpiry: Double?
    var storedBytes: Int64?
    var savedIntro: PlaybackTicket.Interval?
    var savedRecap: PlaybackTicket.Interval?
    var licenceExpired: Bool {
        offlineGrant != true || (licenceExpiry.map { $0 <= Date().timeIntervalSince1970 } ?? false)
    }
    var localURL: URL? { relativePath.map { URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent($0) } }
}

@MainActor
final class Downloads: NSObject, ObservableObject {
    @Published private(set) var items: [SavedMovie] = []
    @Published var storageError: String?
    static let shared = Downloads()
    private var backgroundCompletions: [String: () -> Void] = [:]
    private var finishedSessions = Set<String>()
    private var verifying: [String: Int] = [:]
    func finishBackgroundEvents(for session: String, completion: @escaping () -> Void) {
        backgroundCompletions[session] = completion
        deliverCompletion(for: session)
    }
    private func deliverCompletion(for session: String) {
        guard finishedSessions.contains(session), verifying[session,default:0] == 0,
              let completion = backgroundCompletions.removeValue(forKey:session) else { return }
        finishedSessions.remove(session)
        completion()
    }
    private var preparing: [UUID: Task<Void, Never>] = [:]
    private var activeJobs = Set<UUID>()
    nonisolated static var directory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Offline", isDirectory: true)
    }
    private static var index: URL { directory.appendingPathComponent("index.json") }
    private lazy var hls: AVAssetDownloadURLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: (Bundle.main.bundleIdentifier ?? "Frame") + ".hls")
        c.isDiscretionary = false; c.sessionSendsLaunchEvents = true
        c.timeoutIntervalForResource = 14_000
        return AVAssetDownloadURLSession(configuration: c, assetDownloadDelegate: self, delegateQueue: .main)
    }()
    private lazy var files: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: (Bundle.main.bundleIdentifier ?? "Frame") + ".files")
        c.isDiscretionary = false; c.sessionSendsLaunchEvents = true; c.httpCookieStorage = nil
        c.timeoutIntervalForResource = 14_000
        return URLSession(configuration: c, delegate: self, delegateQueue: .main)
    }()
    private lazy var hlsWiFi: AVAssetDownloadURLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: (Bundle.main.bundleIdentifier ?? "Frame") + ".hls.wifi")
        c.isDiscretionary = false; c.sessionSendsLaunchEvents = true; c.allowsCellularAccess = false; c.timeoutIntervalForResource = 14_000
        return AVAssetDownloadURLSession(configuration:c,assetDownloadDelegate:self,delegateQueue:.main)
    }()
    private lazy var filesWiFi: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: (Bundle.main.bundleIdentifier ?? "Frame") + ".files.wifi")
        c.isDiscretionary = false; c.sessionSendsLaunchEvents = true; c.allowsCellularAccess = false; c.httpCookieStorage = nil; c.timeoutIntervalForResource = 14_000
        return URLSession(configuration:c,delegate:self,delegateQueue:.main)
    }()

    override init() {
        super.init()
        UserDefaults.standard.register(defaults:["downloadWiFiOnly":true])
        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            var folder = Self.directory
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: folder.path)
            if FileManager.default.fileExists(atPath: Self.index.path) {
                items = try JSONDecoder().decode([SavedMovie].self, from: Data(contentsOf: Self.index))
            }
        } catch { storageError = "Saved downloads could not be loaded. \(error.localizedDescription)" }
        _ = hls; _ = files; _ = hlsWiFi; _ = filesWiFi
        Task { await reconcile() }
    }
    func forOwner(_ owner: String) -> [SavedMovie] { items.filter { $0.owner == owner } }
    private func save() {
        do {
            try JSONEncoder().encode(items).write(to: Self.index, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { storageError = "Download information could not be saved. Free some space and retry." }
    }
    private func update(_ id: UUID, _ change: (inout SavedMovie) -> Void) {
        guard let n = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[n]); save()
    }
    private func allTasks() async -> [URLSessionTask] {
        let a: [URLSessionTask] = await withCheckedContinuation { continuation in hls.getAllTasks { continuation.resume(returning: $0) } }
        let b: [URLSessionTask] = await withCheckedContinuation { continuation in files.getAllTasks { continuation.resume(returning: $0) } }
        let c: [URLSessionTask] = await withCheckedContinuation { continuation in hlsWiFi.getAllTasks { continuation.resume(returning: $0) } }
        let d: [URLSessionTask] = await withCheckedContinuation { continuation in filesWiFi.getAllTasks { continuation.resume(returning: $0) } }
        return a + b + c + d
    }
    private func reconcile() async {
        let tasks = await allTasks()
        let active = Set(tasks.compactMap(\.taskDescription))
        activeJobs.formUnion(tasks.filter{$0.state == .running}.compactMap{ $0.taskDescription.flatMap(UUID.init(uuidString:)) })
        var finished: [UUID] = []
        for i in items.indices {
            if [.preparing, .downloading, .paused].contains(items[i].status), !active.contains(items[i].id.uuidString), preparing[items[i].id] == nil {
                if items[i].status == .downloading, let file = items[i].localURL, FileManager.default.fileExists(atPath:file.path) { finished.append(items[i].id) }
                else { items[i].status = .failed; items[i].error = "Download interrupted. Connect and retry." }
            }
            if items[i].status == .ready, let url = items[i].localURL, !FileManager.default.fileExists(atPath: url.path) {
                items[i].status = .failed; items[i].error = "iOS removed this download to free space. Download it again."
            }
        }
        for task in tasks where !items.contains(where: { $0.id.uuidString == task.taskDescription }) { task.cancel() }
        save()
        for id in finished { await verifyLocalAsset(id) }
    }
    func begin(movie: Movie, api: FrameAPI, variantID: String?) {
        guard let account = api.account, let profile = api.selectedProfileID else { return }
        let owner = api.configuration.key + ":" + account.id
        guard !items.contains(where: { $0.owner == owner && $0.profileID == profile && $0.movie.playbackKey == movie.playbackKey }) else { return }
        let id = UUID()
        items.append(SavedMovie(id: id, owner: owner, movie: movie, quality: "Auto", variantID: variantID))
        update(id) { $0.profileID = api.selectedProfileID }
        save()
        preparing[id] = Task { [weak self] in
            guard let self else { return }
            var launched = false
            defer { self.preparing[id] = nil; if !launched {self.activeJobs.remove(id)} }
            do {
                while self.activeJobs.count >= 2 {try await Task.sleep(nanoseconds:400_000_000)}
                try Task.checkCancellation(); self.activeJobs.insert(id)
                let wifiOnly = UserDefaults.standard.bool(forKey:"downloadWiFiOnly")
                let available = try Self.directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? Int64.max
                guard available > 256 * 1024 * 1024 else { throw FrameError.server("Free at least 256 MB before starting a download. Movies usually need substantially more space.") }
                let ticket = try await api.ticket(for: movie)
                guard let policy = ticket.download, policy.permitsClearOffline else {
                    throw FrameError.server("This provider has not granted offline playback for this title. Stream it while connected.")
                }
                self.update(id) {
                    $0.offlineGrant = true; $0.licenceExpiry = policy.expiresAt
                    $0.savedIntro = ticket.intro; $0.savedRecap = ticket.recap
                }
                let variant = ticket.variants.first { $0.id == variantID }
                guard variantID == nil || variant != nil else { throw FrameError.server("That quality is no longer available. Choose another quality.") }
                let url = variant?.proxyUrl ?? ticket.proxyUrl
                self.update(id) { $0.quality = variant?.label ?? "Auto" }
                if let path = movie.poster_path, let bytes = try? await api.image(path) {
                    let filename = id.uuidString + ".jpg"
                    if (try? bytes.write(to:Self.directory.appendingPathComponent(filename),options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])) != nil {
                        self.update(id) {$0.artworkFilename=filename}
                    }
                }
                // Save captions as real local files; expiring relay URLs are never used for offline playback.
                for track in ticket.subtitles {
                    try Task.checkCancellation()
                    do {
                        let data = try await api.relayData(track.url)
                        guard let text = String(data: data, encoding: .utf8), text.hasPrefix("WEBVTT") else { throw FrameError.invalidResponse }
                        let filename = id.uuidString + "-" + UUID().uuidString + ".vtt"
                        try data.write(to: Self.directory.appendingPathComponent(filename), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                        self.update(id) { $0.captions.append(LocalCaption(id: track.id, label: track.label, lang: track.lang, filename: filename)) }
                    } catch is CancellationError { throw CancellationError() }
                    catch { self.update(id) { $0.error = "Some subtitles could not be saved. Only downloaded subtitles will be available offline." } }
                }
                try Task.checkCancellation()
                guard self.items.contains(where: { $0.id == id }) else { return }
                let task: URLSessionTask
                if ticket.format == "hls" {
                    let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: api.relayAssetCookies()])
                    let preferred = asset.preferredMediaSelection
                    var selections = [preferred]
                    // Download each alternative audio/subtitle selection as well as the default selection.
                    for characteristic in [AVMediaCharacteristic.audible, .legible] {
                        if let group = try await asset.loadMediaSelectionGroup(for: characteristic) {
                            for option in group.options {
                                if let selection = preferred.mutableCopy() as? AVMutableMediaSelection {
                                    selection.select(option, in: group); selections.append(selection)
                                }
                            }
                        }
                    }
                    try Task.checkCancellation()
                    let session = wifiOnly ? self.hlsWiFi : self.hls
                    guard let download = session.aggregateAssetDownloadTask(with: asset, mediaSelections: selections,
                        assetTitle: movie.displayTitle, assetArtworkData: nil, options: nil) else {
                        throw FrameError.server("iOS could not create an offline download for this stream.")
                    }
                    self.update(id) { $0.selectionCount = selections.count }
                    task = download
                } else {
                    var request = URLRequest(url: url)
                    request.httpShouldHandleCookies = false
                    request.setValue(HTTPCookie.requestHeaderFields(with: api.relayAssetCookies())["Cookie"], forHTTPHeaderField: "Cookie")
                    task = (wifiOnly ? self.filesWiFi : self.files).downloadTask(with: request)
                }
                task.taskDescription = id.uuidString
                self.update(id) { $0.status = .downloading }
                launched = true
                task.resume()
            } catch is CancellationError { }
            catch { self.update(id) { $0.status = .failed; $0.error = error.localizedDescription } }
        }
    }
    func pause(_ item: SavedMovie) async {
        for task in await allTasks() where task.taskDescription == item.id.uuidString { task.suspend() }
        update(item.id) { $0.status = .paused }
    }
    func resume(_ item: SavedMovie) async {
        for task in await allTasks() where task.taskDescription == item.id.uuidString { task.resume() }
        update(item.id) { $0.status = .downloading }
    }
    func remove(_ item: SavedMovie) async {
        activeJobs.remove(item.id)
        preparing[item.id]?.cancel(); preparing[item.id] = nil
        for task in await allTasks() where task.taskDescription == item.id.uuidString { task.cancel() }
        let item = items.first(where: { $0.id == item.id }) ?? item
        do {
            if let filename=item.artworkFilename {try? FileManager.default.removeItem(at:Self.directory.appendingPathComponent(filename))}
            if let url = item.localURL, FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            for caption in item.captions {
                let url = Self.directory.appendingPathComponent(caption.filename)
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            }
            items.removeAll { $0.id == item.id }; save()
        } catch { storageError = "The download could not be deleted. \(error.localizedDescription)" }
    }
    func stop(owner: String) async {
        for item in forOwner(owner) where [.preparing, .downloading, .paused].contains(item.status) {
            preparing[item.id]?.cancel(); preparing[item.id] = nil
            for task in await allTasks() where task.taskDescription == item.id.uuidString { task.cancel() }
            update(item.id) { $0.status = .failed; $0.error = "Download stopped when you signed out. Connect and retry." }
        }
    }
    private func identify(_ task: URLSessionTask) -> UUID? { task.taskDescription.flatMap(UUID.init(uuidString:)) }
    private func verifyLocalAsset(_ id: UUID) async {
        guard let item = items.first(where: { $0.id == id }), item.status != .failed else { return }
        guard let url = item.localURL, FileManager.default.fileExists(atPath: url.path) else {
            update(id) { $0.status = .failed; $0.error = "The media file is missing. Connect and retry." }
            return
        }
        let asset = AVURLAsset(url: url)
        let playable = (try? await asset.load(.isPlayable)) == true
        let cached = url.pathExtension != "movpkg" || asset.assetCache?.isPlayableOffline == true
        update(id) {
            if playable && cached {
                let sidecars = ($0.captions.map(\.filename) + [$0.artworkFilename].compactMap { $0 })
                $0.storedBytes = sidecars.reduce(Self.bytes(at:url)) { $0 + Self.bytes(at:Self.directory.appendingPathComponent($1)) }
                $0.status = .ready; $0.progress = 1
            } else {
                $0.status = .failed; $0.error = "This download could not be played offline. Connect and retry."
            }
        }
    }
    private static func bytes(at url: URL) -> Int64 {
        let key: URLResourceKey = .fileSizeKey
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true {
            return Int64((try? url.resourceValues(forKeys: [key]).fileSize) ?? 0)
        }
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [key])
        var total: Int64 = 0
        while let file = files?.nextObject() as? URL {
            total += Int64((try? file.resourceValues(forKeys: [key]).fileSize) ?? 0)
        }
        return total
    }
    private func storeLocation(_ location: URL, id: UUID) {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).resolvingSymlinksInPath().standardizedFileURL.path + "/"
        guard location.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(home) else {
            update(id) { $0.status = .failed; $0.error = "iOS returned an invalid download location." }; return
        }
        update(id) { $0.relativePath = String(location.resolvingSymlinksInPath().standardizedFileURL.path.dropFirst(home.count)) }
    }
}

extension Downloads: AVAssetDownloadDelegate, URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, aggregateAssetDownloadTask task: AVAggregateAssetDownloadTask, willDownloadTo location: URL) {
        MainActor.assumeIsolated { if let id = self.identify(task) { self.storeLocation(location, id: id) } }
    }
    nonisolated func urlSession(_ session: URLSession, aggregateAssetDownloadTask task: AVAggregateAssetDownloadTask,
        didLoad timeRange: CMTimeRange, totalTimeRangesLoaded ranges: [NSValue], timeRangeExpectedToLoad expected: CMTimeRange, for selection: AVMediaSelection) {
        let denominator = expected.duration.seconds
        let numerator = ranges.reduce(0.0) { $0 + $1.timeRangeValue.duration.seconds }
        guard denominator > 0, numerator.isFinite else { return }
        Task { @MainActor in
            if let id = self.identify(task) {
                self.update(id) { $0.progress = min(0.99, (Double($0.completedSelections) + min(1, numerator / denominator)) / Double(max(1, $0.selectionCount))) }
            }
        }
    }
    nonisolated func urlSession(_ session: URLSession, aggregateAssetDownloadTask task: AVAggregateAssetDownloadTask, didCompleteFor mediaSelection: AVMediaSelection) {
        Task { @MainActor in if let id = self.identify(task) { self.update(id) { $0.completedSelections += 1 } } }
    }
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        Task { @MainActor in if let id = self.identify(downloadTask) {
            self.update(id) { $0.progress = min(0.99, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
        } }
    }
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // A URLSession temporary file must be moved before this delegate callback returns.
        guard let raw = downloadTask.taskDescription, let id = UUID(uuidString: raw) else { return }
        let destination = Self.directory.appendingPathComponent(id.uuidString + ".mp4")
        do {
            guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200,
                  let type = response.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
                  type.hasPrefix("video/") || type.hasPrefix("application/octet-stream") else {
                throw FrameError.server("Download authorization expired. Connect and retry.")
            }
            try FileManager.default.moveItem(at: location, to: destination)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: destination.path)
            MainActor.assumeIsolated {
                guard self.items.contains(where: { $0.id == id }) else { try? FileManager.default.removeItem(at: destination); return }
                self.storeLocation(destination, id: id)
            }
        } catch { Task { @MainActor in self.update(id) { $0.status = .failed; $0.error = error.localizedDescription } } }
    }
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated {
            guard let id = identify(task) else { return }
            activeJobs.remove(id)
            if let error {
                update(id) { $0.status = .failed; $0.error = "Download interrupted. Check your connection and free storage, then retry. \(error.localizedDescription)" }
                return
            }
            let identifier = session.configuration.identifier ?? ""
            verifying[identifier, default:0] += 1
            Task {
                await verifyLocalAsset(id)
                verifying[identifier, default:0] -= 1
                deliverCompletion(for:identifier)
            }
        }
    }
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        guard let identifier = session.configuration.identifier else { return }
        MainActor.assumeIsolated {
            finishedSessions.insert(identifier)
            deliverCompletion(for:identifier)
        }
    }
}

#endif
