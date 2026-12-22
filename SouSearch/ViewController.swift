import UIKit
import WebKit

class ViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, UITableViewDataSource, UITableViewDelegate {
    private let homeURL = URL(string: "https://sou.shiluo.net")!
    private var tabs: [WKWebView] = []
    private var current = 0
    private var container: UIView!
    private var toolbar: UIToolbar!
    private var tabsButton: UIBarButtonItem!
    private var backButton: UIBarButtonItem!
    private var forwardButton: UIBarButtonItem!
    private var overview: UIView!
    private var tableView: UITableView!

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

        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: toolbar.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            toolbar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])
        addTab(url: homeURL)
    }

    private func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.isOpaque = false
        wv.backgroundColor = .white
        wv.scrollView.backgroundColor = .white
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.translatesAutoresizingMaskIntoConstraints = false
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(reload), for: .valueChanged)
        wv.scrollView.refreshControl = refresh
        return wv
    }

    private func addTab(url: URL) {
        let wv = makeWebView()
        tabs.append(wv)
        current = tabs.count - 1
        showCurrent()
        wv.load(URLRequest(url: url))
    }

    private func showCurrent() {
        container.subviews.forEach { $0.removeFromSuperview() }
        let wv = webView
        container.addSubview(wv)
        NSLayoutConstraint.activate([
            wv.topAnchor.constraint(equalTo: container.topAnchor),
            wv.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            wv.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
        updateToolbar()
    }

    private func updateToolbar() {
        tabsButton.title = "\(tabs.count)"
        backButton.isEnabled = webView.canGoBack
        forwardButton.isEnabled = webView.canGoForward
    }

    @objc private func reload() {
        webView.reload()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            self.webView.scrollView.refreshControl?.endRefreshing()
        }
    }
    @objc private func goBack() { webView.goBack() }
    @objc private func goForward() { webView.goForward() }
    @objc private func goHome() { webView.load(URLRequest(url: homeURL)) }
    @objc private func newTabTapped() { addTab(url: homeURL) }

    @objc private func showTabs() {
        overview = UIView(frame: view.bounds)
        overview.backgroundColor = .systemBackground
        overview.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let title = UILabel()
        title.text = "标签页 (\(tabs.count))"
        title.font = .boldSystemFont(ofSize: 18)
        title.translatesAutoresizingMaskIntoConstraints = false
        let close = UIButton(type: .system)
        close.setTitle("完成", for: .normal)
        close.addTarget(self, action: #selector(hideTabs), for: .touchUpInside)
        close.translatesAutoresizingMaskIntoConstraints = false
        tableView = UITableView()
        tableView.dataSource = self
        tableView.delegate = self
        tableView.translatesAutoresizingMaskIntoConstraints = false
        overview.addSubview(title)
        overview.addSubview(close)
        overview.addSubview(tableView)
        view.addSubview(overview)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: overview.safeAreaLayoutGuide.topAnchor, constant: 12),
            title.leadingAnchor.constraint(equalTo: overview.leadingAnchor, constant: 16),
            close.topAnchor.constraint(equalTo: overview.safeAreaLayoutGuide.topAnchor, constant: 8),
            close.trailingAnchor.constraint(equalTo: overview.trailingAnchor, constant: -16),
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
        cell.detailTextLabel?.text = wv.url?.absoluteString ?? "https://sou.shiluo.net"
        cell.detailTextLabel?.textColor = .secondaryLabel
        if indexPath.row == current { cell.accessoryType = .checkmark }
        let del = UIButton(type: .system)
        del.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        del.tintColor = .systemGray
        del.tag = indexPath.row
        del.addTarget(self, action: #selector(closeTab(_:)), for: .touchUpInside)
        del.frame = CGRect(x: 0, y: 0, width: 36, height: 36)
        cell.accessoryView = indexPath.row == current ? nil : del
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        current = indexPath.row
        hideTabs()
        showCurrent()
    }

    @objc private func closeTab(_ sender: UIButton) {
        let i = sender.tag
        guard tabs.count > 1, i < tabs.count else { return }
        tabs[i].stopLoading()
        tabs.remove(at: i)
        if current >= tabs.count { current = tabs.count - 1 }
        tableView.reloadData()
        updateToolbar()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { updateToolbar() }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { updateToolbar() }

    // target=_blank opens a new tab
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            addTab(url: url)
        }
        return nil
    }
}
