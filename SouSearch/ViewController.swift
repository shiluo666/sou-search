import UIKit
import WebKit

class ViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, UITableViewDataSource, UITableViewDelegate, UIGestureRecognizerDelegate {
    // Primary / backup entry hosts (2026-12-22): direct access to
    // sou.shiluo.net is intermittently unreachable from mainland networks
    // (Cloudflare free anycast), so the same search is also served at
    // sou.slsms.top. Mode "auto" (default) starts on the last entry that
    // worked and fails over to the other one when the home page fails to
    // load or stalls; the toolbar entry button lets the user pin either.
    private enum EntryMode: String { case auto, primary, backup }
    private let primaryHost = "jp.shiluo.net"
    private let backupHost = "sou.shiluo.net"
    private var entryMode: EntryMode {
        get { EntryMode(rawValue: UserDefaults.standard.string(forKey: "souEntryMode") ?? "") ?? .auto }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "souEntryMode") }
    }
    // Entry currently in use. In auto mode this is persisted so the next
    // launch starts on whichever entry worked last.
    private var currentHost: String {
        get {
            switch entryMode {
            case .primary: return primaryHost
            case .backup: return backupHost
            case .auto:
                let saved = UserDefaults.standard.string(forKey: "souAutoHost") ?? ""
                return (saved == backupHost) ? backupHost : primaryHost
            }
        }
        set {
            if entryMode == .auto {
                UserDefaults.standard.set(newValue, forKey: "souAutoHost")
            }
            updateEntryButton()
        }
    }
    private var homeURL: URL { URL(string: "https://\(currentHost)")! }
    private func isEntryHost(_ host: String?) -> Bool {
        host == primaryHost || host == backupHost
    }
    private func otherHost(_ host: String) -> String {
        host == primaryHost ? backupHost : primaryHost
    }
    private func entryName(_ host: String) -> String {
        host == primaryHost ? "日本入口" : "美国入口"
    }
    // Pending home-entry load per tab, for the stall watchdog + failover.
    // generation guards against a stale timer firing after a newer load.
    private var pendingEntryLoad: [ObjectIdentifier: (host: String, url: URL, generation: Int, triedOther: Bool)] = [:]
    private var loadGeneration = 0
    private var entryButton: UIBarButtonItem!
    private var toastLabel: UILabel!
    private var tabs: [WKWebView] = []
    private var current = 0
    private var container: UIView!
    private var toolbar: UIToolbar!
    private var progressBar: UIProgressView!
    private var tabsButton: UIBarButtonItem!
    private var backButton: UIBarButtonItem!
    private var forwardButton: UIBarButtonItem!
    private var overview: UIView!
    private var tableView: UITableView!
    // Last known URL per tab, so a terminated web-content process can be
    // reloaded to where the user was instead of a dead white page.
    private var lastURLs: [ObjectIdentifier: URL] = [:]
    private var terminated: Set<ObjectIdentifier> = []
    private var observations: [ObjectIdentifier: [NSKeyValueObservation]] = [:]
    private var lastNewTab: (url: URL, at: Date)?

    private var webView: WKWebView { tabs[current] }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .white
        container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(container)

        toolbar = UIToolbar()
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(toolbar)
        backButton = UIBarButtonItem(image: UIImage(systemName: "chevron.left"), style: .plain, target: self, action: #selector(goBack))
        forwardButton = UIBarButtonItem(image: UIImage(systemName: "chevron.right"), style: .plain, target: self, action: #selector(goForward))
        let home = UIBarButtonItem(image: UIImage(systemName: "house"), style: .plain, target: self, action: #selector(goHome))
        entryButton = UIBarButtonItem(title: "自动·日", style: .plain, target: nil, action: nil)
        entryButton.menu = makeEntryMenu()
        tabsButton = UIBarButtonItem(title: "1", style: .plain, target: self, action: #selector(showTabs))
        let add = UIBarButtonItem(image: UIImage(systemName: "plus"), style: .plain, target: self, action: #selector(newTabTapped))
        let flex = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
        toolbar.items = [backButton, flex, forwardButton, flex, home, flex, entryButton, flex, tabsButton, flex, add]
        updateEntryButton()

        // Loading progress: taps (history, result, relay links) get instant
        // feedback instead of a frozen-looking page for 1-3s.
        progressBar = UIProgressView(progressViewStyle: .bar)
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.progressTintColor = .systemBlue
        progressBar.trackTintColor = .clear
        progressBar.alpha = 0
        view.addSubview(progressBar)

        // Small pill toast, e.g. "已切换备用入口" after an auto failover.
        toastLabel = UILabel()
        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        toastLabel.font = .systemFont(ofSize: 13, weight: .medium)
        toastLabel.textColor = .white
        toastLabel.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        toastLabel.textAlignment = .center
        toastLabel.layer.cornerRadius = 14
        toastLabel.layer.masksToBounds = true
        toastLabel.alpha = 0
        view.addSubview(toastLabel)

        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: toolbar.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            toolbar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            progressBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            progressBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            progressBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 2.5),
            toastLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toastLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            toastLabel.heightAnchor.constraint(equalToConstant: 28),
            toastLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 150)
        ])
        NotificationCenter.default.addObserver(
            self, selector: #selector(appWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification, object: nil)
        // Explicit edge-swipe back/forward. allowsBackForwardNavigationGestures
        // alone didn't trigger for the user on relay pages (page pan handlers /
        // horizontal content swallow it), so right-swipe did nothing
        // (2026-12-22). These recognizers sit on the container view and run
        // simultaneously with the web view's scroll pan.
        let backEdge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeBack(_:)))
        backEdge.edges = .left
        backEdge.delegate = self
        view.addGestureRecognizer(backEdge)
        let fwdEdge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeForward(_:)))
        fwdEdge.edges = .right
        fwdEdge.delegate = self
        view.addGestureRecognizer(fwdEdge)
        addTab(url: homeURL)
    }

    private func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        // One shared process pool / data store for all tabs: less memory,
        // fewer content-process kills after backgrounding.
        config.processPool = WKProcessPool.shared
        config.websiteDataStore = .default()
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.isOpaque = false
        wv.backgroundColor = .white
        wv.scrollView.backgroundColor = .white
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.allowsLinkPreview = false
        wv.translatesAutoresizingMaskIntoConstraints = false
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(reload), for: .valueChanged)
        wv.scrollView.refreshControl = refresh
        observe(wv)
        return wv
    }

    // KVO keeps back/forward enabled-state and the progress bar truthful at
    // all times. Previously they only updated on didCommit/didFinish, so
    // after JS/history navigations the buttons stayed greyed-out and looked
    // dead (2026-12-22).
    private func observe(_ wv: WKWebView) {
        let id = ObjectIdentifier(wv)
        var obs: [NSKeyValueObservation] = []
        obs.append(wv.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in
            self?.updateToolbar()
        })
        obs.append(wv.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in
            self?.updateToolbar()
        })
        obs.append(wv.observe(\.url, options: [.new]) { [weak self] w, _ in
            if let u = w.url { self?.lastURLs[ObjectIdentifier(w)] = u }
            self?.updateToolbar()
        })
        obs.append(wv.observe(\.estimatedProgress, options: [.new]) { [weak self] w, _ in
            guard let self = self, w === self.webView else { return }
            let p = Float(w.estimatedProgress)
            self.progressBar.alpha = (p > 0.01 && p < 0.99) ? 1 : 0
            self.progressBar.setProgress(max(p, 0.08), animated: true)
        })
        obs.append(wv.observe(\.isLoading, options: [.new]) { [weak self] w, _ in
            guard let self = self, w === self.webView else { return }
            if !w.isLoading {
                UIView.animate(withDuration: 0.25) { self.progressBar.alpha = 0 }
                w.scrollView.refreshControl?.endRefreshing()
            }
            self.updateToolbar()
        })
        observations[id] = obs
    }

    private func addTab(url: URL) {
        // decidePolicy and createWebViewWith can both fire for one
        // target=_blank tap; don't open the same tab twice.
        if let last = lastNewTab, last.url == url, Date().timeIntervalSince(last.at) < 1.5 {
            return
        }
        lastNewTab = (url, Date())
        let wv = makeWebView()
        tabs.append(wv)
        current = tabs.count - 1
        lastURLs[ObjectIdentifier(wv)] = url
        showCurrent()
        if isEntryHost(url.host) {
            loadEntryHome(in: wv, url: url)
        } else {
            wv.load(URLRequest(url: url))
        }
    }

    private func showCurrent() {
        container.subviews.forEach { $0.removeFromSuperview() }
        // Stop hidden tabs loading heavy relay pages in the background;
        // they were competing for connections/memory and freezing the app.
        for (i, w) in tabs.enumerated() where i != current && w.isLoading {
            w.stopLoading()
        }
        let wv = webView
        container.addSubview(wv)
        NSLayoutConstraint.activate([
            wv.topAnchor.constraint(equalTo: container.topAnchor),
            wv.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            wv.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
        updateToolbar()
        reviveIfNeeded(wv)
    }

    private func updateToolbar() {
        guard !tabs.isEmpty, tabsButton != nil else { return }
        tabsButton.title = "\(tabs.count)"
        // Always tappable: goBack falls back to home when there is no
        // history, so the button never looks/feels dead.
        backButton.isEnabled = true
        forwardButton.isEnabled = webView.canGoForward
        backButton.tintColor = webView.canGoBack ? nil : .secondaryLabel
    }

    @objc private func reload() {
        webView.reload()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.webView.scrollView.refreshControl?.endRefreshing()
        }
    }
    @objc private func goBack() {
        if webView.canGoBack {
            webView.goBack()
        } else {
            loadEntryHome(in: webView)
        }
    }
    @objc private func goForward() {
        if webView.canGoForward { webView.goForward() }
    }
    @objc private func edgeBack(_ g: UIScreenEdgePanGestureRecognizer) {
        if g.state == .recognized { goBack() }
    }
    @objc private func edgeForward(_ g: UIScreenEdgePanGestureRecognizer) {
        if g.state == .recognized { goForward() }
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        return true
    }
    @objc private func goHome() { loadEntryHome(in: webView) }
    @objc private func newTabTapped() { addTab(url: homeURL) }

    // MARK: - Primary / backup entry switching
    private func makeEntryMenu() -> UIMenu {
        func action(_ title: String, _ mode: EntryMode) -> UIAction {
            UIAction(title: title, state: entryMode == mode ? .on : .off) { [weak self] _ in
                self?.selectEntryMode(mode)
            }
        }
        return UIMenu(title: "入口切换", children: [
            action("自动切换（失败自动换）", .auto),
            action("日本入口 jp.shiluo.net", .primary),
            action("美国入口 sou.shiluo.net", .backup)
        ])
    }

    private func updateEntryButton() {
        guard entryButton != nil else { return }
        switch entryMode {
        case .auto: entryButton.title = currentHost == primaryHost ? "自动·日" : "自动·美"
        case .primary: entryButton.title = "日本"
        case .backup: entryButton.title = "美国"
        }
        entryButton.menu = makeEntryMenu()
    }

    private func selectEntryMode(_ mode: EntryMode) {
        entryMode = mode
        if mode == .auto {
            // Re-probe from the primary; failover kicks in if it stalls.
            UserDefaults.standard.set(primaryHost, forKey: "souAutoHost")
        }
        updateEntryButton()
        showToast(mode == .auto ? "自动切换入口" : "已切换\(entryName(currentHost))")
        loadEntryHome(in: webView)
    }

    private func showToast(_ text: String) {
        guard toastLabel != nil else { return }
        toastLabel.text = "  \(text)  "
        UIView.animate(withDuration: 0.25) { self.toastLabel.alpha = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            UIView.animate(withDuration: 0.4) { self?.toastLabel.alpha = 0 }
        }
    }

    // Load the search home on the current entry and arm the failover
    // watchdog. Only entry-host loads are tracked: relay/other sites
    // failing must never trigger an entry switch.
    private func loadEntryHome(in wv: WKWebView, url: URL? = nil, triedOther: Bool = false) {
        let target = url ?? homeURL
        armEntryWatchdog(wv, url: target, triedOther: triedOther)
        wv.load(URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
    }


    // Stall watchdog: if the entry page hasn't even committed in 6s
    // (the "主页打不开/加载很慢" case), switch to the other entry
    // instead of leaving the user staring at a spinner.
    private func armEntryWatchdog(_ wv: WKWebView, url: URL, triedOther: Bool = false) {
        loadGeneration += 1
        let gen = loadGeneration
        pendingEntryLoad[ObjectIdentifier(wv)] = (url.host ?? currentHost, url, gen, triedOther)
        guard entryMode == .auto, !triedOther else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) { [weak self, weak wv] in
            guard let self = self, let wv = wv,
                  let pending = self.pendingEntryLoad[ObjectIdentifier(wv)],
                  pending.generation == gen else { return }
            self.failOver(wv, from: pending)
        }
    }

    private func failOver(_ wv: WKWebView,
                          from pending: (host: String, url: URL, generation: Int, triedOther: Bool)) {
        guard entryMode == .auto, !pending.triedOther else { return }
        let next = otherHost(pending.host)
        var comps = URLComponents(url: pending.url, resolvingAgainstBaseURL: false)
        comps?.host = next
        guard let url = comps?.url else { return }
        currentHost = next
        showToast("已切换\(entryName(next))")
        wv.stopLoading()
        loadEntryHome(in: wv, url: url, triedOther: true)
    }

    // MARK: - Background freeze recovery
    // Heavy relay pages get their web-content process killed while the app
    // is backgrounded; returning showed a frozen page where nothing
    // responded (2026-12-22). Reload the tab to its last URL.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        terminated.insert(ObjectIdentifier(webView))
        if webView === self.webView { reviveIfNeeded(webView) }
    }

    @objc private func appWillEnterForeground() {
        guard !tabs.isEmpty else { return }
        let wv = webView
        if terminated.contains(ObjectIdentifier(wv)) || wv.url == nil {
            reviveIfNeeded(wv, force: true)
            return
        }
        // Ping the page; a dead process never answers. Only reload when
        // the ping actually fails, so normal returns keep page state.
        var answered = false
        wv.evaluateJavaScript("1") { _, error in
            answered = (error == nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self = self, !answered, wv === self.webView else { return }
            self.reviveIfNeeded(wv, force: true)
        }
    }

    private func reviveIfNeeded(_ wv: WKWebView, force: Bool = false) {
        let id = ObjectIdentifier(wv)
        guard force || terminated.contains(id) || wv.url == nil else { return }
        terminated.remove(id)
        let target = lastURLs[id] ?? wv.url ?? homeURL
        wv.stopLoading()
        if isEntryHost(target.host) {
            loadEntryHome(in: wv, url: target)
        } else {
            wv.load(URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData))
        }
    }

    @objc private func showTabs() {
        overview = UIView(frame: view.bounds)
        overview.backgroundColor = .systemBackground
        overview.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let title = UILabel()
        title.tag = 100
        title.text = "标签页 (\(tabs.count))"
        title.font = .boldSystemFont(ofSize: 18)
        title.translatesAutoresizingMaskIntoConstraints = false
        let close = UIButton(type: .system)
        close.setTitle("完成", for: .normal)
        close.addTarget(self, action: #selector(hideTabs), for: .touchUpInside)
        close.translatesAutoresizingMaskIntoConstraints = false
        let closeAll = UIButton(type: .system)
        closeAll.setTitle("全部关闭", for: .normal)
        closeAll.setTitleColor(.systemRed, for: .normal)
        closeAll.addTarget(self, action: #selector(closeAllTabs), for: .touchUpInside)
        closeAll.translatesAutoresizingMaskIntoConstraints = false
        tableView = UITableView()
        tableView.dataSource = self
        tableView.delegate = self
        tableView.translatesAutoresizingMaskIntoConstraints = false
        overview.addSubview(title)
        overview.addSubview(close)
        overview.addSubview(closeAll)
        overview.addSubview(tableView)
        view.addSubview(overview)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: overview.safeAreaLayoutGuide.topAnchor, constant: 12),
            title.leadingAnchor.constraint(equalTo: overview.leadingAnchor, constant: 16),
            close.topAnchor.constraint(equalTo: overview.safeAreaLayoutGuide.topAnchor, constant: 8),
            close.trailingAnchor.constraint(equalTo: overview.trailingAnchor, constant: -16),
            closeAll.topAnchor.constraint(equalTo: overview.safeAreaLayoutGuide.topAnchor, constant: 8),
            closeAll.trailingAnchor.constraint(equalTo: close.leadingAnchor, constant: -16),
            tableView.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 12),
            tableView.leadingAnchor.constraint(equalTo: overview.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: overview.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: overview.bottomAnchor)
        ])
    }

    @objc private func hideTabs() { overview?.removeFromSuperview(); overview = nil }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { tabs.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        let wv = tabs[indexPath.row]
        cell.textLabel?.text = (wv.title?.isEmpty == false ? wv.title : "搜索")
        cell.detailTextLabel?.text = (wv.url ?? lastURLs[ObjectIdentifier(wv)])?.absoluteString ?? "https://sou.shiluo.net"
        cell.detailTextLabel?.textColor = .secondaryLabel
        if indexPath.row == current {
            cell.textLabel?.text = "● " + (cell.textLabel?.text ?? "搜索")
        }
        let del = UIButton(type: .system)
        del.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        del.tintColor = .systemRed
        del.tag = indexPath.row
        del.addTarget(self, action: #selector(closeTab(_:)), for: .touchUpInside)
        del.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        cell.accessoryView = del
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        current = indexPath.row
        hideTabs()
        showCurrent()
    }

    @objc private func closeTab(_ sender: UIButton) { removeTab(at: sender.tag) }

    private func teardown(_ wv: WKWebView) {
        let id = ObjectIdentifier(wv)
        observations[id]?.forEach { $0.invalidate() }
        observations[id] = nil
        lastURLs[id] = nil
        terminated.remove(id)
        pendingEntryLoad[id] = nil
        wv.stopLoading()
        wv.navigationDelegate = nil
        wv.uiDelegate = nil
        wv.removeFromSuperview()
    }

    private func removeTab(at i: Int) {
        guard i >= 0, i < tabs.count else { return }
        teardown(tabs[i])
        tabs.remove(at: i)
        if tabs.isEmpty {
            // Deleting the last tab resets to a fresh home tab.
            let wv = makeWebView()
            tabs.append(wv)
            current = 0
            lastURLs[ObjectIdentifier(wv)] = homeURL
            loadEntryHome(in: wv)
        } else if i < current {
            current -= 1
        } else if current >= tabs.count {
            current = tabs.count - 1
        }
        showCurrent()
        tableView?.reloadData()
        updateToolbar()
        refreshOverviewTitle()
    }

    // Swipe-to-delete in the tab list.
    func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle,
                   forRowAt indexPath: IndexPath) {
        if editingStyle == .delete { removeTab(at: indexPath.row) }
    }

    @objc private func closeAllTabs() {
        tabs.forEach { teardown($0) }
        tabs.removeAll()
        let wv = makeWebView()
        tabs.append(wv)
        current = 0
        lastURLs[ObjectIdentifier(wv)] = homeURL
        loadEntryHome(in: wv)
        showCurrent()
        tableView?.reloadData()
        updateToolbar()
        refreshOverviewTitle()
    }

    private func refreshOverviewTitle() {
        (overview?.viewWithTag(100) as? UILabel)?.text = "标签页 (\(tabs.count))"
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let host = webView.url?.host, isEntryHost(host), entryMode == .auto {
            // Remember the entry that actually worked for next launch.
            if currentHost != host { currentHost = host }
        }
        updateToolbar()
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        terminated.remove(ObjectIdentifier(webView))
        // Page started rendering: disarm the stall watchdog.
        pendingEntryLoad[ObjectIdentifier(webView)] = nil
        updateToolbar()
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        updateToolbar()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        updateToolbar()
        // A cancelled load (new tap while loading) is not an error state.
        if (error as NSError).code == NSURLErrorCancelled { return }
        guard let pending = pendingEntryLoad[ObjectIdentifier(webView)] else { return }
        pendingEntryLoad[ObjectIdentifier(webView)] = nil
        if entryMode == .auto && !pending.triedOther {
            failOver(webView, from: pending)
        } else if webView === self.webView {
            showToast("\(entryName(pending.host))打不开，点下方入口切换")
        }
    }

    // ALL navigations load in the SAME tab, including target=_blank /
    // window.open. Opening a new tab for those made relay inner links
    // look dead: the tap was cancelled, a tab was created (or deduped
    // away within 1.5s) and the visible page never moved; after one
    // successful jump further taps did nothing (2026-12-22). Extra tabs
    // are still available manually via the + button.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url,
              url.scheme == "http" || url.scheme == "https" else {
            decisionHandler(.allow)
            return
        }
        if navigationAction.targetFrame == nil {
            decisionHandler(.cancel)
            if isEntryHost(url.host) && (url.path.isEmpty || url.path == "/") {
                loadEntryHome(in: webView, url: url)
            } else {
                webView.load(URLRequest(url: url))
            }
            return
        }
        if isEntryHost(url.host) && (url.path.isEmpty || url.path == "/") {
            armEntryWatchdog(webView, url: url)
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url,
           url.scheme == "http" || url.scheme == "https" {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}

extension WKProcessPool {
    static let shared = WKProcessPool()
}
