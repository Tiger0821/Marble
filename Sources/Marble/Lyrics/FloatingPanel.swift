import AppKit
import SwiftUI

/// Lyrics above all windows: a borderless, non-activating, click-through panel. In edit mode it
/// takes the mouse so it can be dragged and resized, with Confirm and Cancel just above it; it
/// never activates Marble or steals focus.
final class FloatingLyricsPanel: NSPanel {
    /// Called with the new frame after a move or resize.
    var onFrameCommitted: ((NSRect) -> Void)?

    private let host: NSHostingView<LyricsView>
    private let overlay = EditOverlayView()
    private let bar = EditBar()
    /// Where the panel was when editing began, for Cancel.
    private var startFrame: NSRect?

    private(set) var editing = false

    init(model: LyricsModel, frame: NSRect) {
        host = NSHostingView(rootView: LyricsView(model: model))
        // The panel decides its size; the SwiftUI content must not resize it.
        host.sizingOptions = []
        // .nonactivatingPanel has to be set at init: added later it doesn't take effect.
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isMovable = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        overlay.frame = container.bounds
        overlay.autoresizingMask = [.width, .height]
        overlay.isHidden = true
        overlay.onCommit = { [weak self] in
            guard let self else { return }
            self.onFrameCommitted?(self.frame)
        }
        container.addSubview(host)
        container.addSubview(overlay)
        contentView = container

        bar.onConfirm = { NotificationCenter.default.post(name: .marbleLyricsEndEditing, object: nil, userInfo: ["keep": true]) }
        bar.onCancel = { NotificationCenter.default.post(name: .marbleLyricsEndEditing, object: nil, userInfo: ["keep": false]) }

        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSWindow.didMoveNotification, object: self)
        NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSWindow.didResizeNotification, object: self)
    }

    override var canBecomeKey: Bool { editing }
    override var canBecomeMain: Bool { false }

    /// Ends with `keep: false` (Cancel, Esc) to put the panel back where it was.
    func setEditing(_ on: Bool, keep: Bool = true) {
        guard on != editing else { return }
        editing = on
        ignoresMouseEvents = !on
        overlay.isHidden = !on
        overlay.needsDisplay = true
        if on {
            startFrame = frame
            orderFrontRegardless()
            addChildWindow(bar, ordered: .above)
            layoutBar()
            bar.orderFrontRegardless()
        } else {
            removeChildWindow(bar)
            bar.orderOut(nil)
            if !keep, let f = startFrame, f != frame { setFrame(f, display: true) }
            startFrame = nil
            onFrameCommitted?(frame)
        }
    }

    /// Esc while the panel is key (the global Esc hotkey normally gets there first).
    override func cancelOperation(_ sender: Any?) {
        NotificationCenter.default.post(name: .marbleLyricsEndEditing, object: nil, userInfo: ["keep": false])
    }

    @objc private func moved() {
        if editing { onFrameCommitted?(frame); layoutBar() }
    }

    @objc private func resized() {
        if editing { layoutBar() }
    }

    /// Centred just above the panel; just below it when the panel is at the top of the screen.
    private func layoutBar() {
        let s = bar.frame.size
        var origin = NSPoint(x: frame.midX - s.width / 2, y: frame.maxY + 8)
        if let vis = (screen ?? NSScreen.main)?.visibleFrame {
            if origin.y + s.height > vis.maxY { origin.y = frame.minY - 8 - s.height }
            origin.x = min(max(origin.x, vis.minX + 4), vis.maxX - s.width - 4)
        }
        bar.setFrameOrigin(origin)
    }
}

/// Cancel and Confirm, shown just above the floating lyrics while they are being moved.
final class EditBar: NSPanel {
    var onConfirm: (() -> Void)?
    var onCancel: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 200, height: 44),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        appearance = NSAppearance(named: .darkAqua)

        let cancel = PillButton(title: "Cancel", fill: NSColor.white.withAlphaComponent(0.16),
                                target: self, action: #selector(cancelTapped))
        let confirm = PillButton(title: "Confirm", fill: .controlAccentColor, target: self, action: #selector(confirmTapped))
        let stack = NSStackView(views: [cancel, confirm])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        let size = stack.fittingSize

        let fx = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        fx.material = .hudWindow
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 12
        fx.layer?.masksToBounds = true
        stack.frame = fx.bounds
        stack.autoresizingMask = [.width, .height]
        fx.addSubview(stack)
        contentView = fx
        setContentSize(size)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    @objc private func confirmTapped() { onConfirm?() }
    @objc private func cancelTapped() { onCancel?() }
}

/// A filled, rounded button that keeps its colour in a panel that never becomes key (system
/// buttons draw grey there), and takes the first click.
private final class PillButton: NSButton {
    convenience init(title: String, fill: NSColor, target: AnyObject, action: Selector) {
        self.init(frame: .zero)
        self.target = target
        self.action = action
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.backgroundColor = fill.cgColor
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white,
        ])
    }

    override var intrinsicContentSize: NSSize {
        let s = super.intrinsicContentSize
        return NSSize(width: s.width + 28, height: 28)
    }

    override var isHighlighted: Bool {
        didSet { layer?.opacity = isHighlighted ? 0.7 : 1 }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

extension Notification.Name {
    static let marbleLyricsEndEditing = Notification.Name("marbleLyricsEndEditing")
}

/// Shown over the panel in edit mode: drag anywhere to move (through `performDrag`), drag the
/// corner to resize.
final class EditOverlayView: NSView {
    var onCommit: (() -> Void)?
    private let handleSize: CGFloat = 22

    private var handleRect: NSRect {
        NSRect(x: bounds.maxX - handleSize, y: bounds.minY, width: handleSize, height: handleSize)
    }

    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1.5, dy: 1.5)
        let path = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
        NSColor(white: 0.5, alpha: 0.22).setFill()
        path.fill()
        path.lineWidth = 2
        path.setLineDash([7, 5], count: 2, phase: 0)
        NSColor.white.withAlphaComponent(0.85).setStroke()
        path.stroke()

        let hint = "Drag to move · corner to resize" as NSString
        let shadow = NSShadow()
        shadow.shadowColor = .black
        shadow.shadowBlurRadius = 3
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white,
            .shadow: shadow,
        ]
        let size = hint.size(withAttributes: attrs)
        hint.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.maxY - size.height - 10), withAttributes: attrs)

        // Resize grip.
        let grip = NSBezierPath()
        for k in 0..<3 {
            let o = CGFloat(k) * 5 + 6
            grip.move(to: NSPoint(x: bounds.maxX - o, y: bounds.minY + 4))
            grip.line(to: NSPoint(x: bounds.maxX - 4, y: bounds.minY + o))
        }
        grip.lineWidth = 1.5
        NSColor.white.setStroke()
        grip.stroke()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
        addCursorRect(handleRect, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let p = convert(event.locationInWindow, from: nil)
        if handleRect.contains(p) {
            resize(window, from: event)
        } else {
            window.performDrag(with: event)
        }
    }

    /// Resizes from the bottom-right corner, keeping the top-left corner fixed.
    private func resize(_ window: NSWindow, from start: NSEvent) {
        let origin = window.frame
        let startPoint = NSEvent.mouseLocation
        let minSize = NSSize(width: 200, height: 80)
        while let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let p = NSEvent.mouseLocation
            let w = max(minSize.width, origin.width + (p.x - startPoint.x))
            let h = max(minSize.height, origin.height - (p.y - startPoint.y))
            window.setFrame(NSRect(x: origin.minX, y: origin.maxY - h, width: w, height: h), display: true)
            if e.type == .leftMouseUp { break }
        }
        window.invalidateCursorRects(for: self)
        onCommit?()
    }
}
