import AppKit
import SwiftUI
import QuartzCore
import TabnaxCore

/// One material per panel, with every control inside its content view. Keeping the
/// host stable avoids rebuilding the compositor whenever the keyboard cursor moves.
@MainActor final class ThemeSurfaceView: NSView {
    let contents: NSView
    private var effect: NSView?
    private var configuration: (tokens: ThemeTokens, embedded: Bool, radius: CGFloat)?
    private var snapshotFallback = false
    private(set) var activeStyle: ThemeSurfaceStyle = .solid
    override var isFlipped: Bool { true }

    init(contents: NSView) {
        self.contents = contents
        super.init(frame: contents.frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        addSubview(contents)
    }
    required init?(coder: NSCoder) { fatalError("Programmatic views only") }

    @discardableResult func configure(tokens: ThemeTokens, embedded: Bool, cornerRadius: CGFloat) -> ThemeSurfaceStyle {
        let supportsGlass: Bool
        if #available(macOS 26.0, *) { supportsGlass = true } else { supportsGlass = false }
        let style = tokens.surfaceStyle.resolved(
            reduceTransparency: snapshotFallback || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
            supportsLiquidGlass: supportsGlass)
        if style == activeStyle, let configuration, configuration.tokens == tokens,
           configuration.embedded == embedded, configuration.radius == cornerRadius { return style }
        configuration = (tokens, embedded, cornerRadius)
        if style != activeStyle {
            contents.removeFromSuperview()
            if #available(macOS 26.0, *), let glass = effect as? NSGlassEffectView { glass.contentView = nil }
            effect?.removeFromSuperview(); effect = nil
            switch style {
            case .solid: addSubview(contents)
            case .liquidGlass:
                if #available(macOS 26.0, *) {
                    let glass = NSGlassEffectView(frame: bounds)
                    glass.style = .regular
                    glass.contentView = contents
                    effect = glass; addSubview(glass)
                }
            case .frosted:
                let frost = NSVisualEffectView(frame: bounds)
                frost.material = .hudWindow
                frost.state = .active
                frost.addSubview(contents)
                effect = frost; addSubview(frost)
            }
            activeStyle = style
        }
        if let frost = effect as? NSVisualEffectView { frost.blendingMode = embedded ? .withinWindow : .behindWindow }
        if #available(macOS 26.0, *), let glass = effect as? NSGlassEffectView { glass.cornerRadius = cornerRadius }
        layer?.cornerRadius = cornerRadius
        layer?.backgroundColor = style == .solid ? NSColor(tokens.surface).cgColor : NSColor.clear.cgColor
        effect?.autoresizingMask = [.width, .height]
        contents.autoresizingMask = [.width, .height]
        needsLayout = true
        return style
    }
    override func layout() {
        super.layout()
        effect?.frame = bounds
        contents.frame = bounds
    }
    func useSnapshotFallback(_ enabled: Bool) {
        guard let configuration else { return }
        snapshotFallback = enabled
        configure(tokens: configuration.tokens, embedded: configuration.embedded, cornerRadius: configuration.radius)
        layoutSubtreeIfNeeded()
    }
}

/// AppKit's offscreen cache omits the Liquid Glass compositor (including its
/// content). Export readable opaque palette previews, then restore the live effect.
@MainActor func withThemeSnapshotFallback<T>(in view: NSView, _ operation: () throws -> T) rethrows -> T {
    func surfaces(_ view: NSView) -> [ThemeSurfaceView] {
        (view as? ThemeSurfaceView).map { [$0] } ?? view.subviews.flatMap(surfaces)
    }
    let hosts = surfaces(view)
    hosts.forEach { $0.useSnapshotFallback(true) }
    defer { hosts.forEach { $0.useSnapshotFallback(false) } }
    return try operation()
}

@MainActor private func themeRowFill(_ tokens: ThemeTokens, card: Bool) -> NSColor {
    let opaque = tokens.surfaceStyle == .solid || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    return NSColor(tokens.surface).withAlphaComponent(opaque ? 1 : card ? 0.48 : 0.20)
}

@MainActor protocol ModePresenter: AnyObject {
    func present(_ state: SelectionState, icons: [UUID: NSImage], status: String)
    func dismiss()
}
private final class Canvas: NSView {
    // Every present() reassigns these, usually to the same values. Redraw only on a real
    // change: the panel canvas spans the whole window, so repainting it per keystroke is costly.
    var fill = NSColor.windowBackgroundColor { didSet { if fill != oldValue { needsDisplay = true } } }
    /// Non-zero only for a canvas that is a borderless panel's whole surface: the window is
    /// transparent there, so the rounded shape (and the shadow AppKit derives from it) is drawn.
    var cornerRadius: CGFloat = 0 { didSet { if cornerRadius != oldValue { needsDisplay = true } } }
    var outline: NSColor? { didSet { if outline != oldValue { needsDisplay = true } } }
    var outlineWidth: CGFloat = 1 { didSet { if outlineWidth != oldValue { needsDisplay = true } } }
    /// Hairline rules in this view's coordinates, drawn over the fill.
    var rules: [(rect: CGRect, color: NSColor)] = [] {
        didSet { if !rules.elementsEqual(oldValue, by: { $0.rect == $1.rect && $0.color == $1.color }) { needsDisplay = true } }
    }
    /// Unoccupied and neighboring keys are decoration, never buttons or accessibility stops.
    struct KeyGuide: Equatable {
        let frame: CGRect, letter: String, ink: NSColor, size: CGFloat
        let isPrefix: Bool
    }
    var keyGuides: [KeyGuide] = [] { didSet { if keyGuides != oldValue { needsDisplay = true } } }
    var accessibilityContent: (() -> [Any])?
    override func accessibilityChildren() -> [Any]? { accessibilityContent?() ?? super.accessibilityChildren() }
    var onAppearanceChanged: (() -> Void)?
    override var isFlipped: Bool { true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); onAppearanceChanged?() }
    override func draw(_ dirtyRect: NSRect) {
        if cornerRadius > 0 {
            fill.setFill(); NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            if let outline {
                let inset = outlineWidth/2, path = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: cornerRadius-inset, yRadius: cornerRadius-inset)
                path.lineWidth = outlineWidth; outline.setStroke(); path.stroke()
            }
        } else {
            fill.setFill(); dirtyRect.fill()
        }
        for rule in rules where rule.rect.intersects(dirtyRect) { rule.color.setFill(); rule.rect.fill() }
        for guide in keyGuides where guide.frame.intersects(dirtyRect) {
            let rect = guide.frame.insetBy(dx: 0.5, dy: 0.5)
            let radius = min(rect.width/5, guide.size * 0.65)
            let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            guide.ink.withAlphaComponent(0.035).setFill(); path.fill()
            guide.ink.withAlphaComponent(0.10).setStroke(); path.stroke()
            let attributes: [NSAttributedString.Key: Any] = [
                .font: keyCapFont(size: guide.size), .foregroundColor: guide.ink.withAlphaComponent(guide.isPrefix ? 0.85 : 0.26)]
            let letter = guide.letter as NSString
            let inset = min(guide.size * 0.8, (rect.width-letter.size(withAttributes: attributes).width)/2)
            letter.draw(at: CGPoint(x: rect.maxX-inset-letter.size(withAttributes: attributes).width, y: rect.minY+guide.size*0.65),
                        withAttributes: attributes)
        }
    }
}
fileprivate final class SwitcherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var onBecomeKey: (() -> Void)?
    override func becomeKey() { onBecomeKey?(); super.becomeKey() }
    var onKey: ((NSEvent) -> Void)?
    var onCancel: (() -> Void)?
    override func keyDown(with event: NSEvent) { onKey?(event) }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
private class SessionButton: NSButton {
    var navigationAction: NavigationAction?
    var onPress: (() -> Void)?
    /// Mouse hover moves the keyboard cursor onto this row/tile, the same way wheel-scroll
    /// hover already does — there's no separate "unhighlight" action, so leaving the pointer
    /// simply leaves the cursor on the last-hovered item, matching standard menu behavior.
    var onHover: (() -> Void)?
    private var pressedAction: (() -> Void)?
    private var trackingPress = false
    private var hoverArea: NSTrackingArea?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // inVisibleRect tracks clipping/frame changes automatically. Keeping this area
        // also avoids synthetic exit/enter churn when a cached row is presented again.
        guard hoverArea == nil else { return }
        // .mouseMoved lets a row that was already under a resting pointer pick up the highlight
        // once the pointer really moves; the presenter decides whether a report counts.
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area); hoverArea = area
    }
    override func mouseEntered(with event: NSEvent) { guard isEnabled else { return }; onHover?() }
    override func mouseMoved(with event: NSEvent) { guard isEnabled else { return }; onHover?() }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressedAction = onPress; trackingPress = true
        super.mouseDown(with:event)
        trackingPress = false; pressedAction = nil
    }
    @objc func press() { if trackingPress { pressedAction?() } else { onPress?() } }
    override func accessibilityPerformPress() -> Bool { guard isEnabled else { return false }; onPress?(); return true }
}
private final class NotificationLease: @unchecked Sendable {
    let token: NSObjectProtocol
    init(_ token: NSObjectProtocol) { self.token = token }
    deinit { NotificationCenter.default.removeObserver(token) }
}
/// Offscreen destinations remain discoverable to VoiceOver without native row views.
@MainActor private final class VirtualAccessibilityActions {
    var press: (() -> Bool)?
    var reveal: (() -> Bool)?
    var screenFrame: (() -> NSRect)?
}
private final class VirtualTargetElement: NSAccessibilityElement, @unchecked Sendable {
    private let actions: VirtualAccessibilityActions
    init(actions: VirtualAccessibilityActions) { self.actions = actions; super.init() }
    @MainActor var press: (() -> Bool)? { get { actions.press } set { actions.press = newValue } }
    @MainActor var reveal: (() -> Bool)? { get { actions.reveal } set { actions.reveal = newValue } }
    @MainActor var screenFrame: (() -> NSRect)? { get { actions.screenFrame } set { actions.screenFrame = newValue } }
    private func onMain<T: Sendable>(_ work: @MainActor @Sendable () -> T) -> T {
        if Thread.isMainThread { return MainActor.assumeIsolated(work) }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(work) }
    }
    override func accessibilityPerformPress() -> Bool {
        let actions = actions
        return onMain { actions.press?() ?? false }
    }
    override func setAccessibilityFocused(_ focused: Bool) {
        let actions = actions
        onMain { if focused { _ = actions.reveal?() } }
        super.setAccessibilityFocused(focused)
    }
    override func accessibilityFrame() -> NSRect {
        let actions = actions
        return onMain { actions.screenFrame?() ?? .zero }
    }
}
private final class ActionButton: SessionButton {
    convenience init(_ title: String, action: @escaping () -> Void) {
        self.init(frame: .zero); self.title = title; bezelStyle = .rounded
        target = self; self.action = #selector(press); onPress = action
    }
}
/// A tinted card for actionable status, mirroring StatusMenuHeaderView's warning card —
/// truncated footer text plus a hover tooltip is easy to miss entirely.
private final class StatusBanner: NSView {
    private let label = NSTextField(wrappingLabelWithString: "")
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame); wantsLayer = true; layer?.cornerRadius = 7
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.lineBreakMode = .byWordWrapping; label.maximumNumberOfLines = 2
        addSubview(label); setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError("Programmatic views only") }
    func update(_ text: String, tokens: ThemeTokens) {
        label.stringValue = text; label.textColor = NSColor(tokens.text)
        layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.14).cgColor
        setAccessibilityLabel(text)
    }
    override func layout() {
        super.layout()
        label.frame = CGRect(x: 10, y: 6, width: max(0, bounds.width-20), height: max(0, bounds.height-12))
    }
}

/// A display in AppKit points. Stable IDs and an injectable inventory let tests exercise
/// mixed scale factors, negative origins and topology changes without fake NSScreen objects.
struct SwitcherDisplay: Equatable {
    var id: UInt32
    var frame: CGRect
    var visibleFrame: CGRect
    var scale: CGFloat
    @MainActor static func connected() -> [Self] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return Self(id: id.uint32Value, frame: screen.frame, visibleFrame: screen.visibleFrame, scale: screen.backingScaleFactor)
        }
    }
}

/// One coordinator, one input owner, and non-recursive renderers. These renderers only
/// cache a published SelectionState; all actions go back to the single InputRouter.
@MainActor final class SwitcherPresenter: ModePresenter {
    private let primary = SwitcherSurfacePresenter()
    private var mirrors: [UInt32: SwitcherSurfacePresenter] = [:]
    /// Closed switchers for the other displays. Building one costs far more than showing it again.
    private var retired: [UInt32: SwitcherSurfacePresenter] = [:]
    private var reportedColumns: Int?
    private var ordered: [SwitcherSurfacePresenter] = []
    private weak var owner: SwitcherSurfacePresenter?
    private weak var menuOwner: SwitcherSurfacePresenter?
    private var inventory: [SwitcherDisplay] = []
    private var state = SelectionState()
    private var icons: [UUID: NSImage] = [:]
    private var status = ""
    private var transferringInput = false
    private var presenting = false
    private var wasSimultaneous = false
    /// The router publishes asynchronously. Keep the newest native draft until that
    /// edit revision is acknowledged, so repeated text in an older publication cannot
    /// masquerade as the latest acknowledgement.
    private var pendingQuery: (session: UInt64, text: String, revision: UInt64)?
    private var publishedQueryRevision: UInt64 = 0
    var displayProvider: () -> [SwitcherDisplay] = { SwitcherDisplay.connected() }
    var settings = SettingsDocument() { didSet {
        primary.settings = settings; mirrors.values.forEach { $0.settings = settings }
    } }
    var embedded = false
    var previewOnly = false { didSet {
        primary.previewOnly = previewOnly; mirrors.values.forEach { $0.previewOnly = previewOnly }
    } }
    var previewSize: CGSize?
    var allowsDesktopSpotlight = true
    var desktopSpotlightReady = true
    var embeddedView: NSView { primary.embeddedView }
    var desktopSpotlight: DesktopSpotlight { primary.desktopSpotlight }
    var onSurfaces: (([CGRect]) -> Void)?
    var onColumns: ((Int) -> Void)?
    var onChoose: ((TargetID, UInt64) -> Void)?
    var onKey: ((SelectionKey, UInt64) -> Void)?
    var onAction: ((SwitcherAction, UInt64) -> Void)?
    var onMenuTracking: ((Bool, UInt64) -> Void)?
    var onMenuReady: ((UInt64) -> Void)?
    var onMenuDisarm: ((UInt64) -> Void)?
    var onMenuAction: ((SwitcherAction, TargetID, UInt64) -> Void)?
    var onInspectActions: (([SwitcherActionItem], @escaping @MainActor @Sendable ([SwitcherActionItem]) -> Void) -> Void)?
    var onRefresh: (() -> Void)?
    /// App-owned windows/views also serve native verification without desktop capture.
    var panels: [NSPanel] { ordered.map { $0.panel } }
    var inputPanel: NSPanel? { owner?.panel }

    init() { wire(primary); owner = primary }
    private func wire(_ surface: SwitcherSurfacePresenter) {
        surface.onChoose = { [weak self] id, session in
            guard let self, state.active, state.session == session, menuOwner == nil else { return }
            onChoose?(id, session)
        }
        surface.onKey = { [weak self] key, session in
            guard let self, state.active, state.session == session, menuOwner == nil else { return }
            forwardKey(key, session: session)
        }
        surface.onAction = { [weak self] action, session in self?.onAction?(action, session) }
        surface.onInteraction = { [weak self, weak surface] in
            guard let self, let surface else { return }; claimInput(surface)
        }
        surface.onAppearance = { [weak self] in
            guard let self, !presenting else { return }; present(state, icons: icons, status: status)
        }
        surface.onMenuTracking = { [weak self, weak surface] tracking, session in
            guard let self, let surface else { return }
            if tracking {
                claimInput(surface); menuOwner = surface; desktopSpotlight.dismiss()
            } else if menuOwner === surface { menuOwner = nil }
            for copy in ordered { copy.peerMenuTracking = tracking && copy !== surface }
            onMenuTracking?(tracking, session)
        }
        surface.onMenuReady = { [weak self] in self?.onMenuReady?($0) }
        surface.onMenuDisarm = { [weak self] in self?.onMenuDisarm?($0) }
        surface.onMenuAction = { [weak self] in self?.onMenuAction?($0, $1, $2) }
        surface.onInspectActions = { [weak self] items, completion in
            if let inspect = self?.onInspectActions { inspect(items, completion) }
            else { completion(items.map { item in
                var item = item
                if item.disabledReason == nil { item.disabledReason = "Preview does not control real windows" }
                return item
            }) }
        }
        surface.onRefresh = { [weak self] in self?.onRefresh?() }
    }
    /// Up and Down follow the rows of the display that has the keyboard, and displays differ.
    private func reportColumns() {
        guard state.mode == .reel, let columns = owner?.columns, columns != reportedColumns else { return }
        reportedColumns = columns; onColumns?(columns)
    }
    private func configure(_ surface: SwitcherSurfacePresenter) {
        surface.settings = settings; surface.embedded = embedded; surface.previewOnly = previewOnly
        surface.previewSize = previewSize; surface.desktopSpotlightReady = desktopSpotlightReady
        surface.allowsDesktopSpotlight = surface === primary && allowsDesktopSpotlight && menuOwner == nil
        surface.ownsInput = surface === owner
        surface.peerMenuTracking = menuOwner != nil && menuOwner !== surface
    }
    private func forwardKey(_ key: SelectionKey, session: UInt64) {
        if case .query(let text) = key {
            pendingQuery = (session, String(text.prefix(1024)), max(publishedQueryRevision, pendingQuery?.revision ?? 0) &+ 1)
            for copy in ordered where copy !== owner {
                copy.search.stringValue = text
            }
        }
        onKey?(key, session)
    }
    private func claimInput(_ surface: SwitcherSurfacePresenter) {
        guard !transferringInput, menuOwner == nil || menuOwner === surface,
              ordered.contains(where: { $0 === surface }), owner !== surface else { return }
        transferringInput = true
        defer { transferringInput = false }
        // Finish composition in its original native editor before moving ownership.
        // Never copy an NSTextInputContext or let two editors maintain marked ranges.
        var transferredText: String?, transferredSelection: NSRange?
        if let old = owner {
            if let editor = old.search.currentEditor() as? NSTextView {
                editor.unmarkText()
                transferredText = editor.string; transferredSelection = editor.selectedRange()
                if state.query != editor.string || pendingQuery != nil { forwardKey(.query(editor.string), session: state.session) }
            }
            old.panel.makeFirstResponder(old.panel)
            old.ownsInput = false
        }
        owner = surface; surface.ownsInput = true
        reportColumns()
        if let transferredText { surface.search.stringValue = transferredText }
        if !previewOnly && !embedded {
            surface.panel.makeKeyAndOrderFront(nil)
            if state.query != nil {
                surface.focusSearch(session: state.session)
                if let range = transferredSelection, let editor = surface.search.currentEditor() as? NSTextView {
                    let length = (editor.string as NSString).length
                    let start = min(range.location, length)
                    editor.setSelectedRange(NSRange(location: start, length: min(range.length, length-start)))
                }
            }
            else { surface.panel.makeFirstResponder(surface.panel) }
        }
    }
    func present(_ state: SelectionState, icons: [UUID: NSImage], status: String) {
        guard state.active else { dismiss(); return }
        let screens = displayProvider().filter { $0.visibleFrame.width > 1 && $0.visibleFrame.height > 1 }
        guard !screens.isEmpty || embedded || previewOnly else { dismiss(); return }
        let simultaneous = settings.allDisplays && !embedded && !previewOnly
        // Topology is frozen for an opening. AppDelegate cancels the router on changes;
        // this guard also ensures callers cannot retain windows on removed displays.
        if self.state.active, inventory != screens || wasSimultaneous != simultaneous { dismiss() }
        let opening = !self.state.active || self.state.session != state.session || self.state.mode != state.mode
        if opening {
            dismiss(); inventory = screens; wasSimultaneous = simultaneous
            let connected = simultaneous ? Set(screens.map(\.id)) : []
            retired = retired.filter { connected.contains($0.key) }
            ordered = [primary]; owner = primary
            primary.panel.identifier = .init("switcher")
            primary.displayBounds = nil
            if simultaneous, !screens.isEmpty {
                let focused = state.snapshot.windows.first { $0.id == state.focusHistory.current }?.bounds
                let focusFrame = focused.map { CGRect(x: $0.minX, y: screens[0].frame.maxY - $0.maxY, width: $0.width, height: $0.height) }
                let initial: SwitcherDisplay?
                switch settings.placement(for: state.mode).display {
                case .main: initial = screens.first
                case .pointer: initial = screens.first { $0.frame.contains(NSEvent.mouseLocation) }
                case .focused:
                    initial = focusFrame.flatMap { rect in screens.max { a, b in
                        let a = a.frame.intersection(rect), b = b.frame.intersection(rect)
                        return (a.isNull ? 0 : a.width*a.height) < (b.isNull ? 0 : b.width*b.height)
                    } }
                }
                let first = initial ?? screens.first!
                primary.displayBounds = first.visibleFrame
                for screen in screens where screen.id != first.id {
                    let reused = retired.removeValue(forKey: screen.id)
                    let copy = reused ?? SwitcherSurfacePresenter()
                    if reused == nil { wire(copy) }
                    copy.displayBounds = screen.visibleFrame
                    copy.panel.identifier = .init("switcher-display-\(screen.id)")
                    copy.panel.title = "Tabnax window switcher · display \(screen.id)"
                    mirrors[screen.id] = copy; ordered.append(copy)
                }
            }
        }
        publishedQueryRevision = state.queryRevision
        var state = state
        if let draft = pendingQuery {
            if draft.session != state.session || state.query == nil || state.queryRevision >= draft.revision { pendingQuery = nil }
            else { _ = state.handle(.query(draft.text)) }
        }
        self.state = state; self.icons = icons; self.status = status
        presenting = true
        defer { presenting = false }
        for copy in ordered {
            configure(copy)
            copy.sharedBeaconBank = simultaneous
            copy.showsPlaques = copy === primary
        }
        // The display in use comes first, except in Beacons: its labels are planned around the
        // other displays' lists, so those must be placed already.
        let mirrorsFirst = state.mode == .beacons
        func presentMirrors() { for copy in ordered.dropFirst() { copy.present(state, icons: icons, status: status) } }
        if mirrorsFirst { presentMirrors() }
        primary.additionalReservedFrames = mirrorsFirst ? ordered.dropFirst().map { $0.panel.frame } : []
        primary.present(state, icons: icons, status: status)
        if !mirrorsFirst { presentMirrors() }
        reportColumns()
        if !embedded { onSurfaces?(ordered.flatMap(\.surfaceFrames)) }
    }
    func dismiss() {
        guard !ordered.isEmpty else { return }
        state.cancel(); pendingQuery = nil
        for copy in ordered { copy.dismiss() }
        for (id, copy) in mirrors { copy.peerMenuTracking = false; retired[id] = copy }
        mirrors.removeAll(); ordered.removeAll(); inventory.removeAll(); owner = primary; menuOwner = nil
        primary.peerMenuTracking = false
        onSurfaces?([])
    }
    @discardableResult func prepare(_ snapshot: CatalogueSnapshot, icons: [UUID: NSImage]) -> Task<Void, Never>? {
        configure(primary); return primary.prepare(snapshot, icons: icons)
    }
    func focusSearch(session: UInt64) { owner?.focusSearch(session: session) }
    func deliverSearchInput(_ event: CGEvent, session: UInt64) { owner?.deliverSearchInput(event, session: session) }
    func restoreSearchInputAfterPreview() { owner?.restoreSearchInputAfterPreview() }
    func showActionMenu(for state: SelectionState? = nil) { (owner ?? primary).showActionMenu(for: state) }
    func performMenuShortcut(_ action: SwitcherAction, session: UInt64) {
        menuOwner?.performMenuShortcut(action, session: session)
    }
    func makeActionMenu(_ items: [SwitcherActionItem], title: String, session: UInt64) -> NSMenu {
        configure(primary); return primary.makeActionMenu(items, title: title, session: session)
    }
    func showActionOutcome(_ message: String, action: SwitcherAction, target: TargetID) {
        let accepted = ordered.map { $0.showActionOutcome(message, action: action, target: target) }.contains(true)
        if state.active && accepted { present(state, icons: icons, status: message) }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        (owner ?? primary).control(control, textView: textView, doCommandBy: selector)
    }
    func savePreview(to path: String) throws { try primary.savePreview(to: path) }
}

/// Constructs only the selected layout. All input and identity live outside the views.
@MainActor final class SwitcherSurfacePresenter: NSObject, ModePresenter, NSSearchFieldDelegate {
    fileprivate let panel = SwitcherSurfacePresenter.makePanel(String(localized: "Tabnax window switcher"), id: "switcher")
    private let content = Canvas()
    private lazy var surface = ThemeSurfaceView(contents: content)
    private let hint = NSTextField(labelWithString: "")
    private let footer = NSTextField(labelWithString: "")
    /// Full title for the highlighted tile in Reel and Key map.
    private let caption = NSTextField(labelWithString: "")
    private let searchButton = ActionButton(String(localized: "Search  /")) {}
    private let backButton = ActionButton("") {}
    private let closeButton = ActionButton("") {}
    private let helpButton = ActionButton("") {}
    private let actionsButton = ActionButton("") {}
    private var trackingMenu = false
    private var activeMenu: NSMenu?
    private var menuGeneration: UInt64 = 0
    private var actionStatus: (session: UInt64, message: String)?
    private var pendingMenuAction: (session: UInt64, action: SwitcherAction, target: TargetID)?
    private let statusBanner = StatusBanner(frame: .zero)
    fileprivate let search = NSSearchField()
    private let scroll = NSScrollView()
    private let body = Canvas()
    private var rows: [TargetID: TargetRow] = [:]
    private var desiredBodyViews: [NSView] = []
    private struct VirtualRow {
        let target: Target
        let frame: CGRect
        let address: String?
        let outline: NSColor?
        let radius: CGFloat
        let tile: Bool
    }
    private var virtualRows: [VirtualRow] = []
    private var virtualElements: [TargetID:VirtualTargetElement] = [:]
    private var virtualizing = false
    private var layingOutBody = false
    private var recycledRows: [TargetRow] = []
    private var scrollObserver: NotificationLease?
    private var preparationTask: Task<Void, Never>?
    private var preparationGeneration: UInt64 = 0
    private var pendingPreparation: (snapshot: CatalogueSnapshot, icons: [UUID: NSImage])?
    private var plaques: [TargetID: SwitcherPanel] = [:]
    let desktopSpotlight = DesktopSpotlight()
    private var familyButtons: [String: ActionButton] = [:]
    private var familyIcons: [String: NSImageView] = [:]
    private var familyMinimizedBadges: [String: MinimizedBadge] = [:]
    private var familyLabels: [String: NSTextField] = [:]
    private var familyAddresses: [String: NSTextField] = [:]
    private let emptyStateRefresh = ActionButton(String(localized: "Refresh")) {}
    private var labelPool: [NSTextField] = []
    private var labelCursor = 0
    private var imagePool: [NSImageView] = []
    private var imageCursor = 0
    fileprivate var lastState = SelectionState()
    private var display: NSScreen?
    private var shownMode: DisplayMode?
    private var previouslySearching = false
    private var lastIcons: [UUID:NSImage] = [:]
    private var lastStatus = ""
    var displayBounds: CGRect?
    var sharedBeaconBank = false
    var showsPlaques = true
    var additionalReservedFrames: [CGRect] = [] { didSet {
        if oldValue != additionalReservedFrames { needsFullPresent = true }
    } }
    private var plaqueRows: [TargetID: TargetRow] = [:]
    /// Closed Beacons labels, kept with their row. Creating the window is most of the cost.
    private var plaquePool: [(panel: SwitcherPanel, row: TargetRow)] = []
    var ownsInput = true
    var peerMenuTracking = false
    var onInteraction: (() -> Void)?
    var onAppearance: (() -> Void)?
    var surfaceFrames: [CGRect] { [panel.frame] + plaques.values.filter(\.isVisible).map(\.frame) }
    var settings = SettingsDocument() { didSet {
        if settings != oldValue { needsFullPresent = true; cancelPreparation() }
    } }
    /// Set whenever something present() reads changed outside its arguments.
    private var needsFullPresent = true
    /// Derived once per present() and shared by every row/tile built in that frame.
    private var frameMatches: [Target] = []
    private var frameMatchIDs = Set<TargetID>()
    private var frameMinimizedOwners = Set<UUID>()
    private var frameHighlight: NavigationAction?
    private var relatedKeys = Set<TargetID>()
    /// Shared stand-in for apps without an icon, so a frame never reassigns a fresh image.
    private static let placeholderIcon = NSImage(systemSymbolName: "app", accessibilityDescription: nil)
    /// Also derived once per present(): these SelectionState properties re-filter and re-sort
    /// every target on each read, and the layout reads them several times per frame.
    private var frameDisplayTargets: [Target] = []
    /// Collected while laying out, then handed to the body in one assignment.
    private var frameRules: [(rect: CGRect, color: NSColor)] = []
    /// Where the pointer rested when the keyboard last owned the highlight. Rebuilding or
    /// scrolling rows under a resting pointer raises mouseEntered without the mouse moving,
    /// so hover is ignored until the pointer has actually left this spot.
    private var hoverAnchor: CGPoint?
    /// When hover last asked for the highlight, so the frame it causes is not mistaken for a
    /// keyboard move. A timestamp rather than a flag: a refused request produces no frame.
    private var hoverSent: CFTimeInterval = 0
    var onSurfaces: (([CGRect]) -> Void)?
    private var mouseMonitor: Any?
    private var wheel = WheelGesture()
    private var sessionPlacement = Placement()
    /// Recomputed once per present() call and read by row()/label()/fold();
    /// avoids re-resolving the palette on every row and section label within a frame.
    private var tokens = ThemeTokens.resolve(AppearancePreferences(),dark:false)
    /// Cache for ThemeTokens.resolve keyed by the inputs it depends on; present() is called
    /// far more often than appearance actually changes, so skip re-resolving when it hasn't.
    private var cachedTokensKey: (appearance: AppearancePreferences, dark: Bool)?
    /// Derived from the tokens once per present(): divider rules, and the outline of card rows.
    private var hairline = NSColor.separatorColor, cardLine = NSColor.separatorColor
    /// A transparent window's shadow follows its drawn shape, so it is rebuilt on resize.
    private var shadowSize = CGSize.zero
    private var sessionHeight: CGFloat = 0
    private var rowHeight: CGFloat { (embedded ? 42 : 54) + (settings.appearance.scale.factor-1)*30 }
    private var rowStride: CGFloat { rowHeight + (embedded ? 4 : 6) }
    private var tileHeight: CGFloat { 112 + (settings.appearance.scale.factor-1)*40 }
    private var reelTile: CGSize {
        let base = SwitcherGeometry.reelTile, extra = settings.appearance.scale.factor-1
        if embedded { return CGSize(width: 84+extra*24, height: 104+extra*32) }
        return CGSize(width: base.width+extra*40, height: base.height+extra*50)
    }
    private var captionHeight: CGFloat { (embedded ? 22 : 30) + (settings.appearance.scale.factor-1)*14 }
    private var sectionHeight: CGFloat { 32 * settings.appearance.scale.factor }
    var embedded = false { didSet { if oldValue != embedded { needsFullPresent = true } } }
    var embeddedView: NSView { surface }
    var previewOnly = false { didSet { if oldValue != previewOnly { needsFullPresent = true } } }
    var allowsDesktopSpotlight = true { didSet { if oldValue != allowsDesktopSpotlight { needsFullPresent = true } } }
    private var spotlightNeedsUpdate = false
    var desktopSpotlightReady = true {
        didSet { if oldValue != desktopSpotlightReady { spotlightNeedsUpdate = true } }
    }
    var previewSize: CGSize? { didSet { if oldValue != previewSize { needsFullPresent = true } } }
    /// Icons per row in Reel, as last laid out.
    private(set) var columns: Int?
    var onChoose: ((TargetID, UInt64) -> Void)?
    var onKey: ((SelectionKey, UInt64) -> Void)?
    var onAction: ((SwitcherAction, UInt64) -> Void)?
    var onMenuTracking: ((Bool, UInt64) -> Void)?
    var onMenuReady: ((UInt64) -> Void)?
    var onMenuDisarm: ((UInt64) -> Void)?
    var onMenuAction: ((SwitcherAction, TargetID, UInt64) -> Void)?
    var onInspectActions: (([SwitcherActionItem], @escaping @MainActor @Sendable ([SwitcherActionItem]) -> Void) -> Void)?
    /// Wired by the app delegate to the same catalogue refresh the status-bar menu's
    /// "Refresh Windows" item triggers; nil until then, so the button is a no-op until wired.
    var onRefresh: (() -> Void)?
    override init() {
        super.init()
        panel.contentView = surface
        hint.font = .systemFont(ofSize: 12); hint.textColor = .secondaryLabelColor
        footer.font = .systemFont(ofSize: 11); footer.textColor = .secondaryLabelColor
        caption.lineBreakMode = .byTruncatingMiddle; caption.alignment = .center
        // Each tile already speaks its full title.
        caption.setAccessibilityElement(false)
        hint.lineBreakMode = .byTruncatingTail; footer.lineBreakMode = .byTruncatingTail
        search.placeholderString = String(localized: "Search windows, tabs & apps"); search.delegate = self
        search.sendsSearchStringImmediately = true
        search.setAccessibilityLabel(String(localized: "Search windows or apps")); search.identifier = .init("switcher-search")
        scroll.documentView = body; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.drawsBackground = false
        scroll.contentView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationLease(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
            object: scroll.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.materializeViewport() }
            })
        body.accessibilityContent = { [weak self] in self?.virtualAccessibilityChildren() ?? [] }
        statusBanner.isHidden = true
        for view in [hint, search, scroll, footer, caption, statusBanner, searchButton, backButton, closeButton, helpButton, actionsButton] { content.addSubview(view) }
        searchButton.onPress = { [weak self] in
            guard let self else { return }
            send(lastState.query == nil ? .beginSearch : .escape)
        }
        searchButton.identifier = .init("begin-search")
        backButton.onPress = { [weak self] in self?.send(.backspace) }
        closeButton.onPress = { [weak self] in self?.send(.dismiss) }
        helpButton.onPress = { [weak self] in self?.showKeyboardHelp() }
        actionsButton.onPress = { [weak self] in self?.showActionMenu() }
        for (button, symbol, label, id) in [
            (backButton, "chevron.left", String(localized: "Go back one letter"), "back-prefix"),
            (closeButton, "xmark", String(localized: "Close switcher"), "close-switcher"),
            (helpButton, "questionmark.circle", String(localized: "Keyboard shortcuts"), "switcher-help"),
            (actionsButton, "ellipsis.circle", String(localized: "Window actions"), "switcher-actions")
        ] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.imagePosition = .imageOnly; button.isBordered = false
            button.setAccessibilityLabel(label); button.toolTip = label; button.identifier = .init(id)
        }
        actionsButton.toolTip = String(localized: "Actions for highlighted target (⌘.)")
        panel.onBecomeKey = { [weak self] in self?.onInteraction?() }
        panel.onKey = { [weak self] in _ = self?.localKey($0) }
        panel.onCancel = { [weak self] in if self?.trackingMenu != true { self?.send(.escape) } }
        content.onAppearanceChanged = { [weak self] in DispatchQueue.main.async { self?.refreshAppearance() } }
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(refreshAppearance),name:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil)
    }
    @objc private func refreshAppearance() {
        guard lastState.active else { return }
        needsFullPresent = true
        if let onAppearance { onAppearance() } else { present(lastState,icons:lastIcons,status:lastStatus) }
    }
    private func startMouseMonitor() {
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.leftMouseDown,.rightMouseDown,.otherMouseDown,.scrollWheel]) { [weak self] event in
            MainActor.assumeIsolated { EventRoute(event: self == nil ? event : self!.mouse(event)) }.event
        }
    }
    private func send(_ key: SelectionKey) { guard !peerMenuTracking else { return }; onKey?(key,lastState.session) }
    private func showKeyboardHelp() {
        guard !trackingMenu, !peerMenuTracking else { return }
        let session = lastState.session
        beginMenu(session: session)
        defer { endMenu(session: session) }
        let menu = NSMenu()
        activeMenu = menu
        let searching = lastState.query != nil
        let enter = String(localized: "↵  Select highlighted item")
        var shortcuts = [searching ? String(localized: "Search by app, window or tab title") : String(localized: "Type an item's letters to select it"),
                         (lastState.mode == .reel || lastState.mode == .keyMap) && !searching ? String(localized: "← → ↑ ↓ / Tab  Move selection") : String(localized: "↑ ↓ / Tab  Move selection"), enter,
                         searching ? String(localized: "Esc  Exit search") : String(localized: "Esc  Back / Close"),
                         String(localized: "⌘ Q  Quit highlighted app")]
        if settings.windowActionsEnabled {
            shortcuts.append(String(localized: "⌘ .  Window actions"))
            if settings.activation.modifiers & CGEventFlags.maskCommand.rawValue != 0 {
                shortcuts.append(String(localized: "Displayed letters win over ⌘W, ⌘M, ⌘R and ⌘H"))
            }
            shortcuts += lastState.actionMenuItems.filter { $0.action != .quitApplication }.map { "\($0.action.shortcut.label)  \($0.action.title)" }
        }
        if !searching {
            shortcuts += [String(localized: "/  Search"), String(localized: "⌫  Go back one letter"), String(localized: "⌥  Restore minimized window")]
        }
        for text in shortcuts {
            menu.addItem(withTitle: text, action: nil, keyEquivalent: "")
        }
        onMenuReady?(session)
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: helpButton.bounds.maxY), in: helpButton)
    }
    private func beginMenu(session: UInt64) {
        trackingMenu = true; menuGeneration &+= 1
        onMenuTracking?(true, session)
        desktopSpotlight.dismiss()
    }
    private func endMenu(session: UInt64) {
        activeMenu = nil; trackingMenu = false
        onMenuTracking?(false, session)
        // NSMenu restores the existing responder. Re-selecting the search control here
        // would select all of its text and discard the user's insertion/marked-text state.
    }
    func showActionMenu(for state: SelectionState? = nil) {
        let frozen = state ?? lastState
        guard !embedded, !trackingMenu, !peerMenuTracking, frozen.active, settings.windowActionsEnabled else { return }
        beginMenu(session: frozen.session)
        let generation = menuGeneration
        let title = frozen.highlightedTarget.map { $0.id.window == nil ? $0.app : "\($0.app) · \($0.title)" } ?? "Highlighted target"
        let items = frozen.actionMenuItems
        let complete: @MainActor @Sendable ([SwitcherActionItem]) -> Void = { [weak self] checked in
            guard let self, generation == menuGeneration else { return }
            guard lastState.active, lastState.session == frozen.session else { endMenu(session: frozen.session); return }
            let menu = makeActionMenu(checked, title: title, session: frozen.session)
            activeMenu = menu
            onMenuReady?(frozen.session)
            menu.popUp(positioning: nil, at: CGPoint(x: 0, y: actionsButton.bounds.maxY), in: actionsButton)
            endMenu(session: frozen.session)
        }
        if previewOnly || onInspectActions == nil {
            complete(items.map { entry in
                var entry = entry
                if entry.disabledReason == nil { entry.disabledReason = "Preview does not control real windows" }
                return entry
            })
        } else { onInspectActions?(items, complete) }
    }
    /// Builds a native menu with immutable action/target pairs. Kept separate from
    /// tracking so the exact commands can be verified without acting on desktop windows.
    func makeActionMenu(_ checked: [SwitcherActionItem], title: String, session: UInt64) -> NSMenu {
        let menu = NSMenu(title: "Window actions"); menu.autoenablesItems = false
        let heading = menu.addItem(withTitle: String(title.prefix(90)), action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(.separator())
        for entry in checked {
            let label = entry.action.title + (entry.disabledReason.map { " — \($0)" } ?? "")
            let item = NSMenuItem(title: label, action: nil, keyEquivalent: entry.action.shortcut.keyEquivalent)
            item.keyEquivalentModifierMask = entry.action.shortcut.modifiers
            item.identifier = .init("action-\(entry.action.rawValue)")
            item.toolTip = entry.disabledReason ?? "\(entry.action.title): \(title)"
            item.isEnabled = entry.target != nil && entry.disabledReason == nil
            if let id = entry.target, item.isEnabled {
                let command = SwitcherMenuCommand { [weak self] in
                    guard let self, !previewOnly else { return }
                    pendingMenuAction = (session, entry.action, id)
                    onMenuAction?(entry.action, id, session)
                }
                item.target = command; item.action = #selector(SwitcherMenuCommand.invokeAction(_:)); item.representedObject = command
            }
            menu.addItem(item)
        }
        return menu
    }
    func performMenuShortcut(_ action: SwitcherAction, session: UInt64) {
        guard trackingMenu, lastState.active, lastState.session == session else { return }
        activeMenu?.performWindowActionShortcut(action)
    }
    private func hover(_ action: NavigationAction, session: UInt64) {
        guard !trackingMenu, !peerMenuTracking, lastState.active, lastState.session == session, settings.mouse != .off, frameHighlight != action else { return }
        if let anchor = hoverAnchor {
            let pointer = NSEvent.mouseLocation
            guard hypot(pointer.x-anchor.x, pointer.y-anchor.y) > 4 else { return }
            hoverAnchor = nil
        }
        hoverSent = CACurrentMediaTime(); send(.highlight(action))
    }
    private func mouse(_ event: NSEvent) -> NSEvent? {
        if trackingMenu || peerMenuTracking { return event }
        if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type),
           event.window === panel || plaques.values.contains(where: { $0 === event.window }) {
            onInteraction?()
        }
        if event.type == .leftMouseDown, event.window === panel {
            let point = content.convert(event.locationInWindow, from: nil)
            if (!actionsButton.isHidden && actionsButton.frame.contains(point)) || helpButton.frame.contains(point) {
                // NSButton invokes on mouse-up. Protect a release while the button is held.
                onMenuDisarm?(lastState.session)
            }
        }
        // Observe gesture boundaries even when the pointer is outside our body.
        if event.type == .scrollWheel, event.phase.contains(.began) || event.phase.contains(.mayBegin) || event.phase.contains(.ended) || event.phase.contains(.cancelled) { wheel.reset() }
        guard !previewOnly || embedded, lastState.active, event.window === panel || (embedded && event.window === content.window) || plaques.values.contains(where: { $0 === event.window }) else { return event }
        // Native panels can handle Escape before their responder's keyDown.
        // Route direct commands once, before AppKit's default cancel handling.
        // Embedded settings previews leave all keyboard input to their controls.
        if event.type == .keyDown {
            return !embedded && localKey(event) ? nil : event
        }
        let point = content.convert(event.locationInWindow,from:nil)
        let inBody = scroll.frame.contains(point)
        let inPlaque = plaques.values.contains { $0 === event.window }
        guard inBody || inPlaque else { return event }
        if settings.mouse == .off { return nil }
        guard event.type == .scrollWheel, settings.mouse == .clickAndWheel, inBody, !inPlaque else { return event }
        let region = lastState.mode == .fold && point.x < scroll.frame.minX + min(240,body.frame.width*0.36) ? "family" : "targets"
        // Reel runs sideways, so a sideways swipe moves along it as well as a vertical one.
        let sideways = lastState.mode == .reel && abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        let along = sideways ? event.scrollingDeltaX : event.scrollingDeltaY, across = sideways ? event.scrollingDeltaY : event.scrollingDeltaX
        let phase: WheelPhase = event.phase.contains(.began) ? .began : event.phase.contains(.mayBegin) ? .mayBegin : event.phase.contains(.ended) ? .ended : event.phase.contains(.cancelled) ? .cancelled : event.phase.isEmpty ? .unphased : .changed
        if let movement = wheel.navigate(region:region,phase:phase,delta:-along,precise:event.hasPreciseScrollingDeltas,momentum:!event.momentumPhase.isEmpty,horizontal:across) {
            let (region,steps) = movement
            let navigable = Set(lastState.navigationItems.map(\.action))
            var actions = body.subviews.compactMap { $0 as? SessionButton }.filter { button in
                guard button.isEnabled,let action = button.navigationAction else { return false }
                if lastState.mode == .fold {
                    let isFamily = button.accessibilityIdentifier().hasPrefix("family-")
                    return isFamily == (region == "family") && (lastState.query == nil || navigable.contains(action))
                }
                return navigable.contains(action)
            }.compactMap(\.navigationAction)
            if virtualizing && region != "family" {
                actions = lastState.navigationItems.map(\.action)
                if lastState.mode == .fold { actions = virtualRows.filter { $0.target.available }.map { .target($0.target.id) } }
            }
            if !actions.isEmpty {
                let index = actions.firstIndex(where: { $0 == frameHighlight }) ?? (steps > 0 ? -1 : actions.count)
                send(.highlight(actions[max(0,min(actions.count-1,index+steps))]))
            }
        }
        return nil
    }
    private static func makePanel(_ title: String, id: String) -> SwitcherPanel {
        let panel = SwitcherPanel(contentRect: NSRect(x: 0, y: 0, width: 390, height: 650),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = title; panel.identifier = .init(id); panel.level = .floating
        // Without .fullScreenAuxiliary the panel cannot appear over another app's full-screen Space.
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false
        // The canvas paints an opaque rounded surface; the window itself is clear so its corners
        // (and the shadow AppKit derives from the drawn shape) follow that radius.
        panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = true
        panel.animationBehavior = .none
        return panel
    }
    private func retirePlaque(_ id: TargetID) {
        guard let panel = plaques.removeValue(forKey: id) else { return }
        panel.close(); panel.onKey = nil
        guard let row = plaqueRows.removeValue(forKey: id), plaquePool.count < 24 else { return }
        plaquePool.append((panel, row))
    }
    private func pooledPlaque(for id: TargetID) -> SwitcherPanel? {
        guard let reused = plaquePool.popLast() else { return nil }
        plaqueRows[id] = reused.row; return reused.panel
    }
    @discardableResult private func localKey(_ event: NSEvent) -> Bool {
        let shortcutAction = WindowActionShortcut.action(code: event.keyCode,
            flags: CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)), activation: CGEventFlags(rawValue: settings.activation.modifiers))
        if trackingMenu, let shortcutAction {
            if !event.isARepeat { performMenuShortcut(shortcutAction, session: lastState.session) }
            return true
        }
        guard !trackingMenu, !peerMenuTracking else { return false }
        if settings.windowActionsEnabled, InputRouter.isActionMenuShortcut(code: event.keyCode,
            flags: CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)), activation: CGEventFlags(rawValue: settings.activation.modifiers)) {
            if !event.isARepeat { showActionMenu() }; return true
        }
        let typed = settings.selection.interpretation == .physical ? InputRouter.letters[event.keyCode] : event.charactersIgnoringModifiers?.lowercased()
        if let shortcutAction, shortcutAction != .quitApplication, let typed, InputRouter.labelWins(typed, in: lastState,
            flags: CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)), activation: CGEventFlags(rawValue: settings.activation.modifiers)) {
            if !event.isARepeat { send(.letter(typed)) }; return true
        }
        if let shortcutAction, shortcutAction == .quitApplication || settings.windowActionsEnabled {
            if !event.isARepeat, !previewOnly { onAction?(shortcutAction, lastState.session) }
            return true
        }
        guard lastState.query == nil else { return false }
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let key: SelectionKey?
        switch event.keyCode {
        case 53: key = .escape
        case 51: key = .backspace
        case 48: key = event.modifierFlags.contains(.shift) ? .previous : .next
        case 125: key = .vertical(event.modifierFlags.contains(.shift) ? -1 : 1)
        case 126: key = .vertical(-1)
        case 123: key = .lateral(-1)
        case 124: key = .lateral(1)
        case 36, 76: key = .enter
        case 44: key = .beginSearch
        default: key = typed.map { .letter($0) }
        }
        // A stray key is swallowed, as in the router, rather than beeping; function keys pass.
        guard let key else { return !InputRouter.functionKeys.contains(event.keyCode) }
        if !event.isARepeat { send(key) }; return true
    }
    func controlTextDidBeginEditing(_ obj: Notification) { onInteraction?() }
    func controlTextDidChange(_ obj: Notification) {
        guard ownsInput, lastState.active else { return }
        send(.query(search.stringValue))
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !trackingMenu, !peerMenuTracking else { return false }
        // AppKit resolves marked text before these commands; search uses the native field editor.
        guard !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): send(.enter)
        case #selector(NSResponder.cancelOperation(_:)): send(.escape)
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)): send(.next)
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)): send(.previous)
        default: return false
        }
        return true
    }
    /// Warms reusable row content without opening a session, fixing placement, ordering a
    /// window, installing input monitors, or announcing anything to accessibility clients.
    /// Each batch yields to input. Catalogue changes replace the pending snapshot without
    /// restarting the delay or interrupting progress; presentation/settings changes cancel it.
    @discardableResult func prepare(_ snapshot: CatalogueSnapshot, icons: [UUID: NSImage]) -> Task<Void, Never>? {
        guard !embedded, !lastState.active else { return nil }
        pendingPreparation = (snapshot, icons)
        if let preparationTask { return preparationTask }
        let generation = preparationGeneration
        let appearance = settings.appearance
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(40))
            guard let self, !Task.isCancelled, generation == preparationGeneration, !lastState.active else { return }
            let native = appearance.source == .system ? content.effectiveAppearance : NSAppearance(named: appearance.source == .dark ? .darkAqua : .aqua)!
            let palette = ThemeTokens.resolve(appearance, dark: native.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
            // Instantiate native glass while hidden. The opening rechecks the resolved
            // style, including any intervening system contrast/transparency changes.
            surface.configure(tokens: palette, embedded: false, cornerRadius: 20)
            while let pending = pendingPreparation {
                guard !Task.isCancelled, generation == preparationGeneration, !lastState.active else { return }
                pendingPreparation = nil
                var state = SelectionState(); state.configure(mode: settings.mode)
                state.open(snapshot: pending.snapshot, ordering: settings.traversalOrder, memory: nil)
                // Bound retained preparation for large tab catalogues. Finish this bounded
                // pass before consuming newer metadata so frequently changing titles cannot
                // starve rows at the end of the catalogue.
                let targets = Array(state.displayTargets.prefix(128))
                let live = Set(state.targets.map(\.id))
                rows = rows.filter { live.contains($0.key) }
                var index = 0
                while index < targets.count {
                    guard !Task.isCancelled, generation == preparationGeneration, !lastState.active else { return }
                    let started = CACurrentMediaTime()
                    repeat {
                        let target = targets[index]
                        let row = rows[target.id] ?? recycledRows.popLast() ?? TargetRow()
                        rows[target.id] = row
                        row.style = appearance; row.compact = false
                        row.grouped = state.mode == .canopy || state.mode == .fold; row.poster = state.mode == .reel
                        row.keyMap = state.mode == .keyMap
                        // Never change the layout of an attached, retained row while hidden.
                        if row.superview == nil { row.frame = CGRect(origin: .zero, size: row.poster ? reelTile : CGSize(width: 260, height: rowHeight)) }
                        row.prepare(target, image: pending.icons[target.id.process], tokens: palette)
                        row.layoutSubtreeIfNeeded()
                        index += 1
                    } while index < targets.count && CACurrentMediaTime()-started < 0.002
                    if index < targets.count { try? await Task.sleep(for: .milliseconds(1)) }
                }
                if pendingPreparation != nil { try? await Task.sleep(for: .milliseconds(1)) }
            }
            if generation == preparationGeneration { preparationTask = nil }
        }
        preparationTask = task
        return task
    }
    private func cancelPreparation() {
        preparationGeneration &+= 1
        preparationTask?.cancel(); preparationTask = nil
        pendingPreparation = nil
    }
    private func attachToBody(_ view: NSView) {
        desiredBodyViews.append(view)
        if view.superview !== body { body.addSubview(view) }
    }
    private func reconcileBodyViews() {
        let desired = virtualizing ? desiredBodyViews + body.subviews.filter { $0 is TargetRow } : desiredBodyViews
        let wanted = Set(desired.map(ObjectIdentifier.init))
        for view in body.subviews where !wanted.contains(ObjectIdentifier(view)) { view.removeFromSuperview() }
        // Subview order is also the mouse-wheel navigation order. Only touch it when
        // identities/order really changed, retaining AppKit tracking and layout state.
        if body.subviews.map(ObjectIdentifier.init) != desired.map(ObjectIdentifier.init) {
            body.subviews = desired
        }
        desiredBodyViews.removeAll(keepingCapacity: true)
    }
    func present(_ state: SelectionState, icons: [UUID: NSImage], status: String) {
        guard state.active else { dismiss(); return }
        let status = actionStatus?.session == state.session ? actionStatus!.message : status
        cancelPreparation()
        Trace.log.info("perf: present entry t=\(CACurrentMediaTime(), privacy: .public) mode=\(state.mode.rawValue, privacy: .public)")
        let previousStatus = lastStatus, previousMode = shownMode
        let opening = shownMode != state.mode || lastState.session != state.session || (!previewOnly && !panel.isVisible)
        let canReuse = !opening && !needsFullPresent && !embedded && status == lastStatus && icons == lastIcons
        let sameLists = canReuse && state.sharesPresentationLists(with: lastState)
        // A preview finishing changes the desktop overlay independently of the rows.
        if canReuse && state.rendersSame(as: lastState) {
            if spotlightNeedsUpdate { updateSpotlight(state) }
            lastState = state; return
        }
        lastIcons = icons; lastStatus = status
        if opening {
            if shownMode != nil { dismiss() }
            shownMode = state.mode
            sessionPlacement = settings.placement(for:state.mode)
            let focused = state.snapshot.windows.first { $0.id == state.focusHistory.current }.flatMap { cocoaBounds($0.bounds) }
            let mouse = NSEvent.mouseLocation
            let pointer = NSScreen.screens.first { NSMouseInRect(mouse,$0.frame,false) } ?? NSScreen.screens.first { $0.frame.insetBy(dx:-1,dy:-1).contains(mouse) }
            let focusDisplay = focused.flatMap { rect in NSScreen.screens.max { a,b in a.frame.intersection(rect).width*a.frame.intersection(rect).height < b.frame.intersection(rect).width*b.frame.intersection(rect).height } }
            display = switch sessionPlacement.display { case .focused: focusDisplay ?? NSScreen.main; case .pointer: pointer ?? NSScreen.main; case .main: NSScreen.screens.first }
            display = display ?? NSScreen.screens.first
        }
        startMouseMonitor()
        let cursorMoved = opening || lastState.cursor != state.cursor || lastState.prefix != state.prefix || lastState.query != state.query
        if cursorMoved || lastState.pointerFocus != state.pointerFocus {
            if opening || CACurrentMediaTime()-hoverSent > 0.25 { hoverAnchor = NSEvent.mouseLocation }
        }
        if opening || lastState.prefix != state.prefix || lastState.query != state.query { wheel.reset() }
        lastState = state
        // Fold only needs a new child pane when navigation leaves the displayed family.
        if sameLists && (state.mode != .fold || movingWithinFoldFamily(to: state.highlightedAction)) {
            moveHighlight(to: state.highlightedAction)
            updateSpotlight(state)
            return
        }
        frameMatches = state.displayMatches; frameMatchIDs = Set(frameMatches.map(\.id)); frameHighlight = state.highlightedAction
        frameDisplayTargets = state.displayTargets
        relatedKeys = relatedWindowKeys()
        frameMinimizedOwners = Set(state.snapshot.windows.filter { $0.minimized && $0.available && $0.isRunning }.map(\.groupOwner))
        let appearance = settings.appearance.source
        let nativeAppearance: NSAppearance? = appearance == .system ? nil : NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        if panel.appearance?.name != nativeAppearance?.name { panel.appearance = nativeAppearance }
        if surface.appearance?.name != nativeAppearance?.name { surface.appearance = nativeAppearance }
        if content.appearance?.name != nativeAppearance?.name { content.appearance = nativeAppearance }
        let dark = (nativeAppearance ?? content.effectiveAppearance).bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        if let cached = cachedTokensKey, cached.appearance == settings.appearance, cached.dark == dark {
            // Appearance hasn't changed since the last present(); reuse the resolved palette.
        } else {
            tokens = ThemeTokens.resolve(settings.appearance,dark:dark)
            cachedTokensKey = (settings.appearance, dark)
        }
        let material = surface.configure(tokens: tokens, embedded: embedded, cornerRadius: embedded ? 9 : 20)
        content.fill = NSColor(tokens.surface).withAlphaComponent(material == .solid ? 1 : material == .frosted ? 0.28 : 0.08)
        body.fill = .clear
        // Borders and rules are the text colour mixed into the surface rather than a system
        // separator, so they stay in family with every theme and both appearances.
        let strong = settings.appearance.strongOutlines || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        updateSpotlight(state)
        // On glass/frosted surfaces a fully opaque rule reads as a hard seam cut through the
        // blur. Mixing further towards the text colour but drawing it back at partial alpha
        // keeps the line legible while letting it sit on the material like a real hairline.
        let glassSurface = material != .solid
        let lineAlpha: CGFloat = glassSurface ? (strong ? 0.85 : 0.55) : 1
        hairline = NSColor(tokens.surface.mixed(with:tokens.text,amount:strong ? 0.5 : (glassSurface ? 0.22 : 0.1))).withAlphaComponent(lineAlpha)
        cardLine = NSColor(tokens.surface.mixed(with:tokens.text,amount:strong ? 0.6 : (glassSurface ? 0.3 : 0.14))).withAlphaComponent(lineAlpha)
        // Settings clips its embedded preview itself; only a real panel owns its corners.
        content.cornerRadius = embedded ? 0 : 20
        content.outline = NSColor(tokens.surface.mixed(with:tokens.text,amount:strong ? 0.6 : (glassSurface ? 0.32 : 0.22))).withAlphaComponent(lineAlpha); content.outlineWidth = strong ? 2 : 1
        // Mirrors TargetRow.bind's contrast handling: fall back from the secondary token
        // to the full-strength text token when the system asks for increased contrast.
        let secondaryText = NSColor(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? tokens.text : tokens.secondary)
        hint.textColor = secondaryText; footer.textColor = secondaryText
        var safe = displayBounds ?? display?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1000, height: 700)
        if let previewSize { safe.size.width = min(safe.width, previewSize.width); safe.size.height = min(safe.height, previewSize.height) }
        let searchMode = state.query != nil
        let mode = state.mode
        let targetName = "windows, tabs & apps"
        let searchLabel = String(localized: "Search \(targetName)")
        if search.placeholderString != searchLabel { search.placeholderString = searchLabel }
        if search.accessibilityLabel() != searchLabel { search.setAccessibilityLabel(searchLabel) }
        // Search filters inside the mode's own layout, so the panel keeps that mode's size too.
        var geometry = SwitcherGeometry.size(mode:mode,count:frameDisplayTargets.count,rowStride:rowStride,
                                             keyMap:mode == .keyMap ? state.keyMap : nil)
        if mode != .shore && mode != .keyMap { geometry.height = max(180, geometry.height-100) }
        if mode == .shore {
            // Size the narrow index to its actual chrome. Keep its full-session row
            // allowance while filtering so the panel does not jump with every letter.
            let rowsHeight: CGFloat = frameDisplayTargets.isEmpty ? 66 : CGFloat(min(12, frameDisplayTargets.count))*rowStride
            let searchHeight: CGFloat = searchMode ? 36 : 0
            let warningHeight: CGFloat = status.isEmpty ? 0 : 44
            geometry.height = rowsHeight + 64 + searchHeight + warningHeight
        }
        if mode == .canopy {
            // Canopy hugs its content: enough columns for every app group, widened up
            // to whatever the screen allows, but never narrower than fold's layout.
            // Sized off the full target set (not the prefix-filtered matches) so typing
            // a letter dims non-matching tiles in place instead of reflowing the grid.
            let columns = max(1, canopyOrder(frameDisplayTargets).count)
            let columnWidth: CGFloat = 260, gap: CGFloat = 12, margins: CGFloat = 36
            let gutter = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
            let natural = CGFloat(columns)*columnWidth + CGFloat(columns-1)*gap + margins + gutter
            geometry.width = max(SwitcherGeometry.size(mode:.fold,count:0).width, natural)
        }
        if mode == .keyMap {
            // The opening snapshot fixes the hand span through filtering and live updates.
            geometry.width += (settings.appearance.scale.factor-1)*200
            geometry.height = 52 + 46 + captionHeight + CGFloat(max(1, state.keyMap.keyboardRows)) * (tileHeight + 10)
        }
        if mode == .reel {
            // Sized off every target, so filtering or typing a letter never resizes the strip.
            let columns = CGFloat(SwitcherGeometry.reelColumns(count: frameDisplayTargets.count))
            let gutter = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
            geometry.width = columns*(reelTile.width+SwitcherGeometry.reelGap)-SwitcherGeometry.reelGap+36+gutter*2
        }
        let desiredWidth: CGFloat = min(safe.width,geometry.width)
        let defaultHeight = geometry.height
        let desiredHeight = embedded ? safe.height : min(safe.height, defaultHeight)
        let size = CGSize(width:desiredWidth,height:desiredHeight)
        let frame = embedded ? CGRect(origin:.zero,size:size) : sessionPlacement.frame(size:size,visible:safe)
        let width = frame.width, height = frame.height
        // Measure with the proposed viewport, then resize the panel only once
        // the body has determined its final height.
        layingOutBody = true
        // Key map reserves its header so searching never pushes keys down.
        let typingAddress = !searchMode && !state.prefix.isEmpty
        let mapHint = mode == .keyMap && !searchMode && !typingAddress
        hint.isHidden = !typingAddress && !mapHint
        hint.frame = CGRect(x: mapHint ? 22 : 48, y: 15, width: width-66, height: 22)
        hint.font = .systemFont(ofSize: 12, weight: .semibold)
        hint.textColor = mapHint ? secondaryText : NSColor(tokens.selection)
        hint.stringValue = mapHint ? String(localized: "Press a letter to switch") : typingAddress ? String(localized: "\(state.prefix.uppercased()) · Next letter") : ""
        if mapHint, !embedded, let prefix = state.keyMap.overflowPrefix {
            hint.stringValue = String(localized: "Press a letter to switch · \(prefix.uppercased()) starts the shortcuts below the keyboard")
        }
        backButton.isHidden = !typingAddress
        backButton.frame = CGRect(x: 14, y: 12, width: 28, height: 28)
        search.isHidden = !searchMode
        search.frame = CGRect(x: 18, y: 14, width: width-36, height: 28)
        if searchMode, search.stringValue != state.query,
           opening || (search.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            search.stringValue = state.query ?? ""
        }
        let hasCaption = mode == .reel || mode == .keyMap
        var top: CGFloat = searchMode || typingAddress || mapHint || (mode == .reel && !embedded) ? 52 : embedded ? 10 : 18
        let footerHeight: CGFloat = embedded ? 10 : 46
        let bottomMargin: CGFloat = footerHeight + (hasCaption ? captionHeight : 0)
        let bannerText = status
        statusBanner.isHidden = bannerText.isEmpty
        if !bannerText.isEmpty {
            statusBanner.update(bannerText, tokens: tokens)
            statusBanner.frame = CGRect(x: embedded ? 10 : 18, y: top, width: width-(embedded ? 20 : 36), height: 38)
            top += 44
        }
        scroll.frame = CGRect(x: embedded ? 10 : 18, y: top, width: width-(embedded ? 20 : 36), height: max(40,height-top-bottomMargin))
        footer.font = .systemFont(ofSize: 11)
        footer.maximumNumberOfLines = 1
        footer.stringValue = mode == .reel ? (searchMode ? String(localized: "Tab Choose · ↵ Select") : String(localized: "← → Choose · ↵ Select")) : String(localized: "↑ ↓ Choose · ↵ Select")
        if mode == .keyMap && !searchMode { footer.stringValue = String(localized: "← ↑ ↓ → Navigate · Tab Cycle · ↵ Select") }
        caption.isHidden = !hasCaption
        if hasCaption {
            caption.font = .systemFont(ofSize: (embedded ? 11 : 13)*settings.appearance.scale.factor, weight: .medium)
            caption.textColor = NSColor(tokens.text)
            updateCaption()
        }
        let footerTip = searchMode ? String(localized: "Use the arrows or Tab to move the highlight, then Return to select.") : String(localized: "Type an item's letters to select it immediately. Use the arrows or Tab to move the highlight.")
        if footer.toolTip != footerTip { footer.toolTip = footerTip }
        func placeControls(at height: CGFloat) {
            caption.frame = CGRect(x: 18, y: height-footerHeight-captionHeight+4, width: max(0,width-36), height: captionHeight-8)
            for view in [footer, searchButton, helpButton, closeButton] { view.isHidden = embedded }
            footer.frame = CGRect(x: 110, y: height-32, width: max(0,width-230), height: 18)
            // Compact previews already provide controls in Settings, outside the renderer.
            footer.isHidden = embedded || width < 390
            let searchTitle = searchMode ? String(localized: "Done") : String(localized: "Search  /")
            let searchTip = searchMode ? String(localized: "Exit search (Esc)") : String(localized: "Search windows, tabs and apps (/)")
            if searchButton.title != searchTitle { searchButton.title = searchTitle }
            if searchButton.toolTip != searchTip { searchButton.toolTip = searchTip }
            searchButton.frame = CGRect(x: 14, y: height-37, width: 86, height: 26)
            helpButton.frame = CGRect(x: width-74, y: height-37, width: 28, height: 26)
            actionsButton.isHidden = embedded || !settings.windowActionsEnabled
            actionsButton.frame = CGRect(x: width-108, y: height-37, width: 28, height: 26)
            closeButton.frame = CGRect(x: width-40, y: height-37, width: 28, height: 26)
            for button in [backButton, helpButton, closeButton, actionsButton] { button.contentTintColor = secondaryText }
        }
        // Even a medium-sized desktop can fill several screens. Only attach
        // rows in and around the viewport once the list exceeds a typical grid.
        virtualizing = !embedded && frameDisplayTargets.count > 48
        virtualRows.removeAll(keepingCapacity: true)
        desiredBodyViews.removeAll(keepingCapacity: true)
        frameRules.removeAll(keepingCapacity: true)
        labelCursor = 0; imageCursor = 0
        let liveIDs = Set(state.targets.map(\.id))
        rows = rows.filter { liveIDs.contains($0.key) }
        scroll.tile()
        // Reserve the native scroller gutter before drawing; AppKit may switch
        // from overlay to legacy scrollers after the first window layout.
        let gutter = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        let bodyWidth = max(100, min(scroll.contentView.bounds.width, scroll.frame.width-gutter))
        var bodyHeight: CGFloat = 0
        var wantedPlaques = Set<TargetID>()
        // Filtering narrows what each mode shows; it never swaps the mode for a plain list.
        let shown = searchMode ? frameMatches : frameDisplayTargets
        if mode != .keyMap || (searchMode && frameMatches.isEmpty) { body.keyGuides = [] }
        if !(searchMode && frameMatches.isEmpty) {
            switch mode {
            case .shore: bodyHeight = list(frameMatches, width: bodyWidth, state: state, icons: icons)
            case .keyMap: bodyHeight = keyMap(width: bodyWidth, state: state, icons: icons)
            case .canopy: bodyHeight = canopy(state, width: bodyWidth, icons: icons)
            case .fold: bodyHeight = fold(state, width: bodyWidth, icons: icons, reuseSpine: sameLists)
            case .reel: bodyHeight = reel(shown, width: bodyWidth, state: state, icons: icons)
            case .beacons:
                let beaconsStart = CACurrentMediaTime()
                // The shared target pool also contains browser tabs and application
                // launchers. They have no desktop rectangle; label their bank sections
                // by what they are instead of reporting a failed window position.
                let tabIDs = Set(state.snapshot.tabs.map(\.id)), appIDs = Set(state.snapshot.apps.map(\.id))
                let windows = shown.filter { !tabIDs.contains($0.id) && !appIDs.contains($0.id) }
                let tabs = shown.filter { tabIDs.contains($0.id) }.map(\.id)
                let apps = shown.filter { appIDs.contains($0.id) }.map(\.id)
                let frames = Dictionary(uniqueKeysWithValues: windows.compactMap { t in cocoaBounds(t.bounds).map { (t.id, $0) } })
                var plan = BeaconPlan.make(targets: windows, frames: frames, screens: showsPlaques ? NSScreen.screens.map(\.visibleFrame) : [], reserved: frame.insetBy(dx: -8, dy: -8),plaqueHeight:rowHeight)
                let columns = max(1, Int(bodyWidth/300))
                func bankGroups(_ plan: BeaconPlan) -> [(String, [TargetID])] {
                    // Geometry reasons belong in diagnostics, not the user's destination list.
                    let bankIDs = sharedBeaconBank ? Set(windows.map(\.id)) : Set(plan.bank.map(\.id))
                    if state.ordering != .stable || state.hasSearchTerms {
                        // Preserve the shared traversal order across windows, tabs and app
                        // rows. Spatial plaques keep their positions; the bank is the same
                        // ordered sequence with those plaque targets omitted.
                        let ids = shown.filter { bankIDs.contains($0.id) || tabIDs.contains($0.id) || appIDs.contains($0.id) }.map(\.id)
                        return ids.isEmpty ? [] : [(String(localized: "Targets"), ids)]
                    }
                    return [
                        (String(localized: "Windows"), windows.filter { bankIDs.contains($0.id) }.map(\.id)),
                        (String(localized: "Browser tabs"), tabs),
                        (String(localized: "Apps"), apps),
                    ].filter { !$0.1.isEmpty }
                }
                func bankHeight(_ groups: [(String, [TargetID])]) -> CGFloat {
                    groups.isEmpty ? 65 : groups.reduce(CGFloat.zero) { total, group in
                        total + sectionHeight + CGFloat((group.1.count+columns-1)/columns)*rowStride + 10
                    }
                }
                if !embedded {
                    // The bank may grow after its sections are laid out. Remove plaques
                    // covered by that final footprint, then include those rows in the next
                    // size calculation. Every pass removes at least one plaque (at most
                    // 24 total); surviving plaques keep their original window positions.
                    while true {
                        let bankSize = CGSize(width: width, height: min(safe.height, max(height, bankHeight(bankGroups(plan))+top+bottomMargin)))
                        let bankFrame = sessionPlacement.frame(size: bankSize, visible: safe).insetBy(dx: -8, dy: -8)
                        let covered = windows.filter { target in plan.plaques[target.id].map { plaque in plaque.intersects(bankFrame) || additionalReservedFrames.contains { $0.insetBy(dx: -8, dy: -8).intersects(plaque) } } ?? false }
                        guard !covered.isEmpty else { break }
                        for target in covered {
                            plan.plaques.removeValue(forKey: target.id)
                            plan.bank.append(BankEntry(id: target.id, reason: .colliding))
                        }
                    }
                }
                Trace.log.info("perf: beacon plan \(shown.count, privacy: .public) targets, \(plan.plaques.count, privacy: .public) plaques, elapsed=\(CACurrentMediaTime()-beaconsStart, privacy: .public)")
                for target in windows {
                    guard let plaqueFrame = plan.plaques[target.id] else { continue }
                    wantedPlaques.insert(target.id)
                    let isNewPlaque = plaques[target.id] == nil
                    let plaque = plaques[target.id] ?? pooledPlaque(for: target.id) ?? Self.makePanel("", id: "")
                    if isNewPlaque { plaque.title = String(localized: "Tabnax · \(target.app)"); plaque.identifier = .init("beacon-\(target.address)") }
                    plaques[target.id] = plaque; plaque.onKey = { [weak self] in _ = self?.localKey($0) }
                    // The row is the plaque's whole surface, so it carries the plaque's radius and
                    // outline; the clear wrapper only hosts it inside the transparent window.
                    let row = row(target, state: state, icons: icons, outline: content.outline, radius: 9, plaque: true)
                    let plaqueSurface = (plaque.contentView as? ThemeSurfaceView) ?? ThemeSurfaceView(contents: Canvas())
                    let wrapper = plaqueSurface.contents as! Canvas
                    if row.superview !== wrapper { wrapper.addSubview(row) }
                    row.frame = CGRect(origin: .zero, size: plaqueFrame.size)
                    plaqueSurface.frame = CGRect(origin: .zero, size: plaqueFrame.size)
                    if plaqueSurface.appearance?.name != nativeAppearance?.name { plaqueSurface.appearance = nativeAppearance }
                    let plaqueMaterial = plaqueSurface.configure(tokens: tokens, embedded: false, cornerRadius: 12)
                    wrapper.fill = NSColor(tokens.surface).withAlphaComponent(plaqueMaterial == .solid ? 1 : 0.12)
                    if plaque.appearance?.name != nativeAppearance?.name { plaque.appearance = nativeAppearance }
                    if plaque.contentView !== plaqueSurface { plaque.contentView = plaqueSurface }
                    plaque.setFrame(plaqueFrame, display: false)
                    let orderStart = CACurrentMediaTime()
                    // Ordering is a WindowServer round trip; a plaque already on screen keeps its place.
                    if !previewOnly && !plaque.isVisible { plaque.orderFront(nil) }
                    Trace.log.info("perf: plaque \(target.app, privacy: .public) new=\(isNewPlaque, privacy: .public) orderFront elapsed=\(CACurrentMediaTime()-orderStart, privacy: .public)")
                }
                Trace.log.info("perf: beacons loop done t=\(CACurrentMediaTime(), privacy: .public)")
                let groups = bankGroups(plan)
                if groups.isEmpty {
                    label(String(localized: "Choose a letter beside a window."), x: 0, y: 30, width: bodyWidth); bodyHeight = 65
                } else {
                    var y: CGFloat = 0
                    for (text, ids) in groups {
                        let idSet = Set(ids)
                        label("\(text) · \(ids.count)", x: 0, y: y, width: bodyWidth, section: true)
                        y = grid(shown.filter { idSet.contains($0.id) }, width: bodyWidth, y: y+sectionHeight, columns: columns, state: state, icons: icons, outline: cardLine) + 10
                    }
                    bodyHeight = y
                }
            }
        }
        for id in plaques.keys where !wantedPlaques.contains(id) { retirePlaque(id) }
        if frameDisplayTargets.isEmpty || (searchMode && frameMatches.isEmpty) {
            if searchMode {
                label(String(localized: "No matching \(targetName)."), x: 0, y: 0, width: bodyWidth); bodyHeight = 48
            } else {
                label(String(localized: "No windows or apps available."), x: 0, y: 0, width: bodyWidth)
                emptyStateRefresh.onPress = { [weak self] in self?.onRefresh?() }
                emptyStateRefresh.frame = CGRect(x: 0, y: 26, width: 90, height: 24)
                emptyStateRefresh.setAccessibilityLabel(String(localized: "Refresh windows"))
                attachToBody(emptyStateRefresh); bodyHeight = 66
            }
        }
        reconcileBodyViews()
        body.rules = frameRules
        // Fit the initial content, then retain that height while searching or moving
        // between Fold families. Fewer results should not move the panel under the pointer.
        let requiredHeight = min(safe.height, max(140, sessionHeight, bodyHeight+top+bottomMargin))
        if !embedded { sessionHeight = requiredHeight }
        var finalFrame = frame
        if !embedded && requiredHeight != height {
            finalFrame = sessionPlacement.frame(size: CGSize(width: width, height: requiredHeight), visible: safe)
            // For a centered keyboard grow down into the available space. Adding an
            // overflow row should not shift the learned locations of all the single keys.
            if mode == .keyMap, sessionPlacement.anchor.coordinates.1 == 0.5,
               state.keyMap.keyboardRows > 0, state.keyMap.overflowRows > 0, requiredHeight > height {
                let bottom = sessionPlacement.frame(size: safe.size, visible: safe).minY
                if frame.minY - bottom >= rowHeight + 20 {
                    finalFrame.size.height = min(finalFrame.height, frame.maxY-bottom)
                    finalFrame.origin.y = frame.maxY-finalFrame.height
                }
            }
        }
        if !embedded && panel.frame != finalFrame { panel.setFrame(finalFrame, display: false) }
        surface.frame = CGRect(origin: .zero, size: finalFrame.size)
        content.frame = CGRect(origin: .zero, size: finalFrame.size)
        placeControls(at: finalFrame.height)
        if finalFrame.height != height { scroll.frame.size.height = max(40, finalFrame.height-top-bottomMargin) }
        // Keep a row that is cut off by scrolling clear of the caption below it.
        if mode == .reel, bodyHeight-SwitcherGeometry.reelGap > scroll.frame.height { scroll.frame.size.height -= 10 }
        body.frame = CGRect(x: 0, y: 0, width: bodyWidth, height: max(bodyHeight, scroll.contentSize.height))
        // The key hints sit below a rule, apart from the targets above them.
        content.rules = embedded ? [] : [(CGRect(x: 0, y: content.frame.height-46, width: content.frame.width, height: 1), hairline)]
        if !embedded, shadowSize != panel.frame.size { shadowSize = panel.frame.size; panel.invalidateShadow() }
        if opening && !previewOnly { if ownsInput { panel.makeKeyAndOrderFront(nil) } else { panel.orderFront(nil) }; Trace.signposter.emitEvent("panelCommit"); Trace.log.info("perf: panelCommit session=\(state.session, privacy: .public) t=\(CACurrentMediaTime(), privacy: .public)") }
        if ownsInput && !previewOnly && searchMode && (!previouslySearching || opening) { panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(search) }
        if ownsInput && !embedded && !previewOnly && !searchMode && (opening || previouslySearching) { panel.makeFirstResponder(panel) }
        previouslySearching = searchMode
        if !embedded { onSurfaces?([panel.frame] + plaques.values.filter(\.isVisible).map(\.frame)) }
        if cursorMoved { revealHighlight() }
        layingOutBody = false
        materializeViewport()
        if opening && !embedded && !previewOnly {
            // Ordering is not drawing. In particular, after a long hidden interval AppKit
            // still owes us layout/backing-store work. Submit it before the caller queues
            // catalogue refreshes, whose main-queue callbacks can overtake deferred drawing.
            // Include the final scroll position and any Beacons panels in the first frame.
            let started = CACurrentMediaTime()
            for window in [panel] + plaques.values.filter(\.isVisible) + desktopSpotlight.panels.filter(\.isVisible) {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            CATransaction.flush()
            Trace.signposter.emitEvent("firstFrameSubmitted", "session=\(state.session, privacy: .public)")
            // Submission is not proof that WindowServer has displayed the pixels.
            Trace.log.info("perf: firstFrameSubmitted session=\(state.session, privacy: .public) t=\(CACurrentMediaTime(), privacy: .public) drawing=\(CACurrentMediaTime()-started, privacy: .public)")
        }
        // VoiceOver users get no visual redraw cue for these, so announce them explicitly
        // instead of relying on incidental focus-change announcements.
        if ownsInput && !previewOnly {
            if opening {
                announce(String(localized: "Tabnax \(mode.title) switcher, \(frameDisplayTargets.count) targets"))
            } else if previousMode != nil && previousMode != state.mode {
                announce(String(localized: "\(mode.title) mode"))
            } else if previousStatus != status && !status.isEmpty {
                announce(status)
            }
        }
        needsFullPresent = false
        if opening {
            Trace.signposter.emitEvent("presentationPrepared")
            Trace.log.info("perf: presentationPrepared session=\(state.session, privacy: .public) t=\(CACurrentMediaTime(), privacy: .public)")
        }
    }
    private func updateSpotlight(_ state: SelectionState) {
        spotlightNeedsUpdate = false
        let preferences = settings.appearance.desktopSpotlight
        guard preferences.enabled, allowsDesktopSpotlight, !trackingMenu, !embedded, !previewOnly else {
            desktopSpotlight.dismiss(); return
        }
        let strong = settings.appearance.strongOutlines || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        desktopSpotlight.present(state, preferences: preferences, accent: NSColor(tokens.selection),
                                 strong: strong, screens: NSScreen.screens.map(\.frame), ready: desktopSpotlightReady)
    }
    private func updateCaption() {
        let highlighted = frameDisplayTargets.first { frameHighlight == .target($0.id) }
        caption.stringValue = highlighted.map { target in
            let name = target.title == target.app || target.title.isEmpty ? target.app : "\(target.title) — \(target.app)"
            return [name, TargetRow.stateText(target)].filter { !$0.isEmpty }.joined(separator: " · ")
        } ?? ""
    }
    /// Keep a single selection. Outline the other destinations owned by a
    /// highlighted app so its windows can be picked directly from the keyboard.
    private func relatedWindowKeys() -> Set<TargetID> {
        guard lastState.mode == .keyMap, case .target(let id) = frameHighlight, id.window == nil,
              frameMatches.contains(where: { $0.id == id && $0.keyMapWindowCount != nil }) else { return [] }
        return Set(frameMatches.compactMap {
            $0.groupOwner == id.process && $0.id.window != nil && $0.available ? $0.id : nil
        })
    }
    private func moveHighlight(to highlight: NavigationAction?) {
        func select(_ action: NavigationAction?, _ selected: Bool) {
            guard case .target(let id) = action else { return }
            rows[id]?.setRowSelected(selected)
            plaqueRows[id]?.setRowSelected(selected)
            virtualElements[id]?.setAccessibilityValue(selected ? "Selected" : "")
        }
        select(frameHighlight, false)
        frameHighlight = highlight
        select(highlight, true)
        if lastState.mode == .keyMap {
            let related = relatedWindowKeys()
            for id in relatedKeys.symmetricDifference(related) { rows[id]?.setRelated(related.contains(id)) }
            relatedKeys = related
        }
        if lastState.mode == .reel || lastState.mode == .keyMap { updateCaption() }
        let viewport = scroll.contentView.bounds
        layingOutBody = true
        revealHighlight()
        layingOutBody = false
        if virtualizing && viewport != scroll.contentView.bounds { materializeViewport() }
    }
    private func revealHighlight() {
        guard let frameHighlight else { return }
        let frame: CGRect?
        switch frameHighlight {
        case .target(let id) where virtualizing:
            frame = virtualRows.first { $0.target.id == id }?.frame
        case .target(let id):
            frame = rows[id].flatMap { $0.superview === body ? $0.frame : nil }
        case .branch(let code):
            frame = familyButtons[code]?.frame
        }
        if let frame, !scroll.contentView.bounds.contains(frame) { body.scrollToVisible(frame) }
    }
    private func announce(_ message: String) {
        NSAccessibility.post(element: panel, notification: .announcementRequested,
                              userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
    func focusSearch(session: UInt64) {
        guard lastState.session == session, lastState.active, lastState.query != nil, ownsInput, !peerMenuTracking, !trackingMenu else { return }
        panel.makeKeyAndOrderFront(nil)
        // Do not select all or discard marked text on repeated search invocation.
        if search.currentEditor() == nil { panel.makeFirstResponder(search) }
    }
    func deliverSearchInput(_ event: CGEvent, session: UInt64) {
        guard lastState.session == session, lastState.active, lastState.query != nil, ownsInput, !peerMenuTracking, !trackingMenu,
              let native = NSEvent(cgEvent: event) else { return }
        focusSearch(session: session)
        search.currentEditor()?.keyDown(with: native)
    }
    func restoreSearchInputAfterPreview() {
        guard ownsInput, lastState.active, lastState.query != nil, panel.isVisible else { return }
        panel.makeKeyAndOrderFront(nil)
        if search.currentEditor() == nil { panel.makeFirstResponder(search) }
    }
    private func cocoaBounds(_ bounds: CGRect?) -> CGRect? {
        guard let bounds, bounds.width.isFinite, bounds.height.isFinite, bounds.minX.isFinite, bounds.minY.isFinite else { return nil }
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        return CGRect(x: bounds.minX, y: primaryTop-bounds.maxY, width: bounds.width, height: bounds.height)
    }
    /// `outline` turns the row into a card: a bordered surface for rows that stand on their own
    /// (tiles, shelves, plaques) rather than reading as lines of one list.
    private func row(_ target: Target, state: SelectionState, icons: [UUID: NSImage], addressOverride: String? = nil, outline: NSColor? = nil, radius: CGFloat = 7, tile: Bool = false, plaque: Bool = false) -> TargetRow {
        let row = (plaque ? plaqueRows[target.id] : rows[target.id]) ?? (!plaque && !recycledRows.isEmpty ? recycledRows.removeLast() : TargetRow())
        if plaque { plaqueRows[target.id] = row } else { rows[target.id] = row }
        row.onPress = { [weak self] in
            guard let self, !peerMenuTracking, !trackingMenu, lastState.active, lastState.session == state.session else { return }
            onChoose?(target.id,state.session)
        }
        row.onHover = { [weak self] in self?.hover(.target(target.id), session: state.session) }
        row.navigationAction = .target(target.id)
        row.style = settings.appearance
        row.compact = embedded; row.tile = tile
        row.keyMap = state.mode == .keyMap
        row.grouped = state.mode == .canopy || state.mode == .fold; row.poster = state.mode == .reel
        // The letters already typed fade on every address they lead to, leaving what is still
        // to press. Fold's child rows show only that remainder, so they have nothing to fade.
        let typed = addressOverride == nil && state.query == nil && target.address.hasPrefix(state.prefix) ? state.prefix.count : 0
        row.bind(target, image: icons[target.id.process], matches: frameMatchIDs.contains(target.id),
                 selected: frameHighlight == .target(target.id), tokens: tokens, addressOverride: addressOverride,
                 typed: typed, current: target.id == state.focusHistory.current, outline: outline, radius: radius,
                 containsMinimizedWindows: target.id.window == nil && frameMinimizedOwners.contains(target.groupOwner),
                 related: relatedKeys.contains(target.id))
        return row
    }
    private func placeRow(_ target: Target, frame: CGRect, state: SelectionState, icons: [UUID:NSImage],
                          address: String? = nil, outline: NSColor? = nil, radius: CGFloat = 7, tile: Bool = false) {
        if virtualizing {
            virtualRows.append(VirtualRow(target: target, frame: frame, address: address, outline: outline, radius: radius, tile: tile))
        } else {
            let view = row(target, state: state, icons: icons, addressOverride: address, outline: outline, radius: radius, tile: tile)
            view.frame = frame; attachToBody(view)
        }
    }
    private func materializeViewport() {
        guard virtualizing, !layingOutBody, lastState.active else { return }
        let viewport = scroll.contentView.bounds.insetBy(dx: 0, dy: lastState.mode == .reel ? -reelTile.height : -rowStride * 2)
        let visible = virtualRows.filter { $0.frame.intersects(viewport) || frameHighlight == .target($0.target.id) }
        let wanted = Set(visible.map { $0.target.id })
        for (id, view) in rows where !wanted.contains(id) {
            view.removeFromSuperview(); rows[id] = nil
            view.onPress = nil; view.onHover = nil
            if recycledRows.count < 128 { recycledRows.append(view) }
        }
        let scaffolding = body.subviews.filter { !($0 is TargetRow) }
        var views = scaffolding
        for item in visible {
            let view = row(item.target, state: lastState, icons: lastIcons, addressOverride: item.address,
                           outline: item.outline, radius: item.radius, tile: item.tile)
            view.frame = item.frame; views.append(view)
        }
        if body.subviews.map(ObjectIdentifier.init) != views.map(ObjectIdentifier.init) { body.subviews = views }
    }
    private func virtualAccessibilityChildren() -> [Any] {
        guard virtualizing else { return body.subviews }
        let session = lastState.session
        let elements: [Any] = virtualRows.map { item in
            let element = virtualElements[item.target.id] ?? VirtualTargetElement(actions: VirtualAccessibilityActions())
            virtualElements[item.target.id] = element
            element.setAccessibilityParent(body); element.setAccessibilityRole(.button)
            element.setAccessibilityIdentifier("target-" + item.target.address)
            let status = TargetRow.stateText(item.target)
            element.setAccessibilityLabel([item.target.address.uppercased(), item.target.app, item.target.title, status].filter { !$0.isEmpty }.joined(separator: ", "))
            element.setAccessibilityEnabled(item.target.available && (lastState.mode != .keyMap || frameMatchIDs.contains(item.target.id)))
            element.setAccessibilityValue(frameHighlight == .target(item.target.id) ? "Selected" : "")
            element.press = { [weak self] in
                guard let self, lastState.active, lastState.session == session, !trackingMenu, !peerMenuTracking,
                      lastState.mode != .keyMap || frameMatchIDs.contains(item.target.id),
                      virtualRows.contains(where: { $0.target.id == item.target.id && $0.target.available }) else { return false }
                onChoose?(item.target.id, session); return true
            }
            element.reveal = { [weak self] in
                guard let self, lastState.active, lastState.session == session else { return false }
                body.scrollToVisible(item.frame); materializeViewport(); return true
            }
            element.screenFrame = { [weak self] in
                guard let self, let window = body.window else { return .zero }
                return window.convertToScreen(body.convert(item.frame, to: nil))
            }
            return element
        }
        return body.subviews.filter { !($0 is TargetRow) } + elements
    }
    /// `section` is the quiet, letter-spaced caption that names a group of rows; plain labels
    /// stay at reading size for messages and app names.
    @discardableResult private func label(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, section: Bool = false) -> NSTextField {
        let label: NSTextField
        if labelCursor < labelPool.count { label = labelPool[labelCursor] } else { label = NSTextField(wrappingLabelWithString: ""); labelPool.append(label) }
        labelCursor += 1
        label.alphaValue = 1
        if section {
            let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            label.font = NSFont.monospacedSystemFont(ofSize: 10 * settings.appearance.scale.factor, weight: .medium)
            label.attributedStringValue = NSAttributedString(string: text.localizedUppercase, attributes: [
                .font: label.font as Any,
                .foregroundColor: NSColor(contrast ? tokens.text : tokens.secondary), .kern: 1.1])
            // VoiceOver reads the caption as written, not as a run of capitals.
            label.setAccessibilityLabel(text)
        } else {
            label.stringValue = text; label.font = .systemFont(ofSize: 12 * settings.appearance.scale.factor, weight: .medium); label.textColor = NSColor(tokens.text)
            label.setAccessibilityLabel(nil)
        }
        label.frame = CGRect(x: x, y: y, width: width, height: sectionHeight); attachToBody(label); return label
    }
    private func list(_ targets: [Target], width: CGFloat, state: SelectionState, icons: [UUID: NSImage]) -> CGFloat {
        grid(targets, width: width, y: 0, columns: 1, state: state, icons: icons)
    }
    private func grid(_ targets: [Target], width: CGFloat, y: CGFloat, columns: Int, state: SelectionState, icons: [UUID: NSImage], outline: NSColor? = nil) -> CGFloat {
        let gap: CGFloat = 8, cellWidth = (width - CGFloat(columns-1)*gap)/CGFloat(columns)
        for (i, target) in targets.enumerated() {
            placeRow(target, frame: CGRect(x: CGFloat(i%columns)*(cellWidth+gap), y: y+CGFloat(i/columns)*rowStride, width: cellWidth, height: rowHeight), state: state, icons: icons, outline: outline)
        }
        return y + CGFloat((targets.count+columns-1)/columns)*rowStride
    }
    /// Position every card from the whole catalogue. A filter only changes emphasis and
    /// interactivity, so a window can be learned even when it was first found by search.
    private func keyMap(width: CGFloat, state: SelectionState, icons: [UUID: NSImage]) -> CGFloat {
        let map = state.keyMap
        let gap: CGFloat = embedded ? 4 : 10, scale = settings.appearance.scale.factor
        let available = floor(scroll.frame.height / CGFloat(max(1, map.keyboardRows)) - gap)
        let minHeight: CGFloat = embedded ? 54 + (scale-1)*32 : 84 + (scale-1)*60
        let height = min(embedded ? 72 + (scale-1)*32 : tileHeight, max(minHeight, available))
        let pitch = width + gap, keyHeight = CGFloat(map.keyboardRows) * (height + gap)
        let smallOverflow = pitch / CGFloat(KeyMapLayout.overflowColumns) < 155
        let extraHeight = smallOverflow ? height : rowHeight
        let extraStart = keyHeight + (map.keyboardRows > 0 && map.overflowRows > 0 ? gap : 0)
        if extraStart > keyHeight { frameRules.append((CGRect(x: 0, y: keyHeight-0.5, width: width, height: 1), hairline)) }
        func frame(_ position: KeyMapLayout.Position) -> CGRect {
            let onKeyboard = position.row < map.keyboardRows
            let y = onKeyboard ? CGFloat(position.row)*(height+gap) : extraStart + CGFloat(position.row-map.keyboardRows)*(extraHeight+gap)
            return CGRect(x: (position.center-position.width/2)*pitch, y: y,
                          width: max(1, position.width*pitch-gap), height: onKeyboard ? height : extraHeight).integral
        }
        body.keyGuides = map.emptyKeys.compactMap { key in
            let rect = frame(key.position)
            guard rect.intersection(CGRect(x: 0, y: 0, width: width, height: keyHeight)).width >= rect.width/4 else { return nil }
            let prefix = key.letter == map.overflowPrefix
            let label = key.letter.uppercased() + (prefix ? "…" : "")
            let size = min((embedded ? 12 : 19)*scale, rect.width / CGFloat(label.count))
            return Canvas.KeyGuide(frame: rect, letter: label, ink: NSColor(tokens.text), size: size, isPrefix: prefix)
        }
        // Subview order drives VoiceOver and wheel movement. Match ranked keyboard
        // traversal even though the frames themselves remain in keyboard order.
        let ordered = frameMatches.count == frameDisplayTargets.count ? frameMatches : frameMatches + frameDisplayTargets.filter { !frameMatchIDs.contains($0.id) }
        for target in ordered {
            guard let position = map.positions[target.id] else { continue }
            placeRow(target, frame: frame(position), state: state, icons: icons, outline: cardLine,
                     radius: embedded ? 7 : 14, tile: position.row < map.keyboardRows || smallOverflow)
        }
        return extraStart + CGFloat(map.overflowRows)*(extraHeight+gap)
    }
    /// Large icons in reading order. Typing a letter dims tiles in place; only search removes them.
    private func reel(_ targets: [Target], width: CGFloat, state: SelectionState, icons: [UUID: NSImage]) -> CGFloat {
        let tile = reelTile, gap = SwitcherGeometry.reelGap
        let columns = max(1, min(SwitcherGeometry.reelMaxColumns, Int((width+gap)/(tile.width+gap))))
        self.columns = columns
        // A single short row sits in the middle; wrapped rows share their left edge.
        let used = CGFloat(min(columns, targets.count))*(tile.width+gap)-gap
        let inset = max(0, min(width-used, (scroll.frame.width-used)/2))
        for (i, target) in targets.enumerated() {
            placeRow(target, frame: CGRect(x: inset+CGFloat(i%columns)*(tile.width+gap), y: CGFloat(i/columns)*(tile.height+gap), width: tile.width, height: tile.height),
                     state: state, icons: icons, radius: 12)
        }
        return CGFloat((targets.count+columns-1)/columns)*(tile.height+gap)
    }
    private func canopyGroupKey(_ target: Target) -> UUID { target.groupOwner }
    private func canopyOrder(_ matches: [Target]) -> [Target] {
        var seen = Set<UUID>()
        return matches.filter { seen.insert(canopyGroupKey($0)).inserted }
    }
    private func canopy(_ state: SelectionState, width: CGFloat, icons: [UUID: NSImage]) -> CGFloat {
        // Grouped and ordered off the full target set so a letter-prefix narrows via
        // per-row dimming (see TargetRow.bind's `matches` alpha) rather than dropping
        // tiles and reflowing the grid underneath the user.
        // A search drops the apps and windows that don't match, but columns keep the width
        // they had before filtering.
        let shown = state.query != nil ? frameMatches : frameDisplayTargets
        let groups = Dictionary(grouping: shown, by: canopyGroupKey)
        let order = canopyOrder(shown)
        let matchedGroups = Set(frameMatches.map(canopyGroupKey))
        let columns = max(1, min(canopyOrder(frameDisplayTargets).count, Int(width/260))), w = (width-CGFloat(columns-1)*12)/CGFloat(columns)
        let iconSize: CGFloat = (embedded ? 32 : 36) + (settings.appearance.scale.factor-1)*12
        let header = max(iconSize+8,sectionHeight+8)
        var y: CGFloat = 0
        for start in stride(from: 0, to: order.count, by: columns) {
            let chunk = Array(order[start..<min(start+columns, order.count)])
            var maxHeight: CGFloat = 0
            for (column, app) in chunk.enumerated() {
                let x = CGFloat(column)*(w+12), children = groups[canopyGroupKey(app)] ?? []
                let iconX: CGFloat = embedded ? 4 : 7
                let image: NSImageView
                if imageCursor < imagePool.count { image = imagePool[imageCursor] } else { image = NSImageView(); imagePool.append(image) }
                imageCursor += 1
                image.frame = CGRect(x:x+iconX,y:y,width:iconSize,height:iconSize)
                let appImage = icons[app.groupOwner] ?? Self.placeholderIcon
                if image.image !== appImage { image.image = appImage }
                image.imageScaling = .scaleProportionallyUpOrDown; attachToBody(image)
                let groupMatches = matchedGroups.contains(canopyGroupKey(app))
                image.alphaValue = groupMatches ? 1 : 0.4
                let textX = iconX+iconSize+6
                let countText = String(children.count)
                let countFont = NSFont.monospacedDigitSystemFont(ofSize: 11 * settings.appearance.scale.factor, weight: .medium)
                let countWidth = ceil((countText as NSString).size(withAttributes: [.font: countFont]).width)+2
                let count = label(countText, x:x+w-countWidth-10, y:y, width:countWidth)
                count.font = countFont
                count.textColor = NSColor(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? tokens.text : tokens.secondary)
                count.alphaValue = groupMatches ? 1 : 0.4
                count.setAccessibilityLabel(children.count == 1 ? String(localized: "1 target") : String(localized: "\(children.count) targets"))
                let countHeight = ceil(count.intrinsicContentSize.height)
                count.frame.origin.y = y+(iconSize-countHeight)/2; count.frame.size.height = countHeight
                let nameWidth = max(20,w-textX-countWidth-24)
                let name = label(app.app,x:x+textX,y:y,width:nameWidth)
                name.alphaValue = groupMatches ? 1 : 0.4
                let nameHeight = ceil(name.intrinsicContentSize.height)
                name.frame = CGRect(x:x+textX,y:y+(iconSize-nameHeight)/2,width:nameWidth,height:nameHeight)
                // A quiet rule makes the app heading readable across glass and solid surfaces.
                frameRules.append((CGRect(x:x+7,y:y+header-3,width:max(0,w-14),height:1),hairline))
                for (i, target) in children.enumerated() {
                    placeRow(target, frame: CGRect(x: x, y: y+header+CGFloat(i)*rowStride, width: w, height: rowHeight), state: state, icons: icons)
                }
                maxHeight = max(maxHeight, header+CGFloat(children.count)*rowStride)
            }
            // Each app is a column of its own; a rule in the gutter keeps neighbours apart.
            for column in chunk.indices.dropFirst() {
                frameRules.append((CGRect(x: CGFloat(column)*(w+12)-6, y: y, width: 1, height: maxHeight), hairline))
            }
            y += maxHeight+16
        }
        return y
    }
    private func movingWithinFoldFamily(to highlight: NavigationAction?) -> Bool {
        // A branch changes the focus ring on the app itself. Only two child
        // highlights can share it, including offscreen rows and browser tabs.
        guard case .target = frameHighlight, case .target(let id) = highlight else { return false }
        if virtualizing { return virtualRows.contains { $0.target.id == id } }
        return rows[id]?.superview === body
    }
    private func fold(_ state: SelectionState, width: CGFloat, icons: [UUID: NSImage], reuseSpine: Bool) -> CGFloat {
        // While searching, the spine lists only apps with a result and the right side follows
        // the highlighted result's app.
        let searching = state.query != nil
        // A closed assigned app has no window to fold into, so its family button never
        // draws either — same rule as its missing column in Canopy.
        let foldFamilies = state.foldFamilies.filter(\.isRunning)
        let spine = min(240, width*0.36)
        let families: [Target]
        if searching {
            var seen = Set<UUID>()
            let owners = frameMatches.map(\.groupOwner).filter { seen.insert($0).inserted }
            families = owners.compactMap { owner in foldFamilies.first { $0.id.process == owner } }
        } else { families = foldFamilies }
        let highlightedOwner: UUID? = { if case .target(let id)? = frameHighlight { return frameMatches.first { $0.id == id }?.groupOwner }; return nil }()
        // Preview the right panel from whatever's highlighted (hover or Tab cursor), not
        // just a committed prefix, so windows appear as soon as an app is highlighted.
        let previewCode: String? = state.foldFamily?.foldAddress ?? {
            if case .branch(let code)? = frameHighlight { return code }
            return nil
        }()
        let family = searching ? families.first { $0.id.process == highlightedOwner } : families.first { $0.foldAddress == previewCode }
        let familyTargets = Dictionary(grouping: searching ? frameMatches : state.targets, by: \.groupOwner)
        let availableOwners = Set(familyTargets.compactMap { owner, targets in targets.contains(where: \.available) ? owner : nil })
        let scale = settings.appearance.scale.factor, familyWidth = spine-12
        let compactPane = width < 520
        let headingHeight: CGFloat = compactPane ? 26 : sectionHeight
        // The pointer region still uses the original spine width. A narrow spine changes
        // its internal arrangement instead of squeezing three overlapping columns into it.
        let stackedFamily = familyWidth < (40*scale-16)+max(28,14+9*scale)+48*scale+32
        let familyNameSize = stackedFamily ? min(13*scale,14) : 13*scale
        let familyHeight = stackedFamily ? max(68,14*scale+10+familyNameSize+24) : 40*scale
        let familyStride = familyHeight+8
        func heading(_ text: String, x: CGFloat, width: CGFloat) {
            let field = label(text, x: x, y: 0, width: width, section: true)
            guard compactPane else { return }
            let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingTail
            field.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .medium)
            field.attributedStringValue = NSAttributedString(string: text.localizedUppercase, attributes: [
                .font: field.font as Any,
                .foregroundColor: NSColor(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? tokens.text : tokens.secondary),
                .kern: 0.7, .paragraphStyle: paragraph])
            field.frame.size.height = headingHeight
        }
        heading(String(localized: "Apps"), x: 0, width: spine-8)
        for (i, app) in families.enumerated() {
            let button = familyButtons[app.foldAddress] ?? {
                let button = ActionButton("") {}
                button.setButtonType(.momentaryPushIn); button.isBordered = false; button.wantsLayer = true
                button.layer?.cornerRadius = 8
                return button
            }()
            familyButtons[app.foldAddress] = button
            button.onPress = { [weak self] in self?.onKey?(.prefix(app.foldAddress),state.session) }
            button.onHover = { [weak self] in self?.hover(.branch(app.foldAddress), session: state.session) }
            button.navigationAction = .branch(app.foldAddress)
            if searching {
                let first = familyTargets[app.id.process]?.first(where: \.available)
                button.navigationAction = first.map { .target($0.id) }
                button.onPress = nil; button.onHover = nil
                if let first {
                    // The app spine navigates results without leaving the search field.
                    button.onPress = { [weak self] in self?.onKey?(.highlight(.target(first.id)),state.session) }
                    button.onHover = { [weak self] in
                        guard let self, highlightedOwner != app.id.process else { return }
                        hover(.target(first.id), session: state.session)
                    }
                }
            }
            let focused = frameHighlight == .branch(app.foldAddress)
            let selected = app.id == family?.id || focused
            button.layer?.backgroundColor = (selected ? NSColor(tokens.selection.mixed(with:tokens.surface,amount:focused ? 0.88 : 0.94)) : themeRowFill(tokens, card: false)).cgColor
            // Keep the containing app visible while the child owns the stronger focus ring.
            let strong = settings.appearance.strongOutlines || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            button.layer?.borderColor = (focused ? NSColor(tokens.selection) : cardLine).cgColor
            button.layer?.borderWidth = strong ? 2 : selected ? 1 : 0
            let value = selected ? String(localized: "Selected") : ""
            if button.accessibilityValue() as? String != value { button.setAccessibilityValue(value) }
            let frame = CGRect(x: 0, y: headingHeight+CGFloat(i)*familyStride, width: familyWidth, height: familyHeight)
            // A different app can be highlighted without any change to the spine.
            // Keep the search hover handlers and selection current, but leave the
            // existing icon, text, key cap, badge and accessibility label alone.
            if reuseSpine && button.frame == frame {
                attachToBody(button)
                continue
            }
            let buttonFont = NSFont.systemFont(ofSize:13*settings.appearance.scale.factor)
            if button.font != buttonFont { button.font = buttonFont }
            button.frame = frame
            button.isEnabled = (searching || !app.foldAddress.isEmpty) && availableOwners.contains(app.id.process)
            let itemCount = familyTargets[app.id.process]?.count ?? 0
            let hasMinimized = frameMinimizedOwners.contains(app.id.process)
            let minimizedContext = hasMinimized ? String(localized: "Contains minimized windows") : ""
            // Accessibility registration and tooltips are costly to rewrite; most frames only
            // move the highlight, so these change only when their text does.
            let spoken = String(localized: "\(app.foldAddress.uppercased()), \(app.app), \(itemCount) items") + (hasMinimized ? ", " + minimizedContext : "")
            button.setAccessibilityRole(.button)
            if button.accessibilityLabel() != spoken { button.setAccessibilityLabel(spoken) }
            if button.accessibilityIdentifier() != "family-\(app.foldAddress)" { button.setAccessibilityIdentifier("family-\(app.foldAddress)") }
            let tip = hasMinimized ? minimizedContext : nil
            if button.toolTip != tip { button.toolTip = tip }
            attachToBody(button)
            let iconSize = stackedFamily ? min(28,max(20,familyWidth*0.3)) : familyHeight-16
            let icon = familyIcons[app.foldAddress] ?? NSImageView()
            familyIcons[app.foldAddress] = icon
            let iconImage = icons[app.id.process] ?? Self.placeholderIcon
            if icon.image !== iconImage { icon.image = iconImage }
            icon.imageScaling = .scaleProportionallyUpOrDown
            // Re-adding an attached subview detaches and reattaches it; only add it once.
            if icon.superview !== button { button.addSubview(icon) }
            let address = familyAddresses[app.foldAddress] ?? makeKeyCapField()
            familyAddresses[app.foldAddress] = address
            address.stringValue = app.foldAddress.uppercased()
            let preferredKeySize = 14*scale
            let preferredKeyFont = keyCapFont(size: preferredKeySize)
            let preferredKeyWidth = ceil((address.stringValue as NSString).size(withAttributes: [.font: preferredKeyFont]).width)+14
            let keyWidth = min(familyWidth-16,max(28,preferredKeyWidth))
            let keyFontSize = preferredKeySize*min(1,max(1,keyWidth-14)/max(1,preferredKeyWidth-14))
            let keyHeight = keyFontSize+10
            address.font = keyCapFont(size: keyFontSize)
            styleKeyCap(address, tokens: tokens, strong: strong)
            address.frame = CGRect(x: familyWidth-8-keyWidth, y: stackedFamily ? familyHeight-8-keyHeight : (familyHeight-keyHeight)/2, width: keyWidth, height: keyHeight)
            icon.isHidden = stackedFamily && iconSize+keyWidth+22 > familyWidth
            icon.frame = CGRect(x: 8, y: stackedFamily ? familyHeight-8-max(iconSize,keyHeight)+(max(iconSize,keyHeight)-iconSize)/2 : (familyHeight-iconSize)/2, width: iconSize, height: iconSize)
            let badge = familyMinimizedBadges[app.foldAddress] ?? MinimizedBadge()
            familyMinimizedBadges[app.foldAddress] = badge
            badge.isHidden = !hasMinimized; badge.apply(tokens, strong: strong)
            badge.frame = CGRect(x: icon.isHidden ? 8 : icon.frame.maxX-12,
                                 y: icon.isHidden ? (button.isFlipped ? 8 : familyHeight-22)
                                    : (button.isFlipped ? icon.frame.maxY-12 : icon.frame.minY), width: 12, height: 12)
            if badge.superview !== button { button.addSubview(badge) }
            if address.superview !== button { button.addSubview(address) }
            let textX = 8+iconSize+8
            let name = familyLabels[app.foldAddress] ?? NSTextField(labelWithString: "")
            familyLabels[app.foldAddress] = name
            name.stringValue = app.app
            name.font = .systemFont(ofSize:familyNameSize)
            name.textColor = NSColor(tokens.text)
            name.lineBreakMode = .byTruncatingTail
            // A label drawn into the full button height hugs the top edge; size it to its text.
            let nameHeight = ceil(name.intrinsicContentSize.height)
            name.frame = stackedFamily
                ? CGRect(x: 8, y: 8, width: max(1,familyWidth-16), height: nameHeight)
                : CGRect(x: textX, y: (familyHeight-nameHeight)/2, width: max(20,familyWidth-textX-8-keyWidth-8), height: nameHeight)
            if name.superview !== button { button.addSubview(name) }
        }
        let liveFamilies = Set(families.map(\.foldAddress))
        familyButtons = familyButtons.filter { liveFamilies.contains($0.key) }
        familyIcons = familyIcons.filter { liveFamilies.contains($0.key) }
        familyMinimizedBadges = familyMinimizedBadges.filter { liveFamilies.contains($0.key) }
        familyLabels = familyLabels.filter { liveFamilies.contains($0.key) }
        familyAddresses = familyAddresses.filter { liveFamilies.contains($0.key) }
        guard let family else {
            heading(String(localized: "Windows & tabs"), x: spine+8, width: width-spine-8)
            let message = label(String(localized: "Choose an app to see its windows and tabs."), x: spine+8, y: headingHeight, width: width-spine-8)
            message.frame.size.height = 110 * settings.appearance.scale.factor
            let height = max(message.frame.maxY, headingHeight+CGFloat(families.count)*familyStride)
            frameRules.append((CGRect(x: spine-2, y: 0, width: 1, height: max(height, scroll.contentSize.height)), hairline))
            return height
        }
        let children = familyTargets[family.id.process] ?? []
        let childHeading = family.app
        heading(childHeading, x: spine+8, width: width-spine-8)
        let compact = width-spine-8 < 300, childHeight = compact ? tileHeight : rowHeight
        for (i, target) in children.enumerated() {
            // SelectionState also assumes the highlighted app's head at the root, so child
            // suffixes are actionable before explicit entry. Search displays stable full
            // identities instead: letters enter text there and Return selects the result.
            let suffix = target.address.hasPrefix(family.foldAddress) ? String(target.address.dropFirst(family.foldAddress.count)) : target.address
            let addressOverride = !searching && !suffix.isEmpty ? suffix : nil
            placeRow(target, frame: CGRect(x: spine+8, y: headingHeight+CGFloat(i)*(childHeight+8), width: width-spine-8, height: childHeight), state: state, icons: icons, address: addressOverride, outline: cardLine, radius: 8, tile: compact)
        }
        let height = headingHeight+max(CGFloat(families.count)*familyStride, CGFloat(children.count)*(childHeight+8))
        // The spine and the open app's windows are two panes; a rule between them says so.
        frameRules.append((CGRect(x: spine-2, y: 0, width: 1, height: max(height, scroll.contentSize.height)), hairline))
        return height
    }
    func dismiss() {
        actionStatus = nil; pendingMenuAction = nil
        menuGeneration &+= 1
        activeMenu?.cancelTracking()
        if trackingMenu { endMenu(session: lastState.session) }
        desktopSpotlight.dismiss()
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor); self.mouseMonitor = nil }
        lastState.cancel()
        virtualRows.removeAll(); virtualElements.removeAll(); virtualizing = false
        onSurfaces?([]); wheel.reset(); shownMode = nil
        panel.close(); for id in plaques.keys { retirePlaque(id) }; previouslySearching = false; sessionHeight = 0
    }
    @discardableResult func showActionOutcome(_ message: String, action: SwitcherAction, target: TargetID) -> Bool {
        guard lastState.active, let pending = pendingMenuAction, pending.session == lastState.session,
              pending.action == action, pending.target == target else { return false }
        actionStatus = (lastState.session, message)
        present(lastState, icons: lastIcons, status: message)
        return true
    }
    func savePreview(to path: String) throws {
        // Render only our own views, including Beacons plaques; no display capture.
        let visible = [panel] + plaques.values.sorted { $0.frame.minX < $1.frame.minX }
        let bounds = visible.reduce(panel.frame) { $0.union($1.frame) }
        let rendered = visible.compactMap { window -> (CGRect, NSBitmapImageRep)? in
            guard let view = window.contentView else { return nil }; view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            withThemeSnapshotFallback(in: view) { view.cacheDisplay(in: view.bounds, to: bitmap) }
            return (window.frame, bitmap)
        }
        if rendered.count == 1, let png = rendered[0].1.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: path)); return
        }
        let image = NSImage(size: bounds.size); image.lockFocus()
        for (frame, bitmap) in rendered {
            bitmap.draw(in: CGRect(x: frame.minX-bounds.minX, y: frame.minY-bounds.minY, width: frame.width, height: frame.height))
        }
        image.unlockFocus()
        guard let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data), let png = bitmap.representation(using: .png, properties: [:]) else { return }
        try png.write(to: URL(fileURLWithPath: path))
    }
}

// NSTextField's default cell only centers a single line of text horizontally;
// with a frame taller than the font's own line height (as the key-cap badges
// need, for hit-target/visual padding) the glyphs drift toward the top-left.
// This cell recenters the title rect vertically within whatever frame it's given.
private final class VerticallyCenteredKeyCell: NSTextFieldCell {
    override func titleRect(forBounds rect: NSRect) -> NSRect {
        let size = cellSize(forBounds: rect)
        var titleRect = rect
        titleRect.origin.y = rect.origin.y + (rect.height - size.height) / 2
        titleRect.size.height = size.height
        return titleRect
    }
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.drawInterior(withFrame: titleRect(forBounds: cellFrame), in: controlView)
    }
    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: titleRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }
}
private func keyCapFont(size: CGFloat, weight: NSFont.Weight = .semibold) -> NSFont {
    .monospacedSystemFont(ofSize: size, weight: weight)
}
/// The cap's colour lives on its layer, not in the cell: a cell-drawn background is a square
/// the layer's corner radius can only clip, and own-view renders do not apply that clip.
@MainActor private func styleKeyCap(_ field: NSTextField, tokens: ThemeTokens, strong: Bool) {
    field.textColor = NSColor(tokens.keyText); field.drawsBackground = false
    field.wantsLayer = true; field.layer?.cornerRadius = 5; field.layer?.cornerCurve = .continuous
    field.layer?.backgroundColor = NSColor(tokens.key).cgColor
    field.layer?.borderWidth = strong ? 2 : 0.5
    field.layer?.borderColor = NSColor(tokens.keyText).withAlphaComponent(strong ? 1 : 0.25).cgColor
}
@MainActor private func makeKeyCapField() -> NSTextField {
    let field = NSTextField(labelWithString: "")
    let cell = VerticallyCenteredKeyCell()
    cell.isEditable = false; cell.isSelectable = false; cell.isBezeled = false; cell.isBordered = false
    cell.usesSingleLineMode = true; cell.lineBreakMode = .byClipping; cell.alignment = .center
    field.cell = cell
    return field
}
/// A quiet Dock-style minus, drawn rather than relying on colour or dimming the
/// whole icon. The parent row/group speaks the state; the badge is decorative.
private final class MinimizedBadge: NSView {
    private var fill = NSColor.windowBackgroundColor, ink = NSColor.secondaryLabelColor
    private var strong = false
    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = .init("minimized-indicator"); setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("Programmatic views only") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func apply(_ tokens: ThemeTokens, strong: Bool) {
        self.strong = strong
        fill = NSColor(tokens.surface); ink = NSColor(strong ? tokens.text : tokens.secondary)
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.75, dy: 0.75))
        fill.setFill(); circle.fill()
        ink.withAlphaComponent(strong ? 1 : 0.65).setStroke()
        circle.lineWidth = strong ? 1.5 : 0.75; circle.stroke()
        let minus = NSBezierPath(); minus.lineWidth = strong ? 2 : 1.5; minus.lineCapStyle = .round
        minus.move(to: NSPoint(x: bounds.width*0.3, y: bounds.midY))
        minus.line(to: NSPoint(x: bounds.width*0.7, y: bounds.midY))
        ink.setStroke(); minus.stroke()
    }
}

private final class TargetRow: SessionButton {
    override var isFlipped: Bool { false }
    private let icon = NSImageView(), heading = NSTextField(labelWithString: ""), detail = NSTextField(labelWithString: ""), address = makeKeyCapField()
    // A corner badge on the icon, not just detail text, so "will launch" reads at a
    // glance instead of requiring the secondary label to be read.
    private let launchBadge = NSImageView()
    private var countBadge: NSTextField?
    private let minimizedBadge = MinimizedBadge()
    /// Marks the window that had focus when the switcher opened.
    private let currentDot = NSView()
    private var homeMark: NSView?
    var style = AppearancePreferences()
    var tile = false { didSet { if tile != oldValue { needsLayout = true } } }
    var keyMap = false { didSet { if keyMap != oldValue { needsLayout = true } } }
    var compact = false { didSet { if compact != oldValue { needsLayout = true } } }
    var grouped = false
    /// Reel's upright tile: a large icon, one line of title, then the key.
    var poster = false { didSet { if poster != oldValue { needsLayout = true } } }
    private struct Binding: Equatable {
        var target: Target
        var image: ObjectIdentifier?
        var matches: Bool
        var selected: Bool
        var related: Bool
        var tokens: ThemeTokens
        var addressOverride: String?
        var typed: Int
        var current: Bool
        var outline: NSColor?
        var radius: CGFloat
        var style: AppearancePreferences
        var compact: Bool
        var grouped: Bool
        var poster: Bool
        var keyMap: Bool
        var tile: Bool
        var contrast: Bool
        var reduceTransparency: Bool
        var containsMinimizedWindows: Bool
    }
    private var binding: Binding?
    private var boundFonts: (compact: Bool, poster: Bool, mapTile: Bool, scale: Double)?
    private var boundToolTip: String?, boundSpoken: String?, boundAddress: String?, boundSelected: Bool?
    private var showsPlaceholder = false, boundTyped = false, isCurrent = false
    override init(frame: NSRect) {
        super.init(frame: frame); title = ""; isBordered = false; wantsLayer = true; layer?.cornerRadius = 7; layer?.cornerCurve = .continuous
        target = self; action = #selector(press)
        currentDot.wantsLayer = true; currentDot.layer?.cornerRadius = 2; currentDot.isHidden = true
        heading.font = .systemFont(ofSize: 13, weight: .medium); heading.lineBreakMode = .byTruncatingMiddle
        detail.font = .systemFont(ofSize: 11); detail.textColor = .secondaryLabelColor; detail.lineBreakMode = .byTruncatingMiddle
        address.font = keyCapFont(size: 14); address.alignment = .center
        icon.imageScaling = .scaleProportionallyUpOrDown
        launchBadge.image = NSImage(systemSymbolName: "arrow.up.forward.app.fill", accessibilityDescription: nil)
        launchBadge.imageScaling = .scaleProportionallyDown; launchBadge.wantsLayer = true
        launchBadge.layer?.cornerRadius = 7; launchBadge.setAccessibilityElement(false); launchBadge.isHidden = true
        minimizedBadge.isHidden = true
        for view in [icon, heading, detail, address, launchBadge, minimizedBadge, currentDot] { addSubview(view) }
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError("Programmatic views only") }
    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let narrowKey = keyMap && tile && w < 70
        heading.isHidden = narrowKey
        detail.isHidden = narrowKey || poster || detail.stringValue.isEmpty
        // Keep both lines together: centering independent, oversized text fields
        // creates a visible gap and makes the icon look lower than the title.
        let headingHeight = ceil(heading.intrinsicContentSize.height)
        let detailHeight = detail.isHidden ? 0 : ceil(detail.intrinsicContentSize.height)
        let textGap: CGFloat = detail.isHidden ? 0 : 2
        let textHeight = headingHeight+textGap+detailHeight
        // Native application artwork includes transparent padding inside its
        // image bounds, so reserve a slightly larger box than the visible icon.
        let iconSize: CGFloat = (poster ? (compact ? 40 : 72) : compact ? 32 : 36)+(style.scale.factor-1)*12
        let codeWidth = max(compact ? 28 : 34, min(tile || poster ? bounds.width-20 : bounds.width*0.50, CGFloat(address.stringValue.count)*(compact ? 8 : 9)*style.scale.factor+12))
        let keyHeight = (compact ? 12 : 14)*style.scale.factor+(compact ? 10 : 12)
        if keyMap && tile {
            let inset: CGFloat = w < 105 ? 6 : 13
            let letterHeight = ceil(address.intrinsicContentSize.height) + 4
            let letterWidth = min(w-4, max(20, ceil(address.intrinsicContentSize.width) + 6))
            icon.isHidden = false
            if narrowKey {
                let side = max(0, min(w-4, h-letterHeight-10, iconSize))
                address.frame = CGRect(x: 2, y: h-letterHeight-4, width: max(0,w-4), height: letterHeight)
                icon.frame = CGRect(x: (w-side)/2, y: 4, width: side, height: side)
            } else {
                let textWidth = w-inset*2
                let bottom: CGFloat = compact || h < 100 ? 5 : 10
                let wrap = !compact && h >= 110 && style.scale == .standard && textWidth > 100
                let lineBreak: NSLineBreakMode = wrap ? .byWordWrapping : .byTruncatingMiddle
                if heading.lineBreakMode != lineBreak { heading.lineBreakMode = lineBreak }
                let titleHeight = wrap ? min(36, ceil(heading.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: textWidth, height: 36)).height ?? headingHeight)) : headingHeight
                let side = max(0, min(iconSize+7, w-letterWidth-inset*2, h-titleHeight-detailHeight-textGap-bottom-12))
                icon.isHidden = side < 16
                icon.frame = CGRect(x: inset-2, y: h-side-7, width: side, height: side)
                address.frame = CGRect(x: w-letterWidth-inset+3, y: h-letterHeight-9, width: letterWidth, height: letterHeight)
                let offset: CGFloat = isCurrent && !detail.isHidden ? 9 : 0
                heading.frame = CGRect(x: inset, y: bottom+detailHeight+textGap, width: textWidth, height: titleHeight)
                detail.frame = CGRect(x: inset+offset, y: bottom, width: textWidth-offset, height: detailHeight)
            }
            homeMark?.frame = CGRect(x: address.frame.midX-5, y: address.frame.minY-2, width: 10, height: 2)
        } else if poster {
            icon.isHidden = false
            let top: CGFloat = compact ? 6 : 10, gap: CGFloat = compact ? 4 : 6
            icon.frame = CGRect(x:(w-iconSize)/2,y:h-top-iconSize,width:iconSize,height:iconSize)
            heading.frame = CGRect(x:6,y:icon.frame.minY-gap-headingHeight,width:w-12,height:headingHeight)
            address.frame = CGRect(x:(w-codeWidth)/2,y:heading.frame.minY-gap-keyHeight,width:codeWidth,height:keyHeight)
        } else if tile {
            icon.isHidden = w-codeWidth-26 < iconSize
            let topHeight = max(icon.isHidden ? 0 : iconSize,keyHeight)
            let topBottom = h-10-topHeight
            icon.frame = CGRect(x:7,y:topBottom+(topHeight-iconSize)/2,width:iconSize,height:iconSize)
            address.frame = CGRect(x:w-codeWidth-10,y:topBottom+(topHeight-keyHeight)/2,width:codeWidth,height:keyHeight)
            heading.frame = CGRect(x:10,y:topBottom-6-headingHeight,width:w-20,height:headingHeight)
            detail.frame = CGRect(x:10,y:heading.frame.minY-textGap-detailHeight,width:w-20,height:detailHeight)
        } else {
            icon.isHidden = false
            let iconX: CGFloat = compact ? 4 : 7
            let textX = iconX+iconSize+6
            let textY = (h-textHeight)/2
            icon.frame = CGRect(x:iconX,y:(h-iconSize)/2,width:iconSize,height:iconSize)
            address.frame = CGRect(x: w-codeWidth-10, y: (h-keyHeight)/2, width: codeWidth, height: keyHeight)
            heading.frame = CGRect(x:textX,y:textY+detailHeight+textGap,width:max(20,w-codeWidth-textX-24),height:headingHeight)
            detail.frame = CGRect(x:textX,y:textY,width:max(20,w-codeWidth-textX-24),height:detailHeight)
        }
        let badgeSize: CGFloat = 14
        launchBadge.frame = CGRect(x: icon.frame.maxX-badgeSize+2, y: icon.frame.minY-4, width: badgeSize, height: badgeSize)
        if let badge = countBadge, !badge.isHidden {
            let height = ceil(badge.intrinsicContentSize.height) + 2
            let width = min(w-2, max(height, ceil(badge.intrinsicContentSize.width) + 4))
            let right = narrowKey ? w-1 : min(address.frame.minX-2, icon.frame.maxX+width/2)
            let top = narrowKey ? icon.frame.maxY : min(h-2, icon.frame.maxY+4)
            badge.frame = CGRect(x: max(1, right-width), y: max(1, top-height), width: width, height: height)
            badge.layer?.cornerRadius = height/2
        }
        // Long addresses can hide tile artwork. Keep its state marker in the free
        // leading corner rather than hiding the only visual minimized cue with it.
        let minimizedSize: CGFloat = poster && !compact ? 20 : compact ? 12 : 14
        minimizedBadge.frame = CGRect(x: icon.isHidden ? 10 : icon.frame.maxX-minimizedSize,
                                     y: icon.isHidden ? icon.frame.midY-minimizedSize/2 : icon.frame.minY,
                                     width: minimizedSize, height: minimizedSize)
        if keyMap && tile {
            let dot = detail.isHidden ? CGPoint(x: 5, y: 5) : CGPoint(x: heading.frame.minX+2, y: detail.frame.midY-2.5)
            currentDot.frame = CGRect(origin: dot, size: CGSize(width: 5, height: 5))
        } else {
            currentDot.frame = CGRect(x: poster ? 8 : 2, y: poster ? h-12 : (h-4)/2, width: 4, height: 4)
        }
        currentDot.isHidden = (tile && !keyMap) || !isCurrent
    }
    /// Refresh hidden metadata without resetting the retained presentation's highlight,
    /// outline or address treatment. Opening will bind the actual new session state.
    func prepare(_ target: Target, image: NSImage?, tokens: ThemeTokens) {
        bind(target, image: image,
             matches: binding?.matches ?? true, selected: binding?.selected ?? false, tokens: tokens,
             addressOverride: binding?.addressOverride, typed: binding?.typed ?? 0,
             current: binding?.current ?? false, outline: binding?.outline, radius: binding?.radius ?? 7,
             containsMinimizedWindows: binding?.containsMinimizedWindows ?? false,
             related: binding?.related ?? false)
    }
    static func stateText(_ target: Target) -> String {
        if !target.available { return String(localized: "Unavailable") }
        if !target.isRunning { return String(localized: "Launch") }
        if let count = target.keyMapWindowCount, count > 1 { return String(localized: "\(count) windows") }
        return target.minimized ? String(localized: "Minimized") : target.hidden ? String(localized: "Hidden app") : target.elsewhere ? String(localized: "Elsewhere") : ""
    }
    func setRelated(_ related: Bool) {
        guard binding?.related != related else { return }
        binding?.related = related
        applySelection()
    }
    func setRowSelected(_ selected: Bool) {
        guard binding?.selected != selected else { return }
        binding?.selected = selected
        applySelection()
    }
    private func applySelection() {
        guard let binding else { return }
        let selected = binding.selected, tokens = binding.tokens, outline = binding.outline
        let strong = binding.style.strongOutlines || binding.contrast
        if binding.keyMap {
            let card = tokens.surface.mixed(with: tokens.text, amount: 0.065)
            let ink = selected ? tokens.selection.readableText : tokens.text
            layer?.backgroundColor = NSColor(selected ? tokens.selection : card).cgColor
            countBadge?.layer?.backgroundColor = NSColor(selected ? ink : tokens.selection).cgColor
            countBadge?.textColor = NSColor(selected ? tokens.selection : tokens.selection.readableText)
            heading.textColor = NSColor(ink)
            detail.textColor = NSColor(selected || strong || tokens.secondary.contrast(card) < 4.5 ? ink : tokens.secondary)
            currentDot.layer?.backgroundColor = NSColor(selected ? ink : tokens.selection).cgColor
            if binding.tile && binding.typed == 0 {
                let accent = tokens.key.contrast(card) >= 4.5 ? tokens.key : tokens.selection
                let letter = selected || accent.contrast(card) < 4.5 ? ink : accent
                address.layer?.backgroundColor = nil; address.layer?.borderWidth = 0
                address.textColor = NSColor(letter)
                homeMark?.layer?.backgroundColor = NSColor(letter).cgColor
            }
        } else {
            layer?.backgroundColor = (selected ? NSColor(tokens.selection.mixed(with:tokens.surface,amount:0.88)) : themeRowFill(tokens, card: outline != nil)).cgColor
        }
        layer?.borderWidth = strong || binding.related ? 2 : selected || outline != nil ? 1 : 0
        layer?.borderColor = (selected || binding.related ? NSColor(tokens.selection) : outline ?? NSColor.separatorColor).cgColor
        if selected != boundSelected { setAccessibilityValue(selected ? "Selected" : ""); boundSelected = selected }
    }
    func bind(_ target: Target, image: NSImage?, matches: Bool, selected: Bool, tokens: ThemeTokens, addressOverride: String? = nil,
              typed: Int = 0, current: Bool = false, outline: NSColor? = nil, radius: CGFloat = 7,
              containsMinimizedWindows: Bool = false, related: Bool = false) {
        let next = Binding(target: target, image: image.map(ObjectIdentifier.init), matches: matches,
                           selected: selected, related: related, tokens: tokens, addressOverride: addressOverride,
                           typed: typed, current: current, outline: outline, radius: radius,
                           style: style, compact: compact, grouped: grouped, poster: poster, keyMap: keyMap, tile: tile,
                           contrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
                           reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
                           containsMinimizedWindows: containsMinimizedWindows)
        guard next != binding else { return }
        binding = next
        let oldHeading = heading.stringValue, oldDetail = detail.stringValue, oldAddress = address.stringValue
        let scale = style.scale.factor
        let mapTile = keyMap && tile
        let fontsChanged = boundFonts?.compact != compact || boundFonts?.poster != poster || boundFonts?.mapTile != mapTile || boundFonts?.scale != scale
        if fontsChanged {
            heading.font = .systemFont(ofSize:(compact ? (poster ? 10 : 11) : poster ? 12 : 13) * scale,weight:.medium)
            detail.font = .systemFont(ofSize:(compact ? 9 : 11) * scale)
            address.font = keyCapFont(size:(compact ? 12 : 14)*scale)
            let wrap = mapTile && !compact && style.scale == .standard
            heading.cell?.usesSingleLineMode = !wrap
            heading.cell?.wraps = wrap
            heading.maximumNumberOfLines = wrap ? 2 : 1
            heading.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingMiddle
            if mapTile {
                heading.font = .systemFont(ofSize: (compact ? 11 : 14)*scale, weight: .semibold)
                detail.font = .systemFont(ofSize: (compact ? 9 : 12)*scale)
                address.font = keyCapFont(size: (compact ? 12 : 19)*scale)
            }
            boundFonts = (compact, poster, mapTile, scale)
        }
        heading.textColor = NSColor(tokens.text); detail.textColor = NSColor(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? tokens.text : tokens.secondary)
        let strong = style.strongOutlines || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        styleKeyCap(address, tokens: tokens, strong: strong)
        if heading.stringValue != target.title { heading.stringValue = target.title }
        let state = Self.stateText(target)
        let context = target.group.isEmpty || target.group == target.app ? target.app : target.group.hasPrefix(target.app + " · ") ? target.group : target.app + " · " + target.group
        let visibleContext = grouped ? (target.group == target.app ? "" : target.group.replacingOccurrences(of: target.app + " · ", with: "", options: .anchored)) : target.title == target.app && context == target.app ? "" : context
        let detailText = [visibleContext, state].filter { !$0.isEmpty }.joined(separator: " · ")
        // Reel spells out the highlighted item below the strip instead of on every tile.
        detail.isHidden = poster || detailText.isEmpty || (mapTile && bounds.width < 70)
        heading.alignment = poster ? .center : .natural
        if detail.stringValue != detailText { detail.stringValue = detailText }
        let shown = addressOverride ?? target.address, shownText = shown.isEmpty ? "—" : shown.uppercased()
        if typed > 0, typed < shownText.count {
            let centered = NSMutableParagraphStyle(); centered.alignment = .center; centered.lineBreakMode = .byClipping
            let text = NSMutableAttributedString(string: shownText, attributes: [.font: address.font as Any, .foregroundColor: NSColor(tokens.keyText), .paragraphStyle: centered])
            text.addAttribute(.foregroundColor, value: NSColor(tokens.keyText).withAlphaComponent(0.4), range: NSRange(location: 0, length: typed))
            address.attributedStringValue = text
        } else if address.stringValue != shownText || boundTyped { address.stringValue = shownText }
        boundTyped = typed > 0 && typed < shownText.count
        if isCurrent != current && mapTile { needsLayout = true }
        isCurrent = current; currentDot.layer?.backgroundColor = NSColor(tokens.selection).cgColor
        let home = mapTile && (shown == "j" || shown == "f")
        if home && homeMark == nil {
            let mark = NSView()
            mark.wantsLayer = true; mark.layer?.cornerRadius = 1; mark.setAccessibilityElement(false)
            addSubview(mark); homeMark = mark; needsLayout = true
        }
        homeMark?.isHidden = !home
        if let image { if icon.image !== image { icon.image = image } }
        else if !showsPlaceholder || icon.image == nil { icon.image = NSImage(systemSymbolName: "app", accessibilityDescription: nil) }
        showsPlaceholder = image == nil
        launchBadge.isHidden = !target.available || target.isRunning
        launchBadge.contentTintColor = NSColor(tokens.surface)
        launchBadge.layer?.backgroundColor = NSColor(tokens.selection).cgColor
        if let count = target.keyMapWindowCount, count > 1 {
            if countBadge == nil {
                let badge = NSTextField(labelWithString: "")
                badge.alignment = .center; badge.wantsLayer = true; badge.layer?.masksToBounds = true
                badge.setAccessibilityElement(false)
                addSubview(badge); countBadge = badge
            }
            countBadge?.stringValue = String(count)
            countBadge?.font = .monospacedDigitSystemFont(ofSize: compact ? 9 : 11, weight: .bold)
            countBadge?.isHidden = false
        } else { countBadge?.isHidden = true }
        minimizedBadge.isHidden = !target.available || !target.isRunning || !(target.minimized || containsMinimizedWindows)
        minimizedBadge.apply(tokens, strong: strong)
        alphaValue = matches && !((poster || keyMap) && !target.available) ? 1 : keyMap ? 0.28 : 0.4
        if keyMap && matches && !target.isRunning { alphaValue = target.available ? 0.68 : 0.4 }
        isEnabled = target.available && (!keyMap || matches)
        layer?.cornerRadius = radius
        applySelection()
        // Tooltip and accessibility registration are the costly part of a rebind; most frames
        // only move the highlight, so they are rewritten only when their text changed.
        let minimizedContext = containsMinimizedWindows ? String(localized: "Contains minimized windows") : ""
        let spokenState = [state, minimizedContext].filter { !$0.isEmpty }.joined(separator: ", ")
        let tip = "\(context) — \(target.title) · \(target.address.uppercased())\(spokenState.isEmpty ? "" : " · " + spokenState)"
        if tip != boundToolTip { toolTip = tip; boundToolTip = tip }
        let filteredSuffix = matches ? "" : String(localized: ", filtered out")
        let spoken = "\(target.address.uppercased()), \(context), \(target.title)\(spokenState.isEmpty ? "" : ", " + spokenState)\(filteredSuffix)"
        if spoken != boundSpoken { setAccessibilityLabel(spoken); boundSpoken = spoken }
        if target.address != boundAddress { setAccessibilityIdentifier("target-\(target.address)"); boundAddress = target.address }
        currentDot.isHidden = (tile && !keyMap) || !current
        if fontsChanged || oldHeading != heading.stringValue || oldDetail != detail.stringValue || oldAddress != address.stringValue {
            needsLayout = true
        }
    }
}

extension NSColor {
    convenience init(_ rgb: RGB) { self.init(srgbRed:rgb.r,green:rgb.g,blue:rgb.b,alpha:1) }
    var rgb: RGB { let c = usingColorSpace(.sRGB) ?? .black; return RGB(r:c.redComponent,g:c.greenComponent,b:c.blueComponent) }
}

struct EventRoute: @unchecked Sendable { let event: NSEvent? }
