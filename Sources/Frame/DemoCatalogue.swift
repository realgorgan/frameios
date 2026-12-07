#if os(iOS)
import UIKit
#if SWIFT_PACKAGE
import FrameCore
#endif

// These two trailers are presented as a local anthology. Each episode has its own
// source and identity. Media uses the production downloader and player.
enum DemoCatalogue {
    static let episodes: [JSONValue] = [
        .object(["episode_number": .number(1), "name": .string("Sintel"), "overview": .string("A traveller crosses a frozen pass in search of a dragon. c Blender Foundation, durian.blender.org. CC BY 3.0.")]),
        .object(["episode_number": .number(2), "name": .string("Big Buck Bunny"), "overview": .string("A quiet afternoon in the meadow takes a mischievous turn. c 2008 Blender Foundation, bigbuckbunny.org. CC BY 3.0.")])
    ]
    static let titles: [Movie] = {
        var series = Movie(id: 91001, title: "Open Film Sessions", type: "tv", overview: "Two short introductions to Blender's open films.", poster: "frame-art:pass")
        #if DEBUG
        if let title=ProcessInfo.processInfo.environment["FRAME_LAYOUT_TITLE"] { series.title=title }
        #endif
        series.genres = ["Animation", "Adventure"]; series.episodeCount = 2
        series.runtime = 1; series.release_date = "2010"; series.cast = ["Halina Reijn", "Thom Hoffman"]
        var film = Movie(id: 91002, title: "Big Buck Bunny", overview: "A gentle giant stands up to three woodland bullies. c 2008 Blender Foundation, bigbuckbunny.org. CC BY 3.0.", poster: "frame-art:meadow")
        film.genres = ["Comedy", "Animation"]; film.runtime = 10; film.release_date = "2008"
        return [series, film]
    }()
    static func ticket(_ movie: Movie) throws -> PlaybackTicket {
        guard titles.contains(where: { $0.key == movie.key }) else { throw FrameError.invalidResponse }
        let isSeries = movie.mediaType == "tv"
        guard !isSeries || (movie.season == 1 && (1...2).contains(movie.episode)) else { throw FrameError.invalidResponse }
        let urls = ["https://media.w3.org/2010/05/sintel/trailer.mp4", "https://media.w3.org/2010/05/bunny/trailer.mp4"]
        let endpoint = isSeries ? urls[movie.episode - 1] : "https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8"
        let json: [String: Any] = ["source": movie.source, "format": isSeries ? "mp4" : "hls",
            "proxyUrl": endpoint, "variants": isSeries ? [] : [["id": "480", "label": "480p", "proxyUrl": "https://test-streams.mux.dev/x36xhzz/url_6/193039199_mp4_h264_aac_hq_7.m3u8"]], "subtitles": [], "expiresAt": Date().timeIntervalSince1970 + 86400,
            "download": ["allowed": true]]
        return try JSONDecoder().decode(PlaybackTicket.self, from: JSONSerialization.data(withJSONObject: json))
    }
    @MainActor static func artwork(_ name: String) -> Data? {
        let warm = name.contains("meadow")
        let size = CGSize(width: 600, height: 840)
        return UIGraphicsImageRenderer(size: size).jpegData(withCompressionQuality: 0.83) { context in
            let g = context.cgContext
            (warm ? UIColor(red:0.11, green:0.23, blue:0.17, alpha:1) : UIColor(red:0.05, green:0.13, blue:0.19, alpha:1)).setFill()
            g.fill(CGRect(origin: .zero, size: size))
            (warm ? UIColor.systemYellow : UIColor.systemMint).setFill()
            g.fillEllipse(in: CGRect(x: 300, y: 130, width: 220, height: 220))
            for ridge in 0..<10 {
                let y = CGFloat(210 + ridge * 48)
                g.setStrokeColor(UIColor(white: 0.96, alpha: 0.63).cgColor)
                g.setLineWidth(ridge.isMultiple(of: 3) ? 4 : 1.5)
                g.move(to: CGPoint(x: -20, y: y + 110))
                g.addQuadCurve(to: CGPoint(x: 650, y: y - 48), control: CGPoint(x: 350, y: y - CGFloat(warm ? 240 : 390)))
                g.strokePath()
            }
        }
    }
}
#endif
