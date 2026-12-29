import WebKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

private let home = URL(string: "https://artloggr.com/")!

@MainActor
final class Browser: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    let view: WKWebView
    var inviteRequired: ((Bool) -> Void)?

    override init() {
        let config = WKWebViewConfiguration()
        #if os(iOS)
        // App-bound domains enable the service worker on iOS and scope the web view to ArtLoggr.
        config.limitsNavigationsToAppBoundDomains = true
        config.allowsInlineMediaPlayback = true
        #endif
        view = WKWebView(frame: .zero, configuration: config)
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
    }

    func start() {
        view.load(URLRequest(url: home))
    }

    func openInvite(_ input: String) -> Bool {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let code: String
        if let url = URL(string: text), isArtLoggr(url), url.pathComponents.count == 3,
           url.pathComponents[1] == "join" {
            code = url.lastPathComponent
        } else {
            code = text
        }
        guard code.range(of: "^[A-Za-z0-9_-]{1,150}$", options: .regularExpression) != nil,
              let url = URL(string: "/join/\(code)", relativeTo: home) else { return false }
        view.load(URLRequest(url: url))
        return true
    }

    private func isArtLoggr(_ url: URL) -> Bool {
        url.scheme == "https" && ["artloggr.com", "www.artloggr.com"].contains(url.host ?? "")
    }

    private func openExternal(_ url: URL) {
        guard ["https", "http", "mailto", "sms"].contains(url.scheme ?? "") else { return }
        #if os(iOS)
        UIApplication.shared.open(url)
        #else
        NSWorkspace.shared.open(url)
        #endif
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.shouldPerformDownload {
            decisionHandler(.download)
        } else if let url = action.request.url, action.targetFrame?.isMainFrame == true,
                  !isArtLoggr(url), url.scheme != "blob", url.scheme != "about" {
            decisionHandler(.cancel)
            openExternal(url)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url {
            if isArtLoggr(url) {
                webView.load(action.request)
            } else {
                openExternal(url)
            }
        }
        return nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let attachment = (response.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") == true
        decisionHandler(response.isForMainFrame && (attachment || !response.canShowMIMEType) ? .download : .allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let filename = suggestedFilename.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/").last.map(String.init) ?? "ArtLoggr-export"
        let safeFilename = [".", ".."].contains(filename) ? "ArtLoggr-export" : filename
        #if os(iOS)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = directory.appendingPathComponent(safeFilename)
            downloads[ObjectIdentifier(download)] = destination
            completionHandler(destination)
        } catch {
            completionHandler(nil)
        }
        #else
        let panel = NSSavePanel()
        panel.nameFieldStringValue = safeFilename
        panel.begin { result in completionHandler(result == .OK ? panel.url : nil) }
        #endif
    }

    #if os(iOS)
    private var downloads: [ObjectIdentifier: URL] = [:]

    func downloadDidFinish(_ download: WKDownload) {
        guard let url = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        guard let presenter = view.window?.rootViewController else {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            return
        }
        let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        share.popoverPresentationController?.sourceView = view
        share.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        share.completionWithItemsHandler = { _, _, _, _ in
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        presenter.present(share, animated: true)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let url = downloads.removeValue(forKey: ObjectIdentifier(download)) {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
    }
    #endif

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = webView.url, isArtLoggr(url), url.path == "/" else { return }
        let check = """
        (() => {
            if (!document.title.includes('ArtLoggr')) return '';
            if (document.querySelector('link[rel=manifest]')) return 'app';
            if (document.querySelector('meta[name=description]')?.content.includes('Doors open soon')) return 'invite';
            return '';
        })()
        """
        webView.evaluateJavaScript(check) { [weak self] result, _ in
            guard let state = result as? String, !state.isEmpty else { return }
            self?.inviteRequired?(state == "invite")
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--smoke-test") {
                let marker = FileManager.default.temporaryDirectory.appendingPathComponent("artloggr-smoke-ok")
                try? Data(state.utf8).write(to: marker)
                #if os(macOS)
                NSApplication.shared.terminate(nil)
                #endif
            }
            #endif
        }
    }
}

#if os(iOS)
@main
final class ArtLoggrApp: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private let browser = Browser()

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let controller = UIViewController()
        controller.view.backgroundColor = .systemBackground
        browser.view.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(browser.view)
        let safe = controller.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            browser.view.topAnchor.constraint(equalTo: safe.topAnchor),
            browser.view.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            browser.view.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            browser.view.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
        ])
        controller.title = "ArtLoggr"
        controller.navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Open Invite", style: .plain, target: self, action: #selector(askForInvite))
        let navigation = UINavigationController(rootViewController: controller)
        navigation.setNavigationBarHidden(true, animated: false)
        browser.inviteRequired = { [weak navigation] needed in
            navigation?.setNavigationBarHidden(!needed, animated: false)
        }
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = navigation
        self.window = window
        window.makeKeyAndVisible()
        browser.start()
        return true
    }

    @objc private func askForInvite() {
        guard let presenter = window?.rootViewController else { return }
        let alert = UIAlertController(title: "Open ArtLoggr Invite", message: "Paste your invite link or enter its code.", preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "Invite link or code"
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.keyboardType = .URL
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Open", style: .default) { [weak self, weak alert] _ in
            if let self, !self.browser.openInvite(alert?.textFields?.first?.text ?? "") {
                DispatchQueue.main.async { self.askForInvite() }
            }
        })
        presenter.present(alert, animated: true)
    }
}
#else
@main
@MainActor
final class ArtLoggrApp: NSObject, NSApplicationDelegate, NSToolbarDelegate {
    private let browser = Browser()
    private var window: NSWindow?

    static func main() {
        let app = NSApplication.shared
        let delegate = ArtLoggrApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        let invite = appMenu.addItem(withTitle: "Open Invite…", action: #selector(askForInvite), keyEquivalent: "o")
        invite.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit ArtLoggr", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        NSApplication.shared.mainMenu = menu

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "ArtLoggr"
        window.contentView = browser.view
        window.minSize = NSSize(width: 420, height: 400)
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
        browser.inviteRequired = { [weak self, weak window] needed in
            window?.toolbar = needed ? self?.inviteToolbar() : nil
        }
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        browser.start()
    }

    private let inviteItem = NSToolbarItem.Identifier("OpenInvite")

    private func inviteToolbar() -> NSToolbar {
        let toolbar = NSToolbar(identifier: "ArtLoggrInvite")
        toolbar.delegate = self
        return toolbar
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [inviteItem] }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [inviteItem] }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = "Open Invite"
        item.view = NSButton(title: "Open Invite", target: self, action: #selector(askForInvite))
        return item
    }

    @objc private func askForInvite() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Open ArtLoggr Invite"
        alert.informativeText = "Paste your invite link or enter its code."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.placeholderString = "Invite link or code"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn, self?.browser.openInvite(field.stringValue) == false {
                DispatchQueue.main.async { self?.askForInvite() }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
#endif
