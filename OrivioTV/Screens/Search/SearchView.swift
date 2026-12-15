import SwiftUI
import GlassCore

/// Box-style grid keyboard on the left, live Movie/TV results on the right.
/// The session waits 300 ms, skips queries under 2 characters, cancels the
/// request still in flight, and keeps an in-memory cache for this visit.
@MainActor
final class SearchModel: ObservableObject {
    @Published var query = ""
    @Published private(set) var movies: [MetaItem] = []
    @Published private(set) var shows: [MetaItem] = []
    @Published private(set) var searching = false
    @Published private(set) var searchedQuery = ""
    @Published private(set) var trending: [MetaItem] = []

    private let session: PredictiveSearchSession

    init() {
        session = PredictiveSearchSession { query in
            await SearchModel.fetch(query)
        }
    }

    func queryChanged() {
        let normalized = PredictiveSearchSession.normalize(query)
        if normalized.count < PredictiveSearchSession.minimumCharacters {
            movies = []
            shows = []
            searching = false
            searchedQuery = ""
        } else if normalized != searchedQuery {
            searching = true
            movies = []
            shows = []
        }
        session.submit(query) { [weak self] delivery in
            self?.apply(delivery)
        }
    }

    private func apply(_ delivery: SearchDelivery) {
        switch delivery.source {
        case .tooShort:
            movies = []
            shows = []
            searching = false
            searchedQuery = ""
        case .cached, .fresh:
            var movies: [MetaItem] = []
            var shows: [MetaItem] = []
            var seen = Set<String>()
            let sorted = delivery.hits.sorted { a, b in
                (a.title.lowercased() == delivery.query) && (b.title.lowercased() != delivery.query)
            }
            for hit in sorted where seen.insert(hit.id).inserted {
                let item = MetaItem(id: hit.id, type: hit.kind, name: hit.title, poster: hit.poster, background: hit.background)
                if hit.kind == "movie" { movies.append(item) } else { shows.append(item) }
            }
            self.movies = movies
            self.shows = shows
            searchedQuery = delivery.query
            searching = false
        }
    }

    private static func fetch(_ query: String) async -> [SearchHit] {
        let catalogs = AppStores.shared.addons.searchCatalogs
        let banners = AppStores.shared.home.value.posterBanners
        return await withTaskGroup(of: [SearchHit].self) { group in
            for (addon, cat) in catalogs {
                group.addTask {
                    let items = (try? await AddonClient.catalog(addon, type: cat.type, id: cat.id, extras: ["search": query], timeout: 15)) ?? []
                    return items.compactMap { item -> SearchHit? in
                        let kind: String
                        if item.type == "movie" { kind = "movie" }
                        else if item.type == "series" || item.type == "anime" { kind = "series" }
                        else { return nil }
                        let posted = item.withPoster(banners: banners)
                        return SearchHit(id: item.id, title: item.name, kind: kind, poster: posted.poster, background: item.background)
                    }
                }
            }
            var hits: [SearchHit] = []
            for await batch in group { hits.append(contentsOf: batch) }
            return hits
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
        if model.searchedQuery.isEmpty {
            posterGrid(title: "Trending", items: model.trending, empty: "Type at least 2 letters")
        } else if model.searching && model.movies.isEmpty && model.shows.isEmpty {
            VStack(spacing: 18) {
                ProgressView()
                Text("Searching").font(.system(size: 28, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 36) {
                    if !model.movies.isEmpty { posterGrid(title: "Movies", items: model.movies, empty: nil) }
                    if !model.shows.isEmpty { posterGrid(title: "TV", items: model.shows, empty: nil) }
                    if !model.searching && model.movies.isEmpty && model.shows.isEmpty {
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
