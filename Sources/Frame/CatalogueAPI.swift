#if os(iOS)
import Foundation
#if SWIFT_PACKAGE
import FrameCore
#endif

extension FrameAPI {
    func catalogue(kind: String, query: String = "", category: String = "popular", page: Int = 1, genre: Int? = nil, kids: Bool = false) async throws -> MoviePage {
        if isDemo {
            let items = DemoCatalogue.titles.filter { movie in
                movie.mediaType == kind && (query.isEmpty || ([movie.title] + movie.genres + movie.cast).contains { $0.localizedCaseInsensitiveContains(query) })
            }
            return MoviePage(results: page == 1 ? items : [], pages: 1)
        }
        guard ["movie", "tv", "anime"].contains(kind) else { throw FrameError.invalidResponse }
        if kind == "anime" {
            if kids { return MoviePage(results: [], pages: 1) }
            let graph = "query($page:Int,$search:String){Page(page:$page,perPage:24){pageInfo{hasNextPage}media(type:ANIME,sort:POPULARITY_DESC,isAdult:false,search:$search){id title{english romaji}description(asHtml:false)coverImage{large}bannerImage startDate{year}averageScore genres episodes}}}"
            let result: JSONValue = try await request("api/catalogue/anime", method: "POST", body: ["query": graph,"variables": ["page":page,"search": query.isEmpty ? NSNull() : query] as [String:Any]])
            guard let p = result.object?["data"]?.object?["Page"]?.object else { throw FrameError.server("Anime catalogue is unavailable. Try again.") }
            let titles = p["media"]?.array?.compactMap { value -> Movie? in
                guard let d = value.object, let id = d["id"]?.int else { return nil }
                let title = d["title"]?.object
                var m = Movie(id: id, title: title?["english"]?.string ?? title?["romaji"]?.string ?? "Anime", type: "anime", overview: d["description"]?.string?.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression), poster: d["coverImage"]?.object?["large"]?.string)
                m.backdrop_path = d["bannerImage"]?.string
                m.release_date = d["startDate"]?.object?["year"]?.int.map { String($0) }
                m.vote_average = d["averageScore"]?.double.map { $0 / 10 }
                m.genres = d["genres"]?.array?.compactMap(\.string) ?? []; m.episodeCount = d["episodes"]?.int
                return m
            } ?? []
            return MoviePage(results: titles, pages: p["pageInfo"]?.object?["hasNextPage"]?.bool == true ? page + 1 : page)
        }
        var path = "api/catalogue/tmdb/\(kind)/\(category)"
        var items = [URLQueryItem(name:"page",value:String(page)), .init(name:"language",value:"en-AU")]
        if !query.isEmpty { path = "api/catalogue/tmdb/search/\(kind)"; items.append(.init(name:"query",value:query)) }
        if let genre { path = "api/catalogue/tmdb/discover/\(kind)"; items.append(.init(name:"with_genres",value:String(genre))) }
        if kids {
            path = "api/catalogue/tmdb/discover/\(kind)"
            items += [.init(name:"certification_country",value:"US"), .init(name:"certification.lte",value:kind == "movie" ? "PG" : "TV-PG")]
        }
        let result: MoviePage = try await requestURL(configuration.origin.appendingPathComponent(path).appending(queryItems: items))
        return MoviePage(results: result.results.map { var m = $0; m.mediaType = kind; if kids { m.certification = kind == "movie" ? "PG" : "TV-PG" }; return m }, pages: result.total_pages)
    }
    func searchTitles(_ query: String, page: Int, kids: Bool) async throws -> MoviePage {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if isDemo {
            return MoviePage(results: DemoCatalogue.titles.filter { movie in
                ([movie.title] + movie.genres + movie.cast).contains { $0.localizedCaseInsensitiveContains(term) }
            }, pages: 1)
        }
        let genres = ["action": (28,10759), "adventure": (12,10759), "animation": (16,16), "comedy": (35,35), "drama": (18,18), "documentary": (99,99), "crime": (80,80), "family": (10751,10751), "mystery": (9648,9648), "science fiction": (878,10765), "fantasy": (14,10765), "horror": (27,0), "thriller": (53,0), "romance": (10749,0)]
        if let genre = genres[term.lowercased()] {
            let movies = try await catalogue(kind: "movie", page: page, genre: genre.0, kids: kids)
            let shows = genre.1 > 0 ? try await catalogue(kind: "tv", page: page, genre: genre.1, kids: kids) : MoviePage(results: [], pages: 1)
            return MoviePage(results: movies.results + shows.results, pages: max(movies.total_pages ?? 1, shows.total_pages ?? 1))
        }
        let url = configuration.origin.appendingPathComponent("api/catalogue/tmdb/search/multi").appending(queryItems: [.init(name:"query",value:term), .init(name:"page",value:String(page))])
        let response: JSONValue = try await requestURL(url)
        let rows = response.object?["results"]?.array ?? []
        let candidates = rows.flatMap { row in row.object?["media_type"]?.string == "person" ? row.object?["known_for"]?.array ?? [] : [row] }
        var titles = candidates.filter { ["movie","tv"].contains($0.object?["media_type"]?.string ?? "") }.compactMap(Movie.cloud)
        if kids {
            var family: [Movie] = []
            for title in titles {
                try Task.checkCancellation()
                if let info = try? await detail(title).0, ["G","PG","TV-G","TV-PG","TV-Y","TV-Y7"].contains(info.certification ?? "") { family.append(info) }
            }
            titles = family
        }
        return MoviePage(results: titles, pages: response.object?["total_pages"]?.int)
    }
    func detail(_ movie: Movie) async throws -> (Movie, [JSONValue], [JSONValue], [Movie]) {
        if isDemo { return (movie, [.object(["name": .string("Season 1"), "season_number": .number(1)])], [], DemoCatalogue.titles.filter { $0.key != movie.key }) }
        guard movie.mediaType != "anime" else { return (movie, [], [], []) }
        let url = configuration.origin.appendingPathComponent("api/catalogue/tmdb/\(movie.mediaType)/\(movie.id)").appending(queryItems: [.init(name:"append_to_response",value:"credits,videos,similar,content_ratings,release_dates")])
        let data: JSONValue = try await requestURL(url)
        guard let d = data.object, var m = Movie.cloud(data) else { throw FrameError.invalidResponse }
        m.mediaType = movie.mediaType
        m.certification = movie.certification
        if let ratings = d["content_ratings"]?.object?["results"]?.array,
           let us = ratings.first(where: { $0.object?["iso_3166_1"]?.string == "US" }) { m.certification = us.object?["rating"]?.string }
        if let releases = d["release_dates"]?.object?["results"]?.array,
           let us = releases.first(where: { $0.object?["iso_3166_1"]?.string == "US" }) {
            m.certification = us.object?["release_dates"]?.array?.compactMap { $0.object?["certification"]?.string }.first { !$0.isEmpty } ?? m.certification
        }
        m.cast = d["credits"]?.object?["cast"]?.array?.prefix(12).compactMap { $0.object?["name"]?.string } ?? []
        m.season = movie.season; m.episode = movie.episode
        m.runtime = m.runtime ?? d["episode_run_time"]?.array?.first?.int
        let similar = d["similar"]?.object?["results"]?.array?.compactMap { entry -> Movie? in
            guard var other = Movie.cloud(entry) else { return nil }; other.mediaType = m.mediaType; return other
        } ?? []
        return (m, d["seasons"]?.array ?? [], d["videos"]?.object?["results"]?.array ?? [], similar)
    }
    func episodes(series: Movie, season: Int) async throws -> [JSONValue] {
        if isDemo { return season == 1 ? DemoCatalogue.episodes : [] }
        let result: JSONValue = try await request("api/catalogue/tmdb/tv/\(series.id)/season/\(season)")
        return result.object?["episodes"]?.array ?? []
    }
}
#endif
