import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 可选 TMDB 轻量刮削结果（仅当用户配置 TMDB API Key 时触发，零配置用户不受影响）
struct TMDBMetadata: Codable, Equatable {
    let title: String
    let overview: String?
    let posterURL: URL?
    let backdropURL: URL?
    let rating: Double?
    let year: Int?
}

/// 轻量 TMDB 客户端：带内存 + UserDefaults 缓存
@MainActor
final class TMDBClient {
    static let shared = TMDBClient()
    private static let cacheKey = "tvplayer.tmdbCache.v1"

    private var memoryCache: [String: TMDBMetadata] = [:]
    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 10
            self.session = URLSession(configuration: cfg)
        }
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey),
           let decoded = try? JSONDecoder().decode([String: TMDBMetadata].self, from: data) {
            memoryCache = decoded
        }
    }

    func lookup(title: String, year: Int? = nil, isEpisode: Bool = false) async -> TMDBMetadata? {
        let apiKey = LocalPlaybackStore.tmdbAPIKey()
        guard !apiKey.isEmpty else { return nil }
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }

        let key = "\(clean.lowercased())::\(year ?? 0)::\(isEpisode ? 1 : 0)"
        if let hit = memoryCache[key] { return hit }

        let endpoint = isEpisode ? "search/tv" : "search/multi"
        guard var comps = URLComponents(string: "https://api.themoviedb.org/3/\(endpoint)") else { return nil }
        var items = [
            URLQueryItem(name: "query", value: clean),
            URLQueryItem(name: "language", value: "zh-CN"),
            URLQueryItem(name: "include_adult", value: "false")
        ]
        if let year {
            items.append(URLQueryItem(name: isEpisode ? "first_air_date_year" : "year", value: "\(year)"))
        }
        let isBearer = apiKey.count > 40 && apiKey.contains(".")
        if !isBearer {
            items.append(URLQueryItem(name: "api_key", value: apiKey))
        }
        comps.queryItems = items
        guard let url = comps.url else { return nil }

        var req = URLRequest(url: url)
        if isBearer {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }

        struct SearchResp: Decodable {
            struct Result: Decodable {
                let title: String?
                let name: String?
                let overview: String?
                let poster_path: String?
                let backdrop_path: String?
                let vote_average: Double?
                let release_date: String?
                let first_air_date: String?
                let media_type: String?
            }
            let results: [Result]
        }

        guard let decoded = try? JSONDecoder().decode(SearchResp.self, from: data),
              let first = decoded.results.first(where: { $0.media_type != "person" }) ?? decoded.results.first else {
            return nil
        }

        let poster = first.poster_path.flatMap { URL(string: "https://image.tmdb.org/t/p/w500\($0)") }
        let backdrop = first.backdrop_path.flatMap { URL(string: "https://image.tmdb.org/t/p/w1280\($0)") }
        let dateStr = first.release_date ?? first.first_air_date ?? ""
        let parsedYear = Int(dateStr.prefix(4))
        let meta = TMDBMetadata(
            title: first.title ?? first.name ?? clean,
            overview: first.overview,
            posterURL: poster,
            backdropURL: backdrop,
            rating: first.vote_average,
            year: parsedYear
        )
        memoryCache[key] = meta
        persistCache()
        return meta
    }

    func clearCache() {
        memoryCache.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.cacheKey)
    }

    private func persistCache() {
        if memoryCache.count > 120 {
            let keysToDrop = Array(memoryCache.keys.prefix(memoryCache.count - 100))
            for k in keysToDrop { memoryCache.removeValue(forKey: k) }
        }
        if let data = try? JSONEncoder().encode(memoryCache) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
        }
    }
}
