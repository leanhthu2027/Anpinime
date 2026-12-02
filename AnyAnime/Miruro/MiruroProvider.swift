// AnyAnime/Miruro/MiruroProvider.swift
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CoreFoundation)
import CoreFoundation
#endif
#if canImport(WebKit) && canImport(UIKit)
import WebKit
import UIKit
#endif

/// SvelteKit streams a reference table and separate deferred chunks as NDJSON.
struct MiruroPage {
    typealias Object = [String: Any]
    private let nodes: [[Any]]
    private let chunks: [Int: [Any]]

    init(_ data: Data) throws {
        guard data.count <= 12 * 1024 * 1024, let text = String(data: data, encoding: .utf8) else {
            throw AnimeServiceError.invalidResponse
        }
        var nodes: [[Any]] = []
        var chunks: [Int: [Any]] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{") else { continue }
            guard let packet = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? Object else { continue }
            if let entries = packet["nodes"] as? [Any] {
                nodes += entries.compactMap { entry -> [Any]? in
                    guard let obj = entry as? Object, obj["type"] as? String == "data" || obj["data"] != nil else { return nil }
                    return obj["data"] as? [Any]
                }
            } else if packet["type"] as? String == "chunk", let id = Self.intIndex(packet["id"]),
                      let table = packet["data"] as? [Any] {
                chunks[id] = table
            }
        }
        guard !nodes.isEmpty else { throw AnimeServiceError.emptyData }
        self.nodes = nodes
        self.chunks = chunks
    }

    func field(_ key: String) -> Any? {
        for table in nodes.reversed() {
            if let root = table.first as? Object, let index = Self.intIndex(root[key]) {
                var budget = 400_000
                var memo: [Int: Any] = [:]
                var visiting = Set<Int>()
                return decode(index, in: table, depth: 0, budget: &budget, memo: &memo, visiting: &visiting)
            }
        }
        return nil
    }

    func chunkMatching(_ predicate: (Object) -> Bool) -> Object? {
        for id in chunks.keys.sorted() {
            guard let table = chunks[id] else { continue }
            var budget = 400_000
            var memo: [Int: Any] = [:]
            var visiting = Set<Int>()
            if let decoded = decode(0, in: table, depth: 0, budget: &budget, memo: &memo, visiting: &visiting) as? Object,
               predicate(decoded) {
                return decoded
            }
        }
        return nil
    }

    private static func intIndex(_ value: Any?) -> Int? {
        guard let value else { return nil }
        #if canImport(CoreFoundation)
        // On Apple Darwin, JSONSerialization returns NSNumber for both numbers and booleans,
        // and Swift SE-0170 bridges NSNumber(0)/NSNumber(1) to Bool (`value is Bool == true`!).
        // Always filter CFBoolean FIRST before inspecting numeric indices 0 and 1.
        if CFGetTypeID(value as AnyObject) == CFBooleanGetTypeID() { return nil }
        if let number = value as? NSNumber {
            let d = number.doubleValue
            guard d.isFinite, floor(d) == d else { return nil }
            return number.intValue
        }
        return nil
        #else
        if value is Bool { return nil }
        return value as? Int
        #endif
    }

    private func decode(_ index: Int, in table: [Any], depth: Int, budget: inout Int,
                        memo: inout [Int: Any], visiting: inout Set<Int>) -> Any? {
        guard table.indices.contains(index), depth < 56, budget > 0 else { return nil }
        if let cached = memo[index] { return cached }
        guard visiting.insert(index).inserted else { return nil }
        defer { visiting.remove(index) }
        budget -= 1
        let value = table[index]
        if let object = value as? Object {
            var decoded: Object = [:]
            for (key, reference) in object {
                if let next = Self.intIndex(reference) {
                    if let resolved = decode(next, in: table, depth: depth + 1, budget: &budget, memo: &memo, visiting: &visiting) {
                        decoded[key] = resolved
                    }
                } else if !(reference is NSNull) {
                    decoded[key] = reference
                }
            }
            memo[index] = decoded
            return decoded
        }
        if let array = value as? [Any] {
            if let tag = array.first as? String, array.count >= 2 {
                if tag == "Promise", let rawRef = Self.intIndex(array[1]) {
                    if table.indices.contains(rawRef),
                       let id = Self.intIndex(table[rawRef]),
                       let chunk = chunks[id] {
                        var chunkMemo: [Int: Any] = [:]
                        var chunkVisiting = Set<Int>()
                        if let resolved = decode(0, in: chunk, depth: depth + 1, budget: &budget, memo: &chunkMemo, visiting: &chunkVisiting) {
                            memo[index] = resolved
                            return resolved
                        }
                    }
                    if let chunk = chunks[rawRef] {
                        var chunkMemo: [Int: Any] = [:]
                        var chunkVisiting = Set<Int>()
                        if let resolved = decode(0, in: chunk, depth: depth + 1, budget: &budget, memo: &chunkMemo, visiting: &chunkVisiting) {
                            memo[index] = resolved
                            return resolved
                        }
                    }
                    return nil
                }
                if tag == "Date" || tag == "URL" || tag == "BigInt" {
                    if let next = Self.intIndex(array[1]) {
                        return decode(next, in: table, depth: depth + 1, budget: &budget, memo: &memo, visiting: &visiting)
                    }
                    return array[1] is NSNull ? nil : array[1]
                }
            }
            let decoded = array.compactMap { entry -> Any? in
                if let next = Self.intIndex(entry) {
                    return decode(next, in: table, depth: depth + 1, budget: &budget, memo: &memo, visiting: &visiting)
                }
                return entry is NSNull ? nil : entry
            }
            memo[index] = decoded
            return decoded
        }
        if value is NSNull { return nil }
        memo[index] = value
        return value
    }
}

#if canImport(WebKit) && canImport(UIKit)
@MainActor
private final class MiruroWebBridge: NSObject, WKNavigationDelegate {
    static let shared = MiruroWebBridge()
    static let mirrors: [URL] = [
        URL(string: "https://miruro.cx/")!,
        URL(string: "https://miruro.tv/")!,
        URL(string: "https://miruro.to/")!
    ]
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"

    private(set) var activeOrigin: URL = URL(string: "https://miruro.cx/")!
    private var webView: WKWebView?
    private var warmedAt: Date = .distantPast
    private var warmTask: Task<URL, Error>?
    private weak var presentedHost: UIViewController?
    private var navigationContinuation: CheckedContinuation<Void, Never>?
    private var navigationToken = UUID()

    private func ensureWebView() -> WKWebView {
        if let webView {
            attachHiddenIfNeeded(webView)
            return webView
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        let view = WKWebView(frame: CGRect(x: -2000, y: 0, width: 390, height: 844), configuration: config)
        view.customUserAgent = Self.userAgent
        view.navigationDelegate = self
        view.isOpaque = false
        view.backgroundColor = .clear
        self.webView = view
        attachHiddenIfNeeded(view)
        return view
    }

    private func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first
    }

    private func attachHiddenIfNeeded(_ webView: WKWebView) {
        guard presentedHost == nil else { return }
        guard let window = keyWindow() else { return }
        if webView.superview !== window {
            webView.removeFromSuperview()
            webView.frame = CGRect(x: -2000, y: 0, width: 390, height: 844)
            webView.alpha = 0.01
            webView.isUserInteractionEnabled = false
            window.addSubview(webView)
        }
    }

    private func presentInteractive(_ webView: WKWebView) {
        guard presentedHost == nil, let window = keyWindow() else { return }
        var top = window.rootViewController
        while let next = top?.presentedViewController { top = next }
        guard let presenter = top else { return }

        let controller = UIViewController()
        controller.view.backgroundColor = .systemBackground
        controller.title = "Xác minh Miruro"
        webView.removeFromSuperview()
        webView.alpha = 1
        webView.isUserInteractionEnabled = true
        webView.frame = controller.view.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.addSubview(webView)

        let nav = UINavigationController(rootViewController: controller)
        controller.navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Đóng",
            style: .done,
            target: self,
            action: #selector(dismissInteractive)
        )
        nav.modalPresentationStyle = .pageSheet
        presentedHost = nav
        presenter.present(nav, animated: true)
    }

    @objc private func dismissInteractive() {
        guard let host = presentedHost else { return }
        presentedHost = nil
        host.dismiss(animated: true) { [weak self] in
            Task { @MainActor in
                if let webView = self?.webView { self?.attachHiddenIfNeeded(webView) }
            }
        }
    }

    private func syncCookies() async {
        let cookies = await withCheckedContinuation { (continuation: CheckedContinuation<[HTTPCookie], Never>) in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        for cookie in cookies {
            HTTPCookieStorage.shared.setCookie(cookie)
        }
    }

    func invalidateWarmup() {
        warmedAt = .distantPast
    }

    func ensureWarm(force: Bool = false) async throws -> URL {
        if !force, Date().timeIntervalSince(warmedAt) < 1200, let webView,
           let host = webView.url?.host?.lowercased(),
           Self.mirrors.contains(where: { $0.host?.lowercased() == host }) {
            return activeOrigin
        }
        if let warmTask {
            return try await warmTask.value
        }
        let task = Task<URL, Error> { @MainActor [weak self] in
            guard let self else { throw AnimeServiceError.invalidResponse }
            defer { self.warmTask = nil }
            let webView = self.ensureWebView()
            let orderedMirrors = [self.activeOrigin] + Self.mirrors.filter { $0.host != self.activeOrigin.host }
            var lastError: Error = AnimeServiceError.http(403)
            for mirror in orderedMirrors {
                try Task.checkCancellation()
                let ok = await self.warmMirror(mirror, in: webView)
                if ok {
                    self.activeOrigin = mirror
                    self.warmedAt = Date()
                    await self.syncCookies()
                    self.dismissInteractive()
                    return mirror
                }
                lastError = AnimeServiceError.verificationRequired(mirror)
            }
            self.dismissInteractive()
            throw lastError
        }
        warmTask = task
        return try await task.value
    }

    private func warmMirror(_ origin: URL, in webView: WKWebView) async -> Bool {
        var req = URLRequest(url: origin, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 22)
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        webView.load(req)
        await waitForNavigation(timeoutSeconds: 8)

        let inspectJS = """
        (() => {
          const title = (document.title || '').toLowerCase();
          const html = (document.documentElement && document.documentElement.innerHTML || '');
          const isCF = title.includes('just a moment') || title.includes('attention required')
            || html.includes('cf-browser-verification') || html.includes('_cf_chl_opt')
            || Boolean(document.querySelector('#challenge-form,#challenge-stage,.cf-turnstile,iframe[src*="challenges.cloudflare.com"]'));
          const hasInteractive = Boolean(document.querySelector('iframe[src*="challenges.cloudflare.com"],.cf-turnstile,#challenge-stage input[type="checkbox"]'));
          const hasApp = html.includes('__sveltekit_') || Boolean(document.querySelector('a[href*="/watch/"],a[href*="/info/"],main,[data-sveltekit-preload-data]'))
            || (document.body && (document.body.textContent || '').trim().length > 200);
          const ready = !isCF && hasApp;
          return { ready, isCF, hasInteractive };
        })()
        """

        let start = Date()
        var shownInteractive = false
        while Date().timeIntervalSince(start) < 30 {
            if Task.isCancelled { return false }
            if let result = try? await webView.evaluateJavaScript(inspectJS) as? [String: Any] {
                let ready = result["ready"] as? Bool ?? false
                let isCF = result["isCF"] as? Bool ?? false
                let hasInteractive = result["hasInteractive"] as? Bool ?? false
                if ready { return true }
                if isCF, hasInteractive, !shownInteractive, Date().timeIntervalSince(start) > 4.5 {
                    shownInteractive = true
                    presentInteractive(webView)
                }
            }
            if shownInteractive, presentedHost == nil {
                return false
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        return false
    }

    private func waitForNavigation(timeoutSeconds: Double) async {
        let token = UUID()
        navigationToken = token
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            navigationContinuation?.resume()
            navigationContinuation = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                guard let self, self.navigationToken == token else { return }
                self.navigationContinuation?.resume()
                self.navigationContinuation = nil
            }
        }
    }

    func fetchBatch(paths: [String]) async throws -> [String: (status: Int, body: String)] {
        guard !paths.isEmpty else { return [:] }
        _ = try await ensureWarm(force: false)
        let webView = ensureWebView()
        let firstTry = try await runBatchJS(paths: paths, in: webView)
        let blocked = firstTry.values.contains {
            $0.status == 0 || $0.status == 403 || $0.status == 503 || Self.looksLikeCloudflare($0.body)
        }
        if blocked {
            invalidateWarmup()
            _ = try await ensureWarm(force: true)
            return try await runBatchJS(paths: paths, in: webView)
        }
        return firstTry
    }

    func fetch(path: String) async throws -> Data {
        let map = try await fetchBatch(paths: [path])
        guard let entry = map[path] else { throw AnimeServiceError.invalidResponse }
        guard (200..<300).contains(entry.status) else { throw AnimeServiceError.http(entry.status) }
        guard !Self.looksLikeCloudflare(entry.body) else { throw AnimeServiceError.http(403) }
        return Data(entry.body.utf8)
    }

    private func runBatchJS(paths: [String], in webView: WKWebView) async throws -> [String: (status: Int, body: String)] {
        let script = """
        const entries = await Promise.all(paths.map(async (p) => {
          try {
            const resp = await fetch(p, {
              method: 'GET',
              credentials: 'include',
              cache: 'no-store',
              headers: { 'Accept': 'application/json,text/sveltekit-data,*/*' }
            });
            const text = await resp.text();
            return [p, { status: resp.status, body: text }];
          } catch (e) {
            return [p, { status: 0, body: String(e && e.message || e) }];
          }
        }));
        return Object.fromEntries(entries);
        """
        let raw = try await webView.callAsyncJavaScript(script, arguments: ["paths": paths], in: nil, contentWorld: .page)
        guard let dict = raw as? [String: Any] else { throw AnimeServiceError.invalidResponse }
        var out: [String: (status: Int, body: String)] = [:]
        for (path, val) in dict {
            guard let row = val as? [String: Any],
                  let status = (row["status"] as? NSNumber)?.intValue,
                  let body = row["body"] as? String else { continue }
            out[path] = (status, body)
        }
        return out
    }

    static func looksLikeCloudflare(_ text: String) -> Bool {
        let head = String(text.prefix(1024)).lowercased()
        return head.contains("just a moment") || head.contains("cf-browser-verification") || head.contains("_cf_chl_opt")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        navigationContinuation?.resume()
        navigationContinuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationContinuation?.resume()
        navigationContinuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationContinuation?.resume()
        navigationContinuation = nil
    }
}
#endif

@MainActor
final class MiruroProvider: MovieSourceProviding {
    typealias Object = MiruroPage.Object

    private static let mirrorHosts: Set<String> = ["miruro.cx", "miruro.tv", "miruro.to"]
    private static let safariUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"

    private var activeBaseURL = URL(string: "https://miruro.cx/")!
    var baseURL: URL { activeBaseURL }

    let categories: [AnimeCategory] = [
        .init(title: "Phổ biến nhất", path: "sort=", group: "Danh mục"),
        .init(title: "Đánh giá cao nhất", path: "sort=-score", group: "Danh mục"),
        .init(title: "Mới cập nhật", path: "sort=-updated_at", group: "Danh mục"),
        .init(title: "Năm mới nhất", path: "sort=-season_year", group: "Danh mục"),
        .init(title: "Đang phát sóng", path: "status=RELEASING", group: "Danh mục"),
        .init(title: "Sắp tới", path: "status=NOT_YET_RELEASED", group: "Danh mục"),
        .init(title: "Trọn bộ", path: "status=FINISHED", group: "Danh mục"),
        .init(title: "Phim lẻ (Movie)", path: "format=MOVIE", group: "Danh mục"),
        .init(title: "Phim bộ (TV)", path: "format=TV", group: "Danh mục"),
        .init(title: "OVA", path: "format=OVA", group: "Danh mục"),
        .init(title: "Lồng tiếng (Dub)", path: "tracks=dub", group: "Danh mục")
    ] + ["Action", "Adventure", "Comedy", "Drama", "Fantasy", "Horror", "Mecha",
         "Mystery", "Psychological", "Romance", "Sci-Fi", "Slice of Life", "Sports",
         "Supernatural", "Thriller"].map { AnimeCategory(title: $0, path: "genres=" + $0, group: "Thể loại") }
    let notice = ""

    private let session: URLSession
    private let usesExternalSession: Bool
    private var initialStreams: (url: URL, date: Date, streams: [NativeStream])?
    private var homeCache: (date: Date, sections: [AnimeSection])?
    private var detailCache: [String: (date: Date, detail: AnimeDetail)] = [:]
    private var sourcesCache: [String: (date: Date, streams: [NativeStream])] = [:]
    private var browseCursors: [String: [Int: String]] = [:]
    private var scheduleCache: (date: Date, data: [DayOfWeek: [AnimeScheduleItem]])?

    init(session suppliedSession: URLSession? = nil) {
        self.usesExternalSession = suppliedSession != nil
        if let suppliedSession {
            self.session = suppliedSession
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 25
            config.httpCookieStorage = .shared
            config.httpShouldSetCookies = true
            self.session = URLSession(configuration: config)
        }
    }

    func invalidate() {
        initialStreams = nil
        homeCache = nil
        detailCache.removeAll()
        sourcesCache.removeAll()
        browseCursors.removeAll()
        scheduleCache = nil
        #if canImport(WebKit) && canImport(UIKit)
        if !usesExternalSession { MiruroWebBridge.shared.invalidateWarmup() }
        #endif
    }

    func home(onInitial: ([AnimeSection]) -> Void) async throws -> [AnimeSection] {
        if !usesExternalSession, let cached = homeCache, Date().timeIntervalSince(cached.date) < 180 {
            onInitial(cached.sections)
            return cached.sections
        }

        if usesExternalSession {
            let page = try MiruroPage(await request(activeBaseURL.appendingPathComponent("__data.json")))
            let sections = parseHomeSections(from: page, liveLabels: false)
            guard !sections.isEmpty else { throw AnimeServiceError.emptyData }
            onInitial(sections)
            return sections
        }

        let homePath = "/__data.json?x-sveltekit-trailing-slash=1&x-sveltekit-invalidated=11"
        let popularPath = "/search/__data.json?x-sveltekit-invalidated=01"
        let topRatedPath = "/search/__data.json?sort=-score&x-sveltekit-invalidated=01"
        let newestPath = "/search/__data.json?sort=-updated_at&x-sveltekit-invalidated=01"
        let moviePath = "/search/__data.json?format=MOVIE&x-sveltekit-invalidated=01"

        let batch = try await requestBatch(paths: [homePath, popularPath, topRatedPath, newestPath, moviePath])

        var homePage: MiruroPage? = batch[homePath].flatMap { try? MiruroPage($0) }
        if homePage == nil {
            if let fallbackData = try? await requestPath("/__data.json?x-sveltekit-invalidated=01") {
                homePage = try? MiruroPage(fallbackData)
            }
        }

        func parseSearchPage(_ data: Data?, cursorKey: String? = nil) -> [Anime] {
            guard let data, let page = try? MiruroPage(data) else { return [] }
            if let cursorKey,
               let nextCursor = page.field("nextCursor") as? String, !nextCursor.isEmpty,
               (page.field("hasMore") as? Bool) != false {
                browseCursors[cursorKey, default: [:]][2] = nextCursor
            }
            let rows = (page.field("items") as? [Object]) ?? []
            return catalogItems(rows)
        }

        let popular = parseSearchPage(batch[popularPath], cursorKey: "sort=")
        let topRated = parseSearchPage(batch[topRatedPath], cursorKey: "sort=-score")
        let newest = parseSearchPage(batch[newestPath], cursorKey: "sort=-updated_at")
        let movies = parseSearchPage(batch[moviePath], cursorKey: "format=MOVIE")

        var sections: [AnimeSection] = []
        if let homePage {
            let rails = (homePage.field("rails") as? Object) ?? homePage.chunkMatching { $0["raw"] != nil || $0["dub"] != nil }
            let side = (homePage.field("sideLists") as? Object) ?? homePage.chunkMatching { $0["airing"] != nil || $0["upcoming"] != nil }

            func appendRows(_ title: String, _ rows: Any?, path: String? = nil) {
                let items = catalogItems(rows as? [Object] ?? [])
                if !items.isEmpty { sections.append(.init(title: title, items: items, categoryPath: path)) }
            }

            appendRows("Nổi bật", homePage.field("hero") ?? homePage.field("spotlight"))
            appendRows("Mới nhất · Phụ đề", (rails?["raw"] as? Object)?["latest"], path: "sort=-updated_at")
            appendRows("Mới nhất · Lồng tiếng", (rails?["dub"] as? Object)?["latest"], path: "tracks=dub")
            if !popular.isEmpty {
                sections.append(.init(title: "Phổ biến", items: popular, categoryPath: "sort="))
            }
            if !topRated.isEmpty {
                sections.append(.init(title: "Đánh giá cao nhất", items: topRated, categoryPath: "sort=-score"))
            }
            appendRows("Phát hành hàng đầu", side?["airing"], path: "status=RELEASING")
            appendRows("Sắp tới", side?["upcoming"], path: "status=NOT_YET_RELEASED")
            if !movies.isEmpty {
                sections.append(.init(title: "Phim lẻ (Movie)", items: movies, categoryPath: "format=MOVIE"))
            }
        } else {
            if !newest.isEmpty {
                sections.append(.init(title: "Mới nhất", items: newest, categoryPath: "sort=-updated_at"))
            }
            if !popular.isEmpty {
                sections.append(.init(title: "Phổ biến", items: popular, categoryPath: "sort="))
            }
            if !topRated.isEmpty {
                sections.append(.init(title: "Đánh giá cao nhất", items: topRated, categoryPath: "sort=-score"))
            }
            if !movies.isEmpty {
                sections.append(.init(title: "Phim lẻ (Movie)", items: movies, categoryPath: "format=MOVIE"))
            }
        }

        guard !sections.isEmpty else { throw AnimeServiceError.emptyData }
        homeCache = (Date(), sections)
        onInitial(sections)
        return sections
    }

    private func parseHomeSections(from page: MiruroPage, liveLabels: Bool) -> [AnimeSection] {
        let rails = (page.field("rails") as? Object) ?? page.chunkMatching { $0["raw"] != nil || $0["dub"] != nil }
        let side = (page.field("sideLists") as? Object) ?? page.chunkMatching { $0["airing"] != nil || $0["upcoming"] != nil }
        var sections: [AnimeSection] = []
        func append(_ title: String, _ rows: Any?, path: String? = nil) {
            let items = catalogItems(rows as? [Object] ?? [])
            if !items.isEmpty { sections.append(.init(title: title, items: items, categoryPath: path)) }
        }
        append("Nổi bật", page.field("hero") ?? page.field("spotlight"))
        append(liveLabels ? "Mới nhất · Phụ đề" : "Tập mới · Phụ đề", (rails?["raw"] as? Object)?["latest"])
        append(liveLabels ? "Mới nhất · Lồng tiếng" : "Tập mới · Lồng tiếng", (rails?["dub"] as? Object)?["latest"])
        append("Đang chiếu", side?["airing"], path: "status=RELEASING")
        append("Sắp chiếu", side?["upcoming"], path: "status=NOT_YET_RELEASED")
        return sections
    }

    func list(path: String, page: Int) async throws -> [Anime] {
        guard page > 0 else { return [] }
        let cleanPath = path.trimmingCharacters(in: .whitespacesAndNewlines)

        if usesExternalSession {
            guard let separator = cleanPath.firstIndex(of: "=") else { return [] }
            let name = String(cleanPath[..<separator])
            let value = String(cleanPath[cleanPath.index(after: separator)...])
            var filters = [URLQueryItem(name: name, value: value)]
            if name != "sort" { filters.append(.init(name: "sort", value: "POPULARITY_DESC")) }
            return try await legacyBrowse(filters, page: page)
        }

        var queryItems: [URLQueryItem] = []
        if !cleanPath.isEmpty {
            for pair in cleanPath.split(separator: "&") {
                guard let eq = pair.firstIndex(of: "=") else { continue }
                var key = String(pair[..<eq])
                var val = String(pair[pair.index(after: eq)...])
                if key == "genre" { key = "genres" }
                if key == "sort" {
                    switch val {
                    case "POPULARITY_DESC", "TRENDING_DESC": val = ""
                    case "SCORE_DESC": val = "-score"
                    default: break
                    }
                }
                if !key.isEmpty && !val.isEmpty {
                    queryItems.append(URLQueryItem(name: key, value: val))
                }
            }
        }

        if page > 1 {
            guard let cursor = browseCursors[cleanPath]?[page], !cursor.isEmpty else { return [] }
            queryItems.append(URLQueryItem(name: "cursor", value: cursor))
        }
        queryItems.append(URLQueryItem(name: "x-sveltekit-invalidated", value: "01"))

        var comps = URLComponents()
        comps.path = "/search/__data.json"
        comps.queryItems = queryItems
        guard let relPath = comps.string else { return [] }

        let data = try await requestPath(relPath)
        let sveltePage = try MiruroPage(data)
        if let nextCursor = sveltePage.field("nextCursor") as? String, !nextCursor.isEmpty,
           (sveltePage.field("hasMore") as? Bool) != false {
            browseCursors[cleanPath, default: [:]][page + 1] = nextCursor
        }
        let rows = (sveltePage.field("items") as? [Object]) ?? []
        return catalogItems(rows)
    }

    func search(_ query: String) async throws -> [Anime] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if usesExternalSession {
            return try await legacyBrowse([.init(name: "q", value: trimmed)], page: 1)
        }

        var comps = URLComponents()
        comps.path = "/search/__data.json"
        comps.queryItems = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "x-sveltekit-invalidated", value: "01")
        ]
        if let relPath = comps.string,
           let data = try? await requestPath(relPath),
           let sveltePage = try? MiruroPage(data),
           let rows = sveltePage.field("items") as? [Object] {
            let parsed = catalogItems(rows)
            if !parsed.isEmpty { return parsed }
        }

        var apiComps = URLComponents()
        apiComps.path = "/api/search/browse"
        apiComps.queryItems = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "limit", value: "24"),
            URLQueryItem(name: "type", value: "ANIME")
        ]
        guard let apiPath = apiComps.string else { return [] }
        let apiData = try await requestPath(apiPath)
        guard let json = try JSONSerialization.jsonObject(with: apiData) as? Object,
              let rows = json["data"] as? [Object] else { return [] }
        return catalogItems(rows)
    }

    private func legacyBrowse(_ filters: [URLQueryItem], page: Int) async throws -> [Anime] {
        var route = URLComponents(url: activeBaseURL.appendingPathComponent("api/search/browse"), resolvingAgainstBaseURL: false)!
        route.queryItems = filters + [
            .init(name: "type", value: "ANIME"),
            .init(name: "limit", value: "24"),
            .init(name: "page", value: String(page)),
            .init(name: "offset", value: String((page - 1) * 24))
        ]
        guard let url = route.url, let json = try JSONSerialization.jsonObject(with: await request(url)) as? Object,
              let items = json["data"] as? [Object] else { throw AnimeServiceError.invalidResponse }
        return catalogItems(items)
    }

    func schedule(forceRefresh: Bool = false) async throws -> [DayOfWeek: [AnimeScheduleItem]] {
        if !forceRefresh, let cached = scheduleCache, Date().timeIntervalSince(cached.date) < 600 {
            return cached.data
        }

        var rawEntries: [Object] = []
        if let data = try? await requestPath("/schedule/__data.json?x-sveltekit-invalidated=01"),
           let page = try? MiruroPage(data),
           let entries = page.field("entries") as? [Object], !entries.isEmpty {
            rawEntries = entries
        } else {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
            cal.firstWeekday = 2
            let now = Date()
            let comps = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: now)
            let weekStart = Int((cal.date(from: comps) ?? now).timeIntervalSince1970)
            let data = try await requestPath("/api/schedule?startAt=\(weekStart)&track=all")
            if let arr = try? JSONSerialization.jsonObject(with: data) as? [Object] {
                rawEntries = arr
            }
        }

        guard !rawEntries.isEmpty else { throw AnimeServiceError.emptyData }

        var vnCalendar = Calendar(identifier: .gregorian)
        if let tz = TimeZone(identifier: "Asia/Ho_Chi_Minh") {
            vnCalendar.timeZone = tz
        }
        let formatter = DateFormatter()
        formatter.calendar = vnCalendar
        formatter.timeZone = vnCalendar.timeZone
        formatter.dateFormat = "HH:mm"

        let nowEpoch = Date().timeIntervalSince1970
        var grouped: [DayOfWeek: [AnimeScheduleItem]] = [:]
        var seenPerDay: [DayOfWeek: Set<String>] = [:]

        for entry in rawEntries {
            guard let media = entry["media"] as? Object,
                  let parsedAnime = catalogItems([media]).first else { continue }
            let airingAt = (entry["airingAt"] as? NSNumber)?.doubleValue ?? 0
            guard airingAt > 0 else { continue }
            let airDate = Date(timeIntervalSince1970: airingAt)
            let weekday = vnCalendar.component(.weekday, from: airDate)
            guard let day = DayOfWeek(rawValue: weekday) else { continue }

            let epNum = (entry["episode"] as? NSNumber)?.intValue ?? 0
            let dedupKey = "\(parsedAnime.id):\(epNum)"
            guard seenPerDay[day, default: []].insert(dedupKey).inserted else { continue }

            let timeString = formatter.string(from: airDate)
            let epText = epNum > 0 ? "Tập \(epNum)" : parsedAnime.episodeText
            let statusText = airingAt <= nowEpoch ? "Đã chiếu" : "Sắp chiếu"
            let itemID = (entry["id"] as? String) ?? "\(parsedAnime.id)-\(epNum)-\(Int(airingAt))"

            grouped[day, default: []].append(
                AnimeScheduleItem(
                    id: itemID,
                    anime: parsedAnime,
                    airTime: timeString,
                    pubTimeFormat: timeString,
                    expectedEpisode: epText,
                    statusText: statusText,
                    dayOfWeek: day
                )
            )
        }

        guard !grouped.values.allSatisfy(\.isEmpty) else { throw AnimeServiceError.emptyData }
        scheduleCache = (Date(), grouped)
        return grouped
    }

    func detail(_ anime: Anime) async throws -> AnimeDetail {
        guard anime.source == .miruro, watchRoute(anime.url) else { throw AnimeServiceError.invalidURL }
        let mediaID = anime.url.pathComponents[2]
        if !usesExternalSession, let cached = detailCache[mediaID], Date().timeIntervalSince(cached.date) < 300 {
            return cached.detail
        }
        let rebasedURL = rebaseToActiveHost(anime.url)
        var parsedDetail: AnimeDetail?
        var watchResultPage: MiruroPage?
        var resolvedMediaID = mediaID

        do {
            let (page, canonicalURL) = try await watchPage(rebasedURL, number: "1")
            watchResultPage = page
            if canonicalURL.pathComponents.count >= 3 {
                resolvedMediaID = canonicalURL.pathComponents[2]
            }
            let canonicalAnime = Anime(
                title: anime.title, subtitle: anime.subtitle, url: canonicalURL,
                imageURL: anime.imageURL, bannerURL: anime.bannerURL,
                episodeText: anime.episodeText, quality: anime.quality,
                score: anime.score, summary: anime.summary, info: anime.info,
                source: .miruro, catalogLabel: anime.catalogLabel
            )
            parsedDetail = try detail(from: page, anime: canonicalAnime)
        } catch {
            if usesExternalSession { throw error }
            // Fallback 1: canonical redirect via generic slug `/watch/<id>/anime`
            let genericWatchURL = activeBaseURL.appendingPathComponent("watch").appendingPathComponent(mediaID).appendingPathComponent("anime")
            if let (page, canonicalURL) = try? await watchPage(genericWatchURL, number: "1"),
               let built = try? detail(from: page, anime: Anime(
                   title: anime.title, subtitle: anime.subtitle, url: canonicalURL,
                   imageURL: anime.imageURL, bannerURL: anime.bannerURL,
                   episodeText: anime.episodeText, quality: anime.quality,
                   score: anime.score, summary: anime.summary, info: anime.info,
                   source: .miruro, catalogLabel: anime.catalogLabel
               )) {
                watchResultPage = page
                if canonicalURL.pathComponents.count >= 3 { resolvedMediaID = canonicalURL.pathComponents[2] }
                parsedDetail = built
            } else if let infoBuilt = try? await infoPageDetail(mediaID: mediaID, anime: anime) {
                // Fallback 2: `/info/<id>/<slug>/__data.json?x-sveltekit-invalidated=01`
                parsedDetail = infoBuilt
            } else {
                throw error
            }
        }

        guard let detail = parsedDetail else { throw AnimeServiceError.emptyData }

        if let page = watchResultPage, let first = detail.episodes.first(where: { $0.number == 1 }) {
            let options = streams(from: page, episode: 1)
            initialStreams = options.isEmpty ? nil : (first.url, Date(), options)
            if !options.isEmpty {
                sourcesCache["\(resolvedMediaID):1"] = (Date(), options)
                sourcesCache["\(mediaID):1"] = (Date(), options)
            }
        }
        if !usesExternalSession {
            if detailCache.count >= 40 { detailCache.removeAll() }
            detailCache[mediaID] = (Date(), detail)
        }
        return detail
    }

    private func infoPageDetail(mediaID: String, anime: Anime) async throws -> AnimeDetail {
        let slug = anime.url.pathComponents.count >= 4 ? anime.url.pathComponents[3] : "anime"
        let infoPath = "/info/\(mediaID)/\(slug)/__data.json?x-sveltekit-invalidated=01"
        let data = try await requestPath(infoPath)
        let page = try MiruroPage(data)
        guard let media = (page.field("detail") as? Object) ?? (page.field("media") as? Object) else {
            throw AnimeServiceError.emptyData
        }
        let currentSlug = (page.field("currentSlug") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var watchBase = activeBaseURL.appendingPathComponent("watch").appendingPathComponent(mediaID)
        if let currentSlug, !currentSlug.isEmpty { watchBase.appendPathComponent(currentSlug) }
        else if !slug.isEmpty && slug != "anime" { watchBase.appendPathComponent(slug) }

        var episodes: [Episode] = []
        if let epRows = page.field("episodes") as? [Object] {
            episodes = parseEpisodeRows(epRows, baseWatchURL: watchBase)
        }
        if episodes.isEmpty {
            let counts = (media["episodeCounts"] as? Object) ?? (media["episode_counts"] as? Object)
            let maxCount = [
                (counts?["sub"] as? NSNumber)?.intValue ?? 0,
                (counts?["raw"] as? NSNumber)?.intValue ?? 0,
                (counts?["dub"] as? NSNumber)?.intValue ?? 0,
                (media["episodes"] as? NSNumber)?.intValue ?? 0,
                (media["episode_count"] as? NSNumber)?.intValue ?? 0,
                (media["episodeCount"] as? NSNumber)?.intValue ?? 0
            ].max() ?? 0
            if maxCount > 0 {
                let capped = min(maxCount, 2000)
                let format = (media["format"] as? String ?? "").uppercased()
                episodes = (1...capped).compactMap { num -> Episode? in
                    guard var route = URLComponents(url: watchBase, resolvingAgainstBaseURL: false) else { return nil }
                    route.queryItems = [.init(name: "ep", value: String(num))]
                    guard let epURL = route.url else { return nil }
                    let label = (capped == 1 && format == "MOVIE") ? "Full Movie" : "Tập \(num)"
                    return Episode(title: label, url: epURL, number: num, season: "Miruro", source: .miruro)
                }
            }
        }

        let poster = Self.remoteURL(media["cover_url"] ?? media["coverUrl"]) ?? anime.imageURL
        let banner = Self.remoteURL(media["banner_url"] ?? media["background_url"] ?? media["bannerImage"]) ?? anime.bannerURL ?? poster
        let format = media["format"] as? String
        let year = ((media["season_year"] ?? media["seasonYear"]) as? NSNumber)?.intValue.description
        let score = ((media["average_score"] ?? media["averageScore"]) as? NSNumber).map {
            String(format: "★ %.1f", $0.doubleValue > 10 ? $0.doubleValue / 10 : $0.doubleValue)
        }
        let infoText = [format, year, score].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")

        return AnimeDetail(
            title: title(media) ?? anime.title,
            posterURL: poster,
            bannerURL: banner,
            summary: (media["description"] as? String ?? anime.summary).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression),
            info: infoText,
            episodes: episodes
        )
    }

    func detail(from page: MiruroPage, anime: Anime) throws -> AnimeDetail {
        guard let media = page.field("media") as? Object else { throw AnimeServiceError.emptyData }
        let decoded = (page.field("episodesData") as? Object) ?? page.chunkMatching { $0["episodes"] is [Object] }
        let items = decoded?["episodes"] as? [Object] ?? []
        var episodes = parseEpisodeRows(items, baseWatchURL: anime.url)

        if episodes.isEmpty {
            let counts = (media["episodeCounts"] as? Object) ?? (media["episode_counts"] as? Object)
            let maxCount = [
                (counts?["sub"] as? NSNumber)?.intValue ?? 0,
                (counts?["raw"] as? NSNumber)?.intValue ?? 0,
                (counts?["dub"] as? NSNumber)?.intValue ?? 0,
                (media["episodes"] as? NSNumber)?.intValue ?? 0,
                (media["episodeCount"] as? NSNumber)?.intValue ?? 0
            ].max() ?? 0
            if maxCount > 0 {
                let capped = min(maxCount, 2000)
                let format = (media["format"] as? String ?? "").uppercased()
                episodes = (1...capped).compactMap { num -> Episode? in
                    guard var route = URLComponents(url: anime.url, resolvingAgainstBaseURL: false) else { return nil }
                    route.queryItems = [.init(name: "ep", value: String(num))]
                    guard let epURL = route.url else { return nil }
                    let label = (capped == 1 && format == "MOVIE") ? "Full Movie" : "Tập \(num)"
                    return Episode(title: label, url: epURL, number: num, season: "Miruro", source: .miruro)
                }
            }
        }

        let cover = (media["coverImage"] as? Object) ?? (media["cover_image"] as? Object)
        let poster = Self.remoteURL(cover?["extraLarge"] ?? cover?["large"] ?? media["coverUrl"] ?? media["cover_url"]) ?? anime.imageURL
        let banner = Self.remoteURL(media["bannerImage"] ?? media["backgroundImage"] ?? media["banner_url"] ?? media["background_url"]) ?? anime.bannerURL ?? poster
        let format = media["format"] as? String
        let year = ((media["seasonYear"] ?? media["season_year"]) as? NSNumber)?.intValue.description
        let score = ((media["averageScore"] ?? media["average_score"]) as? NSNumber).map { String(format: "★ %.1f", $0.doubleValue > 10 ? $0.doubleValue / 10 : $0.doubleValue) }
        let infoText = [format, year, score].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")

        return AnimeDetail(
            title: title(media) ?? anime.title,
            posterURL: poster,
            bannerURL: banner,
            summary: (media["description"] as? String ?? anime.summary).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression),
            info: infoText,
            episodes: episodes
        )
    }

    private func parseEpisodeRows(_ items: [Object], baseWatchURL: URL) -> [Episode] {
        var seen = Set<Double>()
        return items.compactMap { row -> Episode? in
            guard let number = row["number"] as? NSNumber, number.doubleValue.isFinite,
                  number.doubleValue > 0, number.doubleValue < 100_000,
                  seen.insert(number.doubleValue).inserted,
                  var route = URLComponents(url: baseWatchURL, resolvingAgainstBaseURL: false) else { return nil }
            route.queryItems = [.init(name: "ep", value: number.stringValue)]
            guard let url = route.url else { return nil }
            let label = "Tập " + number.stringValue
            let name = (row["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasDistinctName = name.map { !$0.isEmpty && $0.caseInsensitiveCompare("Episode \(number.stringValue)") != .orderedSame } ?? false
            return Episode(
                title: hasDistinctName ? "\(label) · \(name!)" : label,
                url: url,
                number: Int(exactly: number.doubleValue),
                season: "Miruro",
                source: .miruro
            )
        }
    }

    func resolve(_ episode: Episode, refresh: Bool) async throws -> ResolvedPlayback {
        guard episode.source == .miruro, watchRoute(episode.url),
              let rawNumber = URLComponents(url: episode.url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "ep" })?.value,
              let number = Double(rawNumber) else { throw AnimeServiceError.invalidURL }
        let mediaID = episode.url.pathComponents[2]
        let cacheKey = "\(mediaID):\(rawNumber)"
        var options: [NativeStream] = []

        if !refresh, let cached = initialStreams, cached.url == episode.url, Date().timeIntervalSince(cached.date) < 180 {
            options = cached.streams
        } else if !refresh, !usesExternalSession, let cached = sourcesCache[cacheKey], Date().timeIntervalSince(cached.date) < 1200 {
            options = cached.streams
        } else {
            var route = URLComponents(url: activeBaseURL.appendingPathComponent("api/sources"), resolvingAgainstBaseURL: false)!
            route.queryItems = [.init(name: "id", value: mediaID), .init(name: "n", value: rawNumber)]
            if let data = try? await request(route.url!),
               let json = try? JSONSerialization.jsonObject(with: data) as? Object {
                options = streams(from: json, episode: number)
            }
            if options.isEmpty, !usesExternalSession {
                if let (page, _) = try? await watchPage(rebaseToActiveHost(episode.url), number: rawNumber) {
                    options = streams(from: page, episode: number)
                }
            }
            if !options.isEmpty, !usesExternalSession {
                if sourcesCache.count >= 60 { sourcesCache.removeAll() }
                sourcesCache[cacheKey] = (Date(), options)
            }
        }

        if !usesExternalSession, options.count > 1 {
            options = await prioritizeHealthyStream(options)
        }

        guard let first = options.first else { throw AnimeServiceError.emptyData }
        return ResolvedPlayback(url: first.url, headers: first.headers, webURL: nil, isWeb: false,
                                nativeFallbacks: Array(options.dropFirst()), captions: first.captions, label: first.label,
                                hlsPlaylistQuery: first.hlsPlaylistQuery, hlsSegmentOrigin: first.hlsSegmentOrigin)
    }

    func streams(from page: MiruroPage, episode: Double) -> [NativeStream] {
        let data = (page.field("sourcesData") as? Object) ?? page.chunkMatching { $0["tracks"] is [Object] }
        return streams(from: data, episode: episode)
    }

    private func streams(from data: Object?, episode: Double) -> [NativeStream] {
        guard let data else { return [] }
        if let epNum = data["episodeNumber"] as? NSNumber, epNum.doubleValue != episode { return [] }
        guard let tracks = data["tracks"] as? [Object] else { return [] }
        let order = data["providerOrder"] as? [String] ?? []
        let config = data["config"] as? [String: Object] ?? [:]

        let addUA = !usesExternalSession
        var sharedCaptions: [RemoteCaption] = []
        var sharedCaptionURLs = Set<URL>()
        for row in tracks {
            for provider in row["providers"] as? [Object] ?? [] {
                let providerHeaders = Self.extractSafeHeaders(
                    (provider["servers"] as? [Object])?.first?["headers"] as? [String: String] ?? [:]
                )
                for subtitle in provider["subtitles"] as? [Object] ?? [] {
                    guard let url = Self.remoteURL(subtitle["file"] ?? subtitle["url"]),
                          let label = subtitle["label"] as? String,
                          sharedCaptionURLs.insert(url).inserted else { continue }
                    let lang = subtitle["language"] as? String ?? ""
                    let captionHeaders = Self.cdnHeaders(for: url, existing: providerHeaders, includeUserAgent: addUA)
                    sharedCaptions.append(RemoteCaption(title: label, language: lang, url: url, headers: captionHeaders))
                }
            }
        }
        sharedCaptions = Self.sortCaptionsVietnameseFirst(sharedCaptions)

        var seen = Set<URL>()
        var options: [NativeStream] = []
        for track in ["ssub", "sub", "dub", "raw"] {
            for row in tracks where (row["track"] as? String)?.lowercased() == track {
                let providers = row["providers"] as? [Object] ?? []
                func priority(_ provider: Object) -> Int {
                    order.firstIndex(of: provider["provider"] as? String ?? "") ?? order.count
                }
                for provider in providers.sorted(by: { priority($0) < priority($1) }) {
                    let providerName = provider["provider"] as? String ?? ""
                    let providerConfig = !providerName.isEmpty ? config[providerName] : nil
                    if providerConfig?["visible"] as? Bool == false { continue }
                    let hlsConfig = providerConfig?["hls"] as? Object
                    let segmentOrigin: URL? = {
                        guard let segCfg = hlsConfig?["segments"] as? Object,
                              segCfg["enabled"] as? Bool == true else { return nil }
                        return Self.remoteURL(segCfg["origin"])
                    }()
                    let playlistQuery: [String: String] = {
                        guard let qCfg = hlsConfig?["query"] as? Object,
                              qCfg["enabled"] as? Bool == true,
                              let params = qCfg["params"] as? Object else { return [:] }
                        var out: [String: String] = [:]
                        for (k, v) in params {
                            if let s = v as? String, !k.isEmpty, !s.isEmpty { out[k] = s }
                        }
                        return out
                    }()
                    for (serverIdx, server) in (provider["servers"] as? [Object] ?? []).enumerated() {
                        let baseHeaders = Self.extractSafeHeaders(server["headers"] as? [String: String] ?? [:])
                        var ownCaptions = (provider["subtitles"] as? [Object] ?? []).compactMap { subtitle -> RemoteCaption? in
                            guard let url = Self.remoteURL(subtitle["file"] ?? subtitle["url"]),
                                  let label = subtitle["label"] as? String else { return nil }
                            return RemoteCaption(title: label, language: subtitle["language"] as? String ?? "",
                                                 url: url, headers: Self.cdnHeaders(for: url, existing: baseHeaders, includeUserAgent: addUA))
                        }
                        if ownCaptions.isEmpty {
                            ownCaptions = sharedCaptions
                        } else if !sharedCaptions.isEmpty {
                            var ownURLs = Set(ownCaptions.map(\.url))
                            let extra = sharedCaptions.filter { ownURLs.insert($0.url).inserted }
                            ownCaptions = Self.sortCaptionsVietnameseFirst(ownCaptions + extra)
                        }
                        let serverTitle = ((server["name"] as? String) ?? (server["server"] as? String))?
                            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let trackBadge: String = {
                            switch track {
                            case "ssub": return "SoftSub"
                            case "sub": return "Sub"
                            case "dub": return "Dub"
                            default: return "Raw"
                            }
                        }()
                        let displayProvider = providerName.isEmpty ? "Server \(serverIdx + 1)" : providerName.capitalized
                        let label = serverTitle.isEmpty ? "\(displayProvider) · \(trackBadge)" : "\(displayProvider) (\(serverTitle)) · \(trackBadge)"
                        for stream in server["streams"] as? [Object] ?? [] {
                            let format = (stream["format"] as? String ?? "").lowercased()
                            guard format.isEmpty || ["hls", "mp4", "m3u8"].contains(format),
                                  let url = Self.remoteURL(stream["url"]), seen.insert(url).inserted else { continue }
                            let finalHeaders = Self.cdnHeaders(for: url, existing: baseHeaders, includeUserAgent: addUA)
                            options.append(NativeStream(url: url, headers: finalHeaders, captions: ownCaptions, label: label,
                                                        hlsPlaylistQuery: playlistQuery, hlsSegmentOrigin: segmentOrigin))
                        }
                    }
                }
            }
        }
        return Array(options.prefix(12))
    }

    private static func extractSafeHeaders(_ raw: [String: String]) -> [String: String] {
        raw.filter { name, value in
            ["origin", "referer", "user-agent"].contains(name.lowercased())
                && !value.contains("\r") && !value.contains("\n")
        }
    }

    private static func cdnHeaders(for url: URL, existing: [String: String], includeUserAgent: Bool = false) -> [String: String] {
        guard let host = url.host?.lowercased() else { return existing }
        let hasOrigin = existing.keys.contains { $0.lowercased() == "origin" }
        let hasReferer = existing.keys.contains { $0.lowercased() == "referer" }
        let hasUA = existing.keys.contains { $0.lowercased() == "user-agent" }
        var out = existing
        if host.contains("pearlwinter.top") || host.contains("sunwaveclear.top") || host.contains("keeply.top") {
            if !hasOrigin { out["Origin"] = "https://strm.cx" }
            if !hasReferer { out["Referer"] = "https://strm.cx/" }
        } else if host.contains("krussdomi.com") || host.contains("advancedairesearchlab.xyz") {
            if !hasOrigin { out["Origin"] = "https://krussdomi.com" }
            if !hasReferer { out["Referer"] = "https://krussdomi.com/" }
        } else if host.contains("megaplay.buzz") || host.contains("nexabloom.top") || host.contains("shiora.top")
                    || host.contains("akirax.buzz") || host.contains("laggedduringcutscene.site") || host.contains("imgnex.top")
                    || host.contains("quavex.top") {
            if !hasReferer { out["Referer"] = "https://megaplay.buzz/" }
        }
        if includeUserAgent {
            if !hasUA { out["User-Agent"] = Self.safariUserAgent }
            if !out.keys.contains(where: { $0.lowercased() == "accept" }) { out["Accept"] = "*/*" }
        }
        return out
    }

    private static func sortCaptionsVietnameseFirst(_ captions: [RemoteCaption]) -> [RemoteCaption] {
        func rank(_ caption: RemoteCaption) -> Int {
            let lang = caption.language.lowercased()
            let title = caption.title.lowercased()
            if lang.hasPrefix("vi") || title.contains("viet") || title.contains("tiếng việt") { return 0 }
            if lang.hasPrefix("en") || title.contains("english") { return 1 }
            return 2
        }
        return captions.enumerated().sorted { a, b in
            let ra = rank(a.element), rb = rank(b.element)
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
    }

    private func prioritizeHealthyStream(_ streams: [NativeStream]) async -> [NativeStream] {
        let probeSession: URLSession = {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 3.5
            cfg.timeoutIntervalForResource = 4.5
            return URLSession(configuration: cfg)
        }()
        defer { probeSession.invalidateAndCancel() }

        let maxToProbe = min(6, streams.count)
        var healthy: [Int] = []
        var failed = Set<Int>()

        for waveStart in stride(from: 0, to: maxToProbe, by: 3) {
            let waveEnd = min(waveStart + 3, maxToProbe)
            let waveResults: [(Int, Bool)] = await withTaskGroup(of: (Int, Bool).self) { group in
                for idx in waveStart..<waveEnd {
                    let stream = streams[idx]
                    group.addTask {
                        var probeURL = stream.url
                        if !stream.hlsPlaylistQuery.isEmpty,
                           var comps = URLComponents(url: probeURL, resolvingAgainstBaseURL: false) {
                            var items = comps.queryItems ?? []
                            for (k, v) in stream.hlsPlaylistQuery {
                                items.removeAll { $0.name == k }
                                items.append(URLQueryItem(name: k, value: v))
                            }
                            comps.queryItems = items
                            if let updated = comps.url { probeURL = updated }
                        }
                        var req = URLRequest(url: probeURL)
                        req.setValue(Self.safariUserAgent, forHTTPHeaderField: "User-Agent")
                        for (k, v) in stream.headers { req.setValue(v, forHTTPHeaderField: k) }
                        guard let (data, resp) = try? await probeSession.data(for: req),
                              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                              !data.isEmpty else {
                            return (idx, false)
                        }
                        let head = String(data: data.prefix(256), encoding: .utf8)?
                            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))) ?? ""
                        let isHTML = head.lowercased().hasPrefix("<!doctype") || head.lowercased().hasPrefix("<html")
                        let ok = !isHTML && (head.hasPrefix("#EXTM3U") || stream.url.pathExtension.lowercased() == "mp4")
                        return (idx, ok)
                    }
                }
                var results: [(Int, Bool)] = []
                for await pair in group { results.append(pair) }
                return results
            }
            for (idx, ok) in waveResults.sorted(by: { $0.0 < $1.0 }) {
                if ok { healthy.append(idx) } else { failed.insert(idx) }
            }
            if !healthy.isEmpty { break }
        }

        guard !healthy.isEmpty else { return streams }
        let remaining = (0..<streams.count).filter { !healthy.contains($0) && !failed.contains($0) }
        let failedOrdered = (0..<streams.count).filter { failed.contains($0) }
        return (healthy + remaining + failedOrdered).map { streams[$0] }
    }

    func catalogItems(_ rows: [Object]) -> [Anime] {
        var seen = Set<String>()
        return rows.compactMap { row in
            guard let id = row["animeId"] as? String ?? row["id"] as? String,
                  id.range(of: #"^[A-Za-z0-9_-]{1,100}$"#, options: .regularExpression) != nil,
                  let title = title(row), seen.insert(id).inserted else { return nil }
            let names = row["title"] as? Object
            let candidates = [names?["english"], names?["romaji"]].compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let routeTitle = candidates.min { $0.utf16.count < $1.utf16.count } ?? title
            let slug = routeTitle.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US"))
                .lowercased().replacingOccurrences(of: #"[^a-z0-9\s-]"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"[\s-]+"#, with: "-", options: .regularExpression)
            var url = activeBaseURL.appendingPathComponent("watch").appendingPathComponent(id)
            if !slug.isEmpty && slug != id { url.appendPathComponent(slug) }

            let counts = (row["episodeCounts"] as? Object) ?? (row["episode_counts"] as? Object)
            let latestEp = (row["episode"] as? NSNumber)?.intValue
                ?? (counts?["sub"] as? NSNumber)?.intValue
                ?? (counts?["raw"] as? NSNumber)?.intValue
                ?? (counts?["dub"] as? NSNumber)?.intValue
            let totalEp = ((row["episodeCount"] ?? row["episode_count"]) as? NSNumber)?.intValue
            let epText: String = {
                if let latestEp, latestEp > 0 { return "Tập \(latestEp)" }
                if let totalEp, totalEp > 0 { return "Tập \(totalEp)" }
                return ""
            }()
            let rawScore = ((row["averageScore"] ?? row["average_score"]) as? NSNumber)?.doubleValue
            let scoreStr = rawScore.flatMap { $0 > 0 ? String(format: "%.1f", $0 > 10 ? $0 / 10 : $0) : nil } ?? ""

            return Anime(
                title: title,
                url: url,
                imageURL: Self.remoteURL(row["coverUrl"] ?? row["cover_url"]),
                bannerURL: Self.remoteURL(row["backdropUrl"] ?? row["backgroundUrl"] ?? row["banner_url"] ?? row["background_url"]),
                episodeText: epText,
                quality: row["format"] as? String ?? "",
                score: scoreStr,
                summary: (row["description"] as? String ?? "").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression),
                source: .miruro
            )
        }
    }

    private func title(_ row: Object) -> String? {
        let names = row["title"] as? Object
        return [names?["english"], names?["romaji"], names?["native"]].compactMap { $0 as? String }.first { !$0.isEmpty }
    }

    private func watchRoute(_ url: URL) -> Bool {
        guard url.scheme == "https",
              let host = url.host?.lowercased(),
              Self.mirrorHosts.contains(host),
              url.user == nil, url.password == nil, url.port == nil,
              (3...4).contains(url.pathComponents.count),
              url.pathComponents[1] == "watch" else { return false }
        return true
    }

    private func stripQueryAndFragment(_ url: URL) -> URL {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        comps.query = nil
        comps.fragment = nil
        return comps.url ?? url
    }

    private func rebaseToActiveHost(_ url: URL) -> URL {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        comps.host = activeBaseURL.host
        return comps.url ?? url
    }

    private func watchPage(_ url: URL, number: String) async throws -> (MiruroPage, URL) {
        var pageURL = stripQueryAndFragment(url)
        var currentNumber = number
        for _ in 0..<4 {
            var route = URLComponents(url: pageURL.appendingPathComponent("__data.json"), resolvingAgainstBaseURL: false)!
            route.queryItems = [.init(name: "ep", value: currentNumber), .init(name: "x-sveltekit-invalidated", value: "01")]
            let data = try await request(route.url!)
            if let packet = try? JSONSerialization.jsonObject(with: data) as? Object,
               packet["type"] as? String == "redirect" {
                guard let location = packet["location"] as? String,
                      let rawNext = URL(string: location, relativeTo: pageURL)?.absoluteURL else {
                    throw AnimeServiceError.invalidResponse
                }
                let next = stripQueryAndFragment(rawNext)
                let nextNumber = URLComponents(url: rawNext, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "ep" })?.value ?? currentNumber
                guard watchRoute(next),
                      (next.path != pageURL.path || nextNumber != currentNumber) else {
                    throw AnimeServiceError.invalidResponse
                }
                pageURL = next
                currentNumber = nextNumber
                continue
            }
            return (try MiruroPage(data), pageURL)
        }
        throw AnimeServiceError.invalidResponse
    }

    private func relativePath(for url: URL) -> String {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.path }
        let path = comps.percentEncodedPath.isEmpty ? "/" : comps.percentEncodedPath
        if let query = comps.percentEncodedQuery, !query.isEmpty {
            return "\(path)?\(query)"
        }
        return path
    }

    private func requestPath(_ path: String) async throws -> Data {
        guard let url = URL(string: path, relativeTo: activeBaseURL)?.absoluteURL else {
            throw AnimeServiceError.invalidURL
        }
        return try await request(url)
    }

    private func requestBatch(paths: [String]) async throws -> [String: Data] {
        #if canImport(WebKit) && canImport(UIKit)
        if !usesExternalSession {
            let map = try await MiruroWebBridge.shared.fetchBatch(paths: paths)
            activeBaseURL = MiruroWebBridge.shared.activeOrigin
            var results: [String: Data] = [:]
            for (path, entry) in map where (200..<300).contains(entry.status) && !MiruroWebBridge.looksLikeCloudflare(entry.body) {
                results[path] = Data(entry.body.utf8)
            }
            return results
        }
        #endif

        var results: [String: Data] = [:]
        await withTaskGroup(of: (String, Data?).self) { group in
            for path in paths {
                guard let url = URL(string: path, relativeTo: activeBaseURL)?.absoluteURL else { continue }
                group.addTask { [weak self] in
                    guard let self else { return (path, nil) }
                    return (path, try? await self.directSessionRequest(url))
                }
            }
            for await (path, data) in group {
                if let data { results[path] = data }
            }
        }
        return results
    }

    private func directSessionRequest(_ url: URL) async throws -> Data {
        var req = URLRequest(url: url)
        req.setValue("application/json,text/sveltekit-data", forHTTPHeaderField: "Accept")
        req.setValue(activeBaseURL.absoluteString, forHTTPHeaderField: "Referer")
        if !usesExternalSession {
            req.setValue(Self.safariUserAgent, forHTTPHeaderField: "User-Agent")
        }
        let (data, response) = try await session.data(for: req)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw AnimeServiceError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw AnimeServiceError.http(http.statusCode) }
        guard let finalHost = http.url?.host?.lowercased(),
              Self.mirrorHosts.contains(finalHost),
              data.count <= 12 * 1024 * 1024 else { throw AnimeServiceError.invalidResponse }
        if !usesExternalSession,
           let head = String(data: data.prefix(512), encoding: .utf8)?.lowercased(),
           head.contains("just a moment") || head.contains("cf-browser-verification") {
            throw AnimeServiceError.http(403)
        }
        return data
    }

    private func request(_ url: URL) async throws -> Data {
        #if canImport(WebKit) && canImport(UIKit)
        if !usesExternalSession {
            let data = try await MiruroWebBridge.shared.fetch(path: relativePath(for: url))
            activeBaseURL = MiruroWebBridge.shared.activeOrigin
            return data
        }
        #endif
        return try await directSessionRequest(url)
    }

    private static func remoteURL(_ value: Any?) -> URL? {
        guard let string = value as? String, let url = URL(string: string), url.scheme == "https",
              url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url
    }
}
