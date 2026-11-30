import AppKit
import Security
import QuartzCore

let accent = NSColor(name:NSColor.Name("HzipAccent")) { appearance in
    appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        ? NSColor(srgbRed:0.43,green:0.67,blue:1,alpha:1)
        : NSColor(srgbRed:0.16,green:0.34,blue:0.88,alpha:1)
}
let savedInk = NSColor(name:NSColor.Name("HzipSaved")) { appearance in
    appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        ? NSColor(srgbRed:0.36,green:0.85,blue:0.76,alpha:1)
        : NSColor(srgbRed:0.02,green:0.43,blue:0.39,alpha:1)
}
let ink = NSColor.labelColor
let muted = NSColor.secondaryLabelColor

/// Settings use solid, quiet surfaces so the blue and mint stay consistent over any desktop.
enum PreferencePalette {
    static func adaptive(_ name: String, light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name:NSColor.Name("HzipPreference"+name)) { appearance in
            let hex = appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed:CGFloat((hex >> 16) & 255)/255,
                           green:CGFloat((hex >> 8) & 255)/255,blue:CGFloat(hex & 255)/255,alpha:1)
        }
    }
    static let background = adaptive("Background",light:0xF3F8FB,dark:0x18252D)
    static let sidebar = adaptive("Sidebar",light:0xEAF3F8,dark:0x1C2D37)
    static let surface = adaptive("Surface",light:0xFFFFFF,dark:0x24343D)
    static let blueWash = adaptive("BlueWash",light:0xE4F1FA,dark:0x2C4453)
    static let mintWash = adaptive("MintWash",light:0xEAF6F0,dark:0x283F38)
    static let blue = adaptive("Blue",light:0x326A8C,dark:0xA4D4EF)
    static let green = adaptive("Green",light:0x33765D,dark:0xA4DCC1)
    static let text = adaptive("Text",light:0x263D4B,dark:0xE4EEF3)
    static let secondary = adaptive("Secondary",light:0x647985,dark:0xAEBDC6)
    static let border = adaptive("Border",light:0xDCE8ED,dark:0x3B505B)
    static let switchOn = adaptive("SwitchOn",light:0x8ACCB0,dark:0x78B99E)
    static let switchOff = adaptive("SwitchOff",light:0xDCE6EB,dark:0x536671)
}

final class PreferenceSurfaceView: FlippedView {
    var highlighted = false
    var fill: NSColor = PreferencePalette.surface
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:12,yRadius:12)
        (highlighted ? PreferencePalette.mintWash : fill).setFill(); shape.fill()
        (NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? NSColor.separatorColor : PreferencePalette.border).setStroke()
        shape.lineWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1.5 : 0.7; shape.stroke()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

final class PreferenceStatusLabel: NSTextField {
    override func draw(_ dirtyRect: NSRect) {
        PreferencePalette.mintWash.setFill()
        NSBezierPath(roundedRect:bounds,xRadius:13,yRadius:13).fill()
        super.draw(dirtyRect)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

class FlippedView: NSView { override var isFlipped: Bool { true } }
/// Native blur with a translucent wash keeps text readable without hiding the backdrop.
final class SurfaceView: FlippedView {
    private let effect = NSVisualEffectView()
    private let finish = GlassFinish()
    override init(frame: NSRect) {
        super.init(frame:frame)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.shadowOpacity = 0.06; layer?.shadowRadius = 12; layer?.shadowOffset = CGSize(width:0,height:-3)
        effect.frame = bounds; effect.autoresizingMask = [.width,.height]
        effect.material = .hudWindow; effect.blendingMode = .withinWindow; effect.state = .followsWindowActiveState
        effect.alphaValue = 0.72
        effect.wantsLayer = true; effect.layer?.cornerRadius = 16; effect.layer?.masksToBounds = true
        addSubview(effect)
        finish.frame = bounds; finish.autoresizingMask = [.width,.height]; addSubview(finish)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); finish.needsDisplay = true }
}

private final class GlassFinish: FlippedView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        let shape = NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:16,yRadius:16)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            NSColor.controlBackgroundColor.setFill(); shape.fill()
        } else {
            NSGradient(starting:NSColor.white.withAlphaComponent(dark ? 0.075 : 0.48),
                       ending:NSColor.white.withAlphaComponent(dark ? 0.025 : 0.24))?.draw(in:shape,angle:90)
        }
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        (contrast ? NSColor.separatorColor : NSColor.white.withAlphaComponent(dark ? 0.17 : 0.72)).setStroke()
        shape.lineWidth = contrast ? 1.5 : 0.8; shape.stroke()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

/// A restrained blue/teal glow beneath the native materials, rather than an opaque canvas.
final class AmbientView: FlippedView {
    var freshStyle = false { didSet { needsDisplay = true } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        if freshStyle { PreferencePalette.background.setFill(); bounds.fill(); return }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency else {
            NSColor.windowBackgroundColor.setFill(); bounds.fill(); return
        }
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        NSColor.windowBackgroundColor.withAlphaComponent(dark ? 0.42 : 0.24).setFill(); bounds.fill()
        let glows: [(NSColor,NSPoint,CGFloat)] = [
            (.systemBlue,NSPoint(x:bounds.width*0.26,y:bounds.height*0.12),bounds.width*0.63),
            (.systemTeal,NSPoint(x:bounds.width*0.95,y:bounds.height*0.75),bounds.width*0.58)]
        for (color,center,radius) in glows {
            NSGradient(starting:color.withAlphaComponent(dark ? 0.18 : 0.13),ending:color.withAlphaComponent(0))?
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
            PreferencePalette.surface.setFill(); shape.fill()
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
    var freshStyle = false { didSet { wash.isHidden = !freshStyle } }
    init(frame: NSRect = .zero, material: NSVisualEffectView.Material, blending: NSVisualEffectView.BlendingMode = .withinWindow, rounded: Bool = false) {
        super.init(frame:frame)
        effect.frame = bounds; effect.autoresizingMask = [.width,.height]
        effect.material = material; effect.blendingMode = blending; effect.state = .followsWindowActiveState
        addSubview(effect)
        wash.frame = bounds; wash.autoresizingMask = [.width,.height]; wash.isHidden = true; addSubview(wash)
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
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) { PreferencePalette.sidebar.setFill(); bounds.fill() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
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
    var freshStyle = false {
        didSet {
            if freshStyle { isBordered = false; contentTintColor = PreferencePalette.blue; focusRingType = .exterior }
            needsDisplay = true
        }
    }
    private var primaryStyle = false
    private var hovering = false
    convenience init(_ title: String, frame: NSRect, primary: Bool = false, action: @escaping () -> Void) {
        self.init(frame: frame)
        self.title = title; self.handler = action
        bezelStyle = .rounded; target = self; self.action = #selector(performAction)
        font = .systemFont(ofSize: 13, weight: .medium)
        if primary { primaryStyle = true; isBordered = false; contentTintColor = .white; focusRingType = .exterior }
    }
    @objc func performAction() { handler?() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
        guard primaryStyle || freshStyle else { return }
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect],owner:self,userInfo:nil))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        if freshStyle {
            let pressed = cell?.isHighlighted == true
            let shape = NSBezierPath(roundedRect:bounds.insetBy(dx:1,dy:1),xRadius:8,yRadius:8)
            let fill = primaryStyle ? PreferencePalette.blueWash : PreferencePalette.surface
            (hovering || pressed ? fill.blended(withFraction:pressed ? 0.12 : 0.06,of:PreferencePalette.blue)! : fill)
                .withAlphaComponent(isEnabled ? 1 : 0.45).setFill(); shape.fill()
            PreferencePalette.border.setStroke(); shape.lineWidth = 0.7; shape.stroke()
            let text = NSAttributedString(string:title,attributes:[.font:font ?? NSFont.systemFont(ofSize:13,weight:.medium),
                .foregroundColor:PreferencePalette.blue.withAlphaComponent(isEnabled ? 1 : 0.45)])
            let size = text.size()
            text.draw(at:NSPoint(x:(bounds.width-size.width)/2,y:(bounds.height-size.height)/2+(pressed ? 1 : 0)))
            return
        }
        guard primaryStyle else { super.draw(dirtyRect); return }
        let pressed = cell?.isHighlighted == true
        let shape = NSBezierPath(roundedRect:bounds.insetBy(dx:1,dy:1),xRadius:9,yRadius:9)
        let opacity: CGFloat = isEnabled ? 1 : 0.35
        let fill = NSColor(srgbRed:0.16,green:0.34,blue:0.88,alpha:1)
        NSGradient(starting:fill.blended(withFraction:pressed ? 0.08 : (hovering ? 0.08 : 0.02),of:pressed ? .black : .white)!.withAlphaComponent(opacity),
                   ending:fill.withAlphaComponent(opacity))?.draw(in:shape,angle:90)
        NSColor.white.withAlphaComponent(0.18).setStroke(); shape.lineWidth = 0.6; shape.stroke()
        let text = NSAttributedString(string:title,attributes:[.font:font ?? NSFont.systemFont(ofSize:13,weight:.medium),.foregroundColor:NSColor.white.withAlphaComponent(isEnabled ? 1 : 0.7)])
        let size = text.size()
        text.draw(at:NSPoint(x:(bounds.width-size.width)/2,y:(bounds.height-size.height)/2+(pressed ? 1 : 0)))
    }
    override var focusRingMaskBounds: NSRect { primaryStyle || freshStyle ? bounds : super.focusRingMaskBounds }
    override func drawFocusRingMask() {
        if primaryStyle || freshStyle { NSBezierPath(roundedRect:bounds.insetBy(dx:1,dy:1),xRadius:9,yRadius:9).fill() }
        else { super.drawFocusRingMask() }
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
final class ActionToggle: NSSwitch {
    var handler: (() -> Void)?
    private let finish = PreferenceSwitchFinish()
    var freshStyle = false { didSet { finish.isHidden = !freshStyle; finish.needsDisplay = true } }
    override var state: NSControl.StateValue { didSet { finish.needsDisplay = true } }
    init(key: String, on: Bool, frame: NSRect) {
        super.init(frame:frame)
        identifier = NSUserInterfaceItemIdentifier(key)
        state = on ? .on : .off
        target = self; action = #selector(change)
        finish.toggle = self; finish.frame = bounds; finish.autoresizingMask = [.width,.height]
        finish.isHidden = true; addSubview(finish)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc func change() { finish.needsDisplay = true; handler?() }
    fileprivate func drawFreshSwitch() {
        let track = NSRect(x:2,y:(bounds.height-24)/2,width:44,height:24)
        let shape = NSBezierPath(roundedRect:track,xRadius:12,yRadius:12)
        (state == .on ? PreferencePalette.switchOn : PreferencePalette.switchOff)
            .withAlphaComponent(isEnabled ? 1 : 0.45).setFill(); shape.fill()
        let knob = NSRect(x:state == .on ? track.maxX-22 : track.minX+2,y:track.minY+2,width:20,height:20)
        NSColor.white.withAlphaComponent(isEnabled ? 1 : 0.65).setFill()
        NSBezierPath(ovalIn:knob).fill()
    }
    override var focusRingMaskBounds: NSRect { freshStyle ? bounds : super.focusRingMaskBounds }
    override func drawFocusRingMask() {
        if freshStyle { NSBezierPath(roundedRect:bounds.insetBy(dx:1,dy:1),xRadius:13,yRadius:13).fill() }
        else { super.drawFocusRingMask() }
    }
}
private final class PreferenceSwitchFinish: FlippedView {
    weak var toggle: ActionToggle?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) { toggle?.drawFreshSwitch() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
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
func uniqueURL(_ url: URL) -> URL {
    var result = url; var n = 2
    while FileManager.default.fileExists(atPath: result.path) || FileManager.default.fileExists(atPath: result.path+".001") {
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
    let error: String?; let kind: String
}

final class CoreRunner {
    private(set) var process: Process?
    var busy: Bool { process != nil }
    func cancel() {
        if let p = process { kill(-p.processIdentifier, SIGTERM); p.terminate() }
    }
    func run(_ request: [String: Any], progress: @escaping (Double, String) -> Void, completion: @escaping (CoreResult) -> Void) {
        guard !busy else { return }
        let p = Process()
        p.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/fastzip-core")
        let input = Pipe(), output = Pipe(), errors = Pipe()
        p.standardInput = input; p.standardOutput = output; p.standardError = errors
        p.qualityOfService = .utility
        do { try p.run() } catch {
            completion(CoreResult(output:nil, entries:[], seconds:0, error:error.localizedDescription, kind:"error")); return
        }
        process = p
        let data = (try? JSONSerialization.data(withJSONObject: request)) ?? Data()
        input.fileHandleForWriting.write(data); try? input.fileHandleForWriting.close()
        DispatchQueue.global(qos: .utility).async {
            var buffer = Data(), entries: [ArchiveEntry] = []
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
            p.waitUntilExit()
            let error = failure["message"] as? String ?? (p.terminationStatus != 0 ? "任务未完成（\(p.terminationStatus)）" : nil)
            let path = result["output"] as? String
            let response = CoreResult(output:path.map { URL(fileURLWithPath:$0) }, entries:entries,
                seconds:result["seconds"] as? Double ?? 0, error:error, kind:failure["kind"] as? String ?? "error")
            DispatchQueue.main.async { self.process = nil; completion(response) }
        }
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
