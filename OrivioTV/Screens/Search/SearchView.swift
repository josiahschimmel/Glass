import SwiftUI
import GlassCore

/// Box-style grid keyboard on the left, live Movie/TV results on the right.
/// The session waits 300 ms, skips queries under 2 characters, drops answers
/// to an older query, and caches answered (never failed) queries for this
/// visit. TMDB answers when a key is set; Cinemeta is the only fallback.
@MainActor
final class SearchModel: ObservableObject {
    enum Phase: Equatable {
        /// Under 2 characters: Trending.
        case idle
        /// A query of 2+ characters is waiting for its answer.
        case searching
        /// `movies` / `shows` hold the answer (possibly empty: "No results").
        case results
        /// No source answered: offer a retry, never "No results".
        case failed
    }

    @Published var query = ""
    @Published private(set) var movies: [MetaItem] = []
    @Published private(set) var shows: [MetaItem] = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var searchedQuery = ""
    @Published private(set) var trending: [MetaItem] = []

    private let session: PredictiveSearchSession

    init() {
        session = PredictiveSearchSession { query in
            await SearchModel.fetch(query)
        }
    }

    func queryChanged() {
        session.submit(query) { [weak self] delivery in
            self?.apply(delivery)
        }
    }

    /// "Try Again" after a failed search: failures are never cached, so this asks the network again.
    func retry() { queryChanged() }

    private func apply(_ delivery: SearchDelivery) {
        switch delivery.source {
        case .tooShort:
            movies = []
            shows = []
            searchedQuery = ""
            phase = .idle
        case .pending:
            movies = []
            shows = []
            searchedQuery = delivery.query
            phase = .searching
        case .failed:
            movies = []
            shows = []
            searchedQuery = delivery.query
            phase = .failed
        case .cached, .fresh:
            var movies: [MetaItem] = []
            var shows: [MetaItem] = []
            var seen = Set<String>()
            let sorted = delivery.hits.enumerated().sorted { a, b in
                let ea = a.element.title.lowercased() == delivery.query, eb = b.element.title.lowercased() == delivery.query
                return ea != eb ? ea : a.offset < b.offset
            }.map(\.element)
            for hit in sorted where seen.insert(hit.id).inserted {
                let item = MetaItem(id: hit.id, type: hit.kind, name: hit.title, poster: hit.poster, background: hit.background)
                if hit.kind == "movie" { movies.append(item) } else { shows.append(item) }
            }
            self.movies = movies
            self.shows = shows
            searchedQuery = delivery.query
            phase = .results
        }
    }

    /// TMDB (6 s), then Cinemeta only. The old version fanned out to every
    /// add-on search catalog, waited for all of them (15 s each), and turned
    /// failures into an empty, cached "No results".
    private static func fetch(_ query: String) async -> SearchFetchResult {
        let stores = AppStores.shared
        let banners = stores.home.value.posterBanners
        let cinemetaBase = stores.addons.enabled.first(where: \.isCinemeta)?.baseURL ?? AddonClient.cinemetaBase
        var tmdb: SearchSourceChain.Source?
        if stores.tmdb.value.isUsable {
            tmdb = { q in hits(try await TMDBService.searchTitles(q), banners: banners) }
        }
        let outcome = await SearchSourceChain.run(query: query, primary: tmdb, fallback: { q in
            hits(try await AddonClient.cinemetaSearch(q, base: cinemetaBase), banners: banners)
        })
        PlayerProbe.event("search", "chars=\(query.count) " + outcome.logLine)
        return outcome.result
    }

    private nonisolated static func hits(_ items: [MetaItem], banners: Bool) -> [SearchHit] {
        items.compactMap { item -> SearchHit? in
            let kind: String
            if item.type == "movie" { kind = "movie" }
            else if item.type == "series" || item.type == "anime" { kind = "series" }
            else { return nil }
            let posted = item.withPoster(banners: banners)
            return SearchHit(id: item.id, title: item.name, kind: kind, poster: posted.poster, background: item.background)
        }
    }

    func loadIdle() async {
        guard trending.isEmpty else { return }
        let stores = AppStores.shared
        let addons = stores.addons.enabled.sorted { a, _ in a.isCinemeta }
        func eligible(_ catalog: ManifestCatalog) -> Bool {
            !catalog.requiresExtra && !catalog.isSearchOnly && MetaItem.isOnDemandType(catalog.type)
        }
        guard let addon = addons.first(where: { $0.manifest.catalogs.contains { $0.id == "top" && eligible($0) } })
                ?? addons.first(where: { $0.manifest.catalogs.contains(where: eligible) }) else { return }
        let cats = addon.manifest.catalogs.filter(eligible)
        let picks = cats.filter { $0.id == "top" }.isEmpty ? Array(cats.prefix(2)) : cats.filter { $0.id == "top" }
        var all: [MetaItem] = []
        for c in picks {
            let items = (try? await AddonClient.catalog(addon, type: c.type, id: c.id)) ?? []
            all.append(contentsOf: items.prefix(12))
        }
        let mv = all.filter { $0.type == "movie" }, sh = all.filter { $0.type != "movie" }
        var mixed: [MetaItem] = []
        for i in 0..<max(mv.count, sh.count) {
            if i < mv.count { mixed.append(mv[i]) }
            if i < sh.count { mixed.append(sh[i]) }
        }
        trending = mixed.map { $0.withPoster(banners: stores.home.value.posterBanners) }
    }
}

struct SearchView: View {
    @StateObject private var model = SearchModel()
    @EnvironmentObject private var router: Router
    @FocusState private var keyFocus: String?
    @Environment(\.currentTab) private var tab
    /// The key focus last sat on: Left or Back out of the results lands there.
    @State private var lastKey = "q"

    private static let rows: [[SearchKey]] = [
        "1234567890".map { .char(String($0)) },
        "qwertyuiop".map { .char(String($0)) },
        "asdfghjkl".map { .char(String($0)) },
        "zxcvbnm".map { .char(String($0)) } + [.delete],
        [.space, .clear],
    ]

    var body: some View {
        HStack(alignment: .top, spacing: 56) {
            keyboard
                .frame(width: 760, alignment: .topLeading)
                .focusSection()
            results
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .focusSection()
        }
        .padding(.leading, 72)
        .padding(.trailing, 56)
        .padding(.top, 88)
        .onChange(of: model.query) { _, _ in model.queryChanged() }
        .task { await model.loadIdle() }
        .defaultFocus($keyFocus, "q")
        .onChange(of: keyFocus) { _, key in if let key { lastKey = key } }
        .onChange(of: lastKey) { _, _ in registerMenu() }
        .onAppear { registerMenu() }
        .onDisappear { PageMenuRouter.shared.unregister(tab) }
    }

    /// The keyboard is this page's own left column, as Settings' categories
    /// are: Left or Back out of the results lands on it, Back on it opens the
    /// app's nav, and a Left the focus engine refuses inside it steps one key
    /// left (only the first column's Left goes to the nav).
    private func registerMenu() {
        let target = lastKey
        PageMenuRouter.shared.register(tab,
                                       isMenuFocused: { keyFocus != nil },
                                       focusMenu: { keyFocus = target },
                                       stepLeft: {
            guard let key = keyFocus, let left = Self.key(leftOf: key) else { return false }
            keyFocus = left
            return true
        })
    }

    /// The key left of `id` on its row; nil on the first column.
    private static func key(leftOf id: String) -> String? {
        for row in rows {
            guard let i = row.firstIndex(where: { $0.id == id }) else { continue }
            return i > 0 ? row[i - 1].id : nil
        }
        return nil
    }

    private var keyboard: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Search").font(.system(size: 40, weight: .bold))
                Text(model.query.isEmpty ? "Movies and TV" : model.query)
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(model.query.isEmpty ? .white.opacity(0.45) : .white)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .frame(height: 72)
                    .background {
                        RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(0.08))
                    }
            }
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Self.rows.indices, id: \.self) { index in
                    HStack(spacing: 12) {
                        ForEach(Self.rows[index]) { key in
                            Button { press(key) } label: { keyLabel(key) }
                                .buttonStyle(SearchKeyStyle())
                                .focused($keyFocus, equals: key.id)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var results: some View {
        switch model.phase {
        case .idle:
            posterGrid(title: "Trending", items: model.trending, empty: "Type at least 2 letters")
        case .searching:
            VStack(spacing: 18) {
                ProgressView()
                Text("Searching").font(.system(size: 28, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            OrivioEmptyState(icon: "wifi.exclamationmark", title: "Couldn't reach search, try again",
                             actionTitle: "Try Again") { model.retry() }
                .frame(maxWidth: .infinity)
                .padding(.top, 80)
        case .results:
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 36) {
                    if !model.movies.isEmpty { posterGrid(title: "Movies", items: model.movies, empty: nil) }
                    if !model.shows.isEmpty { posterGrid(title: "TV", items: model.shows, empty: nil) }
                    if model.movies.isEmpty && model.shows.isEmpty {
                        OrivioEmptyState(icon: "magnifyingglass", title: "No results", message: "Nothing matched “\(model.searchedQuery)”.")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 80)
                    }
                }
                .padding(.bottom, 40)
            }
        }
    }

    private func posterGrid(title: String, items: [MetaItem], empty: String?) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(.system(size: 28, weight: .bold)).foregroundStyle(.white.opacity(0.9))
            if items.isEmpty, let empty {
                Text(empty).font(.system(size: 24, weight: .medium)).foregroundStyle(.white.opacity(0.55)).padding(.top, 24)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, maximum: 210), spacing: 28)], alignment: .leading, spacing: 28) {
                    ForEach(items) { item in
                        let actions = PlayActions(router: router)
                        Button { actions.openDetail(item, siblings: items) } label: { PosterCard(meta: item, width: 190) }
                            .buttonStyle(FlatCardStyle())
                    }
                }
            }
        }
    }

    private func press(_ key: SearchKey) {
        switch key {
        case .char(let s): model.query.append(s)
        case .space: model.query.append(" ")
        case .delete:
            guard !model.query.isEmpty else { return }
            model.query.removeLast()
        case .clear: model.query = ""
        }
    }

    @ViewBuilder private func keyLabel(_ key: SearchKey) -> some View {
        switch key {
        case .char(let s):
            Text(s.uppercased()).font(.system(size: 28, weight: .semibold)).frame(width: 64, height: 64)
        case .space:
            Text("space").font(.system(size: 24, weight: .semibold)).frame(width: 280, height: 64)
        case .delete:
            Image(systemName: "delete.left").font(.system(size: 26, weight: .semibold)).frame(width: 96, height: 64)
        case .clear:
            Text("clear").font(.system(size: 24, weight: .semibold)).frame(width: 140, height: 64)
        }
    }
}

private enum SearchKey: Identifiable, Hashable {
    case char(String)
    case space
    case delete
    case clear

    var id: String {
        switch self {
        case .char(let s): return s
        case .space: return "space"
        case .delete: return "delete"
        case .clear: return "clear"
        }
    }
}

private struct SearchKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Chrome(configuration: configuration) }

    private struct Chrome: View {
        @Environment(\.isFocused) private var focused
        let configuration: Configuration

        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Color.black : Color.white)
                .background {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(focused ? Color.white : Color.white.opacity(0.14))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.white.opacity(focused ? 0 : 0.18), lineWidth: 1)
                }
                .scaleEffect(focused ? 1.06 : 1)
                .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 12, y: 6)
                .animation(Motion.focus, value: focused)
        }
    }
}
