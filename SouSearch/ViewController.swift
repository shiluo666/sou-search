import UIKit
import WebKit

class ViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, UITableViewDataSource, UITableViewDelegate, UIGestureRecognizerDelegate {
    private let homeURL = URL(string: "https://sou.shiluo.net")!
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
        tabsButton = UIBarButtonItem(title: "1", style: .plain, target: self, action: #selector(showTabs))
        let add = UIBarButtonItem(image: UIImage(systemName: "plus"), style: .plain, target: self, action: #selector(newTabTapped))
        let flex = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
        toolbar.items = [backButton, flex, forwardButton, flex, home, flex, tabsButton, flex, add]

        // Loading progress: taps (history, result, relay links) get instant
        // feedback instead of a frozen-looking page for 1-3s.
        progressBar = UIProgressView(progressViewStyle: .bar)
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.progressTintColor = .systemBlue
        progressBar.trackTintColor = .clear
        progressBar.alpha = 0
        view.addSubview(progressBar)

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
            progressBar.heightAnchor.constraint(equalToConstant: 2.5)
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
        wv.load(URLRequest(url: url))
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
            webView.load(URLRequest(url: homeURL))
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
    @objc private func goHome() { webView.load(URLRequest(url: homeURL)) }
    @objc private func newTabTapped() { addTab(url: homeURL) }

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
        wv.load(URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData))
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
            wv.load(URLRequest(url: homeURL))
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
        wv.load(URLRequest(url: homeURL))
        showCurrent()
        tableView?.reloadData()
        updateToolbar()
        refreshOverviewTitle()
    }

    private func refreshOverviewTitle() {
        (overview?.viewWithTag(100) as? UILabel)?.text = "标签页 (\(tabs.count))"
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { updateToolbar() }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        terminated.remove(ObjectIdentifier(webView))
        updateToolbar()
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        updateToolbar()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // A cancelled load (new tap while loading) is not an error state.
        updateToolbar()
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
            webView.load(URLRequest(url: url))
            return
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
