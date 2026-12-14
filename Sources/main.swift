import Cocoa
import WebKit

// MARK: - Split Tree Model & Persistence

enum SplitAxis: String, Codable {
    case horizontal // Left | Right (NSSplitView.isVertical = true, ⌘D)
    case vertical   // Top / Bottom (NSSplitView.isVertical = false, ⌘⇧D)
}

enum ColumnAlign: String, Codable {
    case auto
    case top
    case center
}

struct SavedNode: Codable {
    var axis: SplitAxis?
    var ratio: Double?
    var first: [SavedNode]? // Single-element array to avoid indirect struct issues
    var second: [SavedNode]?
    var url: String?
    var lock16by9: Bool?
    var columnAlign: ColumnAlign?
    var virtualWidth: Double? // 0 = native 100%, 1280 = 720p desktop, 1920 = 1080p desktop

    static func leaf(url: String, lock16by9: Bool = false, columnAlign: ColumnAlign = .auto, virtualWidth: CGFloat = 1280) -> SavedNode {
        SavedNode(
            axis: nil,
            ratio: nil,
            first: nil,
            second: nil,
            url: url,
            lock16by9: lock16by9 ? true : nil,
            columnAlign: columnAlign == .auto ? nil : columnAlign,
            virtualWidth: Double(virtualWidth)
        )
    }

    static func branch(axis: SplitAxis, ratio: Double, first: SavedNode, second: SavedNode) -> SavedNode {
        SavedNode(axis: axis, ratio: ratio, first: [first], second: [second], url: nil, lock16by9: nil, columnAlign: nil, virtualWidth: nil)
    }
}

final class SplitNode {
    weak var parent: SplitNode?
    var axis: SplitAxis?
    var ratio: CGFloat = 0.5
    var first: SplitNode?
    var second: SplitNode?
    var pane: WebPaneView?
    var lock16by9: Bool = false
    var columnAlign: ColumnAlign = .auto

    var isLeaf: Bool { pane != nil }

    init(pane: WebPaneView, lock16by9: Bool = false, columnAlign: ColumnAlign = .auto) {
        self.pane = pane
        self.lock16by9 = lock16by9
        self.columnAlign = columnAlign
    }

    init(axis: SplitAxis, first: SplitNode, second: SplitNode, ratio: CGFloat = 0.5) {
        self.axis = axis
        self.first = first
        self.second = second
        self.ratio = ratio
        first.parent = self
        second.parent = self
    }

    func allLeaves() -> [SplitNode] {
        if isLeaf { return [self] }
        return (first?.allLeaves() ?? []) + (second?.allLeaves() ?? [])
    }

    /// Collect consecutive vertical stack items so a column of 2, 3, ... panes can share adaptive 16:9 layout
    func verticalChainItems() -> [SplitNode] {
        if !isLeaf && axis == .vertical {
            return (first?.verticalChainItems() ?? []) + (second?.verticalChainItems() ?? [])
        }
        return [self]
    }

    func isAllLocked16by9VerticalColumn() -> Bool {
        let items = verticalChainItems()
        return !items.isEmpty && items.allSatisfy { $0.isLeaf && $0.lock16by9 }
    }

    func toSavedNode() -> SavedNode {
        if let pane = pane {
            return .leaf(url: pane.currentURLString, lock16by9: lock16by9, columnAlign: columnAlign, virtualWidth: pane.virtualWidth)
        }
        let f = first?.toSavedNode() ?? .leaf(url: "")
        let s = second?.toSavedNode() ?? .leaf(url: "")
        return .branch(axis: axis ?? .horizontal, ratio: Double(ratio), first: f, second: s)
    }
}

final class AppState {
    static let shared = AppState()
    private let key = "panebrowserSplitTreeV2"

    func saveTree(_ root: SplitNode) {
        let saved = root.toSavedNode()
        if let data = try? JSONEncoder().encode(saved) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    func loadTree() -> SavedNode? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(SavedNode.self, from: data)
    }
}

// MARK: - Deterministic Ratio SplitView (Replaces NSSplitView)

final class SplitDividerHandle: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    let isVerticalDivider: Bool // true = left|right drag, false = top/bottom drag
    var onDragDelta: ((CGPoint) -> Void)?
    var onDragEnd: (() -> Void)?
    private let visualLine = NSView()
    private var trackingArea: NSTrackingArea?

    init(isVerticalDivider: Bool) {
        self.isVerticalDivider = isVerticalDivider
        super.init(frame: .zero)
        wantsLayer = true
        visualLine.wantsLayer = true
        visualLine.layer?.backgroundColor = NSColor(calibratedWhite: 0.16, alpha: 1.0).cgColor
        addSubview(visualLine)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let lineThick: CGFloat = 2.0
        if isVerticalDivider {
            visualLine.frame = NSRect(x: (bounds.width - lineThick) / 2.0, y: 0, width: lineThick, height: bounds.height)
        } else {
            visualLine.frame = NSRect(x: 0, y: (bounds.height - lineThick) / 2.0, width: bounds.width, height: lineThick)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        let cursor: NSCursor = isVerticalDivider ? .resizeLeftRight : .resizeUpDown
        addCursorRect(bounds, cursor: cursor)
    }

    override func mouseEntered(with event: NSEvent) {
        visualLine.layer?.backgroundColor = NSColor(calibratedRed: 0.35, green: 0.62, blue: 1.0, alpha: 0.7).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        visualLine.layer?.backgroundColor = NSColor(calibratedWhite: 0.16, alpha: 1.0).cgColor
    }

    override func mouseDown(with event: NSEvent) {
        let cursor: NSCursor = isVerticalDivider ? .resizeLeftRight : .resizeUpDown
        cursor.push()
        defer { NSCursor.pop() }

        while let nextEvent = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if nextEvent.type == .leftMouseUp {
                onDragEnd?()
                break
            }
            if let sv = superview {
                let loc = sv.convert(nextEvent.locationInWindow, from: nil)
                onDragDelta?(loc)
            }
        }
    }
}

final class RatioSplitView: NSView {
    private let node: SplitNode
    private let firstView: NSView
    private let secondView: NSView
    private let dividerHandle: SplitDividerHandle
    private let dividerVisualThickness: CGFloat = 2.0
    private let dividerHitThickness: CGFloat = 8.0
    var onRatioCommitted: (() -> Void)?

    init(node: SplitNode, firstView: NSView, secondView: NSView) {
        self.node = node
        self.firstView = firstView
        self.secondView = secondView
        let isLeftRight = (node.axis == .horizontal)
        self.dividerHandle = SplitDividerHandle(isVerticalDivider: isLeftRight)
        super.init(frame: .zero)

        firstView.translatesAutoresizingMaskIntoConstraints = true
        firstView.autoresizingMask = []
        secondView.translatesAutoresizingMaskIntoConstraints = true
        secondView.autoresizingMask = []
        dividerHandle.translatesAutoresizingMaskIntoConstraints = true
        dividerHandle.autoresizingMask = []

        addSubview(firstView)
        addSubview(secondView)
        addSubview(dividerHandle)

        dividerHandle.onDragDelta = { [weak self] pointInSplit in
            guard let self = self else { return }
            let total = (self.node.axis == .horizontal) ? self.bounds.width : self.bounds.height
            guard total > 40 else { return }
            let rawRatio: CGFloat
            if self.node.axis == .horizontal {
                rawRatio = pointInSplit.x / total
            } else {
                // macOS Y is bottom-up, firstView is on top
                rawRatio = (total - pointInSplit.y) / total
            }
            let minRatio = min(0.25, 60.0 / total)
            self.node.ratio = max(minRatio, min(1.0 - minRatio, rawRatio))
            self.needsLayout = true
            self.layoutSubtreeIfNeeded()
        }

        dividerHandle.onDragEnd = { [weak self] in
            self?.onRatioCommitted?()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let W = bounds.width
        let H = bounds.height
        guard W > 0, H > 0 else { return }

        let d = dividerVisualThickness
        let hit = dividerHitThickness

        if node.axis == .horizontal {
            let usable = max(0, W - d)
            let clampedRatio = max(0.05, min(0.95, node.ratio))
            let firstW = round(usable * clampedRatio)
            let secondW = max(0, usable - firstW)
            firstView.frame = NSRect(x: 0, y: 0, width: firstW, height: H)
            secondView.frame = NSRect(x: firstW + d, y: 0, width: secondW, height: H)
            dividerHandle.frame = NSRect(x: firstW - (hit - d) / 2.0, y: 0, width: hit, height: H)
        } else {
            let usable = max(0, H - d)
            let clampedRatio = max(0.05, min(0.95, node.ratio))
            let firstH = round(usable * clampedRatio)
            let secondH = max(0, usable - firstH)
            // firstView on top, secondView on bottom
            firstView.frame = NSRect(x: 0, y: secondH + d, width: W, height: firstH)
            secondView.frame = NSRect(x: 0, y: 0, width: W, height: secondH)
            dividerHandle.frame = NSRect(x: 0, y: secondH - (hit - d) / 2.0, width: W, height: hit)
        }
    }
}

// MARK: - Adaptive 16:9 Column View & Empty Slot

final class AdaptiveSlotView: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    var onAddPane: (() -> Void)?
    private let addButton = NSButton()
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedRed: 0.055, green: 0.055, blue: 0.07, alpha: 1.0).cgColor

        addButton.translatesAutoresizingMaskIntoConstraints = false
        addButton.bezelStyle = .regularSquare
        addButton.isBordered = false
        addButton.wantsLayer = true
        addButton.layer?.cornerRadius = 16
        addButton.layer?.backgroundColor = NSColor(calibratedWhite: 0.16, alpha: 0.85).cgColor
        addButton.target = self
        addButton.action = #selector(addClicked)
        addButton.toolTip = "在此空位添加新窗口"
        if let img = NSImage(systemSymbolName: "plus", accessibilityDescription: "添加新窗口") {
            let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            addButton.image = img.withSymbolConfiguration(cfg)
        }
        addButton.contentTintColor = NSColor(calibratedWhite: 0.78, alpha: 1.0)
        addButton.alphaValue = 0.14
        addSubview(addButton)

        NSLayoutConstraint.activate([
            addButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            addButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: 32),
            addButton.heightAnchor.constraint(equalToConstant: 32)
        ])

        let ctxMenu = NSMenu()
        let addItem = NSMenuItem(title: "在此空位添加新窗口", action: #selector(addClicked), keyEquivalent: "")
        addItem.target = self
        ctxMenu.addItem(addItem)
        self.menu = ctxMenu
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            addButton.animator().alphaValue = 1.0
        }
    }

    override func mouseExited(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            addButton.animator().alphaValue = 0.14
        }
    }

    @objc private func addClicked() {
        onAddPane?()
    }
}

final class AspectColumnView: NSView {
    struct Item {
        let view: NSView
        let lock16by9: Bool
    }

    private let items: [Item]
    private let align: ColumnAlign
    private let dividers: [NSView]
    private let topSlot = AdaptiveSlotView()
    private let bottomSlot = AdaptiveSlotView()
    private let topDivider = NSView()
    private let bottomDivider = NSView()
    private let dividerHeight: CGFloat = 2.0

    var onAddAtTop: (() -> Void)? {
        didSet { topSlot.onAddPane = onAddAtTop }
    }
    var onAddAtBottom: (() -> Void)? {
        didSet { bottomSlot.onAddPane = onAddAtBottom }
    }

    init(items: [Item], align: ColumnAlign) {
        self.items = items
        self.align = align
        var divs: [NSView] = []
        for _ in 0..<max(0, items.count - 1) {
            let d = NSView()
            d.wantsLayer = true
            d.layer?.backgroundColor = NSColor(calibratedWhite: 0.16, alpha: 1.0).cgColor
            divs.append(d)
        }
        self.dividers = divs
        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedRed: 0.055, green: 0.055, blue: 0.07, alpha: 1.0).cgColor

        topDivider.wantsLayer = true
        topDivider.layer?.backgroundColor = NSColor(calibratedWhite: 0.16, alpha: 1.0).cgColor
        bottomDivider.wantsLayer = true
        bottomDivider.layer?.backgroundColor = NSColor(calibratedWhite: 0.16, alpha: 1.0).cgColor

        addSubview(topSlot)
        addSubview(topDivider)
        for item in items {
            item.view.translatesAutoresizingMaskIntoConstraints = true
            item.view.autoresizingMask = []
            addSubview(item.view)
        }
        for d in dividers {
            addSubview(d)
        }
        addSubview(bottomDivider)
        addSubview(bottomSlot)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let W = bounds.width
        let H = bounds.height
        guard W > 0, H > 0, !items.isEmpty else { return }

        let aspectH = round(W * 9.0 / 16.0)
        let lockedCount = items.filter { $0.lock16by9 }.count
        let unlockedCount = items.count - lockedCount
        let innerDividerH = CGFloat(max(0, items.count - 1)) * dividerHeight
        let availableH = max(0, H - innerDividerH)

        var heights: [CGFloat] = Array(repeating: 0, count: items.count)
        let useCentered: Bool = (align == .center) || (align == .auto && items.count == 1)

        var topSlotH: CGFloat = 0
        var bottomSlotH: CGFloat = 0

        if unlockedCount == 0 {
            let needed = CGFloat(lockedCount) * aspectH
            let extra = availableH - needed
            if useCentered && extra >= (dividerHeight * 2 + 48) {
                for i in 0..<items.count { heights[i] = aspectH }
                let usableExtra = extra - dividerHeight * 2
                topSlotH = floor(usableExtra / 2.0)
                bottomSlotH = usableExtra - topSlotH
            } else if !useCentered && extra >= (dividerHeight + 24) {
                for i in 0..<items.count { heights[i] = aspectH }
                bottomSlotH = extra - dividerHeight
            } else {
                // Smoothly fit all locked panes without collapsing any pane
                let each = max(40, availableH / CGFloat(items.count))
                for i in 0..<items.count { heights[i] = each }
            }
        } else {
            let minPerUnlocked: CGFloat = 60
            let maxForLocked = max(CGFloat(lockedCount) * 40, availableH - CGFloat(unlockedCount) * minPerUnlocked)
            let desiredLockedTotal = CGFloat(lockedCount) * aspectH
            let actualLockedTotal = min(desiredLockedTotal, maxForLocked)
            let lockedEach = lockedCount > 0 ? (actualLockedTotal / CGFloat(lockedCount)) : 0
            let unlockedEach = max(40, (availableH - actualLockedTotal) / CGFloat(unlockedCount))
            for i in 0..<items.count {
                heights[i] = items[i].lock16by9 ? lockedEach : unlockedEach
            }
        }

        // Top-down placement (macOS origin is bottom-left)
        var cursorY = H

        if topSlotH > 0 {
            cursorY -= topSlotH
            topSlot.isHidden = false
            topSlot.frame = NSRect(x: 0, y: cursorY, width: W, height: topSlotH)
            cursorY -= dividerHeight
            topDivider.isHidden = false
            topDivider.frame = NSRect(x: 0, y: cursorY, width: W, height: dividerHeight)
        } else {
            topSlot.isHidden = true
            topDivider.isHidden = true
        }

        for i in 0..<items.count {
            let h = heights[i]
            cursorY -= h
            items[i].view.frame = NSRect(x: 0, y: cursorY, width: W, height: h)
            if i < items.count - 1 {
                cursorY -= dividerHeight
                dividers[i].isHidden = false
                dividers[i].frame = NSRect(x: 0, y: cursorY, width: W, height: dividerHeight)
            }
        }

        if bottomSlotH > 0 {
            cursorY -= dividerHeight
            bottomDivider.isHidden = false
            bottomDivider.frame = NSRect(x: 0, y: cursorY, width: W, height: dividerHeight)
            bottomSlot.isHidden = false
            bottomSlot.frame = NSRect(x: 0, y: 0, width: W, height: max(0, cursorY))
        } else {
            bottomDivider.isHidden = true
            bottomSlot.isHidden = true
        }
    }
}

// MARK: - Padded TextFieldCell

final class PaddedTextFieldCell: NSTextFieldCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        return rect.insetBy(dx: 10, dy: 6)
    }
    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: rect.insetBy(dx: 10, dy: 6), in: controlView, editor: textObj, delegate: delegate, event: event)
    }
    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: rect.insetBy(dx: 10, dy: 6), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }
}

// MARK: - Web Pane View

protocol WebPaneDelegate: AnyObject {
    func webPaneDidActivate(_ pane: WebPaneView)
    func webPane(_ pane: WebPaneView, didUpdateURL urlString: String)
    func webPaneRequestSplitRight(_ pane: WebPaneView)
    func webPaneRequestSplitDown(_ pane: WebPaneView)
    func webPaneRequestClose(_ pane: WebPaneView)
    func webPaneRequestToggleTopBar(_ pane: WebPaneView)
    func webPaneRequestToggleLock16by9(_ pane: WebPaneView)
    func webPaneIsLock16by9(_ pane: WebPaneView) -> Bool
    func webPaneRequestToggleColumnAlign(_ pane: WebPaneView)
    func webPaneIsColumnCentered(_ pane: WebPaneView) -> Bool
    func webPaneDidChangeVirtualWidth(_ pane: WebPaneView)
    func webPaneRequestSwap(_ pane: WebPaneView)
}

final class PaneBrowserView: WKWebView {
    weak var ownerPane: WebPaneView?

    override func rightMouseDown(with event: NSEvent) {
        ownerPane?.activateFromContextMenu()
        if event.modifierFlags.contains(.option), let menu = ownerPane?.makePaneContextMenu() {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        super.rightMouseDown(with: event)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        ownerPane?.activateFromContextMenu()
        if let items = ownerPane?.makePaneMenuItems() {
            let sep = NSMenuItem.separator()
            for (idx, item) in items.enumerated() {
                menu.insertItem(item, at: idx)
            }
            menu.insertItem(sep, at: items.count)
        }
        super.willOpenMenu(menu, with: event)
    }
}

final class SwapOverlayView: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    var onSelect: (() -> Void)?
    private let badge = NSView()
    private let iconView = NSImageView()
    private var trackingArea: NSTrackingArea?
    private let isSource: Bool

    init(isSource: Bool) {
        self.isSource = isSource
        super.init(frame: .zero)
        wantsLayer = true
        if isSource {
            layer?.backgroundColor = NSColor(calibratedRed: 0.22, green: 0.50, blue: 0.95, alpha: 0.14).cgColor
            layer?.borderWidth = 2.5
            layer?.borderColor = NSColor(calibratedRed: 0.35, green: 0.65, blue: 1.0, alpha: 0.95).cgColor
        } else {
            layer?.backgroundColor = NSColor(calibratedWhite: 0.0, alpha: 0.32).cgColor
            layer?.borderWidth = 1.5
            layer?.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.25).cgColor

            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.wantsLayer = true
            badge.layer?.cornerRadius = 22
            badge.layer?.backgroundColor = NSColor(calibratedRed: 0.14, green: 0.16, blue: 0.22, alpha: 0.92).cgColor
            badge.layer?.borderWidth = 1
            badge.layer?.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.25).cgColor
            addSubview(badge)

            iconView.translatesAutoresizingMaskIntoConstraints = false
            if let img = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: "交换") {
                let cfg = NSImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
                iconView.image = img.withSymbolConfiguration(cfg)
            }
            iconView.contentTintColor = .white
            badge.addSubview(iconView)

            NSLayoutConstraint.activate([
                badge.centerXAnchor.constraint(equalTo: centerXAnchor),
                badge.centerYAnchor.constraint(equalTo: centerYAnchor),
                badge.widthAnchor.constraint(equalToConstant: 44),
                badge.heightAnchor.constraint(equalToConstant: 44),
                iconView.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
                iconView.centerYAnchor.constraint(equalTo: badge.centerYAnchor)
            ])
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isSource else { return }
        layer?.backgroundColor = NSColor(calibratedRed: 0.22, green: 0.50, blue: 0.95, alpha: 0.25).cgColor
        layer?.borderColor = NSColor(calibratedRed: 0.40, green: 0.72, blue: 1.0, alpha: 0.95).cgColor
        layer?.borderWidth = 2.5
        badge.layer?.backgroundColor = NSColor(calibratedRed: 0.22, green: 0.50, blue: 0.95, alpha: 0.95).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        guard !isSource else { return }
        layer?.backgroundColor = NSColor(calibratedWhite: 0.0, alpha: 0.32).cgColor
        layer?.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.25).cgColor
        layer?.borderWidth = 1.5
        badge.layer?.backgroundColor = NSColor(calibratedRed: 0.14, green: 0.16, blue: 0.22, alpha: 0.92).cgColor
    }

    override func mouseDown(with event: NSEvent) {
        onSelect?()
    }
}

final class WebPaneView: NSView, WKNavigationDelegate, WKUIDelegate, NSTextFieldDelegate {
    let id = UUID()
    weak var delegate: WebPaneDelegate?

    private let scaleHost = NSView()
    let webView: PaneBrowserView
    private let borderLayer = CALayer()
    private let emptyContainer = NSView()
    private let emptyField = NSTextField()
    private var swapOverlay: SwapOverlayView?

    private(set) var currentURLString: String = ""
    var virtualWidth: CGFloat = 1280 {
        didSet { updateVirtualViewport() }
    }
    private var manualZoom: CGFloat = 1.0
    var isFocusedPane: Bool = false {
        didSet { updateBorder() }
    }

    init(configuration: WKWebViewConfiguration) {
        self.webView = PaneBrowserView(frame: .zero, configuration: configuration)
        super.init(frame: .zero)

        self.webView.ownerPane = self
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedRed: 0.07, green: 0.07, blue: 0.09, alpha: 1.0).cgColor

        setupWebView()
        setupEmptyState()
        setupBorder()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupWebView() {
        scaleHost.wantsLayer = true
        scaleHost.layer?.masksToBounds = true
        addSubview(scaleHost)

        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = []
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"
        webView.allowsBackForwardNavigationGestures = true
        if #available(macOS 13.3, *) {
            webView.isInspectable = true
        }
        scaleHost.addSubview(webView)
    }

    private func setupEmptyState() {
        emptyContainer.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.wantsLayer = true
        emptyContainer.layer?.backgroundColor = NSColor(calibratedRed: 0.08, green: 0.08, blue: 0.10, alpha: 1.0).cgColor
        emptyContainer.menu = makePaneContextMenu()
        addSubview(emptyContainer)

        emptyField.translatesAutoresizingMaskIntoConstraints = false
        emptyField.isBezeled = false
        emptyField.drawsBackground = true
        emptyField.backgroundColor = NSColor(calibratedWhite: 0.14, alpha: 1.0)
        emptyField.focusRingType = .none
        emptyField.wantsLayer = true
        emptyField.layer?.cornerRadius = 8
        emptyField.layer?.borderWidth = 1
        emptyField.layer?.borderColor = NSColor(calibratedWhite: 0.24, alpha: 1.0).cgColor
        emptyField.delegate = self

        let paddedCell = PaddedTextFieldCell(textCell: "")
        paddedCell.placeholderString = "输入网址回车，例如 live.bilibili.com/..."
        paddedCell.isEditable = true
        paddedCell.isSelectable = true
        paddedCell.isScrollable = true
        paddedCell.drawsBackground = false
        paddedCell.textColor = .white
        paddedCell.font = NSFont.systemFont(ofSize: 13)
        emptyField.cell = paddedCell

        emptyContainer.addSubview(emptyField)

        NSLayoutConstraint.activate([
            emptyContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            emptyContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            emptyContainer.topAnchor.constraint(equalTo: topAnchor),
            emptyContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            emptyField.centerXAnchor.constraint(equalTo: emptyContainer.centerXAnchor),
            emptyField.centerYAnchor.constraint(equalTo: emptyContainer.centerYAnchor),
            emptyField.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
            emptyField.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),
            emptyField.leadingAnchor.constraint(greaterThanOrEqualTo: emptyContainer.leadingAnchor, constant: 20),
            emptyField.trailingAnchor.constraint(lessThanOrEqualTo: emptyContainer.trailingAnchor, constant: -20),
            emptyField.heightAnchor.constraint(equalToConstant: 34)
        ])
    }

    private func setupBorder() {
        borderLayer.borderWidth = 0
        borderLayer.borderColor = NSColor(calibratedRed: 0.35, green: 0.62, blue: 1.0, alpha: 0.85).cgColor
        borderLayer.zPosition = 100
        layer?.addSublayer(borderLayer)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        borderLayer.frame = bounds
        CATransaction.commit()
        swapOverlay?.frame = bounds
        updateVirtualViewport()
    }

    func showSwapOverlay(isSource: Bool, onSelect: @escaping () -> Void) {
        hideSwapOverlay()
        let overlay = SwapOverlayView(isSource: isSource)
        overlay.frame = bounds
        overlay.onSelect = onSelect
        addSubview(overlay)
        swapOverlay = overlay
    }

    func hideSwapOverlay() {
        swapOverlay?.removeFromSuperview()
        swapOverlay = nil
    }

    private func updateVirtualViewport() {
        let w = bounds.width
        let h = bounds.height
        guard w > 10, h > 10 else { return }

        scaleHost.frame = bounds

        if virtualWidth > 0 && w < virtualWidth {
            // True HiRes downscaling: render WKWebView at full virtualWidth (pageZoom = 1.0),
            // and let AppKit/CoreAnimation scale the rendered surface into the pane frame.
            let scale = w / virtualWidth
            let logicalH = h / scale
            scaleHost.setBoundsSize(NSSize(width: virtualWidth, height: logicalH))
            webView.frame = NSRect(x: 0, y: 0, width: virtualWidth, height: logicalH)
            if abs(webView.pageZoom - 1.0) > 0.005 {
                webView.pageZoom = 1.0
            }
        } else {
            scaleHost.setBoundsSize(NSSize(width: w, height: h))
            webView.frame = NSRect(x: 0, y: 0, width: w, height: h)
            let z = (virtualWidth == 0) ? manualZoom : 1.0
            if abs(webView.pageZoom - z) > 0.005 {
                webView.pageZoom = z
            }
        }
    }

    private func updateBorder() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        borderLayer.borderWidth = isFocusedPane ? 1.5 : 0
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit != nil {
            let type = NSApp.currentEvent?.type
            if type == .leftMouseDown || type == .rightMouseDown {
                delegate?.webPaneDidActivate(self)
            }
        }
        return hit
    }

    func activateFromContextMenu() {
        delegate?.webPaneDidActivate(self)
    }

    func makePaneMenuItems() -> [NSMenuItem] {
        let splitRight = NSMenuItem(title: "向右分屏", action: #selector(ctxSplitRight), keyEquivalent: "")
        splitRight.target = self
        let splitDown = NSMenuItem(title: "向下分屏", action: #selector(ctxSplitDown), keyEquivalent: "")
        splitDown.target = self
        let swapItem = NSMenuItem(title: "交换位置", action: #selector(ctxSwap), keyEquivalent: "")
        swapItem.target = self
        let close = NSMenuItem(title: "关闭当前格", action: #selector(ctxClose), keyEquivalent: "")
        close.target = self
        let lock16 = NSMenuItem(title: "锁定 16:9 比例", action: #selector(ctxToggleLock16by9), keyEquivalent: "")
        lock16.target = self
        let isLocked = (delegate?.webPaneIsLock16by9(self) == true)
        lock16.state = isLocked ? .on : .off

        let vw1280 = NSMenuItem(title: "虚拟分辨率: 1280 (推荐)", action: #selector(ctxVirtual1280), keyEquivalent: "")
        vw1280.target = self
        vw1280.state = (virtualWidth == 1280) ? .on : .off
        let vw1920 = NSMenuItem(title: "虚拟分辨率: 1920 (1080P)", action: #selector(ctxVirtual1920), keyEquivalent: "")
        vw1920.target = self
        vw1920.state = (virtualWidth == 1920) ? .on : .off
        let vwNative = NSMenuItem(title: "原始比例 (关闭虚拟缩放)", action: #selector(ctxVirtualOff), keyEquivalent: "")
        vwNative.target = self
        vwNative.state = (virtualWidth == 0) ? .on : .off

        let reloadItem = NSMenuItem(title: "刷新页面", action: #selector(ctxReload), keyEquivalent: "")
        reloadItem.target = self
        let toggleBar = NSMenuItem(title: "隐藏 / 显示顶栏", action: #selector(ctxToggleTopBar), keyEquivalent: "")
        toggleBar.target = self

        var items: [NSMenuItem] = [splitRight, splitDown, swapItem, close, .separator(), lock16]
        if isLocked {
            let isCentered = (delegate?.webPaneIsColumnCentered(self) == true)
            let alignItem = NSMenuItem(title: isCentered ? "改为靠顶对齐" : "改为垂直居中", action: #selector(ctxToggleColumnAlign), keyEquivalent: "")
            alignItem.target = self
            items.append(alignItem)
        }
        items.append(contentsOf: [.separator(), vw1280, vw1920, vwNative, .separator(), reloadItem, toggleBar])
        return items
    }

    func makePaneContextMenu() -> NSMenu {
        let menu = NSMenu()
        for item in makePaneMenuItems() {
            menu.addItem(item)
        }
        return menu
    }

    @objc private func ctxSplitRight() { delegate?.webPaneRequestSplitRight(self) }
    @objc private func ctxSplitDown() { delegate?.webPaneRequestSplitDown(self) }
    @objc private func ctxSwap() { delegate?.webPaneRequestSwap(self) }
    @objc private func ctxClose() { delegate?.webPaneRequestClose(self) }
    @objc private func ctxReload() { reload() }
    @objc private func ctxZoomIn() { zoomIn() }
    @objc private func ctxZoomOut() { zoomOut() }
    @objc private func ctxZoomReset() { resetZoom() }
    @objc private func ctxToggleTopBar() { delegate?.webPaneRequestToggleTopBar(self) }
    @objc private func ctxToggleLock16by9() { delegate?.webPaneRequestToggleLock16by9(self) }
    @objc private func ctxToggleColumnAlign() { delegate?.webPaneRequestToggleColumnAlign(self) }
    @objc private func ctxVirtual1280() { virtualWidth = 1280; delegate?.webPaneDidChangeVirtualWidth(self) }
    @objc private func ctxVirtual1920() { virtualWidth = 1920; delegate?.webPaneDidChangeVirtualWidth(self) }
    @objc private func ctxVirtualOff() { virtualWidth = 0; manualZoom = 1.0; updateVirtualViewport(); delegate?.webPaneDidChangeVirtualWidth(self) }

    func zoomIn() {
        virtualWidth = 0
        manualZoom = min(2.5, webView.pageZoom + 0.1)
        updateVirtualViewport()
        delegate?.webPaneDidChangeVirtualWidth(self)
    }
    func zoomOut() {
        virtualWidth = 0
        manualZoom = max(0.15, webView.pageZoom - 0.1)
        updateVirtualViewport()
        delegate?.webPaneDidChangeVirtualWidth(self)
    }
    func resetZoom() {
        virtualWidth = 1280
        manualZoom = 1.0
        updateVirtualViewport()
        delegate?.webPaneDidChangeVirtualWidth(self)
    }

    func focusEmptyInputIfNeeded() {
        if currentURLString.isEmpty {
            window?.makeFirstResponder(emptyField)
        }
    }

    func load(rawInput: String) {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            currentURLString = ""
            emptyContainer.isHidden = false
            webView.loadHTMLString("", baseURL: nil)
            delegate?.webPane(self, didUpdateURL: "")
            return
        }

        let normalized = trimmed.contains("://") ? trimmed : "https://" + trimmed
        let url = URL(string: normalized) ?? normalized.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap { URL(string: $0) }
        guard let validURL = url else { return }
        currentURLString = validURL.absoluteString
        emptyContainer.isHidden = true
        webView.load(URLRequest(url: validURL))
        delegate?.webPane(self, didUpdateURL: currentURLString)
    }

    func teardown() {
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
        removeFromSuperview()
    }

    func reload() {
        if !currentURLString.isEmpty { webView.reload() }
    }

    func goBack() {
        if webView.canGoBack { webView.goBack() }
    }

    func goForward() {
        if webView.canGoForward { webView.goForward() }
    }

    // MARK: NSTextFieldDelegate
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            load(rawInput: emptyField.stringValue)
            window?.makeFirstResponder(webView)
            return true
        }
        return false
    }

    // MARK: WKNavigationDelegate
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let urlStr = webView.url?.absoluteString, urlStr != "about:blank" {
            currentURLString = urlStr
            emptyContainer.isHidden = true
            delegate?.webPane(self, didUpdateURL: urlStr)
        }
    }

    // MARK: WKUIDelegate
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}

// MARK: - Main Window Controller

final class MainWindowController: NSWindowController, WebPaneDelegate, NSTextFieldDelegate {
    private let sharedConfig: WKWebViewConfiguration
    private var rootNode: SplitNode?
    private var activeNode: SplitNode?

    private let rootView = NSView()
    private let topBar = NSView()
    private var topBarHeightConstraint: NSLayoutConstraint!
    private var isTopBarHidden = false

    private let urlField = NSTextField()
    private var lockAspectBtn: NSButton!
    private var swapBtn: NSButton!
    private var swapSourceNode: SplitNode?
    private var swapKeyMonitor: Any?
    private let contentContainer = NSView()
    private var mountedView: NSView?

    init(initialURLs: [String]?) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore.default()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsAirPlayForMediaPlayback = true
        config.preferences.isElementFullscreenEnabled = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        let ucc = WKUserContentController()
        let mediaDevicesOnly = """
        if (!navigator.mediaDevices) {
          Object.defineProperty(navigator, 'mediaDevices', {
            value: {
              enumerateDevices: function() { return Promise.resolve([]); },
              getUserMedia: function() { return Promise.reject(new Error('NotAllowedError')); },
              addEventListener: function() {},
              removeEventListener: function() {}
            },
            configurable: true
          });
        }
        """
        ucc.addUserScript(WKUserScript(source: mediaDevicesOnly, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController = ucc
        self.sharedConfig = config

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1280, height: 800)
        let window = NSWindow(
            contentRect: screenFrame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.backgroundColor = NSColor(calibratedRed: 0.07, green: 0.07, blue: 0.09, alpha: 1.0)
        window.appearance = NSAppearance(named: .darkAqua)
        window.setFrameAutosaveName("PaneBrowserMainWindow")
        window.minSize = NSSize(width: 400, height: 280)

        super.init(window: window)
        setupUI()

        if let passed = initialURLs, !passed.isEmpty {
            rootNode = buildTreeFromURLs(passed)
        } else if let saved = AppState.shared.loadTree() {
            rootNode = buildNode(from: saved)
        } else {
            rootNode = SplitNode(pane: makePane())
        }

        if let firstLeaf = rootNode?.allLeaves().first {
            activeNode = firstLeaf
            rebuildViewHierarchy()
            selectNode(firstLeaf)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func makePane(url: String = "", virtualWidth: CGFloat = 1280) -> WebPaneView {
        let pane = WebPaneView(configuration: sharedConfig)
        pane.virtualWidth = virtualWidth
        if !url.isEmpty {
            pane.load(rawInput: url)
        }
        pane.delegate = self
        return pane
    }

    private func buildTreeFromURLs(_ urls: [String]) -> SplitNode {
        if urls.count == 1 {
            return SplitNode(pane: makePane(url: urls[0]))
        }
        if urls.count == 2 {
            return SplitNode(
                axis: .horizontal,
                first: SplitNode(pane: makePane(url: urls[0])),
                second: SplitNode(pane: makePane(url: urls[1]))
            )
        }
        if urls.count == 3 {
            let left = SplitNode(
                axis: .vertical,
                first: SplitNode(pane: makePane(url: urls[0])),
                second: SplitNode(pane: makePane(url: urls[1]))
            )
            return SplitNode(axis: .horizontal, first: left, second: SplitNode(pane: makePane(url: urls[2])))
        }
        let top = SplitNode(
            axis: .horizontal,
            first: SplitNode(pane: makePane(url: urls[0])),
            second: SplitNode(pane: makePane(url: urls[1]))
        )
        let bottom = SplitNode(
            axis: .horizontal,
            first: SplitNode(pane: makePane(url: urls[2])),
            second: SplitNode(pane: makePane(url: urls[3]))
        )
        return SplitNode(axis: .vertical, first: top, second: bottom)
    }

    private func buildNode(from saved: SavedNode) -> SplitNode {
        if let axis = saved.axis,
           let f = saved.first?.first,
           let s = saved.second?.first {
            let ratio = CGFloat(saved.ratio ?? 0.5)
            return SplitNode(axis: axis, first: buildNode(from: f), second: buildNode(from: s), ratio: ratio)
        }
        let vw = CGFloat(saved.virtualWidth ?? 1280)
        return SplitNode(
            pane: makePane(url: saved.url ?? "", virtualWidth: vw),
            lock16by9: saved.lock16by9 ?? false,
            columnAlign: saved.columnAlign ?? .auto
        )
    }

    // MARK: UI Setup

    private func setupUI() {
        guard let window = window else { return }
        rootView.wantsLayer = true
        rootView.layer?.backgroundColor = NSColor(calibratedRed: 0.07, green: 0.07, blue: 0.09, alpha: 1.0).cgColor
        window.contentView = rootView

        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.wantsLayer = true
        topBar.layer?.backgroundColor = NSColor(calibratedRed: 0.10, green: 0.10, blue: 0.12, alpha: 1.0).cgColor
        rootView.addSubview(topBar)
        topBarHeightConstraint = topBar.heightAnchor.constraint(equalToConstant: 36)

        let leftStack = NSStackView()
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        leftStack.orientation = .horizontal
        leftStack.spacing = 4

        let splitRightBtn = makeIconButton(symbol: "rectangle.split.2x1", tooltip: "向右分屏 (⌘D)", action: #selector(splitHorizontally))
        let splitDownBtn = makeIconButton(symbol: "rectangle.split.1x2", tooltip: "向下分屏 (⌘⇧D)", action: #selector(splitVertically))
        swapBtn = makeIconButton(symbol: "arrow.left.arrow.right", tooltip: "交换窗口位置", action: #selector(startSwapActivePane))
        let closePaneBtn = makeIconButton(symbol: "xmark", tooltip: "关闭当前格 (⌘W)", action: #selector(closeActivePane))
        lockAspectBtn = makeIconButton(symbol: "aspectratio", tooltip: "锁定当前格 16:9 比例", action: #selector(toggleLock16by9ActivePane))
        leftStack.addArrangedSubview(splitRightBtn)
        leftStack.addArrangedSubview(splitDownBtn)
        leftStack.addArrangedSubview(swapBtn)
        leftStack.addArrangedSubview(closePaneBtn)
        leftStack.addArrangedSubview(lockAspectBtn)
        topBar.addSubview(leftStack)

        urlField.translatesAutoresizingMaskIntoConstraints = false
        urlField.isBezeled = false
        urlField.drawsBackground = true
        urlField.backgroundColor = NSColor(calibratedWhite: 0.16, alpha: 1.0)
        urlField.focusRingType = .none
        urlField.wantsLayer = true
        urlField.layer?.cornerRadius = 6
        urlField.delegate = self

        let urlCell = PaddedTextFieldCell(textCell: "")
        urlCell.placeholderString = "当前格子网址 (⌘L)"
        urlCell.isEditable = true
        urlCell.isSelectable = true
        urlCell.isScrollable = true
        urlCell.drawsBackground = false
        urlCell.textColor = .white
        urlCell.font = NSFont.systemFont(ofSize: 12)
        urlField.cell = urlCell
        topBar.addSubview(urlField)

        let rightStack = NSStackView()
        rightStack.translatesAutoresizingMaskIntoConstraints = false
        rightStack.orientation = .horizontal
        rightStack.spacing = 4

        let reloadBtn = makeIconButton(symbol: "arrow.clockwise", tooltip: "刷新当前格 (⌘R)", action: #selector(reloadActivePane))
        let hideBarBtn = makeIconButton(symbol: "chevron.up", tooltip: "隐藏顶栏 (⌘B)", action: #selector(toggleTopBar))
        rightStack.addArrangedSubview(reloadBtn)
        rightStack.addArrangedSubview(hideBarBtn)
        topBar.addSubview(rightStack)

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(contentContainer)

        NSLayoutConstraint.activate([
            topBar.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            topBar.topAnchor.constraint(equalTo: rootView.topAnchor),
            topBarHeightConstraint,

            leftStack.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 78),
            leftStack.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            urlField.leadingAnchor.constraint(equalTo: leftStack.trailingAnchor, constant: 12),
            urlField.trailingAnchor.constraint(equalTo: rightStack.leadingAnchor, constant: -12),
            urlField.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            urlField.heightAnchor.constraint(equalToConstant: 26),

            rightStack.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -10),
            rightStack.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            contentContainer.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            contentContainer.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: rootView.bottomAnchor)
        ])
    }

    private func makeIconButton(symbol: String, tooltip: String, action: Selector) -> NSButton {
        let btn = NSButton()
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.bezelStyle = .regularSquare
        btn.isBordered = false
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 5
        btn.toolTip = tooltip
        btn.target = self
        btn.action = action
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
            btn.image = img.withSymbolConfiguration(cfg)
        }
        btn.contentTintColor = NSColor(calibratedWhite: 0.75, alpha: 1.0)
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 26),
            btn.heightAnchor.constraint(equalToConstant: 24)
        ])
        return btn
    }

    // MARK: Recursive Split Operations (iTerm2 Style)

    @objc func splitHorizontally() {
        splitActive(axis: .horizontal)
    }

    @objc func splitVertically() {
        splitActive(axis: .vertical)
    }

    private func splitActive(axis: SplitAxis) {
        guard let target = activeNode else { return }

        // New split pane never steals 16:9 height from existing panes
        let newPane = makePane()
        let newLeaf = SplitNode(pane: newPane, lock16by9: false)
        let oldParent = target.parent

        let branch = SplitNode(axis: axis, first: target, second: newLeaf, ratio: 0.5)
        if let parent = oldParent {
            branch.parent = parent
            if parent.first === target {
                parent.first = branch
            } else {
                parent.second = branch
            }
        } else {
            rootNode = branch
        }

        rebuildViewHierarchy()
        selectNode(newLeaf)
        newPane.focusEmptyInputIfNeeded()
        if let r = rootNode { AppState.shared.saveTree(r) }
    }

    private func insertPaneInColumn(of columnRoot: SplitNode, atTop: Bool, containerSize: NSSize? = nil) {
        let chain = columnRoot.verticalChainItems()
        guard !chain.isEmpty else { return }

        // Compute exact split ratio so existing 16:9 panes keep their current visual height
        var splitRatio: CGFloat = 0.5
        if let size = containerSize, size.width > 10, size.height > 40 {
            let aspectH = round(size.width * 9.0 / 16.0)
            let existingH = min(size.height - 60, CGFloat(chain.count) * aspectH)
            let r = max(0.15, min(0.85, existingH / size.height))
            splitRatio = atTop ? (1.0 - r) : r
        }

        // Always insert as flexible pane so it fills the empty slot without squeezing existing panes
        let newPane = makePane()
        let newLeaf = SplitNode(pane: newPane, lock16by9: false)
        let oldParent = columnRoot.parent
        let branch = atTop
            ? SplitNode(axis: .vertical, first: newLeaf, second: columnRoot, ratio: splitRatio)
            : SplitNode(axis: .vertical, first: columnRoot, second: newLeaf, ratio: splitRatio)

        if let parent = oldParent {
            branch.parent = parent
            if parent.first === columnRoot {
                parent.first = branch
            } else {
                parent.second = branch
            }
        } else {
            rootNode = branch
        }

        rebuildViewHierarchy()
        selectNode(newLeaf)
        newPane.focusEmptyInputIfNeeded()
        if let r = rootNode { AppState.shared.saveTree(r) }
    }

    private func verticalColumnRoot(for node: SplitNode) -> SplitNode {
        var cur = node
        while let p = cur.parent, p.axis == .vertical {
            cur = p
        }
        return cur
    }

    private func effectiveColumnAlign(for columnRoot: SplitNode) -> ColumnAlign {
        let chain = columnRoot.verticalChainItems()
        for item in chain where item.isLeaf && item.columnAlign != .auto {
            return item.columnAlign
        }
        return .auto
    }

    private func isColumnCentered(for node: SplitNode) -> Bool {
        let colRoot = verticalColumnRoot(for: node)
        let align = effectiveColumnAlign(for: colRoot)
        let count = colRoot.verticalChainItems().count
        return (align == .center) || (align == .auto && count == 1)
    }

    private func toggleColumnAlign(for node: SplitNode) {
        let colRoot = verticalColumnRoot(for: node)
        let nextAlign: ColumnAlign = isColumnCentered(for: node) ? .top : .center
        for item in colRoot.verticalChainItems() where item.isLeaf {
            item.columnAlign = nextAlign
        }
        rebuildViewHierarchy()
        selectNode(node)
        if let r = rootNode { AppState.shared.saveTree(r) }
    }

    @objc func startSwapActivePane() {
        guard let target = activeNode else { return }
        startSwap(from: target)
    }

    private func startSwap(from source: SplitNode) {
        if swapSourceNode != nil {
            cancelSwapMode()
            return
        }
        guard let root = rootNode else { return }
        let leaves = root.allLeaves()
        guard leaves.count >= 2 else { return }

        // If only 2 panes exist, swap immediately without asking
        if leaves.count == 2 {
            let other = (leaves[0] === source) ? leaves[1] : leaves[0]
            performSwap(source, other)
            return
        }

        swapSourceNode = source
        swapBtn?.layer?.backgroundColor = NSColor(calibratedRed: 0.22, green: 0.45, blue: 0.85, alpha: 0.85).cgColor
        swapBtn?.contentTintColor = .white

        for leaf in leaves {
            let isSrc = (leaf === source)
            leaf.pane?.showSwapOverlay(isSource: isSrc) { [weak self, weak leaf] in
                guard let self = self, let chosen = leaf, let src = self.swapSourceNode else { return }
                self.cancelSwapMode()
                if chosen !== src {
                    self.performSwap(src, chosen)
                }
            }
        }

        swapKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Esc
                self?.cancelSwapMode()
                return nil
            }
            return event
        }
    }

    private func cancelSwapMode() {
        swapSourceNode = nil
        swapBtn?.layer?.backgroundColor = NSColor.clear.cgColor
        swapBtn?.contentTintColor = NSColor(calibratedWhite: 0.75, alpha: 1.0)
        if let monitor = swapKeyMonitor {
            NSEvent.removeMonitor(monitor)
            swapKeyMonitor = nil
        }
        if let leaves = rootNode?.allLeaves() {
            for leaf in leaves {
                leaf.pane?.hideSwapOverlay()
            }
        }
    }

    private func performSwap(_ nodeA: SplitNode, _ nodeB: SplitNode) {
        guard nodeA !== nodeB, let paneA = nodeA.pane, let paneB = nodeB.pane else { return }
        nodeA.pane = paneB
        nodeB.pane = paneA
        rebuildViewHierarchy()
        selectNode(nodeB)
        if let r = rootNode { AppState.shared.saveTree(r) }
    }

    @objc func toggleLock16by9ActivePane() {
        guard let target = activeNode else { return }
        toggleLock16by9(for: target)
    }

    private func toggleLock16by9(for node: SplitNode) {
        node.lock16by9.toggle()
        rebuildViewHierarchy()
        selectNode(node)
        if let r = rootNode { AppState.shared.saveTree(r) }
    }

    @objc func closeActivePane() {
        guard let root = rootNode, let target = activeNode else { return }
        let leaves = root.allLeaves()
        if leaves.count <= 1 {
            window?.performClose(nil)
            return
        }

        guard let parent = target.parent,
              let sibling = (parent.first === target) ? parent.second : parent.first else { return }
        let grandParent = parent.parent

        target.pane?.teardown()

        if let gp = grandParent {
            sibling.parent = gp
            if gp.first === parent {
                gp.first = sibling
            } else {
                gp.second = sibling
            }
        } else {
            sibling.parent = nil
            rootNode = sibling
        }

        rebuildViewHierarchy()
        if let nextActive = sibling.allLeaves().first ?? rootNode?.allLeaves().first {
            selectNode(nextActive)
        }
        if let r = rootNode { AppState.shared.saveTree(r) }
    }

    // MARK: Spatial Focus Navigation (⌘⌥ + Arrow Keys)

    func navigateFocus(dx: CGFloat, dy: CGFloat) {
        guard let root = rootNode, let current = activeNode, let currentPane = current.pane else { return }
        let leaves = root.allLeaves()
        guard leaves.count > 1 else { return }

        let currentRect = currentPane.convert(currentPane.bounds, to: contentContainer)
        let cx = currentRect.midX
        let cy = currentRect.midY

        var bestNode: SplitNode?
        var bestScore = CGFloat.greatestFiniteMagnitude

        for leaf in leaves {
            guard leaf !== current, let p = leaf.pane else { continue }
            let r = p.convert(p.bounds, to: contentContainer)
            let vx = r.midX - cx
            let vy = r.midY - cy

            // Project onto desired direction (note: macOS Y increases upward)
            let primary = vx * dx + vy * dy
            guard primary > 5 else { continue }

            let secondary = abs(vx * dy - vy * dx)
            let score = primary + secondary * 1.5
            if score < bestScore {
                bestScore = score
                bestNode = leaf
            }
        }

        if let target = bestNode {
            selectNode(target)
        }
    }

    // MARK: View Hierarchy Building

    private func rebuildViewHierarchy() {
        guard let root = rootNode else { return }
        mountedView?.removeFromSuperview()
        for leaf in root.allLeaves() {
            leaf.pane?.removeFromSuperview()
        }

        let built = buildView(for: root)
        built.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.addSubview(built)
        NSLayoutConstraint.activate([
            built.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            built.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            built.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            built.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor)
        ])
        mountedView = built
        contentContainer.layoutSubtreeIfNeeded()
    }

    private func buildView(for node: SplitNode) -> NSView {
        if let pane = node.pane {
            pane.translatesAutoresizingMaskIntoConstraints = true
            pane.autoresizingMask = []
            if node.lock16by9 {
                let col = AspectColumnView(items: [.init(view: pane, lock16by9: true)], align: node.columnAlign)
                col.onAddAtTop = { [weak self, weak node, weak col] in
                    guard let self = self, let n = node else { return }
                    self.insertPaneInColumn(of: n, atTop: true, containerSize: col?.bounds.size)
                }
                col.onAddAtBottom = { [weak self, weak node, weak col] in
                    guard let self = self, let n = node else { return }
                    self.insertPaneInColumn(of: n, atTop: false, containerSize: col?.bounds.size)
                }
                return col
            }
            return pane
        }

        // Only merge into AspectColumnView when EVERY item in this vertical column is a 16:9-locked leaf
        if node.axis == .vertical && node.isAllLocked16by9VerticalColumn() {
            let chain = node.verticalChainItems()
            var items: [AspectColumnView.Item] = []
            for child in chain {
                let childView: NSView
                if let p = child.pane {
                    childView = p
                } else {
                    childView = buildView(for: child)
                }
                items.append(.init(view: childView, lock16by9: child.isLeaf && child.lock16by9))
            }
            let align = effectiveColumnAlign(for: node)
            let col = AspectColumnView(items: items, align: align)
            col.onAddAtTop = { [weak self, weak node, weak col] in
                guard let self = self, let n = node else { return }
                self.insertPaneInColumn(of: n, atTop: true, containerSize: col?.bounds.size)
            }
            col.onAddAtBottom = { [weak self, weak node, weak col] in
                guard let self = self, let n = node else { return }
                self.insertPaneInColumn(of: n, atTop: false, containerSize: col?.bounds.size)
            }
            return col
        }

        let firstView = node.first.map { buildView(for: $0) } ?? NSView()
        let secondView = node.second.map { buildView(for: $0) } ?? NSView()
        let split = RatioSplitView(node: node, firstView: firstView, secondView: secondView)
        split.onRatioCommitted = { [weak self] in
            if let self = self, let r = self.rootNode {
                AppState.shared.saveTree(r)
            }
        }
        return split
    }

    // MARK: Selection & Actions

    func selectNode(_ node: SplitNode) {
        guard let root = rootNode else { return }
        activeNode = node
        let leaves = root.allLeaves()
        let showHighlight = leaves.count > 1
        for leaf in leaves {
            leaf.pane?.isFocusedPane = showHighlight && (leaf === activeNode)
        }
        urlField.stringValue = activeNode?.pane?.currentURLString ?? ""
        updateLockButtonAppearance()
    }

    private func updateLockButtonAppearance() {
        let locked = activeNode?.lock16by9 ?? false
        lockAspectBtn?.layer?.backgroundColor = locked
            ? NSColor(calibratedRed: 0.22, green: 0.45, blue: 0.85, alpha: 0.85).cgColor
            : NSColor.clear.cgColor
        lockAspectBtn?.contentTintColor = locked ? .white : NSColor(calibratedWhite: 0.75, alpha: 1.0)
    }

    @objc func toggleTopBar() {
        isTopBarHidden.toggle()
        topBarHeightConstraint.constant = isTopBarHidden ? 0 : 36
        topBar.isHidden = isTopBarHidden
        window?.standardWindowButton(.closeButton)?.isHidden = isTopBarHidden
        window?.standardWindowButton(.miniaturizeButton)?.isHidden = isTopBarHidden
        window?.standardWindowButton(.zoomButton)?.isHidden = isTopBarHidden
    }

    @objc func focusAddressBar() {
        if isTopBarHidden { toggleTopBar() }
        urlField.stringValue = activeNode?.pane?.currentURLString ?? ""
        window?.makeFirstResponder(urlField)
        urlField.selectText(nil)
    }

    @objc func reloadActivePane() { activeNode?.pane?.reload() }
    @objc func goBackActivePane() { activeNode?.pane?.goBack() }
    @objc func goForwardActivePane() { activeNode?.pane?.goForward() }
    @objc func zoomInActivePane() { activeNode?.pane?.zoomIn() }
    @objc func zoomOutActivePane() { activeNode?.pane?.zoomOut() }
    @objc func resetZoomActivePane() { activeNode?.pane?.resetZoom() }

    func openIncomingURL(_ urlString: String) {
        guard let root = rootNode else { return }
        if let emptyLeaf = root.allLeaves().first(where: { $0.pane?.currentURLString.isEmpty == true }) {
            selectNode(emptyLeaf)
            emptyLeaf.pane?.load(rawInput: urlString)
        } else {
            splitActive(axis: .horizontal)
            activeNode?.pane?.load(rawInput: urlString)
        }
        if let r = rootNode { AppState.shared.saveTree(r) }
    }

    func saveStateNow() {
        if let r = rootNode { AppState.shared.saveTree(r) }
    }

    // MARK: WebPaneDelegate

    func webPaneDidActivate(_ pane: WebPaneView) {
        if let node = rootNode?.allLeaves().first(where: { $0.pane === pane }) {
            selectNode(node)
        }
    }

    func webPane(_ pane: WebPaneView, didUpdateURL urlString: String) {
        if activeNode?.pane === pane {
            urlField.stringValue = urlString
        }
        if let r = rootNode { AppState.shared.saveTree(r) }
    }

    func webPaneRequestSplitRight(_ pane: WebPaneView) {
        webPaneDidActivate(pane)
        splitHorizontally()
    }

    func webPaneRequestSplitDown(_ pane: WebPaneView) {
        webPaneDidActivate(pane)
        splitVertically()
    }

    func webPaneRequestClose(_ pane: WebPaneView) {
        webPaneDidActivate(pane)
        closeActivePane()
    }

    func webPaneRequestToggleTopBar(_ pane: WebPaneView) {
        toggleTopBar()
    }

    func webPaneRequestToggleLock16by9(_ pane: WebPaneView) {
        if let node = rootNode?.allLeaves().first(where: { $0.pane === pane }) {
            toggleLock16by9(for: node)
        }
    }

    func webPaneIsLock16by9(_ pane: WebPaneView) -> Bool {
        return rootNode?.allLeaves().first(where: { $0.pane === pane })?.lock16by9 ?? false
    }

    func webPaneRequestToggleColumnAlign(_ pane: WebPaneView) {
        if let node = rootNode?.allLeaves().first(where: { $0.pane === pane }) {
            toggleColumnAlign(for: node)
        }
    }

    func webPaneIsColumnCentered(_ pane: WebPaneView) -> Bool {
        guard let node = rootNode?.allLeaves().first(where: { $0.pane === pane }) else { return false }
        return isColumnCentered(for: node)
    }

    func webPaneDidChangeVirtualWidth(_ pane: WebPaneView) {
        if let r = rootNode { AppState.shared.saveTree(r) }
    }

    func webPaneRequestSwap(_ pane: WebPaneView) {
        if let node = rootNode?.allLeaves().first(where: { $0.pane === pane }) {
            selectNode(node)
            startSwap(from: node)
        }
    }

    // MARK: NSTextFieldDelegate

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            activeNode?.pane?.load(rawInput: urlField.stringValue)
            if let wv = activeNode?.pane?.webView {
                window?.makeFirstResponder(wv)
            }
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            urlField.stringValue = activeNode?.pane?.currentURLString ?? ""
            if let wv = activeNode?.pane?.webView {
                window?.makeFirstResponder(wv)
            }
            return true
        }
        return false
    }
}

// MARK: - AppDelegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    var mainController: MainWindowController!
    var pendingURLs: [String] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let cliURLs = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        let initial = cliURLs.isEmpty ? (pendingURLs.isEmpty ? nil : pendingURLs) : Array(cliURLs)

        setupMenu()
        mainController = MainWindowController(initialURLs: initial)
        mainController.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        mainController?.saveStateNow()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.scheme == "panebrowser",
               let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let target = components.queryItems?.first(where: { $0.name == "url" })?.value {
                if mainController != nil {
                    mainController.openIncomingURL(target)
                    NSApp.activate(ignoringOtherApps: true)
                } else {
                    pendingURLs.append(target)
                }
            } else if url.scheme == "http" || url.scheme == "https" {
                if mainController != nil {
                    mainController.openIncomingURL(url.absoluteString)
                    NSApp.activate(ignoringOtherApps: true)
                } else {
                    pendingURLs.append(url.absoluteString)
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    private func setupMenu() {
        let mainMenu = NSMenu()

        // App Menu
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 PaneBrowser", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        // Edit Menu
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        // Split & View Menu (iTerm2 shortcuts)
        let viewMenuItem = NSMenuItem()
        mainMenu.addItem(viewMenuItem)
        let viewMenu = NSMenu(title: "分屏")

        viewMenu.addItem(withTitle: "向右分屏", action: #selector(splitRight), keyEquivalent: "d")
        let splitDownItem = NSMenuItem(title: "向下分屏", action: #selector(splitDown), keyEquivalent: "D")
        splitDownItem.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(splitDownItem)
        viewMenu.addItem(withTitle: "关闭当前格", action: #selector(closePane), keyEquivalent: "w")

        viewMenu.addItem(.separator())

        let navLeft = NSMenuItem(title: "切换到左侧格", action: #selector(focusLeft), keyEquivalent: String(UnicodeScalar(NSLeftArrowFunctionKey)!))
        navLeft.keyEquivalentModifierMask = [.command, .option]
        let navRight = NSMenuItem(title: "切换到右侧格", action: #selector(focusRight), keyEquivalent: String(UnicodeScalar(NSRightArrowFunctionKey)!))
        navRight.keyEquivalentModifierMask = [.command, .option]
        let navUp = NSMenuItem(title: "切换到上方格", action: #selector(focusUp), keyEquivalent: String(UnicodeScalar(NSUpArrowFunctionKey)!))
        navUp.keyEquivalentModifierMask = [.command, .option]
        let navDown = NSMenuItem(title: "切换到下方格", action: #selector(focusDown), keyEquivalent: String(UnicodeScalar(NSDownArrowFunctionKey)!))
        navDown.keyEquivalentModifierMask = [.command, .option]
        viewMenu.addItem(navLeft)
        viewMenu.addItem(navRight)
        viewMenu.addItem(navUp)
        viewMenu.addItem(navDown)

        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "地址栏", action: #selector(focusURL), keyEquivalent: "l")
        viewMenu.addItem(withTitle: "隐藏/显示顶栏", action: #selector(toggleBar), keyEquivalent: "b")
        viewMenu.addItem(withTitle: "刷新当前格", action: #selector(reloadPane), keyEquivalent: "r")
        viewMenu.addItem(withTitle: "放大当前格", action: #selector(zoomInPane), keyEquivalent: "=")
        viewMenu.addItem(withTitle: "缩小当前格", action: #selector(zoomOutPane), keyEquivalent: "-")
        viewMenu.addItem(withTitle: "重置缩放", action: #selector(resetZoomPane), keyEquivalent: "0")
        viewMenu.addItem(withTitle: "后退", action: #selector(backPane), keyEquivalent: "[")
        viewMenu.addItem(withTitle: "前进", action: #selector(forwardPane), keyEquivalent: "]")
        viewMenuItem.submenu = viewMenu

        // Window Menu
        let winMenuItem = NSMenuItem()
        mainMenu.addItem(winMenuItem)
        let winMenu = NSMenu(title: "窗口")
        winMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winMenuItem.submenu = winMenu

        NSApp.mainMenu = mainMenu
    }

    @objc private func splitRight() { mainController.splitHorizontally() }
    @objc private func splitDown() { mainController.splitVertically() }
    @objc private func closePane() { mainController.closeActivePane() }
    @objc private func focusLeft() { mainController.navigateFocus(dx: -1, dy: 0) }
    @objc private func focusRight() { mainController.navigateFocus(dx: 1, dy: 0) }
    @objc private func focusUp() { mainController.navigateFocus(dx: 0, dy: 1) }
    @objc private func focusDown() { mainController.navigateFocus(dx: 0, dy: -1) }
    @objc private func focusURL() { mainController.focusAddressBar() }
    @objc private func toggleBar() { mainController.toggleTopBar() }
    @objc private func reloadPane() { mainController.reloadActivePane() }
    @objc private func zoomInPane() { mainController.zoomInActivePane() }
    @objc private func zoomOutPane() { mainController.zoomOutActivePane() }
    @objc private func resetZoomPane() { mainController.resetZoomActivePane() }
    @objc private func backPane() { mainController.goBackActivePane() }
    @objc private func forwardPane() { mainController.goForwardActivePane() }
}

// MARK: - Entry

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
