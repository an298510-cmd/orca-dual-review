import Cocoa
let accent=NSColor.controlAccentColor
let darkBlue=NSColor(srgbRed:0.24,green:0.34,blue:0.87,alpha:1)
let deepColor=NSColor(srgbRed:0.01,green:0.49,blue:0.43,alpha:1)
func ink(_ mode:Choice)->NSColor {
    let dark=NSAppearance.currentDrawing().bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
    if mode == .normal{return .secondaryLabelColor}
    if mode == .cross{return dark ? .systemPurple : NSColor(srgbRed:0.47,green:0.26,blue:0.73,alpha:1)}
    if mode == .parallel{return dark ? .systemCyan : NSColor(srgbRed:0.02,green:0.38,blue:0.64,alpha:1)}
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
final class ParallelChip:Touch {
    var selected=false
    func refresh(_ mode:Choice) {
        selected=mode == .parallel
        let hint = selected ? "取消本条消息的并行指令" :
            (mode == .normal ? "添加并行指令" : "将本轮双审切换为并行任务")
        toolTip=hint+"。发送后由主助手派发独立工作者并汇总。"
        setAccessibilityLabel(selected ? "取消并行" : "并行")
        setAccessibilityHelp(toolTip)
        needsDisplay=true
    }
    override func draw(_ dirtyRect:NSRect) {
        let on=hover || isHighlighted
        let tone=ink(.parallel)
        let fg=selected || on ? tone : NSColor.labelColor.withAlphaComponent(0.68)
        let bg=selected || on ? tone.withAlphaComponent(selected ? 0.14 : 0.08) :
            NSColor.labelColor.withAlphaComponent(0.045)
        pill(bounds.insetBy(dx:0.5,dy:0.5),bg,7,selected ? tone.withAlphaComponent(0.4) : nil)
        let small=bounds.width<50
        symbol(selected ? "checkmark.circle" : Choice.parallel.icon,
               small ? bounds.midX : 16,13,12,fg,.semibold)
        if !small {text("并行",30,5,12,fg,selected ? .semibold:.medium)}
    }
}
final class MergeChip:Touch {
    override func draw(_ dirtyRect:NSRect) {
        let on=hover || isHighlighted
        let fg=on ? ink(.deep) : NSColor.labelColor.withAlphaComponent(0.68)
        pill(bounds.insetBy(dx:0.5,dy:0.5),on ? fg.withAlphaComponent(0.1) : NSColor.labelColor.withAlphaComponent(0.045),7)
        symbol("arrow.triangle.merge",bounds.width<50 ? bounds.midX:16,13,12,fg,.semibold)
        if bounds.width>=50 {text("合并",30,5,12,fg,.medium)}
    }
}
final class ModeToolbar:NSView {
    let merge=MergeChip(frame:.zero)
    let review=Chip(frame:CGRect(x:0,y:0,width:76,height:26))
    let parallel=ParallelChip(frame:CGRect(x:82,y:0,width:68,height:26))
    init() {
        super.init(frame:CGRect(x:0,y:0,width:150,height:26))
        addSubview(review);addSubview(parallel);addSubview(merge)
        merge.setAccessibilityLabel("合并分支")
        merge.toolTip="合并当前会话的分支，预览后一起发回原会话"
    }
    required init?(coder:NSCoder){fatalError()}
    func refresh(_ mode:Choice,_ layout:ToolbarLayout,_ provider:String,_ peer:String){
        review.frame=CGRect(x:0,y:0,width:layout.review,height:26)
        parallel.isHidden=layout.parallel==0
        if !parallel.isHidden {
            parallel.frame=CGRect(x:layout.review+6,y:0,width:layout.parallel,height:26)
        }
        merge.isHidden=layout.merge==0
        merge.frame=CGRect(x:layout.width-layout.merge,y:0,width:layout.merge,height:26)
        parallel.refresh(mode)
        review.mode = mode == .parallel && !parallel.isHidden ? .normal : mode
        let message:String
        switch review.mode {
        case .cross: message="交叉会审 · 双方独立出稿，交换互审，"+provider+" 汇总"
        case .parallel: message="并行已选 · 打开菜单切回普通模式"
        case .normal: message="双审 · 选择本轮模式"
        default: message=mode.name+" · "+provider+" 主办，"+peer+" 复核"
        }
        review.setAccessibilityLabel(message)
        review.toolTip=message+"。只对本轮有效。"
        review.needsDisplay=true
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
    var preview:((Row)->Void)?
    override func mouseEntered(with event:NSEvent){super.mouseEntered(with:event);preview?(self)}
    override func mouseExited(with event:NSEvent){super.mouseExited(with:event);preview?(self)}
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
private final class ModelLink:Touch {
    override func draw(_ rect:NSRect) {
        let c = hover || isHighlighted ? accent:NSColor.secondaryLabelColor
        if hover || isHighlighted {pill(bounds,c.withAlphaComponent(0.08),6)}
        symbol("slider.horizontal.3",13,13,11,c,.medium)
        text("模型设置",25,5,11.5,c,.medium)
    }
}
final class Picker:Sheet {
    static let size=CGSize(width:316,height:CGFloat(Choice.allCases.count)*53+74)
    var lead="Codex",peer="反重力",explanation="",warn=false
    var pick:((Choice)->Void)?, history:(()->Void)?, settings:(()->Void)?, merge:(()->Void)?
    var rows=[Row]()
    let preview=HoverPreview()
    func clearHover(){
        preview.hide()
        for row in rows {row.hover=false;row.needsDisplay=true}
    }
    var live=""{didSet{if live != oldValue{needsDisplay=true}}}
    override init(frame:NSRect){
        super.init(frame:frame)
        for m in Choice.allCases{
            let row=Row(frame:CGRect(x:7,y:39+CGFloat(m.rawValue)*53,width:frame.width-14,height:51))
            row.mode=m;row.setAccessibilityLabel(m.name);row.onTap={[weak self] in self?.pick?(m)}
            row.preview={[weak self] row in
                guard let picker=self else{return}
                picker.preview.track(row,picker)
            }
            rows.append(row);addSubview(row)
        }
        let join=ActionLink(frame:CGRect(x:92,y:8,width:106,height:26))
        join.title="合并分支  ›";join.onTap={[weak self] in self?.merge?()};addSubview(join)
        let models=ModelLink(frame:CGRect(x:frame.width-92,y:7,width:80,height:26))
        models.setAccessibilityLabel("模型设置")
        models.toolTip="设置 Codex 和反重力的后台模型与推理强度"
        models.onTap={[weak self] in self?.settings?()}
        addSubview(models)
        let last=ActionLink(frame:CGRect(x:frame.width-72,y:frame.height-31,width:65,height:26))
        last.title="审查流程  ›";last.onTap={[weak self] in self?.history?()};addSubview(last)
    }
    required init?(coder:NSCoder){fatalError()}
    func refresh(_ a:Anchor,_ mode:Choice,_ error:String?=nil){
        lead=a.provider;peer=a.peer
        warn=error != nil
        explanation=error ?? "仅本轮生效，发送后恢复普通"
        let details=["取消本轮双审或并行指令","\(lead) 先做，\(peer) 检查结果","\(peer) 先分析，\(lead) 拟方案，\(peer) 再复核","双方独立出稿，交换互审，\(lead) 汇总","另派工作者，原任务继续，结果回到本会话"]
        for r in rows {
            r.selected=r.mode==mode;r.desc=details[r.mode.rawValue]
            r.setAccessibilityHelp(r.desc);r.needsDisplay=true
        }
        needsDisplay=true
    }
    override func draw(_ d:NSRect){
        super.draw(d)
        text("本轮模式",16,12,13,.labelColor,.semibold)
        pill(CGRect(x:bounds.width-101,y:13,width:0.5,height:14),.separatorColor,0)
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

// This view only knows the two display names. It has no session or draft access.
final class Workflow:Sheet {
    var mode=Choice.normal
    var lead="Codex",peer="反重力"
    var height:CGFloat { [148,244,292,343,244][mode.rawValue] }
    func label(_ s:String,_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ color:NSColor,_ size:CGFloat=12,_ weight:NSFont.Weight = .medium){
        let p=NSMutableParagraphStyle();p.alignment = .center
        (s as NSString).draw(in:CGRect(x:x,y:y,width:w,height:22),withAttributes:[.font:NSFont.systemFont(ofSize:size,weight:weight),.foregroundColor:color,.paragraphStyle:p])
    }
    func link(_ a:CGPoint,_ b:CGPoint){
        let c=NSColor.secondaryLabelColor.withAlphaComponent(0.6)
        let line=NSBezierPath(); line.move(to:a);line.line(to:b)
        let angle=atan2(b.y-a.y,b.x-a.x)
        for delta:CGFloat in [-0.6,0.6] {
            line.move(to:b);line.line(to:CGPoint(x:b.x-5*cos(angle+delta),y:b.y-5*sin(angle+delta)))
        }
        line.lineWidth=1.15;line.lineCapStyle = .round;c.setStroke();line.stroke()
    }
    func card(_ actor:String,_ action:String,_ y:CGFloat,_ x:CGFloat=14,_ width:CGFloat=250){
        let c=actor=="Codex" ? ink(.pair):ink(.deep)
        let narrow=width<180
        pill(CGRect(x:x,y:y,width:width,height:narrow ? 49:33),c.withAlphaComponent(0.065),7,c.withAlphaComponent(0.24))
        if narrow {
            label(actor,x,y+5,width,c,12,.semibold); label(action,x,y+25,width,.labelColor,11.5)
        }else{
            text(actor,x+13,y+8,12.5,c,.semibold)
            text(action,x+82,y+8,12.5,.labelColor,.medium)
        }
    }
    // Ease in and out vertically at each card. Separate the two crossing
    // routes with a background stroke so the intersection isn't a junction.
    private func route(_ x:CGFloat,_ y:CGFloat,_ to:CGFloat,_ bottom:CGFloat,
                       _ tint:NSColor, exchange:Bool=false, over:Bool=false){
        let a=CGPoint(x:x,y:y), b=CGPoint(x:to,y:bottom)
        let h=bottom-y, dx=to-x, path=NSBezierPath()
        path.move(to:a)
        if exchange {
            let m=CGPoint(x:x+dx/2,y:y+h/2)
            path.curve(to:m,controlPoint1:CGPoint(x:x,y:y+h*0.44),
                       controlPoint2:CGPoint(x:m.x-dx*0.19,y:m.y-h*0.37))
            path.curve(to:b,controlPoint1:CGPoint(x:m.x+dx*0.19,y:m.y+h*0.37),
                       controlPoint2:CGPoint(x:to,y:bottom-h*0.44))
        }else{
            path.curve(to:b,controlPoint1:CGPoint(x:x,y:y+h*0.60),
                       controlPoint2:CGPoint(x:to,y:bottom-h*0.60))
        }
        path.lineCapStyle = .round
        if over {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect:CGRect(x:(x+to)/2-18,y:y,width:36,height:h)).addClip()
            NSColor.windowBackgroundColor.setStroke()
            path.lineWidth=6.5;path.stroke()
            NSGraphicsContext.restoreGraphicsState()
        }
        let color=tint.withAlphaComponent(exchange ? 0.9:0.72)
        color.setStroke()
        path.lineWidth=exchange ? 1.8:1.5;path.stroke()
        let arrow=NSBezierPath()
        arrow.move(to:CGPoint(x:to-3.1,y:bottom-3.6));arrow.line(to:b)
        arrow.line(to:CGPoint(x:to+3.1,y:bottom-3.6))
        arrow.lineWidth=path.lineWidth;arrow.lineJoinStyle = .round;arrow.lineCapStyle = .round;arrow.stroke()
        if exchange {
            color.setFill()
            NSBezierPath(ovalIn:CGRect(x:x-2.3,y:y-2.3,width:4.6,height:4.6)).fill()
        }
    }
    private func crossFlow(){
        let blue=ink(.pair),green=ink(.deep)
        let l:CGFloat=74,r:CGFloat=204
        route(137,61,l,85,blue)
        route(141,61,r,85,green)
        card("Codex","独立出稿",89,14,120)
        card("反重力","独立出稿",89,144,120)
        label("交换初稿",14,140,250,.secondaryLabelColor,10.5,.medium)
        route(r,138,l,192,green,exchange:true)
        route(l,138,r,192,blue,exchange:true,over:true)
        card("Codex","审查反重力的稿件",196,14,120)
        card("反重力","审查 Codex 的稿件",196,144,120)
        route(l,246,130,271,blue)
        route(r,246,148,271,green)
        card(lead,"汇总双方意见并答复",275)
        label("双方各调用 2 次",14,bounds.height-28,250,.secondaryLabelColor,11)
    }
    override func draw(_ d:NSRect){
        super.draw(d)
        let color=ink(mode)
        symbol(mode.icon,23,21,13,color)
        text(mode.name,40,12,13,.labelColor,.semibold)
        text("流程预览",208,13,11,.secondaryLabelColor)
        label("你提交问题",14,42,250,.secondaryLabelColor,11.5)
        let center:CGFloat=139
        if mode == .parallel {
            let blue=ink(.parallel),green=ink(.deep)
            route(137,61,74,85,blue);route(141,61,204,85,green)
            card(lead,"继续原任务",89,14,120)
            card("Orca 工作者","执行新任务",89,144,120)
            route(74,138,130,166,blue);route(204,138,148,166,green)
            card(lead,"在本会话统一汇总",170)
            label("发送后由主助手派发，使用额外额度",14,bounds.height-28,250,.secondaryLabelColor,11)
        }else if mode == .cross {
            crossFlow()
        }else{
            let stages=[[(lead,"直接答复")],[(lead,"准备方案"),(peer,"检查方案和证据"),(lead,"核实意见并答复")],
                        [(peer,"独立分析"),(lead,"准备方案"),(peer,"第二轮复核"),(lead,"核实意见并答复")]][mode.rawValue]
            for (i,step) in stages.enumerated(){
                let y=CGFloat(i)*48+76
                link(CGPoint(x:center,y:y-13),CGPoint(x:center,y:y-3))
                card(step.0,step.1,y)
            }
            label(["不额外调用模型","额外调用 1 次","额外调用 2 次"][mode.rawValue],14,bounds.height-28,250,.secondaryLabelColor,11)
        }
    }
}

final class HoverPreview {
    let view=Workflow(frame:CGRect(x:0,y:0,width:278,height:286))
    lazy var panel:FloatWindow={
        let p=FloatWindow(view,shadow:true)
        p.ignoresMouseEvents=true
        return p
    }()
    private var waiting:DispatchWorkItem?
    func hide(){
        waiting?.cancel();waiting=nil
        if panel.isVisible{panel.orderOut(nil)}
    }
    func track(_ row:Row,_ picker:Picker){
        let visible=panel.isVisible
        hide()
        guard row.hover else{return}
        let task=DispatchWorkItem{[weak self,weak row,weak picker] in
            guard let o=self, let row=row, let picker=picker, row.hover,
                  let menu=picker.window, menu.isVisible, let screen=menu.screen?.visibleFrame,
                  row.bounds.contains(row.convert(menu.convertPoint(fromScreen:NSEvent.mouseLocation),from:nil)) else{return}
            let v=o.view
            v.lead=picker.lead;v.peer=picker.peer;v.mode=row.mode
            let f=menu.frame, w:CGFloat=278,h=v.height
            let y=max(screen.minY+5,min(f.maxY-h,screen.maxY-h-5))
            let options=[CGPoint(x:f.maxX+7,y:y),CGPoint(x:f.minX-w-7,y:y),
                         CGPoint(x:f.midX-w/2,y:f.maxY+7),CGPoint(x:f.midX-w/2,y:f.minY-h-7)]
            guard let origin=options.first(where:{screen.contains(CGRect(origin:$0,size:CGSize(width:w,height:h)))}) else{return}
            o.panel.setFrame(CGRect(origin:origin,size:CGSize(width:w,height:h)),display:true)
            v.needsDisplay=true;o.panel.orderFrontRegardless()
        }
        waiting=task
        DispatchQueue.main.asyncAfter(deadline:.now()+(visible ? 0.05:0.18),execute:task)
    }
}
