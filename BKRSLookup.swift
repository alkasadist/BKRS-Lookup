import Cocoa
import WebKit
import ApplicationServices

private let bkrsHome = URL(string: "https://bkrs.info/")!
private let bkrsWord = "https://bkrs.info/slovo.php?ch="
private let maxQueryLength = 50
private let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

private let isolateScript = """
(() => {
  if (!location.hostname.endsWith('bkrs.info')) return;

  const veil = document.createElement('style');
  veil.textContent = 'html { visibility: hidden !important; }';
  document.documentElement.appendChild(veil);
  const reveal = () => veil.remove();

  const keepTags = new Set(['HEAD', 'SCRIPT', 'STYLE', 'LINK', 'META']);
  const flatten = (el) => {
    for (const [prop, value] of [['margin', '0'], ['width', 'auto'], ['max-width', 'none'],
                                 ['min-width', '0'], ['float', 'none'], ['position', 'static']]) {
      el.style.setProperty(prop, value, 'important');
    }
  };

  let found = false;
  const isolate = () => {
    const target = document.getElementById('ajax_search');
    if (!target) return;
    for (let node = target; node.parentElement; node = node.parentElement) {
      const parent = node.parentElement;
      for (const sibling of parent.children) {
        if (sibling !== node && !keepTags.has(sibling.tagName)) {
          sibling.style.setProperty('display', 'none', 'important');
        }
      }
      if (parent !== document.documentElement) {
        flatten(parent);
        parent.style.setProperty('padding', '0', 'important');
      }
    }
    flatten(target);
    target.style.setProperty('padding', '12px', 'important');
    document.body.style.setProperty('overflow-x', 'hidden', 'important');
    found = true;
    reveal();
  };

  let scheduled = false;
  new MutationObserver(() => {
    if (scheduled) return;
    scheduled = true;
    requestAnimationFrame(() => { scheduled = false; isolate(); });
  }).observe(document.documentElement, { childList: true, subtree: true });

  document.addEventListener('DOMContentLoaded', isolate);
  window.addEventListener('load', () => { isolate(); if (!found) reveal(); });
  setTimeout(reveal, 4000);
})();
"""

private let placeholderHTML = """
<html><head><style>
:root { color-scheme: light dark; }
body { margin: 0; height: 100vh; display: flex; align-items: center; justify-content: center;
       font: 14px -apple-system, sans-serif; color: gray; text-align: center; padding: 0 24px; }
</style></head>
<body>Выдели иероглиф и нажми 书<br>или введи слово в поле выше</body></html>
"""

@main
@MainActor
enum BKRSLookupApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
enum AppSettings {
    static let defaultSize = NSSize(width: 560, height: 620)
    static let defaultZoom = 1.0
    static let widthRange: ClosedRange<Double> = 360...1000
    static let heightRange: ClosedRange<Double> = 300...1000
    static let zoomRange: ClosedRange<Double> = 0.5...2.0
    static let sizeDidChange = Notification.Name("BKRSLookupSizeDidChange")

    private static let widthKey = "popoverWidth"
    private static let heightKey = "popoverHeight"
    private static let zoomKey = "pageZoom"

    static var size: NSSize {
        get {
            let defaults = UserDefaults.standard
            let width = defaults.object(forKey: widthKey) as? Double ?? Double(defaultSize.width)
            let height = defaults.object(forKey: heightKey) as? Double ?? Double(defaultSize.height)
            return NSSize(width: clamp(width, to: widthRange), height: clamp(height, to: heightRange))
        }
        set {
            UserDefaults.standard.set(Double(newValue.width), forKey: widthKey)
            UserDefaults.standard.set(Double(newValue.height), forKey: heightKey)
            NotificationCenter.default.post(name: sizeDidChange, object: nil)
        }
    }

    static var zoom: Double {
        get { clamp(UserDefaults.standard.object(forKey: zoomKey) as? Double ?? defaultZoom, to: zoomRange) }
        set { UserDefaults.standard.set(newValue, forKey: zoomKey) }
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

func normalized(_ text: String?) -> String {
    String((text ?? "")
        .split(whereSeparator: \.isWhitespace)
        .joined(separator: " ")
        .prefix(maxQueryLength))
}

func bkrsURL(for query: String) -> URL? {
    guard let encoded = query.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
    return URL(string: bkrsWord + encoded)
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let searchController = SearchViewController()

    private lazy var popover: NSPopover = {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = searchController
        return popover
    }()

    private lazy var menu: NSMenu = {
        let menu = NSMenu()
        menu.addItem(withTitle: "Настройки…", action: #selector(openSettings), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Открыть БКРС в браузере", action: #selector(openHome), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "").target = NSApp
        return menu
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.title = "书"
            button.toolTip = "Поиск в БКРС (ПКМ — меню)"
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        searchController.onCancel = { [weak self] in
            self?.popover.performClose(nil)
            NSApp.hide(nil)
        }

        NotificationCenter.default.addObserver(
            self, selector: #selector(sizeDidChange), name: AppSettings.sizeDidChange, object: nil
        )

        NSApp.servicesProvider = self
        NSUpdateDynamicServices()

        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    @objc private func statusItemClicked() {
        guard let button = statusItem.button else { return }

        if NSApp.currentEvent?.type == .rightMouseUp {
            statusItem.menu = menu
            button.performClick(nil)
            statusItem.menu = nil
            return
        }

        if popover.isShown {
            popover.performClose(nil)
            return
        }

        var selection = ""
        if AXIsProcessTrusted(),
           let app = NSWorkspace.shared.frontmostApplication,
           app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            selection = normalized(SelectionReader.read(from: app))
        }

        showPopover()
        if selection.isEmpty {
            searchController.prefill(NSPasteboard.general.string(forType: .string))
        } else {
            searchController.search(selection)
        }
    }

    @objc private func openHome() {
        NSWorkspace.shared.open(bkrsHome)
    }

    @objc private func openSettings() {
        showPopover()
        searchController.setSettingsVisible(true)
    }

    @objc private func sizeDidChange() {
        popover.contentSize = AppSettings.size
    }

    @objc func lookupService(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        showPopover()
        searchController.search(normalized(pasteboard.string(forType: .string)))
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        NSApp.activate()
        if !popover.isShown {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    private func installMainMenu() {
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Настройки…", action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let mainMenu = NSMenu()
        for submenu in [appMenu, edit] {
            let item = NSMenuItem()
            item.submenu = submenu
            mainMenu.addItem(item)
        }
        NSApp.mainMenu = mainMenu
    }
}

final class SearchViewController: NSViewController, WKNavigationDelegate, WKUIDelegate {
    var onCancel: (() -> Void)?

    private let field = NSTextField()
    private let gearButton = NSButton()

    private let settingsPanel = NSStackView()
    private let widthSlider = NSSlider()
    private let heightSlider = NSSlider()
    private let zoomSlider = NSSlider()
    private let widthLabel = NSTextField(labelWithString: "")
    private let heightLabel = NSTextField(labelWithString: "")
    private let zoomLabel = NSTextField(labelWithString: "")

    private var widthConstraint: NSLayoutConstraint!
    private var heightConstraint: NSLayoutConstraint!

    private lazy var webView: WKWebView = {
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(
            WKUserScript(source: isolateScript, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.pageZoom = AppSettings.zoom
        return webView
    }()

    override func loadView() {
        field.placeholderString = "Иероглиф или слово"
        field.font = .systemFont(ofSize: 18)
        field.target = self
        field.action = #selector(submit)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let searchButton = NSButton(title: "Найти", target: self, action: #selector(submit))

        gearButton.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Настройки")
        gearButton.bezelStyle = .rounded
        gearButton.setButtonType(.pushOnPushOff)
        gearButton.toolTip = "Настройки"
        gearButton.target = self
        gearButton.action = #selector(toggleSettings)

        let searchRow = NSStackView(views: [field, searchButton, gearButton])
        searchRow.orientation = .horizontal
        searchRow.spacing = 8

        buildSettingsPanel()

        let container = NSView()
        for subview in [searchRow, settingsPanel, webView] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(subview)
        }

        let size = AppSettings.size
        widthConstraint = container.widthAnchor.constraint(equalToConstant: size.width)
        heightConstraint = container.heightAnchor.constraint(equalToConstant: size.height)

        NSLayoutConstraint.activate([
            widthConstraint,
            heightConstraint,
            searchRow.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            searchRow.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            searchRow.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            settingsPanel.topAnchor.constraint(equalTo: searchRow.bottomAnchor, constant: 12),
            settingsPanel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            settingsPanel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            webView.topAnchor.constraint(equalTo: searchRow.bottomAnchor, constant: 12),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        settingsPanel.isHidden = true
        preferredContentSize = size
        view = container
        webView.loadHTMLString(placeholderHTML, baseURL: nil)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(field)
    }

    func prefill(_ text: String?) {
        _ = view
        field.stringValue = normalized(text)
        view.window?.makeFirstResponder(field)
    }

    func search(_ query: String) {
        _ = view
        field.stringValue = query
        guard !query.isEmpty, let url = bkrsURL(for: query) else { return }
        setSettingsVisible(false)
        webView.load(URLRequest(url: url))
    }

    func setSettingsVisible(_ visible: Bool) {
        _ = view
        if visible {
            syncSliders()
        }
        settingsPanel.isHidden = !visible
        webView.isHidden = visible
        gearButton.state = visible ? .on : .off
    }

    @objc private func toggleSettings() {
        setSettingsVisible(gearButton.state == .on)
    }

    @objc private func submit() {
        search(normalized(field.stringValue))
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    private func buildSettingsPanel() {
        configure(widthSlider, range: AppSettings.widthRange, action: #selector(sizeSliderChanged))
        configure(heightSlider, range: AppSettings.heightRange, action: #selector(sizeSliderChanged))
        configure(zoomSlider, range: AppSettings.zoomRange, action: #selector(zoomSliderChanged))

        let rows: [NSView] = [
            settingsRow("Ширина", widthSlider, widthLabel),
            settingsRow("Высота", heightSlider, heightLabel),
            settingsRow("Масштаб", zoomSlider, zoomLabel),
        ]

        let reset = NSButton(title: "По умолчанию", target: self, action: #selector(resetToDefaults))
        reset.controlSize = .small

        settingsPanel.setViews(rows + [reset], in: .top)
        settingsPanel.orientation = .vertical
        settingsPanel.alignment = .trailing
        settingsPanel.spacing = 8
        for view in rows {
            view.widthAnchor.constraint(equalTo: settingsPanel.widthAnchor).isActive = true
        }
    }

    private func settingsRow(_ title: String, _ slider: NSSlider, _ valueLabel: NSTextField) -> NSStackView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.widthAnchor.constraint(equalToConstant: 70).isActive = true
        valueLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        valueLabel.alignment = .right
        valueLabel.widthAnchor.constraint(equalToConstant: 60).isActive = true
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [titleLabel, slider, valueLabel])
        row.orientation = .horizontal
        row.distribution = .fill
        row.spacing = 8
        return row
    }

    private func configure(_ slider: NSSlider, range: ClosedRange<Double>, action: Selector) {
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        slider.isContinuous = true
        slider.target = self
        slider.action = action
    }

    @objc private func sizeSliderChanged() {
        let step = 10.0
        let size = NSSize(
            width: (widthSlider.doubleValue / step).rounded() * step,
            height: (heightSlider.doubleValue / step).rounded() * step
        )
        applySize(size)
        AppSettings.size = size
        updateLabels()
    }

    @objc private func zoomSliderChanged() {
        let zoom = (zoomSlider.doubleValue / 0.05).rounded() * 0.05
        AppSettings.zoom = zoom
        webView.pageZoom = zoom
        updateLabels()
    }

    @objc private func resetToDefaults() {
        applySize(AppSettings.defaultSize)
        AppSettings.size = AppSettings.defaultSize
        AppSettings.zoom = AppSettings.defaultZoom
        webView.pageZoom = AppSettings.defaultZoom
        syncSliders()
    }

    private func applySize(_ size: NSSize) {
        widthConstraint.constant = size.width
        heightConstraint.constant = size.height
        preferredContentSize = size
    }

    private func syncSliders() {
        let size = AppSettings.size
        widthSlider.doubleValue = Double(size.width)
        heightSlider.doubleValue = Double(size.height)
        zoomSlider.doubleValue = AppSettings.zoom
        updateLabels()
    }

    private func updateLabels() {
        let size = AppSettings.size
        widthLabel.stringValue = "\(Int(size.width)) pt"
        heightLabel.stringValue = "\(Int(size.height)) pt"
        zoomLabel.stringValue = "\(Int((AppSettings.zoom * 100).rounded())) %"
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard navigationAction.navigationType == .linkActivated,
              let url = navigationAction.request.url,
              !isBKRS(url) else { return .allow }
        NSWorkspace.shared.open(url)
        return .cancel
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            if isBKRS(url) {
                webView.load(navigationAction.request)
            } else {
                NSWorkspace.shared.open(url)
            }
        }
        return nil
    }

    private func isBKRS(_ url: URL) -> Bool {
        url.host?.hasSuffix("bkrs.info") ?? false
    }
}

@MainActor
enum SelectionReader {
    static func read(from app: NSRunningApplication) -> String? {
        if let text = viaAccessibility(pid: app.processIdentifier),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
        return viaCopy()
    }

    private static func viaAccessibility(pid: pid_t) -> String? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused,
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }

        var selected: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXSelectedTextAttribute as CFString, &selected) == .success else {
            return nil
        }
        return selected as? String
    }

    private static func viaCopy() -> String? {
        let pasteboard = NSPasteboard.general
        let saved = snapshot(pasteboard)
        let initialCount = pasteboard.changeCount

        let source = CGEventSource(stateID: .combinedSessionState)
        let keyC: CGKeyCode = 8
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: keyC, keyDown: isDown)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }

        let deadline = Date().addingTimeInterval(0.4)
        while pasteboard.changeCount == initialCount && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        guard pasteboard.changeCount != initialCount else { return nil }

        let text = pasteboard.string(forType: .string)
        pasteboard.clearContents()
        if !saved.isEmpty {
            pasteboard.writeObjects(saved)
        }
        return text
    }

    private static func snapshot(_ pasteboard: NSPasteboard) -> [NSPasteboardItem] {
        (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) {
                    copy.setData(data, forType: type)
                }
            }
            return copy
        }
    }
}
