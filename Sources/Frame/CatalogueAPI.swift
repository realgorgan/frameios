#if os(iOS)
import Foundation
import FrameCore

extension FrameAPI {
    func catalogue(kind: String, query: String = "", category: String = "popular", page: Int = 1, genre: Int? = nil, kids: Bool = false) async throws -> MoviePage {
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
    func detail(_ movie: Movie) async throws -> (Movie, [JSONValue], [JSONValue]) {
        guard movie.mediaType != "anime" else { return (movie, [], []) }
        let url = configuration.origin.appendingPathComponent("api/catalogue/tmdb/\(movie.mediaType)/\(movie.id)").appending(queryItems: [.init(name:"append_to_response",value:"credits,videos,similar,content_ratings,release_dates")])
        let data: JSONValue = try await requestURL(url)
        guard let d = data.object, var m = Movie.cloud(data) else { throw FrameError.invalidResponse }
        m.mediaType = movie.mediaType
        m.certification = movie.certification
        m.cast = d["credits"]?.object?["cast"]?.array?.prefix(12).compactMap { $0.object?["name"]?.string } ?? []
        return (m, d["seasons"]?.array ?? [], d["videos"]?.object?["results"]?.array ?? [])
    }
    func episodes(series: Movie, season: Int) async throws -> [JSONValue] {
        let result: JSONValue = try await request("api/catalogue/tmdb/tv/\(series.id)/season/\(season)")
        return result.object?["episodes"]?.array ?? []
    }
}
#endif
