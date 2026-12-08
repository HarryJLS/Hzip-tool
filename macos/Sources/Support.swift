import AppKit
import Security
import QuartzCore

/// Shared blue glass and mint palette, with matching dark appearance colors.
enum PreferencePalette {
    static func adaptive(_ name: String, light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name:NSColor.Name("HzipPreference"+name)) { appearance in
            let hex = appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed:CGFloat((hex >> 16) & 255)/255,
                           green:CGFloat((hex >> 8) & 255)/255,blue:CGFloat(hex & 255)/255,alpha:1)
        }
    }
    static let background = adaptive("Background",light:0xEAF4FC,dark:0x152633)
    static let sidebar = adaptive("Sidebar",light:0xDDECF8,dark:0x1B3040)
    static let surface = adaptive("Surface",light:0xF5FAFF,dark:0x243C4C)
    static let blueWash = adaptive("BlueWash",light:0xE4F1FA,dark:0x2C4453)
    static let mintWash = adaptive("MintWash",light:0xEAF6F0,dark:0x283F38)
    static let blue = adaptive("Blue",light:0x367AA8,dark:0xA4D4EF)
    static let green = adaptive("Green",light:0x33765D,dark:0xA4DCC1)
    static let text = adaptive("Text",light:0x263D4B,dark:0xE4EEF3)
    static let secondary = adaptive("Secondary",light:0x647985,dark:0xAEBDC6)
    static let border = adaptive("Border",light:0xDCE8ED,dark:0x3B505B)
    static let switchOn = adaptive("SwitchOn",light:0x8ACCB0,dark:0x78B99E)
    static let switchOff = adaptive("SwitchOff",light:0xDCE6EB,dark:0x536671)
}

let accent = PreferencePalette.blue
let savedInk = PreferencePalette.green
let ink = PreferencePalette.text
let muted = PreferencePalette.secondary

final class PreferenceSurfaceView: SurfaceView {
    var highlighted = false { didSet { updateFinish() } }
    var fill: NSColor = PreferencePalette.surface { didSet { updateFinish() } }
    private func updateFinish() { glassTint = highlighted ? PreferencePalette.mintWash : fill }
}

final class PreferenceStatusLabel: NSTextField {
    override func draw(_ dirtyRect: NSRect) {
        PreferencePalette.mintWash.withAlphaComponent(0.65).setFill()
        NSBezierPath(roundedRect:bounds,xRadius:13,yRadius:13).fill()
        super.draw(dirtyRect)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

class FlippedView: NSView { override var isFlipped: Bool { true } }
/// Native blur with a translucent wash keeps text readable without hiding the backdrop.
class SurfaceView: FlippedView {
    var glassTint: NSColor = PreferencePalette.surface { didSet { finish.tint = glassTint; finish.needsDisplay = true } }
    private let effect = NSVisualEffectView()
    private let finish = GlassFinish()
    override init(frame: NSRect) {
        super.init(frame:frame)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.shadowOpacity = 0.06; layer?.shadowRadius = 12; layer?.shadowOffset = CGSize(width:0,height:-3)
        effect.frame = bounds; effect.autoresizingMask = [.width,.height]
        effect.material = .hudWindow; effect.blendingMode = .withinWindow; effect.state = .followsWindowActiveState
        effect.alphaValue = 0.38
        effect.wantsLayer = true; effect.layer?.cornerRadius = 16; effect.layer?.masksToBounds = true
        addSubview(effect)
        finish.frame = bounds; finish.autoresizingMask = [.width,.height]; addSubview(finish)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); finish.needsDisplay = true }
}

private final class GlassFinish: FlippedView {
    var tint = PreferencePalette.surface
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        let shape = NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:16,yRadius:16)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            tint.setFill(); shape.fill()
        } else {
            NSGradient(starting:tint.withAlphaComponent(dark ? 0.45 : 0.54),
                       ending:tint.withAlphaComponent(dark ? 0.25 : 0.28))?.draw(in:shape,angle:90)
        }
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        (contrast ? NSColor.separatorColor : NSColor.white.withAlphaComponent(dark ? 0.17 : 0.72)).setStroke()
        shape.lineWidth = contrast ? 1.5 : 0.8; shape.stroke()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

/// A restrained blue/teal glow beneath the native materials, rather than an opaque canvas.
final class AmbientView: FlippedView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency else {
            PreferencePalette.background.setFill(); bounds.fill(); return
        }
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        PreferencePalette.background.withAlphaComponent(dark ? 0.55 : 0.38).setFill(); bounds.fill()
        let glows: [(NSColor,NSPoint,CGFloat)] = [
            (PreferencePalette.blueWash,NSPoint(x:bounds.width*0.26,y:bounds.height*0.12),bounds.width*0.63),
            (PreferencePalette.blue,NSPoint(x:bounds.width*0.95,y:bounds.height*0.75),bounds.width*0.58)]
        for (color,center,radius) in glows {
            NSGradient(starting:color.withAlphaComponent(dark ? 0.20 : 0.12),ending:color.withAlphaComponent(0))?
                .draw(fromCenter:center,radius:0,toCenter:center,radius:radius,options:[.drawsBeforeStartingLocation])
        }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

final class SettingRowView: FlippedView {
    weak var toggle: ActionToggle?
    var freshStyle = false
    private var hovering = false
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect],owner:self,userInfo:nil))
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return toggle.map { hit === $0 || hit.isDescendant(of:$0) } == true ? hit : self
    }
    override func resetCursorRects() { addCursorRect(bounds,cursor:.pointingHand) }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) { toggle?.performClick(nil) }
    override func draw(_ dirtyRect: NSRect) {
        guard hovering else { return }
        (freshStyle ? PreferencePalette.blueWash.withAlphaComponent(0.6) : accent.withAlphaComponent(0.055)).setFill()
        NSBezierPath(roundedRect:bounds.insetBy(dx:6,dy:4),xRadius:10,yRadius:10).fill()
    }
}

final class PreferenceTabButton: NSButton {
    var handler: (() -> Void)?
    private var hovering = false
    init(_ name: String, icon: String, selected: Bool) {
        super.init(frame:.zero)
        title = name; image = NSImage(systemSymbolName:icon,accessibilityDescription:nil)
        imagePosition = .imageLeading; imageHugsTitle = true
        isBordered = false; font = .systemFont(ofSize:13,weight:.medium)
        setButtonType(.pushOnPushOff); state = selected ? .on : .off
        contentTintColor = selected ? PreferencePalette.blue : PreferencePalette.secondary
        target = self; action = #selector(choose)
        setAccessibilityLabel(name); setAccessibilityValue(selected ? "已选择" : "未选择")
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func choose() { handler?() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect],owner:self,userInfo:nil))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:10,yRadius:10)
        if state == .on {
            PreferencePalette.surface.withAlphaComponent(0.65).setFill(); shape.fill()
            PreferencePalette.border.setStroke(); shape.lineWidth = 0.7; shape.stroke()
        } else if hovering {
            PreferencePalette.surface.withAlphaComponent(0.5).setFill(); shape.fill()
        }
        super.draw(dirtyRect)
    }
}
final class IconTile: FlippedView {
    let tint: NSColor
    init(_ name: String, frame: NSRect, tint: NSColor = accent) {
        self.tint = tint; super.init(frame:frame)
        let icon = symbol(name,bounds.insetBy(dx:6,dy:6),color:tint)
        icon.autoresizingMask = [.width,.height]; icon.setAccessibilityElement(false); addSubview(icon)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        tint.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect:bounds,xRadius:8,yRadius:8).fill()
    }
}
/// Native vibrancy follows the system appearance and Reduce Transparency setting.
class GlassView: FlippedView {
    let effect = NSVisualEffectView()
    private let wash = PreferenceWashView()
    var tint: NSColor = PreferencePalette.sidebar { didSet { wash.tint = tint; wash.needsDisplay = true } }
    init(frame: NSRect = .zero, material: NSVisualEffectView.Material, blending: NSVisualEffectView.BlendingMode = .withinWindow, rounded: Bool = false) {
        super.init(frame:frame)
        effect.frame = bounds; effect.autoresizingMask = [.width,.height]
        effect.material = material; effect.blendingMode = blending; effect.state = .followsWindowActiveState
        addSubview(effect)
        wash.frame = bounds; wash.autoresizingMask = [.width,.height]; addSubview(wash)
        if rounded {
            wantsLayer = true; layer?.cornerRadius = 14; layer?.masksToBounds = true
            layer?.borderWidth = 0.5
            updateBorder()
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateBorder() }
    private func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor }
    }
}
private final class PreferenceWashView: FlippedView {
    var tint = PreferencePalette.sidebar
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        tint.withAlphaComponent(NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : 0.32).setFill(); bounds.fill()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}
final class SidebarView: GlassView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        var view: NSView? = hit
        while let current = view, current !== self {
            if current is NSControl, !(current is NSTextField), !(current is NSImageView) { return hit }
            view = current.superview
        }
        return self
    }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with:event) }
}

final class SidebarDivider: FlippedView {
    var onResize: ((CGFloat) -> Void)?
    var onFinish: (() -> Void)?
    private var startX: CGFloat = 0, startWidth: CGFloat = 0
    private var hovering = false
    override func resetCursorRects() { addCursorRect(bounds,cursor:.resizeLeftRight) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect],owner:self,userInfo:nil))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) { startX = event.locationInWindow.x; startWidth = frame.midX }
    override func mouseDragged(with event: NSEvent) { onResize?(startWidth+event.locationInWindow.x-startX) }
    override func mouseUp(with event: NSEvent) { onFinish?() }
    override func draw(_ dirtyRect: NSRect) {
        (hovering ? accent.withAlphaComponent(0.55) : PreferencePalette.border.withAlphaComponent(0.65)).setFill()
        NSRect(x:bounds.midX-0.5,y:0,width:1,height:bounds.height).fill()
    }
}

final class TaskProgressView: FlippedView {
    var minValue: Double = 0, maxValue: Double = 100
    var doubleValue: Double = 0 { didSet { needsDisplay = true; setAccessibilityValue(doubleValue) } }
    override init(frame: NSRect) {
        super.init(frame:frame); setAccessibilityElement(true); setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("任务进度"); setAccessibilityValue(0)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let track = NSBezierPath(roundedRect:bounds,xRadius:bounds.height/2,yRadius:bounds.height/2)
        PreferencePalette.switchOff.withAlphaComponent(0.55).setFill(); track.fill()
        let fraction = CGFloat(max(0,min(1,(doubleValue-minValue)/max(1,maxValue-minValue))))
        guard fraction > 0 else { return }
        let fill = NSRect(x:0,y:0,width:bounds.width*fraction,height:bounds.height)
        NSGradient(starting:PreferencePalette.switchOn,ending:PreferencePalette.green)?.draw(in:NSBezierPath(roundedRect:fill,xRadius:bounds.height/2,yRadius:bounds.height/2),angle:0)
    }
}

struct CompressionTaskItem {
    let id: UUID
    let name: String
    let percent: Double
    let message: String
    let queued: Bool
}

final class PanelControlButton: NSButton {
    var handler: (() -> Void)?
    var symbolName: String { didSet { needsDisplay = true } }
    private let iconOnly: Bool
    private var hovering = false

    init(title: String = "", symbolName: String, iconOnly: Bool, frame: NSRect, action: @escaping () -> Void) {
        self.symbolName = symbolName
        self.iconOnly = iconOnly
        super.init(frame:frame)
        self.title = title
        self.handler = action
        isBordered = false
        target = self
        self.action = #selector(trigger)
        font = .systemFont(ofSize:11,weight:.medium)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func trigger() { handler?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds,cursor:.pointingHand) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeAlways,.inVisibleRect],owner:self,userInfo:nil))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let pressed = cell?.isHighlighted == true
        if iconOnly {
            if hovering || pressed {
                PreferencePalette.border.withAlphaComponent(pressed ? 0.9 : 0.65).setFill()
                NSBezierPath(ovalIn:bounds.insetBy(dx:1,dy:1)).fill()
            }
            let tint = (hovering || pressed) ? PreferencePalette.text : PreferencePalette.secondary
            if let icon = NSImage(systemSymbolName:symbolName,accessibilityDescription:title)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize:10,weight:.semibold)) {
                let tinted = NSImage(size:icon.size,flipped:false) { rect in
                    icon.draw(in:rect); tint.setFill(); rect.fill(using:.sourceIn); return true
                }
                let size = icon.size
                tinted.draw(in:NSRect(x:(bounds.width-size.width)/2,y:(bounds.height-size.height)/2,width:size.width,height:size.height))
            }
            return
        }

        let shape = NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:6,yRadius:6)
        PreferencePalette.blueWash.withAlphaComponent(pressed ? 0.95 : (hovering ? 0.85 : 0.6)).setFill()
        shape.fill()
        PreferencePalette.border.withAlphaComponent(0.9).setStroke()
        shape.lineWidth = 0.7; shape.stroke()

        let tint = PreferencePalette.blue
        let text = NSAttributedString(string:title,attributes:[
            .font:font ?? NSFont.systemFont(ofSize:11,weight:.medium),
            .foregroundColor:tint,
        ])
        let textSize = text.size()
        let icon = NSImage(systemSymbolName:symbolName,accessibilityDescription:nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize:9,weight:.semibold))
        let iconSize = icon?.size ?? .zero
        let gap: CGFloat = icon == nil ? 0 : 4
        let totalWidth = textSize.width + gap + iconSize.width
        let startX = (bounds.width - totalWidth) / 2
        text.draw(at:NSPoint(x:startX,y:(bounds.height-textSize.height)/2))
        if let icon {
            let tinted = NSImage(size:iconSize,flipped:false) { rect in
                icon.draw(in:rect); tint.setFill(); rect.fill(using:.sourceIn); return true
            }
            tinted.draw(in:NSRect(x:startX+textSize.width+gap,y:(bounds.height-iconSize.height)/2,width:iconSize.width,height:iconSize.height))
        }
    }
}

private final class CompressionTaskRowView: FlippedView {
    private let nameLabel: NSTextField
    private let percentLabel: NSTextField
    private let statusLabel: NSTextField
    private let progress = TaskProgressView(frame:NSRect(x:10,y:41,width:324,height:5))

    override init(frame: NSRect) {
        nameLabel = label("",NSRect(x:10,y:6,width:248,height:17),size:12,weight:.medium)
        percentLabel = label("",NSRect(x:262,y:6,width:72,height:17),size:11,weight:.semibold,color:PreferencePalette.green)
        statusLabel = label("",NSRect(x:10,y:24,width:324,height:14),size:10,color:PreferencePalette.secondary)
        super.init(frame:frame)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        percentLabel.alignment = .right
        statusLabel.lineBreakMode = .byTruncatingTail
        progress.maxValue = 100
        addSubview(nameLabel)
        addSubview(percentLabel)
        addSubview(statusLabel)
        addSubview(progress)
    }
    required init?(coder: NSCoder) { fatalError() }

    func apply(_ item: CompressionTaskItem) {
        let value = max(0,min(100,item.percent))
        nameLabel.stringValue = item.name
        nameLabel.textColor = item.queued ? PreferencePalette.secondary : PreferencePalette.text
        percentLabel.stringValue = item.queued ? "排队中" : "\(Int(value.rounded()))%"
        percentLabel.textColor = item.queued ? PreferencePalette.secondary : PreferencePalette.green
        statusLabel.stringValue = item.queued ? "等待前序任务完成" : (item.message.isEmpty ? "正在压缩…" : item.message)
        progress.doubleValue = item.queued ? 0 : value
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        let shape = NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:9,yRadius:9)
        PreferencePalette.surface.withAlphaComponent(dark ? 0.36 : 0.48).setFill()
        shape.fill()
        PreferencePalette.border.withAlphaComponent(0.45).setStroke()
        shape.lineWidth = 0.7; shape.stroke()
    }
}

final class CompressionProgressPanel: NSPanel {
    private let panelWidth: CGFloat = 380
    private let collapsedHeight: CGFloat = 94
    private let listTop: CGFloat = 100
    private let rowHeight: CGFloat = 52
    private let rowGap: CGFloat = 5
    private let maxListHeight: CGFloat = 233
    private let bottomPadding: CGFloat = 12

    private let card = GlassView(material:.hudWindow,blending:.behindWindow,rounded:true)
    private let titleLabel: NSTextField
    private let detailLabel: NSTextField
    private let percentLabel: NSTextField
    private let progress = TaskProgressView(frame:NSRect(x:18,y:69,width:344,height:8))
    private let divider = NSBox(frame:NSRect(x:18,y:92,width:344,height:1))
    private let taskScrollView = NSScrollView(frame:NSRect(x:12,y:100,width:356,height:0))
    private let taskListContent = FlippedView(frame:NSRect(x:0,y:0,width:356,height:0))
    private var rowViews: [CompressionTaskRowView] = []
    private var renderedTaskIDs: [UUID] = []

    let expandButton: PanelControlButton
    let closeButton: PanelControlButton
    var onClose: (() -> Void)?
    private(set) var isExpanded = false
    private(set) var tasks: [CompressionTaskItem] = []

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        titleLabel = label("正在压缩",NSRect(x:18,y:14,width:200,height:21),size:14,weight:.semibold)
        percentLabel = label("0%",NSRect(x:222,y:14,width:50,height:21),size:13,weight:.medium,color:PreferencePalette.green)
        detailLabel = label("",NSRect(x:18,y:41,width:344,height:18),size:11,color:PreferencePalette.secondary)
        expandButton = PanelControlButton(title:"展开",symbolName:"chevron.down",iconOnly:false,frame:NSRect(x:278,y:13,width:60,height:22)) {}
        closeButton = PanelControlButton(title:"关闭",symbolName:"xmark",iconOnly:true,frame:NSRect(x:346,y:13,width:22,height:22)) {}
        super.init(contentRect:NSRect(x:0,y:0,width:380,height:94),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        ignoresMouseEvents = false
        collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        card.frame = NSRect(origin:.zero,size:contentRect(forFrameRect:frame).size)
        card.autoresizingMask = [.width,.height]
        detailLabel.lineBreakMode = .byTruncatingMiddle
        percentLabel.alignment = .right
        progress.maxValue = 100

        expandButton.toolTip = "展开查看每个任务进度"
        expandButton.setAccessibilityLabel("展开任务列表")
        expandButton.handler = { [weak self] in self?.toggleExpanded() }

        closeButton.toolTip = "关闭浮窗（任务仍在后台运行）"
        closeButton.setAccessibilityLabel("关闭压缩任务浮窗")
        closeButton.handler = { [weak self] in self?.onClose?() }

        divider.boxType = .custom; divider.borderWidth = 0
        divider.fillColor = PreferencePalette.border.withAlphaComponent(0.75)
        divider.isHidden = true

        taskScrollView.drawsBackground = false
        taskScrollView.borderType = .noBorder
        taskScrollView.hasVerticalScroller = true
        taskScrollView.scrollerStyle = .overlay
        taskScrollView.documentView = taskListContent
        taskScrollView.isHidden = true

        card.addSubview(titleLabel)
        card.addSubview(percentLabel)
        card.addSubview(expandButton)
        card.addSubview(closeButton)
        card.addSubview(detailLabel)
        card.addSubview(progress)
        card.addSubview(divider)
        card.addSubview(taskScrollView)
        contentView = card
    }

    required init?(coder: NSCoder) { fatalError() }

    func showOrUpdate(tasks: [CompressionTaskItem], present: Bool = true) {
        self.tasks = tasks
        let activeTasks = tasks.filter { !$0.queued }
        let queuedCount = tasks.count - activeTasks.count
        if queuedCount > 0 {
            titleLabel.stringValue = "正在压缩 · \(activeTasks.count) 进行 \(queuedCount) 排队"
        } else if activeTasks.count > 1 {
            titleLabel.stringValue = "正在压缩 · \(activeTasks.count) 个任务"
        } else {
            titleLabel.stringValue = "正在压缩"
        }

        let average = tasks.isEmpty ? 0 : tasks.reduce(0.0) { $0 + ($1.queued ? 0 : max(0,min(100,$1.percent))) } / Double(tasks.count)
        progress.doubleValue = average
        percentLabel.stringValue = "\(Int(average.rounded()))%"
        if let latest = activeTasks.last ?? tasks.first {
            detailLabel.stringValue = latest.message.isEmpty ? latest.name : "\(latest.message) · \(latest.name)"
        } else {
            detailLabel.stringValue = ""
        }

        syncTaskRows()
        if present {
            let wasVisible = isVisible
            updatePanelFrame(reposition: !wasVisible)
            if !wasVisible { orderFrontRegardless() }
        }
    }

    func setExpanded(_ expanded: Bool) {
        isExpanded = expanded
        expandButton.title = expanded ? "收起" : "展开"
        expandButton.symbolName = expanded ? "chevron.up" : "chevron.down"
        expandButton.toolTip = expanded ? "收起任务列表" : "展开查看每个任务进度"
        expandButton.setAccessibilityLabel(expanded ? "收起任务列表" : "展开任务列表")
        divider.isHidden = !expanded
        taskScrollView.isHidden = !expanded
        updatePanelFrame(reposition: !isVisible)
    }

    func toggleExpanded() {
        setExpanded(!isExpanded)
    }

    func hide() {
        orderOut(nil)
    }

    func reset() {
        isExpanded = false
        expandButton.title = "展开"
        expandButton.symbolName = "chevron.down"
        expandButton.toolTip = "展开查看每个任务进度"
        expandButton.setAccessibilityLabel("展开任务列表")
        divider.isHidden = true
        taskScrollView.isHidden = true
        tasks = []
        renderedTaskIDs = []
        rowViews.forEach { $0.removeFromSuperview() }
        rowViews = []
        taskListContent.frame = NSRect(x:0,y:0,width:356,height:0)
        taskScrollView.frame = NSRect(x:12,y:listTop,width:356,height:0)
        orderOut(nil)
    }

    private func syncTaskRows() {
        let ids = tasks.map(\.id)
        if ids == renderedTaskIDs && rowViews.count == tasks.count {
            for (row, item) in zip(rowViews, tasks) { row.apply(item) }
            return
        }
        renderedTaskIDs = ids
        rowViews.forEach { $0.removeFromSuperview() }
        rowViews = []
        let rowWidth: CGFloat = 344
        for (index, item) in tasks.enumerated() {
            let y = CGFloat(index) * (rowHeight + rowGap)
            let row = CompressionTaskRowView(frame:NSRect(x:6,y:y,width:rowWidth,height:rowHeight))
            row.apply(item)
            taskListContent.addSubview(row)
            rowViews.append(row)
        }
        let contentHeight = tasks.isEmpty ? 0 : CGFloat(tasks.count) * rowHeight + CGFloat(max(0,tasks.count - 1)) * rowGap
        taskListContent.frame = NSRect(x:0,y:0,width:356,height:contentHeight)
    }

    private func targetHeight() -> (panelHeight: CGFloat, listHeight: CGFloat) {
        guard isExpanded else { return (collapsedHeight, 0) }
        let contentHeight = tasks.isEmpty ? rowHeight : CGFloat(tasks.count) * rowHeight + CGFloat(max(0,tasks.count - 1)) * rowGap
        let listHeight = min(contentHeight, maxListHeight)
        return (listTop + listHeight + bottomPadding, listHeight)
    }

    private func updatePanelFrame(reposition: Bool) {
        let (height, listHeight) = targetHeight()
        let scrollFrame = NSRect(x:12,y:listTop,width:356,height:listHeight)
        if taskScrollView.frame != scrollFrame { taskScrollView.frame = scrollFrame }
        let screen = activeScreen()
        var origin = frame.origin
        if reposition, let visible = screen?.visibleFrame {
            origin = NSPoint(x:visible.maxX - panelWidth - 24,y:visible.minY + 24)
        }
        if let visible = screen?.visibleFrame {
            let maxY = max(visible.minY + 24, visible.maxY - 24 - height)
            origin.y = min(max(origin.y, visible.minY + 24), maxY)
        }
        let target = NSRect(origin:origin,size:NSSize(width:panelWidth,height:height))
        if frame != target { setFrame(target,display:true) }
    }

    private func activeScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse,$0.frame,false) } ?? NSScreen.main ?? NSScreen.screens.first
    }
}

class LayoutView: FlippedView {
    var onLayout: (() -> Void)?
    var onFiles: (([URL]) -> Void)?
    override func layout() { super.layout(); onLayout?() }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }; onFiles?(urls); return true
    }
}
final class ActionButton: NSButton {
    var handler: (() -> Void)?
    var navigationStyle = false
    private var primaryStyle = false
    private var hovering = false
    convenience init(_ title: String, frame: NSRect, primary: Bool = false, action: @escaping () -> Void) {
        self.init(frame: frame)
        self.title = title; self.handler = action
        bezelStyle = .rounded; target = self; self.action = #selector(performAction)
        font = .systemFont(ofSize: 13, weight: .medium)
        isBordered = false; contentTintColor = accent; focusRingType = .exterior
        if primary { primaryStyle = true; isBordered = false; contentTintColor = .white; focusRingType = .exterior }
    }
    @objc func performAction() { handler?() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect],owner:self,userInfo:nil))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        if navigationStyle {
            let color = contentTintColor ?? ink
            if hovering || cell?.isHighlighted == true {
                accent.withAlphaComponent(cell?.isHighlighted == true ? 0.12 : 0.06).setFill()
                NSBezierPath(roundedRect:bounds,xRadius:7,yRadius:7).fill()
            }
            if let icon = image?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize:14,weight:.medium)) {
                let tinted = NSImage(size:icon.size,flipped:false) { rect in
                    icon.draw(in:rect); color.setFill(); rect.fill(using:.sourceIn); return true
                }
                tinted.draw(in:NSRect(x:14,y:(bounds.height-18)/2,width:18,height:18))
            }
            let text = NSAttributedString(string:title,attributes:[.font:font ?? NSFont.systemFont(ofSize:13),.foregroundColor:color])
            text.draw(at:NSPoint(x:image == nil ? (bounds.width-text.size().width)/2 : 40,y:(bounds.height-text.size().height)/2))
            return
        }
        let pressed = cell?.isHighlighted == true
        let shape = NSBezierPath(roundedRect:bounds.insetBy(dx:1,dy:1),xRadius:8,yRadius:8)
        let fill = primaryStyle ? PreferencePalette.blueWash : PreferencePalette.surface
        (hovering || pressed ? fill.blended(withFraction:pressed ? 0.12 : 0.06,of:accent)! : fill)
            .withAlphaComponent(isEnabled ? 0.65 : 0.25).setFill(); shape.fill()
        PreferencePalette.border.setStroke(); shape.lineWidth = 0.7; shape.stroke()
        let text = NSAttributedString(string:title,attributes:[.font:font ?? NSFont.systemFont(ofSize:13,weight:.medium),
            .foregroundColor:accent.withAlphaComponent(isEnabled ? 1 : 0.45)])
        let size = text.size()
        text.draw(at:NSPoint(x:(bounds.width-size.width)/2,y:(bounds.height-size.height)/2+(pressed ? 1 : 0)))
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect:bounds.insetBy(dx:1,dy:1),xRadius:8,yRadius:8).fill()
    }
}
final class ActionCheck: NSButton {
    var handler: (() -> Void)?
    convenience init(_ title: String, on: Bool, frame: NSRect, action: (() -> Void)? = nil) {
        self.init(frame: frame); self.title = title; setButtonType(.switch)
        state = on ? .on : .off; font = .systemFont(ofSize: 13)
        target = self; self.action = #selector(change); handler = action
    }
    @objc func change() { handler?() }
}
/// Draw one switch layer; an NSSwitch overlay leaves the native track visible underneath.
final class ActionToggle: NSButton {
    var handler: (() -> Void)?
    override var state: NSControl.StateValue {
        didSet { needsDisplay = true; setAccessibilityValue(state == .on ? 1 : 0) }
    }
    init(key: String, on: Bool, frame: NSRect) {
        super.init(frame:frame)
        title = ""; isBordered = false; setButtonType(.pushOnPushOff)
        identifier = NSUserInterfaceItemIdentifier(key); state = on ? .on : .off
        target = self; action = #selector(change); focusRingType = .exterior
        setAccessibilityRole(.checkBox); setAccessibilityValue(on ? 1 : 0)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func change() { needsDisplay = true; handler?() }
    override var acceptsFirstResponder: Bool { isEnabled }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 { if isEnabled { performClick(nil) } }
        else { super.keyDown(with:event) }
    }
    override func resetCursorRects() { if isEnabled { addCursorRect(bounds,cursor:.pointingHand) } }
    override func draw(_ dirtyRect: NSRect) {
        let track = NSRect(x:(bounds.width-44)/2,y:(bounds.height-24)/2,width:44,height:24)
        let shape = NSBezierPath(roundedRect:track,xRadius:12,yRadius:12)
        let fill = state == .on ? PreferencePalette.switchOn : PreferencePalette.switchOff
        fill.withAlphaComponent(isEnabled ? 0.95 : 0.4).setFill(); shape.fill()
        (NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? ink : PreferencePalette.border).setStroke()
        shape.lineWidth = 0.8; shape.stroke()
        let knob = NSRect(x:state == .on ? track.maxX-22 : track.minX+2,y:track.minY+2,width:20,height:20)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow(); shadow.shadowColor = NSColor.black.withAlphaComponent(0.12)
        shadow.shadowBlurRadius = 2; shadow.shadowOffset = NSSize(width:0,height:-1); shadow.set()
        NSColor.white.withAlphaComponent(isEnabled ? 1 : 0.65).setFill(); NSBezierPath(ovalIn:knob).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect:bounds,xRadius:13,yRadius:13).fill() }
}
func label(_ text: String, _ frame: NSRect, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = ink) -> NSTextField {
    let v = NSTextField(labelWithString: text); v.frame = frame
    v.font = .systemFont(ofSize: size, weight: weight); v.textColor = color
    v.lineBreakMode = .byTruncatingTail
    return v
}
func field(_ value: String, _ frame: NSRect, placeholder: String = "") -> NSTextField {
    let f = NSTextField(frame: frame); f.stringValue = value; f.placeholderString = placeholder
    f.font = .systemFont(ofSize: 13); f.bezelStyle = .roundedBezel
    return f
}
func card(_ frame: NSRect) -> FlippedView {
    let v = SurfaceView(frame:frame)
    v.autoresizingMask = [.width]
    return v
}
func symbol(_ name: String, _ frame: NSRect, color: NSColor = accent) -> NSImageView {
    let v = NSImageView(frame: frame); v.image = NSImage(systemSymbolName: name, accessibilityDescription: name)
    v.contentTintColor = color; v.imageScaling = .scaleProportionallyUpOrDown
    return v
}
func prettySize(_ value: UInt64) -> String {
    if value == 0 { return "0 KB" }
    return ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file)
}
func archiveURL(_ url: URL) -> Bool {
    ["zip","7z","rar","tar","gz","gzip","bz2","bzip2","xz","lz","lzip","iso","cab","pax","jar","ar","cpio","z","001","wim","dmg","tgz","tbz2","txz"].contains(url.pathExtension.lowercased())
}
func uniqueURL(_ url: URL, reserving reserved: Set<String> = []) -> URL {
    var result = url; var n = 2
    while FileManager.default.fileExists(atPath: result.path)
        || FileManager.default.fileExists(atPath: result.path+".001")
        || reserved.contains(result.path) || reserved.contains(result.path+".001") {
        let ext = url.pathExtension
        let base = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        result = url.deletingLastPathComponent().appendingPathComponent("\(base) (\(n))" + (ext.isEmpty ? "" : ".\(ext)")); n += 1
    }
    return result
}

struct FileAccessIssue: Error {
    let url: URL
    let writing: Bool
    let underlying: Error
}
enum FileAccess {
    /// Check only locations involved in this task. macOS can request access here.
    /// A successful check says nothing about other folders or Full Disk Access.
    static func check(_ request: [String:Any]) throws {
        for path in request["paths"] as? [String] ?? [] {
            let url = URL(fileURLWithPath:path)
            do {
                let values = try url.resourceValues(forKeys:[.isDirectoryKey])
                if values.isDirectory == true {
                    _ = try FileManager.default.contentsOfDirectory(atPath:path)
                } else {
                    let handle = try FileHandle(forReadingFrom:url); try handle.close()
                }
            } catch { throw FileAccessIssue(url:url,writing:false,underlying:error) }
        }
        guard let path = request["destination"] as? String, !path.isEmpty else { return }
        let target = URL(fileURLWithPath:path)
        var folder = (try? target.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true ? target : target.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath:folder.path), folder.path != "/" { folder.deleteLastPathComponent() }
        let probe = folder.appendingPathComponent(".fastzip-access-"+UUID().uuidString)
        do {
            try Data().write(to:probe,options:.withoutOverwriting)
            try FileManager.default.removeItem(at:probe)
        } catch { throw FileAccessIssue(url:folder,writing:true,underlying:error) }
    }
    static func isPermissionError(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSPOSIXErrorDomain && [Int(EACCES),Int(EPERM),Int(EROFS)].contains(e.code) { return true }
        if e.domain == NSCocoaErrorDomain && [NSFileReadNoPermissionError,NSFileWriteNoPermissionError,NSFileWriteVolumeReadOnlyError].contains(e.code) { return true }
        return (e.userInfo[NSUnderlyingErrorKey] as? Error).map(isPermissionError) ?? false
    }
    static func isReadOnlyError(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSPOSIXErrorDomain && e.code == Int(EROFS) { return true }
        if e.domain == NSCocoaErrorDomain && e.code == NSFileWriteVolumeReadOnlyError { return true }
        return (e.userInfo[NSUnderlyingErrorKey] as? Error).map(isReadOnlyError) ?? false
    }
    static func isPermissionMessage(_ message: String) -> Bool {
        let text = message.lowercased()
        return ["permission denied","operation not permitted","access is denied","access denied","read-only file system","无权限","没有权限","拒绝访问"].contains { text.contains($0) }
    }
}

final class DropZone: FlippedView {
    var onFiles: (([URL]) -> Void)?
    private var hovering = false
    override init(frame: NSRect) { super.init(frame: frame); registerForDraggedTypes([.fileURL]); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 14, yRadius: 14)
        (hovering ? accent.withAlphaComponent(0.10) : accent.withAlphaComponent(0.025)).setFill(); path.fill()
        accent.withAlphaComponent(hovering ? 0.8 : 0.3).setStroke()
        path.lineWidth = 1.5; path.setLineDash([6, 5], count: 2, phase: 0); path.stroke()
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { hovering = true; needsDisplay = true; return .copy }
    override func draggingExited(_ sender: NSDraggingInfo?) { hovering = false; needsDisplay = true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hovering = false; needsDisplay = true
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly:true]) as? [URL] ?? []
        if urls.isEmpty { return false }; onFiles?(urls); return true
    }
}

struct ArchiveEntry {
    let path: String; let size: UInt64; let packed: UInt64
    let directory: Bool; let encrypted: Bool; let modified: String
    init(_ v: [String: Any]) {
        path = v["path"] as? String ?? ""; size = (v["size"] as? NSNumber)?.uint64Value ?? 0
        packed = (v["packed"] as? NSNumber)?.uint64Value ?? 0
        directory = v["directory"] as? Bool ?? false; encrypted = v["encrypted"] as? Bool ?? false
        modified = v["modified"] as? String ?? ""
    }
}
struct CoreResult {
    let output: URL?; let entries: [ArchiveEntry]; let seconds: Double
    let error: String?; let kind: String; let warnings: [String]; let warningCount: Int
    init(output: URL?, entries: [ArchiveEntry], seconds: Double, error: String?, kind: String, warnings: [String] = [], warningCount: Int? = nil) {
        self.output = output; self.entries = entries; self.seconds = seconds
        self.error = error; self.kind = kind; self.warnings = warnings
        self.warningCount = warningCount ?? warnings.count
    }
}

final class CoreRunner {
    // A Finder action can start another compression while an earlier worker is
    // still streaming. Each worker owns its pipes and process; the app only
    // coordinates the UI and output reservation.
    private var tasks: [UUID: Process] = [:]
    var busy: Bool { !tasks.isEmpty }
    var taskCount: Int { tasks.count }
    func cancel(id: UUID? = nil) {
        let selected: [Process]
        if let id, let task = tasks[id] { selected = [task] }
        else if id == nil { selected = Array(tasks.values) }
        else { selected = [] }
        for p in selected { kill(-p.processIdentifier, SIGTERM); p.terminate() }
    }
    @discardableResult
    func run(id: UUID = UUID(), _ request: [String: Any], progress: @escaping (Double, String) -> Void, completion: @escaping (CoreResult) -> Void) -> UUID? {
        let p = Process()
        p.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/fastzip-core")
        let input = Pipe(), output = Pipe(), errors = Pipe()
        p.standardInput = input; p.standardOutput = output; p.standardError = errors
        p.qualityOfService = .utility
        do { try p.run() } catch {
            completion(CoreResult(output:nil, entries:[], seconds:0, error:error.localizedDescription, kind:"error")); return nil
        }
        tasks[id] = p
        let data = (try? JSONSerialization.data(withJSONObject: request)) ?? Data()
        input.fileHandleForWriting.write(data); try? input.fileHandleForWriting.close()
        // Drain stderr concurrently to EOF so a noisy worker can never block on a full pipe.
        let stderrGroup = DispatchGroup()
        var stderrSample = Data()
        stderrGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let errStream = errors.fileHandleForReading
            let limit = 16 * 1024
            while true {
                let chunk = errStream.availableData
                if chunk.isEmpty { break }
                if stderrSample.count < limit {
                    stderrSample.append(chunk.prefix(limit - stderrSample.count))
                }
            }
            try? errStream.close()
            stderrGroup.leave()
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var buffer = Data(), entries: [ArchiveEntry] = [], warnings: [String] = [], warningCount = 0
            var result: [String:Any] = [:], failure: [String:Any] = [:]
            let stream = output.fileHandleForReading
            while true {
                let chunk = stream.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 10) {
                    let line = buffer.prefix(upTo: newline); buffer.removeSubrange(...newline)
                    guard let event = try? JSONSerialization.jsonObject(with: line) as? [String:Any] else { continue }
                    switch event["event"] as? String {
                    case "entry": if let e = event["entry"] as? [String:Any] { entries.append(ArchiveEntry(e)) }
                    case "warning":
                        let count = max(1, (event["count"] as? NSNumber)?.intValue ?? 1)
                        warningCount += count
                        if let message = event["message"] as? String, warnings.count < 100 { warnings.append(message) }
                    case "progress":
                        let pct = (event["percent"] as? NSNumber)?.doubleValue ?? 0
                        let message = event["message"] as? String ?? "正在处理…"
                        DispatchQueue.main.async { progress(pct, message) }
                    case "result": result = event
                    case "error": failure = event
                    default: break
                    }
                }
            }
            try? stream.close()
            p.waitUntilExit()
            stderrGroup.wait()
            let stderrText = String(data: stderrSample, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = (stderrText?.isEmpty == false ? stderrText : nil) ?? "任务未完成（\(p.terminationStatus)）"
            let error = failure["message"] as? String ?? (p.terminationStatus != 0 ? fallback : nil)
            let path = result["output"] as? String
            let response = CoreResult(output:path.map { URL(fileURLWithPath:$0) }, entries:entries,
                seconds:result["seconds"] as? Double ?? 0, error:error,
                kind:failure["kind"] as? String ?? "error", warnings:warnings, warningCount:warningCount)
            DispatchQueue.main.async { [weak self] in
                self?.tasks.removeValue(forKey: id)
                completion(response)
            }
        }
        return id
    }
}

struct PasswordRecord: Codable {
    let id: String; let name: String; let date: Date
}
final class PasswordVault {
    static let shared = PasswordVault()
    private let service = "local.fastzip.lite.passwords"
    var records: [PasswordRecord] {
        get { (try? JSONDecoder().decode([PasswordRecord].self, from: UserDefaults.standard.data(forKey:"passwordRecords") ?? Data())) ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey:"passwordRecords") }
    }
    func password(_ id: String) -> String? {
        let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:service,
            kSecAttrAccount as String:id, kSecReturnData as String:true, kSecMatchLimit as String:kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data:data, encoding:.utf8)
    }
    @discardableResult func add(_ password: String, name: String) -> Bool {
        if records.contains(where:{ self.password($0.id) == password }) { return true }
        let id = UUID().uuidString
        let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:service,
            kSecAttrAccount as String:id, kSecAttrLabel as String:"Hzip-tool · \(name)",
            kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlocked, kSecValueData as String:Data(password.utf8)]
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { return false }
        records.append(PasswordRecord(id:id, name:name, date:Date())); return true
    }
    func remove(_ id: String) {
        let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:service, kSecAttrAccount as String:id]
        SecItemDelete(query as CFDictionary); records.removeAll { $0.id == id }
    }
}

func makeLogo(size: CGFloat) -> NSImage {
    let image = NSImage(size:NSSize(width:size,height:size))
    image.lockFocus()
    defer { image.unlockFocus() }
    func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed:CGFloat((hex >> 16) & 255)/255,
                green:CGFloat((hex >> 8) & 255)/255,
                blue:CGFloat(hex & 255)/255,alpha:alpha)
    }
    let inset = size * 0.085
    let tile = NSRect(x:inset,y:inset,width:size-2*inset,height:size-2*inset)
    let radius = tile.width * 0.225
    let shape = NSBezierPath(roundedRect:tile,xRadius:radius,yRadius:radius)

    // One vector drawing supplies the Dock, Finder, sidebar and About page.
    NSGraphicsContext.saveGraphicsState()
    let tileShadow = NSShadow()
    tileShadow.shadowColor = color(0x001A48,alpha:0.28)
    tileShadow.shadowBlurRadius = size * 0.035
    tileShadow.shadowOffset = NSSize(width:0,height:-size*0.018)
    tileShadow.set()
    color(0x002FA7).setFill(); shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGradient(colors:[color(0x002FA7),color(0x0754AB),color(0x00BA73)],
               atLocations:[0,0.42,1],colorSpace:.sRGB)!.draw(in:shape,angle:-45)
    NSGradient(starting:NSColor.white.withAlphaComponent(0.055),
               ending:NSColor.white.withAlphaComponent(0))!.draw(in:shape,angle:-90)
    NSGradient(starting:NSColor.black.withAlphaComponent(0),
               ending:color(0x00203D,alpha:0.12))!.draw(in:shape,angle:-90)

    let rimInset = size * 0.002
    let rim = NSBezierPath(roundedRect:tile.insetBy(dx:rimInset,dy:rimInset),
                           xRadius:radius-rimInset,yRadius:radius-rimInset)
    rim.lineWidth = max(0.35,size*0.002)
    NSColor.white.withAlphaComponent(0.30).setStroke(); rim.stroke()

    func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
        NSPoint(x:tile.minX+tile.width*x,y:tile.minY+tile.height*y)
    }
    let bolt = NSBezierPath()
    bolt.move(to:point(0.15,0.15)); bolt.line(to:point(0.465,0.70))
    bolt.line(to:point(0.555,0.55)); bolt.line(to:point(0.855,0.85))
    bolt.line(to:point(0.555,0.28)); bolt.line(to:point(0.445,0.425)); bolt.close()

    NSGraphicsContext.saveGraphicsState()
    let boltShadow = NSShadow()
    boltShadow.shadowColor = color(0x002B35,alpha:0.38)
    boltShadow.shadowBlurRadius = size * 0.010
    boltShadow.shadowOffset = NSSize(width:0,height:-size*0.006)
    boltShadow.set()
    color(0xBF821B).setFill(); bolt.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGradient(colors:[color(0xFFF0AB),color(0xF5CB5B),color(0xD99724)],
               atLocations:[0,0.46,1],colorSpace:.sRGB)!.draw(in:bolt,angle:-65)
    bolt.lineWidth = max(0.2,size*0.0015)
    color(0xFFE6A0,alpha:0.65).setStroke(); bolt.stroke()
    return image
}
