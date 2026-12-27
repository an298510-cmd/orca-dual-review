import Cocoa
let accent=NSColor.controlAccentColor
let darkBlue=NSColor(srgbRed:0.24,green:0.34,blue:0.87,alpha:1)
let deepColor=NSColor(srgbRed:0.01,green:0.49,blue:0.43,alpha:1)
func ink(_ mode:Choice)->NSColor {
    let dark=NSApp.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
    if mode == .normal{return .secondaryLabelColor}
    if mode == .cross{return dark ? .systemPurple : NSColor(srgbRed:0.47,green:0.26,blue:0.73,alpha:1)}
    if mode == .deep{return dark ? .systemTeal : deepColor}
    return dark ? .systemIndigo.blended(withFraction:0.4,of:.white)! : darkBlue
}
func text(_ s:String,_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ c:NSColor,_ w:NSFont.Weight = .regular,_ max:CGFloat=420) {
    let p=NSMutableParagraphStyle();p.lineBreakMode = .byTruncatingTail
    (s as NSString).draw(in:NSRect(x:x,y:y,width:max,height:size+8),withAttributes:[.font:NSFont.systemFont(ofSize:size,weight:w),.foregroundColor:c,.paragraphStyle:p])
}
func symbol(_ name:String,_ x:CGFloat,_ y:CGFloat,_ width:CGFloat,_ c:NSColor,_ weight:NSFont.Weight = .medium) {
    let config=NSImage.SymbolConfiguration(pointSize:width,weight:weight).applying(.init(paletteColors:[c]))
    guard let img=NSImage(systemSymbolName:name,accessibilityDescription:nil)?.withSymbolConfiguration(config) else{return}
    let rect=CGRect(x:x-img.size.width/2,y:y-img.size.height/2,width:img.size.width,height:img.size.height)
    img.draw(in:rect,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
}
func pill(_ r:CGRect,_ color:NSColor,_ radius:CGFloat=7,_ border:NSColor?=nil) {
    let path=NSBezierPath(roundedRect:r,xRadius:radius,yRadius:radius)
    color.setFill();path.fill()
    if let b=border{b.setStroke();path.lineWidth=1;path.stroke()}
}
final class FloatWindow:NSPanel {
    init(_ view:NSView, shadow:Bool) {
        super.init(contentRect:view.bounds,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        backgroundColor = .clear;isOpaque=false;hasShadow=shadow;level = .floating
        collectionBehavior=[.transient,.moveToActiveSpace,.fullScreenAuxiliary,.ignoresCycle]
        hidesOnDeactivate=false;isReleasedWhenClosed=false;becomesKeyOnlyIfNeeded=true;contentView=view
        isMovable=false;animationBehavior = .none
    }
    override var canBecomeKey:Bool{false}
}
class Touch:NSButton {
    var hover=false
    var onTap:(()->Void)?
    override var isFlipped:Bool{true}
    override init(frame:NSRect){
        super.init(frame:frame);isBordered=false;title="";target=self;action=#selector(fire);focusRingType = .none
    }
    required init?(coder:NSCoder){fatalError()}
    override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
    override func resetCursorRects(){addCursorRect(bounds,cursor:.pointingHand)}
    override func updateTrackingAreas(){
        super.updateTrackingAreas()
        trackingAreas.forEach{removeTrackingArea($0)}
        addTrackingArea(NSTrackingArea(rect:bounds,options:[.activeAlways,.mouseEnteredAndExited,.inVisibleRect],owner:self))
    }
    override func mouseEntered(with event:NSEvent){hover=true;needsDisplay=true}
    override func mouseExited(with event:NSEvent){hover=false;needsDisplay=true}
    @objc func fire(){onTap?()}
}
final class Chip: Touch {
    var mode=Choice.normal
    var open=false
    var busy=false{didSet{if busy != oldValue {needsDisplay=true}}}
    override func draw(_ dirtyRect:NSRect){
        let tone=ink(mode)
        let active=mode != .normal
        let t=active ? tone : busy ? ink(.deep):NSColor.labelColor.withAlphaComponent(0.68)
        let on=hover || isHighlighted || open
        pill(bounds.insetBy(dx:0.5,dy:0.5),active ? tone.withAlphaComponent(on ? 0.17:0.10) : NSColor.labelColor.withAlphaComponent(on ? 0.10:0.045),7,active ? tone.withAlphaComponent(0.25):nil)
        if bounds.width<50{symbol(active ? mode.icon:"person.2",bounds.midX,13,12,t);return}
        let expanded=bounds.width>90
        let label=active ? (expanded ? mode.name:mode.compact) : "双审"
        symbol(active ? mode.icon:"person.2",15,13,12,t)
        text(label,29,5,12,t,active ? .semibold:.medium)
        if busy && !active {pill(CGRect(x:bounds.width-16,y:10,width:6,height:6),ink(.deep),3)}
        else{symbol("chevron.down",bounds.width-12,13,8.5,t,.semibold)}
    }
}
class Sheet:NSView {
    override var isFlipped:Bool{true}
    override func draw(_ dirtyRect:NSRect){
        pill(bounds.insetBy(dx:0.5,dy:0.5),NSColor.windowBackgroundColor,13,.separatorColor)
    }
}
final class Row: Touch {
    var mode=Choice.normal, selected=false, desc=""
    override func draw(_ dirtyRect:NSRect) {
        let t=ink(mode)
        if selected || hover || isHighlighted {
            pill(bounds,selected ? t.withAlphaComponent(0.10) : NSColor.labelColor.withAlphaComponent(0.055),8)
        }
        symbol(mode.icon,21,25,14,t)
        text(mode.name,41,6,13,.labelColor,.semibold)
        text(desc,41,26,11,.secondaryLabelColor,.regular,bounds.width-52)
        if selected {symbol("checkmark",bounds.width-19,16,12,mode == .normal ? accent:t,.bold)}
    }
}
final class ActionLink: Touch {

    override func draw(_ dirtyRect:NSRect) {
        let c=hover ? accent:NSColor.secondaryLabelColor
        text(title,1,4,11.5,c,.medium)
    }
}
final class Picker:Sheet {
    static let size=CGSize(width:316,height:CGFloat(Choice.allCases.count)*53+74)
    var lead="Codex",peer="反重力",explanation="",warn=false
    var pick:((Choice)->Void)?, history:(()->Void)?
    var rows=[Row]()
    var live=""{didSet{if live != oldValue{needsDisplay=true}}}
    override init(frame:NSRect){
        super.init(frame:frame)
        for m in Choice.allCases{
            let row=Row(frame:CGRect(x:7,y:39+CGFloat(m.rawValue)*53,width:frame.width-14,height:51))
            row.mode=m;row.setAccessibilityLabel(m.name);row.onTap={[weak self] in self?.pick?(m)}
            rows.append(row);addSubview(row)
        }
        let last=ActionLink(frame:CGRect(x:frame.width-72,y:frame.height-31,width:65,height:26))
        last.title="审查流程  ›";last.onTap={[weak self] in self?.history?()};addSubview(last)
    }
    required init?(coder:NSCoder){fatalError()}
    func refresh(_ a:Anchor,_ mode:Choice,_ error:String?=nil){
        lead=a.provider;peer=a.peer
        warn=error != nil
        explanation=error ?? "仅本轮生效，发送后恢复普通"
        let details=["只用当前助手，关闭本轮审查","\(lead) 先做，\(peer) 检查结果","\(peer) 先分析，\(lead) 拟方案，\(peer) 再复核","双方独立出稿，交换互审，\(lead) 汇总"]
        for r in rows {
            r.selected=r.mode==mode;r.desc=details[r.mode.rawValue]
            r.setAccessibilityHelp(r.desc);r.needsDisplay=true
        }
        needsDisplay=true
    }
    override func draw(_ d:NSRect){
        super.draw(d)
        text("本轮模式",16,12,13,.labelColor,.semibold)
        text(lead+"  ⇄  "+peer,bounds.width-120,13,11.5,.secondaryLabelColor,.medium)
        pill(CGRect(x:15,y:bounds.height-35,width:bounds.width-30,height:0.5),.separatorColor,0)
        let showLive = !warn && !live.isEmpty
        text(showLive ? live:explanation,15,bounds.height-27,11,warn ? .systemOrange:(showLive ? ink(.deep):.secondaryLabelColor),.regular,bounds.width-89)
    }
}
// Keep display local. Only style plain headings, emphasis and simple arithmetic.
// Never load links or images from a model reply.
func reportText(_ raw:String)->NSAttributedString {
    let out=NSMutableAttributedString()
    var code=false
    for part in raw.components(separatedBy:"\n"){
        if part.hasPrefix("```"){code.toggle();continue}
        var line=part
        let heading = !code && line.hasPrefix("#")
        if !code {
            line=line.replacingOccurrences(of:"^#{1,6} +",with:"",options:.regularExpression)
            line=line.replacingOccurrences(of:"^ *[-*] +",with:"•  ",options:.regularExpression)
            line=line.replacingOccurrences(of:#"\$([0-9 ()+*/=×\-\\a-z]+)\$"#,with:"$1",options:.regularExpression)
            line=line.replacingOccurrences(of:#"\times"#,with:"×").replacingOccurrences(of:#"\div"#,with:"÷")
        }
        if line.isEmpty{continue}
        let style=NSMutableParagraphStyle();style.lineSpacing=2;style.paragraphSpacing=6
        let bits=code || line.components(separatedBy:"**").count % 2 == 0 ? [line] : line.components(separatedBy:"**")
        for (i,bit) in bits.enumerated(){
            let weight:NSFont.Weight=heading || i%2==1 ? .semibold:.regular
            let font:NSFont=code ? .monospacedSystemFont(ofSize:11,weight:.regular):.systemFont(ofSize:12,weight:weight)
            out.append(NSAttributedString(string:bit+(i+1==bits.count ? "\n":""),attributes:[.foregroundColor:NSColor.labelColor,.font:font,.paragraphStyle:style]))
        }
    }
    if out.length>0{out.deleteCharacters(in:NSRange(location:out.length-1,length:1))}
    return out
}
