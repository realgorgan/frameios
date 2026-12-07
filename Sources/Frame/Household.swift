#if os(iOS)
import Foundation
import Combine
#if SWIFT_PACKAGE
import FrameCore
#endif

struct Profile: Identifiable {
    var raw: [String: JSONValue]
    var id: String { raw["id"]?.string ?? "" }
    var name: String { raw["name"]?.string ?? "Profile" }
    var kids: Bool { raw["kids"]?.bool ?? false }
    var avatar: String { raw["avatar"]?.string ?? "sun" }
    var pinHash: String? { raw["pinHash"]?.string }
    var pinSalt: String? { raw["pinSalt"]?.string }
    var list: [Movie] { raw["list"]?.array?.compactMap(Movie.cloud) ?? [] }
    var history: [JSONValue] { raw["history"]?.array ?? [] }
    var dislikes: [String] { raw["dislikes"]?.array?.compactMap(\.string) ?? [] }
    var likes: [String] { raw["likes"]?.array?.compactMap(\.string) ?? [] }
    var autoNext: Bool { raw["playback"]?.object?["autoNext"]?.bool ?? true }
    static func make(name: String, kids: Bool = false) -> Profile {
        Profile(raw: ["id": .string(UUID().uuidString), "name": .string(String(name.prefix(24))), "avatar": .string("sun"),
                      "kids": .bool(kids), "list": .array([]), "history": .array([])])
    }
}

@MainActor final class Household: ObservableObject {
    struct Edit: Codable, Identifiable {
        var id = UUID(); let profileID: String; let field: String; let key: String?; let value: JSONValue
    }
    struct Cache: Codable { var root: JSONValue; var edits: [Edit] }
    struct Remote: Decodable { let revision: Int; let state: JSONValue? }
    struct Saved: Decodable { let revision: Int }
    @Published private(set) var root: JSONValue = .object([:])
    @Published var activeID: String?
    @Published private(set) var syncing = false
    @Published var error: String?
    private var edits: [Edit] = []
    private var namespace = ""
    private var api: FrameAPI?
    private var syncTask: Task<Void, Never>?
    private var networkAllowed = false
    var profiles: [Profile] { root.object?["profiles"]?.array?.compactMap { $0.object.map(Profile.init(raw:)) } ?? [] }
    var active: Profile? { profiles.first { $0.id == activeID } }
    var pending: Int { edits.count }
    private var cacheURL: URL { Downloads.directory.appendingPathComponent("profiles-" + namespace + ".json") }
    func attach(_ api: FrameAPI, online: Bool) async {
        self.api = api
        networkAllowed = online
        guard let account = api.account else { return }
        let next = api.configuration.key + "-" + account.id
        if next != namespace {
            syncTask?.cancel(); namespace = next; self.api = api; activeID = nil; edits = []
            if let data = try? Data(contentsOf: cacheURL), let cached = try? JSONDecoder().decode(Cache.self, from: data) {
                root = cached.root; edits = cached.edits
            } else {
                let profile = Profile.make(name: account.username)
                root = .object(["profiles": .array([.object(profile.raw)]), "preferences": .object([:])])
            }
        }
        if activeID == nil, let last = UserDefaults.standard.string(forKey: "profile." + namespace),
           let profile = profiles.first(where: { $0.id == last && $0.pinHash == nil }) {
            activeID = profile.id
        }
        api.selectedProfileID = activeID
        persist()
        if online && !api.isDemo { await sync() }
    }
    func lock() {networkAllowed=false;syncTask?.cancel();activeID=nil;api?.selectedProfileID=nil}
    func select(_ profile: Profile, pin: String) async throws {
        if let hash = profile.pinHash, let salt = profile.pinSalt {
            let derived = try await Task.detached { try Credential.derivePIN(pin, salt: salt) }.value
            guard derived == hash else { throw FrameError.server("Incorrect profile PIN.") }
        }
        activeID = profile.id; api?.selectedProfileID = profile.id
        UserDefaults.standard.set(profile.id, forKey: "profile." + namespace)
    }
    func editProfile(_ profile: Profile) {
        var metadata = profile.raw.filter { ["id","name","avatar","kids","pinHash","pinSalt"].contains($0.key) }
        if !profiles.contains(where: {$0.id == profile.id}) { metadata["list"] = .array([]); metadata["history"] = .array([]) }
        enqueue(Edit(profileID: profile.id, field: "profile", key: nil, value: .object(metadata)))
    }
    func removeProfile(_ profile: Profile) {
        guard profiles.count > 1 else { error = "Keep at least one profile."; return }
        enqueue(Edit(profileID:profile.id,field:"deleteProfile",key:nil,value:.null))
        if activeID == profile.id { activeID = nil }
    }
    func toggleList(_ movie: Movie) {
        guard let active else { return }
        enqueue(Edit(profileID:active.id,field:"list",key:movie.key,value: active.list.contains(where: {$0.key == movie.key}) ? .null : movie.cloudItem))
    }
    func feedback(_ movie: Movie, field: String) {
        guard let active, ["likes","dislikes","moreLike"].contains(field) else { return }
        let selected = active.raw[field]?.array?.contains(.string(movie.key)) ?? false
        enqueue(Edit(profileID:active.id,field:field,key:movie.key,value:selected ? .null : .string(movie.key)))
    }
    func record(_ movie: Movie, time: Double, duration: Double) {
        guard let active, time.isFinite, duration.isFinite, time >= 0, duration > 0 else { return }
        let value: JSONValue = .object(["key":.string(movie.playbackKey),"item":movie.cloudItem,"season":.number(Double(movie.season)),"episode":.number(Double(movie.episode)),"time":.number(time),"duration":.number(duration),"completed":.bool(time >= duration - min(5, duration * 0.02)),"updated":.number(Date().timeIntervalSince1970*1000)])
        enqueue(Edit(profileID:active.id,field:"history",key:movie.playbackKey,value:value))
    }
    func removeHistory(_ movie: Movie) {
        guard let active else { return }
        enqueue(Edit(profileID: active.id, field: "history", key: movie.playbackKey, value: .null))
    }
    func markWatched(_ movie: Movie) {
        let duration = historyEntry(movie)?["duration"]?.double ?? 1
        record(movie, time: duration, duration: duration)
    }
    func resumeItem(_ movie: Movie) -> Movie {
        guard movie.mediaType != "movie", let entry = active?.history.compactMap(\.object).first(where: {
            $0["item"].flatMap(Movie.cloud)?.key == movie.key && $0["completed"]?.bool != true
        }) else { return movie }
        var result = movie
        result.season = entry["season"]?.int ?? movie.season; result.episode = entry["episode"]?.int ?? movie.episode
        if let stored = entry["item"].flatMap(Movie.cloud) { result.episodeCount = stored.episodeCount; result.episodeTitle = stored.episodeTitle }
        return result
    }
    func historyEntry(_ movie: Movie) -> [String: JSONValue]? {
        active?.history.first { $0.object?["key"]?.string == movie.playbackKey }?.object
    }
    func progress(_ movie: Movie) -> Double {
        guard let entry = historyEntry(movie), let duration = entry["duration"]?.double, duration > 0 else { return 0 }
        return min(1, max(0, (entry["time"]?.double ?? 0) / duration))
    }
    func playbackPreference(_ name: String, value: JSONValue) {
        guard let active else { return }
        enqueue(Edit(profileID:active.id,field:"playback",key:name,value:value))
    }
    func intro(for movie: Movie) -> (Double, Double)? {
        guard let m = active?.raw["intros"]?.object?[movie.playbackKey]?.object,
              let a = m["start"]?.double, let b = m["end"]?.double else { return nil }
        return (a,b)
    }
    func historyPosition(_ movie: Movie) -> Double? {
        guard let entry=active?.history.first(where: { $0.object?["key"]?.string == movie.playbackKey })?.object else{return nil}
        return entry["completed"]?.bool == true ? 0 : entry["time"]?.double
    }
    private func enqueue(_ edit: Edit) {
        edits.removeAll { $0.profileID == edit.profileID && $0.field == edit.field && $0.key == edit.key }
        if api?.isDemo != true { edits.append(edit) }
        root = apply([edit], to: root); persist()
        guard api?.isDemo != true else { return }
        syncTask?.cancel()
        syncTask = Task { try? await Task.sleep(nanoseconds:1_000_000_000); if !Task.isCancelled { await sync() } }
    }
    private func apply(_ edits: [Edit], to value: JSONValue) -> JSONValue {
        var root = value.object ?? [:]
        var profiles = root["profiles"]?.array?.compactMap(\.object) ?? []
        for edit in edits {
            if edit.field == "deleteProfile" { if profiles.count > 1 { profiles.removeAll { $0["id"]?.string == edit.profileID } }; continue }
            if edit.field == "profile", let changes = edit.value.object {
                if let i = profiles.firstIndex(where: { $0["id"]?.string == edit.profileID }) { profiles[i].merge(changes) { _,new in new } }
                else if profiles.count < 6 { profiles.append(changes) }
                continue
            }
            guard let i = profiles.firstIndex(where: { $0["id"]?.string == edit.profileID }) else { continue }
            if edit.field == "playback", let key = edit.key {
                var p = profiles[i]["playback"]?.object ?? [:]; p[key] = edit.value; profiles[i]["playback"] = .object(p); continue
            }
            var list = profiles[i][edit.field]?.array ?? []
            let existing = list.first { element in
                if edit.field == "list" { return Movie.cloud(element)?.key == edit.key }
                return edit.field == "history" ? element.object?["key"]?.string == edit.key : element.string == edit.key
            }
            if edit.field == "history", edit.value != .null, let remote = existing?.object?["updated"]?.double,
               remote > (edit.value.object?["updated"]?.double ?? 0) { continue }
            list.removeAll { element in
                if edit.field == "list" { return Movie.cloud(element)?.key == edit.key }
                return edit.field == "history" ? element.object?["key"]?.string == edit.key : element.string == edit.key
            }
            if edit.value != .null { list.insert(edit.value,at:0) }
            profiles[i][edit.field] = .array(Array(list.prefix(edit.field == "history" ? 100 : edit.field == "moreLike" ? 50 : 250)))
        }
        root["profiles"] = .array(profiles.map(JSONValue.object))
        return .object(root)
    }
    private func persist() {
        guard !namespace.isEmpty else { return }
        do { try JSONEncoder().encode(Cache(root:root,edits:edits)).write(to:cacheURL,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication]) }
        catch { self.error = "Profile changes could not be saved on this device." }
    }
    func sync() async {
        guard networkAllowed, !syncing, let api, !namespace.isEmpty else { return }
        let accountNamespace = namespace; syncing = true
        defer { syncing = false }
        for _ in 0..<3 {
            do {
                let remote: Remote = try await api.request("api/state")
                guard namespace == accountNamespace else { return }
                let batch = edits
                var base = remote.state ?? root
                base = apply(batch,to:base)
                if batch.isEmpty && remote.state != nil { root = base; persist(); error = nil; return }
                let _: Saved = try await api.request("api/state",method:"PUT",body:["revision":remote.revision,"state":base.foundation])
                guard namespace == accountNamespace else { return }
                let ids = Set(batch.map(\.id)); edits.removeAll { ids.contains($0.id) }
                root = apply(edits,to:base); persist(); error = nil
                if edits.isEmpty { return }
            } catch is CancellationError { return }
            catch FrameError.conflict { continue }
            catch { self.error = "Changes saved on this device. Sync will retry when connected. \(error.localizedDescription)"; return }
        }
        error = FrameError.conflict.localizedDescription
    }
}
#endif
