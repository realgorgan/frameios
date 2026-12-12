#if os(iOS)
import SwiftUI
#if SWIFT_PACKAGE
import FrameCore
#endif

@MainActor struct CinemaTabs: View {
    @EnvironmentObject var model: AppState
    @EnvironmentObject var household: Household
    @State private var tab = 0
    var body: some View {
        TabView(selection:$tab) {
            Tab("Home", systemImage: "house.fill", value: 0) { CinemaHome() }
            Tab("Search", systemImage: "magnifyingglass", value: 1) { MediaBrowse(search: true) }
            Tab("My List", systemImage: "bookmark.fill", value: 2) { MyListScreen() }
            Tab("Downloads", systemImage: "arrow.down.circle.fill", value: 3) {
                DownloadsScreen(downloads: model.downloads)
            }
        }
        .onAppear { if model.phase == .offline { tab = 3 } }
        .onChange(of:model.phase) { _,phase in if phase == .offline { tab = 3 } }
        .onChange(of:household.activeID) { _,id in model.api.selectedProfileID = id }
    }
}

@MainActor struct ProfilePicker: View {
    @EnvironmentObject var household: Household
    @EnvironmentObject var model: AppState
    @State private var target: Profile?
    @State private var pin = ""
    @State private var busy = false
    var body: some View {
        NavigationStack {
            VStack(spacing:32) {
                Text("FRAME").font(.system(size:30,weight:.black,design:.rounded)).foregroundStyle(.mint).tracking(6)
                Text("Who's watching?").font(.largeTitle.bold())
                LazyVGrid(columns:[GridItem(.adaptive(minimum:120))],spacing:24) {
                    ForEach(household.profiles) { profile in
                        Button {
                            if profile.pinHash != nil { target = profile }
                            else { Task { try? await household.select(profile,pin:"") } }
                        } label: {
                            VStack(spacing:12) {
                                Image(systemName:profile.kids ? "face.smiling.fill" : "person.crop.square.fill")
                                    .font(.system(size:68)).foregroundStyle(profile.kids ? .green : .mint)
                                Text(profile.name).font(.headline).foregroundStyle(.primary)
                                if profile.pinHash != nil { Image(systemName:"lock.fill").font(.caption) }
                            }.frame(minHeight:120)
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal)
                if model.phase == .offline { Label("Offline",systemImage:"wifi.slash").foregroundStyle(.secondary) }
                Button("Sign out") { Task { await model.signOut() } }.foregroundStyle(.secondary)
            }.frame(maxWidth:600).frame(maxWidth:.infinity,maxHeight:.infinity)
                .background(Color.black)
                .alert("Profile PIN",isPresented:Binding(get:{target != nil},set:{if !$0 {target=nil;pin=""}})) {
                    SecureField("PIN",text:$pin).keyboardType(.numberPad)
                    Button("Unlock") {
                        guard let profile=target else {return}; let input=pin; pin=""; target=nil; busy=true
                        Task { defer {busy=false}; do {try await household.select(profile,pin:input)} catch { model.error=error.localizedDescription } }
                    }
                    Button("Cancel",role:.cancel) {target=nil;pin=""}
                } message: {Text("Enter the PIN for \(target?.name ?? "this profile").")}
                .overlay { if busy {ProgressView().padding().background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:12))} }
        }
    }
}

@MainActor struct MediaCard: View {
    let movie: Movie
    @EnvironmentObject var model: AppState
    @EnvironmentObject var household: Household
    var body: some View {
        NavigationLink { MediaDetail(movie:movie) } label: {
            VStack(alignment:.leading,spacing:7) {
                Poster(movie: movie, api: model.api)
                    .aspectRatio(2.0 / 3, contentMode: .fit)
                    .overlay(alignment: .bottom) {
                        let progress = household.progress(household.resumeItem(movie))
                        if progress > 0 {
                            ProgressView(value: progress).padding(8).background(.black.opacity(0.72))
                                .accessibilityLabel("Viewing progress")
                        }
                    }
                    .clipShape(.rect(cornerRadius: 14))
                Text(movie.title).font(.subheadline.weight(.medium)).lineLimit(2)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.buttonStyle(.plain)
    }
}

@MainActor struct MediaRow: View {
    let title: String
    let movies: [Movie]
    var body: some View {
        if !movies.isEmpty {
            VStack(alignment:.leading,spacing:12) {
                Text(title).font(.title3.bold()).padding(.horizontal,20)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(movies, id: \.key) { MediaCard(movie: $0).frame(width: 132) }
                    }.scrollTargetLayout().padding(.horizontal, 20)
                }.scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden)
            }
        }
    }
}

@MainActor struct CinemaHome: View {
    @EnvironmentObject var model: AppState
    @EnvironmentObject var household: Household
    @State private var movies: [Movie] = []
    @State private var television: [Movie] = []
    @State private var anime: [Movie] = []
    @State private var top: [Movie] = []
    @State private var error: String?
    @State private var loading = false
    private var allowed: [Movie] { movies.filter { !(household.active?.dislikes.contains($0.key) ?? false) } }
    private var continuing: [Movie] {
        household.active?.history.compactMap { entry in
            guard let d=entry.object, d["completed"]?.bool != true, var m=d["item"].flatMap(Movie.cloud),
                  household.active?.kids != true || ["G","PG","TV-Y","TV-Y7","TV-G","TV-PG"].contains(m.certification ?? "") else {return nil}
            m.season=d["season"]?.int ?? 1; m.episode=d["episode"]?.int ?? 1; return m
        } ?? []
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment:.leading,spacing:22) {
                    if let featured=television.first ?? allowed.first {
                        VStack(alignment: .leading, spacing: 10) {
                            Label(featured.mediaType == "movie" ? "MOVIE" : "SERIES", systemImage: "film.stack")
                                .font(.caption.bold()).tracking(1.6).foregroundStyle(.mint)
                            NavigationLink { MediaDetail(movie:featured) } label: {
                                Text(featured.title).font(.system(.largeTitle, design:.rounded).weight(.bold))
                                    .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                            }.buttonStyle(.plain).accessibilityIdentifier("featured-title")
                            Text(([featured.year] + Array(featured.genres.prefix(2))).filter { !$0.isEmpty }.joined(separator:"  ·  ")).font(.subheadline).foregroundStyle(.secondary)
                            ViewThatFits(in:.horizontal) {
                                HStack(spacing:12) { featuredActions(featured) }
                                VStack(alignment:.leading) { featuredActions(featured) }
                            }
                        }
                        .padding(.top, 172)
                         .padding(.horizontal, 20).padding(.bottom, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background {
                            Poster(movie:featured.heroArtwork,api:model.api,fills:true)
                                .overlay(LinearGradient(stops:[.init(color:.clear,location:0),.init(color:.black.opacity(0.28),location:0.35),.init(color:.black.opacity(0.93),location:0.75),.init(color:.black,location:1)],startPoint:.top,endPoint:.bottom))
                        }.clipped()
                    }
                    ResumeRow(title:"Continue Watching", movies:continuing, editable:true)
                    ResumeRow(title:"Up Next", movies:nextEpisodes, editable:false)
                    if model.phase == .offline {
                        ContentUnavailableView("You're offline",systemImage:"wifi.slash",description:Text("Saved titles are available in Downloads."))
                        Button("Reconnect") {Task {await model.connect()}}.padding(.horizontal)
                    } else {
                        ForEach(genreRows, id: \.self) { genre in MediaRow(title: genre, movies: genreTitles.filter { $0.genres.contains(genre) }) }
                        MediaRow(title:"My List",movies:household.active?.list ?? [])
                        MediaRow(title:"Popular Movies",movies:allowed)
                        MediaRow(title:"Series to Get Into",movies:television.filter{!(household.active?.dislikes.contains($0.key) ?? false)})
                        MediaRow(title:"Anime",movies:anime)
                        MediaRow(title:"Top Rated",movies:top)
                    }
                    if loading {ProgressView().frame(maxWidth:.infinity)}
                    if let error {Text(error).foregroundStyle(.orange).padding(); Button("Retry") {Task {await load()}}}
                }.padding(.bottom,24)
            }.background(.black).scrollIndicators(.hidden)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Label("Frame", systemImage: "viewfinder").labelStyle(.titleAndIcon)
                            .font(.title2.bold()).foregroundStyle(.mint)
                    }.sharedBackgroundVisibility(.hidden)
                    ProfileToolbar()
                }
                .task(id:"\(household.activeID ?? "")-\(model.phase)") {await load()}
                .refreshable {await household.sync();await load()}
        }
    }
    @ViewBuilder private func featuredActions(_ movie:Movie) -> some View {
        Button { model.play(household.resumeItem(movie)) } label: {
            Label("Play",systemImage:"play.fill").font(.headline).padding(.horizontal,17).frame(minHeight:44)
        }.buttonStyle(.plain).foregroundStyle(.black).background(.mint,in:Capsule())
        let saved = household.active?.list.contains(where: { $0.key == movie.key }) == true
        Button { household.toggleList(movie) } label: {
            Label(saved ? "In My List" : "My List",systemImage:saved ? "checkmark" : "plus").padding(.horizontal,15).frame(minHeight:44)
        }.buttonStyle(.glass)
    }
    @State private var genreTitles: [Movie] = []
    private var genreRows: [String] { Array(Set(genreTitles.flatMap(\.genres))).sorted() }
    private var nextEpisodes: [Movie] {
        var seen = Set<String>()
        return (household.active?.history ?? []).compactMap { entry in
            guard let data = entry.object, var show = data["item"].flatMap(Movie.cloud),
                  show.mediaType != "movie", seen.insert(show.key).inserted else { return nil }
            show.season = data["season"]?.int ?? 1
            show.episode = (data["episode"]?.int ?? 1) + 1
            guard show.episode <= (show.episodeCount ?? 0), household.historyEntry(show)?["completed"]?.bool != true else { return nil }
            show.episodeTitle = nil
            return show
        }
    }
    private func load() async {
        guard model.phase == .online else {return}; loading=true;error=nil
        defer {loading=false}
        do {
            let kids=household.active?.kids == true
            movies=try await model.api.catalogue(kind:"movie",kids:kids).results
            television=try await model.api.catalogue(kind:"tv",kids:kids).results
            if model.api.isDemo { genreTitles = movies + television }
            else {
                var selections: [Movie] = []
                for (name, number) in [("Drama",18),("Animation",16),("Comedy",35)] {
                    let page = try await model.api.catalogue(kind:"movie", genre:number, kids:kids)
                    selections += page.results.filter { !(household.active?.dislikes.contains($0.key) ?? false) }.map { var film = $0; film.genres = [name]; return film }
                }
                genreTitles = selections
            }
            if !kids {anime=try await model.api.catalogue(kind:"anime").results}
            top=try await model.api.catalogue(kind:"movie",category:"top_rated",kids:kids).results
        } catch {self.error=error.localizedDescription}
    }
}

@MainActor struct MediaBrowse: View {
    let search: Bool
    @EnvironmentObject var model: AppState
    @EnvironmentObject var household: Household
    @State private var kind="movie"
    @State private var query=""
    @State private var titles:[Movie]=[]
    @State private var page=0
    @State private var hasMore=true
    @State private var loading=false
    @State private var generation=0
    @State private var error:String?
    @State private var genre=0
    @State private var recents: [String] = []
    private var recentKey: String { "search." + (model.owner ?? "") + "." + (household.activeID ?? "") }
    private func remember() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        recents = Array(([term] + recents.filter { $0.caseInsensitiveCompare(term) != .orderedSame }).prefix(8))
        UserDefaults.standard.set(recents, forKey: recentKey)
    }
    private var identity:String {kind+":"+query+":"+String(genre)}
    var body: some View {
        NavigationStack {
            VStack(spacing:0) {
                if query.isEmpty && !recents.isEmpty {
                    ScrollView(.horizontal) {
                        HStack { ForEach(recents,id:\.self) { term in Button(term) { query = term }.buttonStyle(.bordered) } }.padding(.horizontal)
                    }.accessibilityLabel("Recent searches")
                }
                ScrollView {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:140),spacing:14)],alignment:.center,spacing:20) {
                        ForEach(titles,id:\.key) {movie in
                            MediaCard(movie: movie)
                                .simultaneousGesture(TapGesture().onEnded { remember() })
                                .onAppear {if movie.key == titles.last?.key {Task {await load(reset:false)}}}
                        }
                    }.padding()
                    if loading {ProgressView().padding()}
                    if let error {Text(error).foregroundStyle(.orange).padding();Button("Retry"){Task{await load(reset:true)}}}
                    if titles.isEmpty && !loading && error == nil {ContentUnavailableView.search(text:query)}
                }
            }.background(.black).navigationTitle(search ? "Search" : "Browse")
                .searchable(text:$query,prompt:"Title, genre or cast")
                .toolbar { ProfileToolbar() }
                .onAppear { recents = UserDefaults.standard.stringArray(forKey: recentKey) ?? [] }
                .onSubmit(of:.search) { remember() }
                .task(id:identity) {do{try await Task.sleep(nanoseconds:350_000_000);try Task.checkCancellation();await load(reset:true)}catch{}}
        }
    }
    private func load(reset:Bool) async {
        guard model.phase == .online, reset || (!loading && hasMore) else {return}
        generation += 1;let current=generation;loading=true;error=nil
        defer {if generation == current {loading=false}}
        do {
            let next=reset ? 1 : page+1
            let result = query.isEmpty ? try await model.api.catalogue(kind:kind,page:next,kids:household.active?.kids == true) : try await model.api.searchTitles(query,page:next,kids:household.active?.kids == true)
            try Task.checkCancellation();guard generation == current else{return}
            let old=reset ? [] : titles;var keys=Set(old.map(\.key))
            titles=old+result.results.filter{keys.insert($0.key).inserted && !(household.active?.dislikes.contains($0.key) ?? false)}
            page=next;hasMore=next < min(result.total_pages ?? next,500)
        }catch is CancellationError{}catch{if generation == current {self.error=error.localizedDescription}}
    }
}

@MainActor struct MediaDetail: View {
    let movie:Movie
    var selectedEpisode: Movie? = nil
    @EnvironmentObject var model:AppState
    @EnvironmentObject var household:Household
    @State private var detail:Movie?
    @State private var seasons:[JSONValue]=[]
    @State private var episodes:[JSONValue]=[]
    @State private var trailers:[JSONValue]=[]
    @State private var season=1
    @State private var ticket:PlaybackTicket?
    @State private var downloadTarget:Movie?
    @State private var choosingQuality = false
    @State private var related:[Movie]=[]
    @State private var error:String?
    private var item:Movie {detail ?? movie}
    private var playbackItem: Movie { selectedEpisode ?? household.resumeItem(item) }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:20) {
                Poster(movie: item.heroArtwork, api: model.api, fills: true)
                    .aspectRatio(16.0 / 9, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 20))
                Text(item.title).font(.largeTitle.bold()).fixedSize(horizontal: false, vertical: true)
                Text([item.year,item.genres.joined(separator:" · "),item.runtime.map{"\($0) min"} ?? ""].filter{!$0.isEmpty}.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
                let target = playbackItem
                let progress = household.progress(target)
                if progress > 0 {
                    ProgressView(value: progress).accessibilityLabel("Viewing progress")
                }
                Button { model.play(target) } label: {
                    Label(playLabel(target, progress: progress), systemImage: "play.fill")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.plain).foregroundStyle(.black).background(.mint, in: Capsule())
                .accessibilityIdentifier("detail-play")
                GlassEffectContainer {
                    HStack {
                        let saved = household.active?.list.contains { $0.key == item.key } == true
                        Button { household.toggleList(item) } label: {
                            Label(saved ? "In My List" : "My List", systemImage: saved ? "checkmark" : "plus")
                        }
                        Spacer()
                        Button { chooseDownload(target) } label: {
                            Label("Download", systemImage: "arrow.down.circle")
                        }
                    }.buttonStyle(.glass).controlSize(.large)
                }
                if let rating = item.vote_average { Label(String(format:"%.1f / 10",rating), systemImage:"star.fill") }
                if let certification = item.certification, !certification.isEmpty { Text(certification) }
                Text(item.overview ?? "").foregroundStyle(.secondary)
                if !item.cast.isEmpty {Text("Cast: "+item.cast.joined(separator:", ")).font(.footnote).foregroundStyle(.secondary)}
                HStack {
                    Button {household.feedback(item,field:"likes")} label:{Label("Like",systemImage:household.active?.likes.contains(item.key) == true ? "hand.thumbsup.fill" : "hand.thumbsup")}
                    Menu("More") {Button("More like this"){household.feedback(item,field:"moreLike")};Button("Not for me"){household.feedback(item,field:"dislikes")}}
                    if let trailer=trailers.first(where:{$0.object?["site"]?.string == "YouTube"}),let key=trailer.object?["key"]?.string,
                       key.range(of:"^[A-Za-z0-9_-]+$",options:.regularExpression) != nil,let url=URL(string:"https://www.youtube.com/watch?v="+key) {Link("Trailer",destination:url)}
                }.font(.callout)
                if item.mediaType != "movie" {
                    HStack {
                        Text("Episodes").font(.title2.bold());Spacer()
                        if !seasons.isEmpty {Picker("Season",selection:$season){ForEach(seasons.indices,id:\.self){i in let d=seasons[i].object ?? [:];Text(d["name"]?.string ?? "Season").tag(d["season_number"]?.int ?? 1)}}}
                    }
                    Button("Download season") {for episode in episodeMovies {model.downloads.begin(movie:episode,api:model.api,variantID:nil)}}.disabled(episodeMovies.isEmpty)
                    ForEach(episodeMovies,id:\.playbackKey) {episode in
                        HStack(alignment:.top) {
                            Button {model.play(episode)} label:{VStack(alignment:.leading,spacing:6){Text("\(episode.episode). "+(episode.episodeTitle ?? episode.title)).font(.headline);if household.progress(episode) > 0 { ProgressView(value:household.progress(episode)) };Text(episode.overview ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(3)}}.buttonStyle(.plain)
                            Spacer();Button {chooseDownload(episode)} label:{Image(systemName:"arrow.down.circle").frame(minWidth:44,minHeight:44)}.accessibilityLabel("Download episode \(episode.episode)")
                        }.padding(.vertical,8)
                    }
                }
                MediaRow(title:"You Might Also Like",movies:related)
                if let error {Text(error).font(.caption).foregroundStyle(.orange)}
            }.padding(20).frame(maxWidth:800).frame(maxWidth:.infinity)
        }.background(.black).navigationBarTitleDisplayMode(.inline)
            .task {
                do {
                    season = playbackItem.season
                    let result=try await model.api.detail(movie);detail=result.0;seasons=result.1.filter{($0.object?["season_number"]?.int ?? 0)>0};trailers=result.2
                    
                    related = result.3.filter { !(household.active?.dislikes.contains($0.key) ?? false) && household.active?.kids != true }
                } catch {self.error=error.localizedDescription}
            }
            .task(id:season) {
                guard movie.mediaType == "tv" else { return }
                episodes = []
                do {
                    let list = try await model.api.episodes(series:movie,season:season)
                    try Task.checkCancellation()
                    episodes = list
                } catch is CancellationError {} catch { self.error = error.localizedDescription }
            }
            .confirmationDialog("Download quality", isPresented:$choosingQuality, titleVisibility:.visible, presenting:downloadTarget) { target in
                Button("Auto") { model.downloads.begin(movie:target,api:model.api,variantID:nil) }
                ForEach(ticket?.sortedVariants ?? []) { variant in
                    Button(variant.label) { model.downloads.begin(movie:target,api:model.api,variantID:variant.id) }
                }
            }
    }
    private var episodeMovies:[Movie] {
        if item.mediaType == "anime" {return (1...max(1,min(item.episodeCount ?? 1,2000))).map {number in var m=item;m.episode=number;return m}}
        return episodes.compactMap {value in guard let d=value.object,let number=d["episode_number"]?.int else{return nil};var m=item;m.season=season;m.episode=number;m.episodeCount=episodes.count;m.episodeTitle=d["name"]?.string;m.overview=d["overview"]?.string;return m}
    }
    private func playLabel(_ target: Movie, progress: Double) -> String {
        let action = progress > 0 ? "Resume" : "Play"
        return target.mediaType == "movie" ? action : "\(action) S\(target.season) E\(target.episode)"
    }

    private func chooseDownload(_ movie:Movie) {Task{do{let offer = try await model.api.ticket(for:movie);guard offer.download?.permitsClearOffline == true else { throw FrameError.server("The provider has not authorised an offline copy of this title.") };if offer.variants.isEmpty { model.downloads.begin(movie:movie,api:model.api,variantID:nil) } else { ticket=offer;downloadTarget=movie;choosingQuality=true }}catch{model.error=error.localizedDescription}}}
}


@MainActor struct MyFrame:View {
    @EnvironmentObject var model:AppState
    @EnvironmentObject var household:Household
    @AppStorage("downloadWiFiOnly") private var wifi=true
    @AppStorage("captionSize") private var captionSize=22.0
    @State private var edit=false
    @State private var add=false
    var body:some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing:14) {
                        Text(String((household.active?.name ?? "F").prefix(1)).uppercased())
                            .font(.title.bold()).foregroundStyle(.black)
                            .frame(width: 56, height: 56).background(.mint.gradient, in: Circle())
                        VStack(alignment:.leading) {
                            Text(household.active?.name ?? "Profile").font(.title2.bold())
                            if let name=model.api.account?.username, name.caseInsensitiveCompare(household.active?.name ?? "") != .orderedSame {
                                Text(name).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }.padding(.vertical,6)
                    Button("Switch profiles") { household.activeID=nil }
                    if household.active?.kids != true {
                        Menu("Manage profiles") { Button("Edit this profile"){edit=true}; Button("Add profile"){add=true}.disabled(household.profiles.count>=6) }
                    }
                }
                Section {
                    NavigationLink { List {
                        if recent.isEmpty { ContentUnavailableView("No viewing history",systemImage:"clock") }
                        ForEach(recent,id:\.key) { movie in
                            NavigationLink { MediaDetail(movie:movie) } label: {
                                VStack(alignment:.leading) { Text(movie.title); if movie.mediaType != "movie" { Text("Season \(movie.season) · Episode \(movie.episode)").font(.caption).foregroundStyle(.secondary) } }
                            }
                        }
                    }.navigationTitle("Viewing history") } label: { Label("Viewing history",systemImage:"clock") }
                    NavigationLink { preferences.navigationTitle("Playback & downloads") } label: { Label("Playback & downloads",systemImage:"slider.horizontal.3") }
                    NavigationLink { connection.navigationTitle("Connection") } label: { Label("Connection",systemImage:"network") }
                }
                Button("Sign out",role:.destructive){Task{await model.signOut()}}
            }.navigationTitle("My Frame").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Done"){dismiss()} } }
                .sheet(isPresented:$edit){if let profile=household.active{ProfileEditor(profile:profile,isNew:false)}}
                .sheet(isPresented:$add){ProfileEditor(profile:Profile.make(name:"New profile"),isNew:true)}
        }
    }
    @Environment(\.dismiss) private var dismiss
    private var recent:[Movie] {
        var seen=Set<String>()
        return (household.active?.history ?? []).compactMap { entry in
            guard let d=entry.object, var m=d["item"].flatMap(Movie.cloud), seen.insert(m.key).inserted else {return nil}
            m.season=d["season"]?.int ?? 1; m.episode=d["episode"]?.int ?? 1
            return m
        }
    }
    private var preferences:some View { Form {
                Section("Playback") {
                    Toggle("Play next episode automatically",isOn:Binding(get:{household.active?.autoNext ?? true},set:{household.playbackPreference("autoNext",value:.bool($0))}))
                    Picker("Audio language",selection:Binding(get:{household.active?.raw["playback"]?.object?["audio"]?.string ?? "en"},set:{household.playbackPreference("audio",value:.string($0))})) {Text("English").tag("en");Text("Japanese").tag("ja");Text("Spanish").tag("es");Text("French").tag("fr");Text("German").tag("de")}
                    Picker("Subtitle language",selection:Binding(get:{household.active?.raw["playback"]?.object?["subtitles"]?.string ?? "off"},set:{household.playbackPreference("subtitles",value:.string($0))})) {Text("Off").tag("off");Text("English").tag("en");Text("Japanese").tag("ja");Text("Spanish").tag("es")}
                    LabeledContent("Subtitle size",value:"\(Int(captionSize)) pt");Slider(value:$captionSize,in:16...40,step:1)
                }
                Section("Downloads") {Toggle("Download over Wi-Fi only",isOn:$wifi);Text("Available offline movies and episodes can be managed in Downloads.").font(.footnote)}
    } }
    private var connection:some View { Form {
                Section("Sync and connection") {
                    if model.api.isDemo { Text("Demo history is saved on this iPhone.") }
                    if !model.api.isDemo { NavigationLink("Server addresses") { ConfigurationScreen() } }
                    if model.api.isDemo { Link("Blender open films · CC BY 3.0", destination:URL(string:"https://creativecommons.org/licenses/by/3.0/")!) }
                    if household.syncing {ProgressView("Syncing.")}
                    Text("\(household.pending) changes waiting to sync").font(.footnote)
                    Button("Sync now"){Task{await household.sync()}}.disabled(model.phase != .online || household.syncing)
                    if let error=household.error{Text(error).font(.caption).foregroundStyle(.orange)}
                    Button("Reconnect"){Task{await model.connect()}}
                    Button("Use offline mode"){model.offline()}
                }
    } }
}

@MainActor struct ProfileEditor:View {
    let profile:Profile
    let isNew:Bool
    @EnvironmentObject var household:Household
    @Environment(\.dismiss) var dismiss
    @State private var name=""
    @State private var kids=false
    @State private var pin=""
    @State private var removePin=false
    @State private var error:String?
    var body:some View {
        NavigationStack {
            Form {
                TextField("Name",text:$name)
                Toggle("Kids profile",isOn:$kids)
                SecureField("New PIN (4-8 digits)",text:$pin).keyboardType(.numberPad)
                if profile.pinHash != nil{Toggle("Remove PIN",isOn:$removePin)}
                Text("Kids profiles browse titles with a family certification. Profile PINs are household convenience controls, not separate accounts.").font(.footnote).foregroundStyle(.secondary)
                if let error{Text(error).foregroundStyle(.red)}
                if !isNew{Button("Delete profile",role:.destructive){household.removeProfile(profile);dismiss()}.disabled(household.profiles.count<=1)}
            }.navigationTitle(isNew ? "Add Profile" : "Edit Profile")
                .toolbar {
                    ToolbarItem(placement:.cancellationAction){Button("Cancel"){dismiss()}}
                    ToolbarItem(placement:.confirmationAction){Button("Save"){Task{await save()}}.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)}
                }.onAppear{name=profile.name;kids=profile.kids}
        }
    }
    private func save() async {
        var result=profile;result.raw["name"] = .string(String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(24)));result.raw["kids"] = .bool(kids)
        if removePin{result.raw["pinHash"] = .null;result.raw["pinSalt"] = .null}
        if !pin.isEmpty {
            guard pin.range(of:"^[0-9]{4,8}$",options:.regularExpression) != nil else{error="Use a PIN of 4-8 digits.";return}
            let salt=UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
            do {let input=pin;let hash=try await Task.detached{try Credential.derivePIN(input,salt:salt)}.value;result.raw["pinHash"] = .string(hash);result.raw["pinSalt"] = .string(salt)}catch{self.error=error.localizedDescription;return}
        }
        household.editProfile(result);dismiss()
    }
}
#endif
