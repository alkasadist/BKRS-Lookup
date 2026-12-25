import Cocoa
import WebKit
import ApplicationServices
import Carbon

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
<body>Введи слово или вставь фото с иероглифами (⌘V).<br>Для поиска по выделению нажми 书.</body></html>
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

    private static let hotKeyCodeKey = "hotKeyCode"
    private static let hotKeyModifiersKey = "hotKeyModifiers"
    private static let hotKeyDisabledKey = "hotKeyDisabled"

    static var hotKey: Shortcut? {
        get {
            let defaults = UserDefaults.standard
            if defaults.bool(forKey: hotKeyDisabledKey) { return nil }
            guard let code = defaults.object(forKey: hotKeyCodeKey) as? Int,
                  let modifiers = defaults.object(forKey: hotKeyModifiersKey) as? Int else { return .defaultValue }
            return Shortcut(keyCode: UInt32(code), modifiers: NSEvent.ModifierFlags(rawValue: UInt(modifiers)))
        }
        set {
            let defaults = UserDefaults.standard
            defaults.set(newValue == nil, forKey: hotKeyDisabledKey)
            if let newValue {
                defaults.set(Int(newValue.keyCode), forKey: hotKeyCodeKey)
                defaults.set(Int(newValue.modifiers.rawValue), forKey: hotKeyModifiersKey)
            }
        }
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

struct Shortcut: Equatable {
    static let relevantModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    static let defaultValue = Shortcut(keyCode: UInt32(kVK_ANSI_B), modifiers: .option)

    let keyCode: UInt32
    let modifiers: NSEvent.ModifierFlags

    init(keyCode: UInt32, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection(Shortcut.relevantModifiers)
    }

    var carbonModifiers: UInt32 {
        var result = 0
        if modifiers.contains(.command) { result |= cmdKey }
        if modifiers.contains(.option) { result |= optionKey }
        if modifiers.contains(.control) { result |= controlKey }
        if modifiers.contains(.shift) { result |= shiftKey }
        return UInt32(result)
    }

    var displayString: String {
        var result = ""
        if modifiers.contains(.control) { result += "⌃" }
        if modifiers.contains(.option) { result += "⌥" }
        if modifiers.contains(.shift) { result += "⇧" }
        if modifiers.contains(.command) { result += "⌘" }
        return result + (Shortcut.keyNames[Int(keyCode)] ?? "#\(keyCode)")
    }

    private static let keyNames: [Int: String] = Dictionary(keyNamePairs, uniquingKeysWith: { first, _ in first })

    private static let keyNamePairs: [(Int, String)] = [
        (kVK_ANSI_A, "A"), (kVK_ANSI_B, "B"), (kVK_ANSI_C, "C"), (kVK_ANSI_D, "D"), (kVK_ANSI_E, "E"),
        (kVK_ANSI_F, "F"), (kVK_ANSI_G, "G"), (kVK_ANSI_H, "H"), (kVK_ANSI_I, "I"), (kVK_ANSI_J, "J"),
        (kVK_ANSI_K, "K"), (kVK_ANSI_L, "L"), (kVK_ANSI_M, "M"), (kVK_ANSI_N, "N"), (kVK_ANSI_O, "O"),
        (kVK_ANSI_P, "P"), (kVK_ANSI_Q, "Q"), (kVK_ANSI_R, "R"), (kVK_ANSI_S, "S"), (kVK_ANSI_T, "T"),
        (kVK_ANSI_U, "U"), (kVK_ANSI_V, "V"), (kVK_ANSI_W, "W"), (kVK_ANSI_X, "X"), (kVK_ANSI_Y, "Y"),
        (kVK_ANSI_Z, "Z"),
        (kVK_ANSI_0, "0"), (kVK_ANSI_1, "1"), (kVK_ANSI_2, "2"), (kVK_ANSI_3, "3"), (kVK_ANSI_4, "4"),
        (kVK_ANSI_5, "5"), (kVK_ANSI_6, "6"), (kVK_ANSI_7, "7"), (kVK_ANSI_8, "8"), (kVK_ANSI_9, "9"),
        (kVK_ANSI_Minus, "-"), (kVK_ANSI_Equal, "="), (kVK_ANSI_LeftBracket, "["), (kVK_ANSI_RightBracket, "]"),
        (kVK_ANSI_Semicolon, ";"), (kVK_ANSI_Quote, "'"), (kVK_ANSI_Backslash, "\\"), (kVK_ANSI_Comma, ","),
        (kVK_ANSI_Period, "."), (kVK_ANSI_Slash, "/"), (kVK_ANSI_Grave, "`"),
        (kVK_Return, "↩"), (kVK_Tab, "⇥"), (kVK_Space, "Space"), (kVK_Delete, "⌫"), (kVK_ForwardDelete, "⌦"),
        (kVK_Escape, "⎋"), (kVK_Home, "↖"), (kVK_End, "↘"), (kVK_PageUp, "⇞"), (kVK_PageDown, "⇟"),
        (kVK_LeftArrow, "←"), (kVK_RightArrow, "→"), (kVK_UpArrow, "↑"), (kVK_DownArrow, "↓"),
        (kVK_F1, "F1"), (kVK_F2, "F2"), (kVK_F3, "F3"), (kVK_F4, "F4"), (kVK_F5, "F5"), (kVK_F6, "F6"),
        (kVK_F7, "F7"), (kVK_F8, "F8"), (kVK_F9, "F9"), (kVK_F10, "F10"), (kVK_F11, "F11"), (kVK_F12, "F12"),
    ]
}

private func hotKeyEventHandler(_ call: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    DispatchQueue.main.async {
        MainActor.assumeIsolated { HotKeyManager.shared.fire() }
    }
    return noErr
}

@MainActor
final class HotKeyManager {
    static let shared = HotKeyManager()

    var onPress: (() -> Void)?
    private var hotKeyRef: EventHotKeyRef?
    private var handlerInstalled = false

    @discardableResult
    func register(_ shortcut: Shortcut?) -> Bool {
        installHandlerIfNeeded()
        unregister()
        guard let shortcut else { return true }

        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x424B5253), id: 1)
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.carbonModifiers, id, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr else { return false }
        hotKeyRef = ref
        return true
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
    }

    fileprivate func fire() {
        onPress?()
    }

    private func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), hotKeyEventHandler, 1, &spec, nil, nil)
        handlerInstalled = true
    }
}

final class ShortcutRecorder: NSButton {
    var shortcut: Shortcut? {
        didSet { updateTitle() }
    }
    var onChange: ((Shortcut?) -> Void)?
    var onRecordingChange: ((Bool) -> Void)?

    private var monitor: Any?

    init() {
        super.init(frame: .zero)
        bezelStyle = .rounded
        target = self
        action = #selector(toggleRecording)
        updateTitle()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func stopRecording() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        updateTitle()
        onRecordingChange?(false)
    }

    @objc private func toggleRecording() {
        if monitor == nil {
            startRecording()
        } else {
            stopRecording()
        }
    }

    private func startRecording() {
        onRecordingChange?(true)
        title = "Нажми сочетание…"
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event)
            return nil
        }
    }

    private func handle(_ event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(Shortcut.relevantModifiers)
        let keyCode = Int(event.keyCode)

        if modifiers.isEmpty && keyCode == kVK_Escape {
            stopRecording()
            return
        }
        if modifiers.isEmpty && (keyCode == kVK_Delete || keyCode == kVK_ForwardDelete) {
            shortcut = nil
            onChange?(nil)
            stopRecording()
            return
        }
        guard !modifiers.intersection([.command, .option, .control]).isEmpty else {
            NSSound.beep()
            return
        }

        let newShortcut = Shortcut(keyCode: UInt32(keyCode), modifiers: modifiers)
        shortcut = newShortcut
        onChange?(newShortcut)
        stopRecording()
    }

    private func updateTitle() {
        title = shortcut?.displayString ?? "Не задано"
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

    private var menu: NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Настройки…", action: #selector(openSettings), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Открыть БКРС в браузере", action: #selector(openHome), keyEquivalent: "").target = self
        if !AXIsProcessTrusted() {
            menu.addItem(withTitle: "Разрешить чтение выделения…", action: #selector(requestAccessibility), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "").target = NSApp
        return menu
    }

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

        HotKeyManager.shared.onPress = { [weak self] in
            self?.togglePopover()
        }
        HotKeyManager.shared.register(AppSettings.hotKey)
    }

    @objc private func statusItemClicked() {
        guard let button = statusItem.button else { return }

        if NSApp.currentEvent?.type == .rightMouseUp {
            statusItem.menu = menu
            button.performClick(nil)
            statusItem.menu = nil
            return
        }

        togglePopover()
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
            return
        }

        if !AXIsProcessTrusted() && !UserDefaults.standard.bool(forKey: "accessibilityAsked") {
            UserDefaults.standard.set(true, forKey: "accessibilityAsked")
            requestAccessibility()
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

    @objc private func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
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

final class SearchViewController: NSViewController, NSTextFieldDelegate, WKNavigationDelegate, WKUIDelegate {
    var onCancel: (() -> Void)?

    private let field = NSTextField()
    private let gearButton = NSButton()
    private let imageHint = NSTextField(labelWithString: "")
    private var isImageQuery = false
    private var recognition: Task<Void, Never>?
    private var pasteMonitor: Any?

    private let settingsPanel = NSStackView()
    private let widthSlider = NSSlider()
    private let heightSlider = NSSlider()
    private let zoomSlider = NSSlider()
    private let widthLabel = NSTextField(labelWithString: "")
    private let heightLabel = NSTextField(labelWithString: "")
    private let zoomLabel = NSTextField(labelWithString: "")
    private let shortcutRecorder = ShortcutRecorder()
    private let shortcutHint = NSTextField(wrappingLabelWithString: "")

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
        field.delegate = self
        field.target = self
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.action = #selector(submit)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let searchButton = NSButton(title: "Найти", target: self, action: #selector(submit))

        gearButton.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Настройки")
        gearButton.bezelStyle = .rounded
        gearButton.setButtonType(.pushOnPushOff)
        gearButton.toolTip = "Настройки"
        gearButton.target = self
        gearButton.action = #selector(toggleSettings)

        let pasteButton = NSButton()
        pasteButton.image = NSImage(systemSymbolName: "photo", accessibilityDescription: "Вставить фото")
        pasteButton.bezelStyle = .rounded
        pasteButton.target = self
        pasteButton.action = #selector(pastePhoto)
        pasteButton.toolTip = "Распознать иероглифы на фото из буфера обмена (⌘V)"

        let searchRow = NSStackView(views: [field, pasteButton, searchButton, gearButton])
        searchRow.orientation = .horizontal
        searchRow.spacing = 8

        imageHint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        imageHint.textColor = .secondaryLabelColor
        imageHint.isHidden = true
        let header = NSStackView(views: [searchRow, imageHint])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 4
        searchRow.widthAnchor.constraint(equalTo: header.widthAnchor).isActive = true

        buildSettingsPanel()

        let container = NSView()
        for subview in [header, settingsPanel, webView] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(subview)
        }

        let size = AppSettings.size
        widthConstraint = container.widthAnchor.constraint(equalToConstant: size.width)
        heightConstraint = container.heightAnchor.constraint(equalToConstant: size.height)

        NSLayoutConstraint.activate([
            widthConstraint,
            heightConstraint,
            header.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            settingsPanel.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            settingsPanel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            settingsPanel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            webView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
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
        // Handle image paste even when the dictionary page has focus.
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.view.window, self.settingsPanel.isHidden,
                  event.modifierFlags.intersection(Shortcut.relevantModifiers) == .command,
                  event.keyCode == kVK_ANSI_V, let image = ClipboardImage.read(from: .general)
            else { return event }
            self.recognize(image)
            return nil
        }
        view.window?.makeFirstResponder(field)
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        if let pasteMonitor {
            NSEvent.removeMonitor(pasteMonitor)
            self.pasteMonitor = nil
        }
        cancelRecognition()
        shortcutRecorder.stopRecording()
    }

    func prefill(_ text: String?) {
        _ = view
        cancelRecognition()
        isImageQuery = false
        field.stringValue = normalized(text)
        view.window?.makeFirstResponder(field)
    }

    func search(_ query: String) {
        _ = view
        cancelRecognition()
        isImageQuery = false
        field.stringValue = query
        guard !query.isEmpty, let url = bkrsURL(for: query) else { return }
        setSettingsVisible(false)
        webView.load(URLRequest(url: url))
    }

    func setSettingsVisible(_ visible: Bool) {
        _ = view
        if visible {
            cancelRecognition()
            syncSliders()
        } else {
            shortcutRecorder.stopRecording()
        }
        settingsPanel.isHidden = !visible
        webView.isHidden = visible
        gearButton.state = visible ? .on : .off
    }

    private func showImageHint(_ message: String) {
        imageHint.stringValue = message
        imageHint.isHidden = message.isEmpty
    }

    private func cancelRecognition() {
        recognition?.cancel()
        recognition = nil
        showImageHint("")
    }

    func controlTextDidChange(_ notification: Notification) {
        cancelRecognition()
        if field.stringValue.isEmpty { isImageQuery = false }
    }

    // AppKit resets the selection before sending the field's Return action.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard isImageQuery, command == #selector(NSResponder.insertNewline(_:)),
              !textView.hasMarkedText() else { return false }
        submit()
        return true
    }

    @objc private func pastePhoto() {
        guard let image = ClipboardImage.read(from: .general) else {
            cancelRecognition()
            showImageHint("Сначала скопируй фото или снимок экрана.")
            return
        }
        setSettingsVisible(false)
        recognize(image)
    }

    private func recognize(_ image: ClipboardImage) {
        cancelRecognition()
        showImageHint("Распознаю иероглифы…")
        recognition = Task { [weak self] in
            do {
                let text = try await image.recognizeChinese()
                guard let self, !Task.isCancelled else { return }
                self.recognition = nil
                guard !text.isEmpty else {
                    self.showImageHint("Иероглифы не найдены. Попробуй другое фото.")
                    return
                }
                self.isImageQuery = true
                self.field.stringValue = text
                self.view.window?.makeFirstResponder(self.field)
                self.field.selectText(nil)
                self.showImageHint(text.count > maxQueryLength ? self.lengthHint : "Нажми Enter для поиска или выдели нужное слово.")
            } catch {
                guard !Task.isCancelled else { return }
                self?.recognition = nil
                self?.showImageHint("Не удалось распознать фото. Попробуй другое.")
            }
        }
    }

    private var lengthHint: String {
        "Выдели до \(maxQueryLength) знаков и нажми Enter."
    }

    @objc private func toggleSettings() {
        setSettingsVisible(gearButton.state == .on)
    }

    @objc private func submit() {
        guard recognition == nil else { return }
        var query = field.stringValue
        if isImageQuery {
            if let editor = field.currentEditor(),
               let range = Range(editor.selectedRange, in: query), !range.isEmpty {
                query = String(query[range])
            }
            guard query.count <= maxQueryLength else {
                showImageHint(lengthHint)
                return
            }
        }
        search(normalized(query))
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    private func buildSettingsPanel() {
        configure(widthSlider, range: AppSettings.widthRange, action: #selector(sizeSliderChanged))
        configure(heightSlider, range: AppSettings.heightRange, action: #selector(sizeSliderChanged))
        configure(zoomSlider, range: AppSettings.zoomRange, action: #selector(zoomSliderChanged))

        shortcutRecorder.shortcut = AppSettings.hotKey
        shortcutRecorder.onChange = { shortcut in
            AppSettings.hotKey = shortcut
        }
        shortcutRecorder.onRecordingChange = { [weak self] recording in
            if recording {
                HotKeyManager.shared.unregister()
            } else {
                self?.applyHotKey()
            }
        }
        shortcutRecorder.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        shortcutRecorder.widthAnchor.constraint(equalToConstant: 150).isActive = true

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let shortcutRow = NSStackView(views: [titleLabel("Горячая клавиша"), shortcutRecorder, spacer])
        shortcutRow.orientation = .horizontal
        shortcutRow.spacing = 8

        shortcutHint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        updateShortcutHint(failed: false)

        let rows: [NSView] = [
            settingsRow("Ширина", widthSlider, widthLabel),
            settingsRow("Высота", heightSlider, heightLabel),
            settingsRow("Масштаб", zoomSlider, zoomLabel),
            shortcutRow,
            shortcutHint,
        ]

        let reset = NSButton(title: "По умолчанию", target: self, action: #selector(resetToDefaults))
        reset.controlSize = .small

        settingsPanel.setViews(rows + [reset], in: .top)
        settingsPanel.orientation = .vertical
        settingsPanel.alignment = .trailing
        settingsPanel.spacing = 8
        settingsPanel.setCustomSpacing(16, after: rows[2])
        for view in rows {
            view.widthAnchor.constraint(equalTo: settingsPanel.widthAnchor).isActive = true
        }
    }

    private func titleLabel(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.widthAnchor.constraint(equalToConstant: 120).isActive = true
        return label
    }

    private func applyHotKey() {
        let registered = HotKeyManager.shared.register(AppSettings.hotKey)
        shortcutRecorder.shortcut = AppSettings.hotKey
        updateShortcutHint(failed: !registered)
    }

    private func updateShortcutHint(failed: Bool) {
        if failed {
            shortcutHint.stringValue = "Не удалось назначить: сочетание занято другим приложением."
            shortcutHint.textColor = .systemRed
        } else {
            shortcutHint.stringValue = "Нажми на кнопку и введи сочетание. Delete — отключить, Esc — отмена."
            shortcutHint.textColor = .secondaryLabelColor
        }
    }

    private func settingsRow(_ title: String, _ slider: NSSlider, _ valueLabel: NSTextField) -> NSStackView {
        let label = titleLabel(title)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        valueLabel.alignment = .right
        valueLabel.widthAnchor.constraint(equalToConstant: 60).isActive = true
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [label, slider, valueLabel])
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
        shortcutRecorder.stopRecording()
        AppSettings.hotKey = .defaultValue
        applyHotKey()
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
        shortcutRecorder.shortcut = AppSettings.hotKey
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
