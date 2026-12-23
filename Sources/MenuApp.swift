import AppKit

@main
@MainActor
final class MenuApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let intervals = [1, 5, 15, 30, 60, 0]
    private let failureThresholdsByMinutes = [1: 5]
    private var consecutiveFailures = 0
    private var minutes = 5
    private var intervalFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier!, isDirectory: true)
            .appendingPathComponent("refresh-minutes")
    }
    private let menu = NSMenu()
    private let intervalMenu = NSMenu()
    private let statusLine = NSMenuItem()
    private let errorLine = NSMenuItem()
    private var item: NSStatusItem!
    private var refreshItem: NSMenuItem!
    private var signInItem: NSMenuItem!
    private var timer: Timer?
    private var retryAt = Date.distantPast
    private var signIn: SignIn?
    private var account: BalanceAPI?
    private var savedCookies: [SessionCookie] = []
    private var request: Task<Void, Never>?
    private var lastBalance: String?
    private var updated: Date?
    private var message: String?

    static func main() {
        let app = NSApplication.shared
        let delegate = MenuApp()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let text = try? String(contentsOf: intervalFile, encoding: .utf8),
           let saved = Int(text), intervals.contains(saved) { minutes = saved }
        configureMenus()
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(localDateChanged(_:)), name: name, object: nil)
        }
        do {
            savedCookies = try SessionStore.load()
            if !savedCookies.isEmpty { account = BalanceAPI(cookies: savedCookies) }
        } catch { message = errorMessage(error) }
        render()
        schedule()
        refresh()
        if account == nil && message == nil {
            DispatchQueue.main.async { self.openSignIn() }
        }
    }

    private func configureMenus() {
        // A menu-bar app still needs a responder-chain Edit menu for editing sign-in fields in WebKit.
        let main = NSMenu()
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = NSMenu()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = main

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = menu
        menu.autoenablesItems = false
        statusLine.isEnabled = false
        errorLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(errorLine)
        menu.addItem(.separator())
        refreshItem = add("Fetch", #selector(refresh), keyEquivalent: "r")
        let intervalItem = menu.addItem(withTitle: "Autofetch", action: nil, keyEquivalent: "")
        intervalItem.submenu = intervalMenu
        for (minutes, title) in zip(intervals, ["1 min", "5 min", "15 min", "30 min", "1 hour", "Off"]) {
            let choice = intervalMenu.addItem(withTitle: title, action: #selector(changeInterval(_:)), keyEquivalent: "")
            choice.tag = minutes
            choice.target = self
        }
        signInItem = add("Sign In...", #selector(openSignIn))
        menu.addItem(.separator())
        add("Uninstall app", #selector(uninstall))
        add("Quit Waibee Balance", #selector(quit), keyEquivalent: "q")
        menu.delegate = self
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, keyEquivalent: String = "") -> NSMenuItem {
        let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: keyEquivalent)
        entry.target = self
        return entry
    }

    @objc private func changeInterval(_ sender: NSMenuItem) {
        do {
            try FileManager.default.createDirectory(at: intervalFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try String(sender.tag).write(to: intervalFile, atomically: true, encoding: .utf8)
            minutes = sender.tag
            schedule()
            render()
        } catch { showError(error) }
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        let selected = minutes
        for choice in intervalMenu.items { choice.state = choice.tag == selected ? .on : .off }
        guard selected > 0, account != nil else { return }
        let timer = Timer(timeInterval: Double(selected * 60), target: self,
                          selector: #selector(refresh), userInfo: nil, repeats: true)
        timer.tolerance = min(timer.timeInterval / 10, 30)
        timer.fireDate = max(timer.fireDate, retryAt)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @objc private func refresh() {
        guard let account, signIn == nil, request == nil, Date() >= retryAt else { return }
        fetch(account, connecting: false)
    }

    private func saveCookies(_ cookies: [SessionCookie]) throws {
        guard cookies != savedCookies else { return }
        try SessionStore.save(cookies)
        savedCookies = cookies
    }

    private func fetch(_ client: BalanceAPI, connecting: Bool) {
        guard request == nil, Date() >= retryAt else { return }
        request = Task {
            var connectionError: Error?
            do {
                let result = try await client.personalBalance()
                try Task.checkCancellation()
                let cookies = client.cookies
                guard !cookies.isEmpty else { throw BalanceError.signIn }
                try saveCookies(cookies)
                retryAt = .distantPast
                account = client
                lastBalance = result.display
                updated = Date()
                consecutiveFailures = 0
                message = nil
                if connecting { schedule() }
            } catch {
                guard !Task.isCancelled else { return }
                message = errorMessage(error)
                if case BalanceError.http(_, let deadline?) = error {
                    retryAt = deadline
                    if let timer { timer.fireDate = max(timer.fireDate, deadline) }
                }
                if connecting {
                    connectionError = error
                } else {
                    consecutiveFailures += 1
                    do {
                        let cookies = client.cookies
                        if cookies.isEmpty || (error as? BalanceError)?.isExpired == true {
                            message = BalanceError.signIn.errorDescription
                            account = nil
                            savedCookies = []
                            updated = nil
                            lastBalance = nil
                            schedule()
                            try SessionStore.delete()
                        } else if !(error is StoreError) {
                            // The profile can rotate cookies before the balance request fails.
                            try saveCookies(cookies)
                        }
                    } catch { message = errorMessage(error) }
                }
            }
            request = nil
            render()
            if let connectionError { showError(connectionError) }
        }
        render()
    }

    func menuNeedsUpdate(_ menu: NSMenu) { render() }

    @objc private nonisolated func localDateChanged(_ notification: Notification) {
        Task { @MainActor in self.render() }
    }

    static func updatedAtText(_ date: Date, relativeTo now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        let isToday = Calendar.current.isDate(date, inSameDayAs: now)
        formatter.dateFormat = isToday ? "HH:mm" : "MMM d, HH:mm"
        return "Updated at \(formatter.string(from: date))"
    }

    private func render() {
        let title = lastBalance ?? "Waibee"
        let threshold = failureThresholdsByMinutes[minutes] ?? 1
        let stale = lastBalance != nil && consecutiveFailures >= threshold
        item.button?.title = stale ? "\(title) !" : title
        if request != nil {
            statusLine.title = "Fetching balance..."
        } else if let updated {
            statusLine.title = Self.updatedAtText(updated)
        } else {
            statusLine.title = account == nil ? "Sign in to Waibee" : "Waibee personal balance"
        }
        errorLine.title = message ?? ""
        errorLine.isHidden = message == nil
        signInItem.isEnabled = request == nil && Date() >= retryAt
        refreshItem.isEnabled = account != nil && signIn == nil && signInItem.isEnabled
        item.button?.setAccessibilityLabel("Waibee · \(item.button?.title ?? title)")
        let help = ["Waibee · Personal Balance", statusLine.title, message].compactMap { $0 }.joined(separator: "\n")
        item.button?.setAccessibilityHelp(help)
    }

    @objc private func openSignIn() {
        guard NSApp.modalWindow == nil, request == nil, Date() >= retryAt else { return }
        activate()
        if signIn == nil {
            signIn = SignIn { [weak self] cookies in
                guard let self else { return }
                self.signIn = nil
                if let cookies { self.fetch(BalanceAPI(cookies: cookies), connecting: true) }
            }
        }
        signIn?.show()
    }

    private func activate() {
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
    }

    private func errorMessage(_ error: Error) -> String {
        if let error = error as? BalanceError, let message = error.errorDescription { return message }
        if let error = error as? StoreError, let message = error.errorDescription { return message }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet: return "You are offline."
            case .timedOut: return "The request to Waibee timed out."
            default: return "Could not reach Waibee (network error \(error.errorCode))."
            }
        }
        let details = error as NSError
        return "The operation failed (\(details.domain) \(details.code))."
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = errorMessage(error)
        alert.addButton(withTitle: "OK")
        activate()
        alert.runModal()
    }

    @objc private func uninstall() {
        let alert = NSAlert()
        alert.messageText = "Uninstall Waibee Balance?"
        alert.informativeText = "This will delete the saved session, sign-in browser data and settings from this Mac and move Waibee Balance to the Bin."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Uninstall")
        activate()
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        request?.cancel()
        request = nil
        timer?.invalidate()
        item.menu = nil
        signIn?.close()
        SignIn.clearWebsiteData { self.finishUninstall() }
    }

    private func finishUninstall() {
        do {
            try SessionStore.delete()
            savedCookies = []
            account = nil
            lastBalance = nil
            updated = nil
            let bundle = Bundle.main
            let id = bundle.bundleIdentifier!
            let files = FileManager.default
            let library = try files.url(for: .libraryDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            for path in ["Application Support/\(id)", "Preferences/\(id).plist", "Caches/\(id)",
                         "WebKit/\(id)", "HTTPStorages/\(id)", "Saved Application State/\(id).savedState"] {
                let url = library.appendingPathComponent(path)
                if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
            }
            try files.trashItem(at: bundle.bundleURL, resultingItemURL: nil)
            quit()
        } catch {
            item.menu = menu
            message = errorMessage(error)
            schedule()
            render()
            showError(error)
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
