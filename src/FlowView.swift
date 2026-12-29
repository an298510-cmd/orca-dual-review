import Cocoa

private func tint(_ s:String)->NSColor {
    if s=="finished" || s=="reviewed"{return ink(.deep)}
    if ["drafting","crosschecking"].contains(s){return ink(.cross)}
    if ["waiting","checking","analyzing","synth"].contains(s){return ink(.pair)}
    return .systemOrange
}
private func actorTone(_ actor:String)->NSColor {
    return actor=="你" ? .secondaryLabelColor : ink(actor=="Codex" ? .pair:.deep)
}
private func summaryLine(_ value:String)->String {
    let lines=value.components(separatedBy:.newlines).map{$0.trimmingCharacters(in:.whitespaces)}
    let line=lines.first(where:{!$0.isEmpty && !$0.hasPrefix("#")}) ?? value
    return line.replacingOccurrences(of:"**",with:"").replacingOccurrences(of:"`",with:"")
}
private func statusTag(_ title:String,_ right:CGFloat,_ y:CGFloat,_ c:NSColor) {
    let w=CGFloat(title.count)*11.8+17
    pill(CGRect(x:right-w,y:y,width:w,height:22),c.withAlphaComponent(0.105),7)
    text(title,right-w+8,y+3,11.5,c,.medium,w-10)
}
private func rightText(_ title:String,_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ c:NSColor,_ weight:NSFont.Weight = .regular) {
    let w=ceil((title as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:size,weight:weight)]).width)
    text(title,x-w,y,size,c,weight,w+2)
}
// Retain the request made at the time, including explicit CLI defaults.
// The assistant performing the final synthesis uses the main chat settings.
private struct ModelStrip {
    struct Entry {
        let actor:String,model:String,effort:String
        let fast:Bool?
        var full:String {
            let speed=fast.map{$0 ? " · 已请求 Fast":" · 普通速度"} ?? ""
            return actor+" "+model+(effort.isEmpty ? "":" · 推理强度"+effort)+speed
        }
        func fitted(_ limit:CGFloat)->(String,CGFloat,CGFloat) {
            // Keep the identifying suffix visible in the narrow history rows.
            let short=model.replacingOccurrences(of:"Orchestrator (",with:"编排 (")
                .replacingOccurrences(of:"Gemini ",with:"").replacingOccurrences(of:"Claude ",with:"")
            for name in [model,short] {
                for size:CGFloat in [11,10.5,10] {
                    let w=ceil((name as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:size)]).width)
                    if w<=limit{return (name,size,w)}
                }
            }
            return (short,10,limit)
        }
    }
    let entries:[Entry]
    init(_ run:Run?) {
        guard let run=run,let snapshot=run.models else{entries=[];return}
        entries=(run.isCross ? ["codex","agy"]:[run.reviewer]).compactMap{key in
            guard let item=snapshot[key] else{return nil}
            return Entry(actor:key=="codex" ? "Codex":"反重力",model:item.displayName,effort:item.strength(key),
                         fast:key=="codex" ? item.fast:nil)
        }
    }
    var height:CGFloat {entries.isEmpty ? 0:27}
    var description:String? {
        entries.isEmpty ? nil : "本轮后台模型设置\n"+entries.map{$0.full}.joined(separator:"\n")
    }
    func draw(_ rect:NSRect) {
        guard !entries.isEmpty else{return}
        let y=rect.minY
        text("后台",rect.minX,y+3,11,.secondaryLabelColor,.medium,26)
        let w=floor((rect.width-30-6*CGFloat(entries.count-1))/CGFloat(entries.count))
        for (i,e) in entries.enumerated() {
            let c=actorTone(e.actor),x=rect.minX+30+CGFloat(i)*(w+6)
            let compact=e.fast != nil && entries.count>1
            // A narrow standard-speed badge needs two full characters in place of a bolt.
            let small=compact && e.fast==false
            let font:CGFloat=small ? 10:11
            let inset:CGFloat=small ? 41:compact ? 45:48
            let pad:CGFloat=small ? 5:7
            let effort:CGFloat=e.effort.isEmpty ? 0:CGFloat(e.effort.count)*font+(compact ? 5:8)
            let room=w-inset-pad-effort
            let bolt=e.fast==true && e.fitted(room).2+29>room
            let speed:CGFloat=e.fast==nil ? 0:bolt ? 13:small ? 25:29
            let (title,size,name)=e.fitted(room-speed)
            let width=inset+name+effort+speed+pad
            pill(CGRect(x:x,y:y,width:width,height:21),c.withAlphaComponent(0.075),6)
            text(e.actor,x+(compact ? 5:7),y+3+(11-font),font,c,.semibold,37)
            text(title,x+inset,y+3+(11-size),size,.labelColor,.regular,name+2)
            if !e.effort.isEmpty {rightText(e.effort,x+width-pad-speed,y+3+(11-font),font,c,.medium)}
            if let fast=e.fast {
                if bolt {symbol("bolt.fill",x+width-10,y+10.5,10,c)}
                else {rightText(fast ? "Fast":"普通",x+width-pad,y+3+(11-font),font,fast ? c:.secondaryLabelColor,.semibold)}
            }
        }
    }
}
private final class ModelHeading:NSView {
    override var isFlipped:Bool{true}
    var strip=ModelStrip(nil)
    func update(_ run:Run?) {
        strip=ModelStrip(run)
        toolTip=strip.description
        isHidden=strip.entries.isEmpty
        setAccessibilityElement(!isHidden);setAccessibilityRole(.staticText)
        setAccessibilityLabel(strip.description)
        needsDisplay=true
    }
    override func draw(_ dirtyRect:NSRect){strip.draw(bounds)}
}
private final class HeaderAction:Touch{
    var icon="",active=false
    override func draw(_ r:NSRect) {
        let c=active ? ink(.pair):NSColor.secondaryLabelColor
        if active || hover {pill(bounds,c.withAlphaComponent(active ? 0.11:0.07),6)}
        if !icon.isEmpty{symbol(icon,bounds.midX,bounds.midY,12,c)}
        else{text(title,6,5,12,c,.medium)}
    }
}
private final class HistoryButton:Touch{
    var run:Run!,at:Double=0
    var strip=ModelStrip(nil)
    override func draw(_ dirtyRect:NSRect){
        let r=run!,s=r.stage(at:at)
        let c=tint(s)
        if hover{pill(bounds,c.withAlphaComponent(0.07))}
        symbol("chevron.right",bounds.width-12,30,10,.tertiaryLabelColor)
        let title=r.turn.question.isEmpty ? r.name+" · "+r.host+"主办":summaryLine(r.turn.question)
        text(title,10,9,13,.labelColor,.semibold,bounds.width-116)
        statusTag(r.label(s),bounds.width-28,8,c)
        text(r.info,10,32,11,.secondaryLabelColor,.regular,bounds.width-78)
        text(r.name,bounds.width-81,32,11,ink(r.isCross ? .cross:r.deep ? .deep:.pair),.medium)
        strip.draw(CGRect(x:10,y:55,width:bounds.width-20,height:strip.height))
        pill(CGRect(x:10,y:bounds.height-1,width:bounds.width-23,height:0.5),.separatorColor,0)
    }
}
private final class Track:NSView {
    override var isFlipped:Bool{true}
    var centers=[CGFloat]()
    var completed=[Bool]()
    override func draw(_ d:NSRect){
        for i in centers.indices where i+1<centers.count{
            let path=NSBezierPath()
            let a=centers[i]+10,b=centers[i+1]-11
            let c=completed[i] ? ink(.deep).withAlphaComponent(0.45):NSColor.tertiaryLabelColor
            path.move(to:CGPoint(x:68,y:a));path.line(to:CGPoint(x:68,y:b))
            if !completed[i] {path.setLineDash([3,3],count:2,phase:0)}
            c.setStroke();path.lineWidth=1.3;path.stroke()
            let tip=NSBezierPath()
            tip.move(to:CGPoint(x:65,y:b-4));tip.line(to:CGPoint(x:68,y:b));tip.line(to:CGPoint(x:71,y:b-4))
            tip.lineWidth=1.3;tip.stroke()
        }
    }
}
private final class StepCard:Touch {
    var step:FlowStep!,now:Double=0,open=false
    override func draw(_ d:NSRect){
        guard let s=step else{return}
        let working=s.state == .working
        let later=s.state == .later || s.state == .skipped
        let warning=s.state == .stopped || s.state == .uncertain
        let tint=warning ? NSColor.systemOrange : later ? NSColor.secondaryLabelColor:actorTone(s.actor)
        let cc=working ? tint : later ? NSColor.tertiaryLabelColor : warning ? .systemOrange:ink(.deep)
        let x:CGFloat=84
        let card=CGRect(x:x,y:1,width:bounds.width-x-1,height:bounds.height-2)
        let stroke=working ? tint.withAlphaComponent(0.85) : tint.withAlphaComponent(later ? 0.12:0.23)
        let fill=tint.withAlphaComponent(working || hover || open ? 0.095:later ? 0.025:0.042)
        pill(card,fill,10,stroke)
        if s.at != nil {
            let font=NSFont.monospacedDigitSystemFont(ofSize:10.5,weight:.medium)
            (clockText(s.at) as NSString).draw(at:CGPoint(x:2,y:17),withAttributes:[.font:font,.foregroundColor:NSColor.secondaryLabelColor])
        }
        if !working{
            if later{symbol("circle",68,24,11,cc)}
            else{
                cc.setFill();NSBezierPath(ovalIn:CGRect(x:61,y:17,width:14,height:14)).fill()
                symbol(warning ? "exclamationmark":"checkmark",68,24,8,.white,.bold)
            }
        }
        let duration=s.duration(now)
        if !duration.isEmpty{rightText(duration,48,35,10,working ? tint:.secondaryLabelColor,.medium)}
        let y:CGFloat=11
        text(s.actor,x+13,y,13,tint,.semibold)
        let left=x+(s.actor=="你" ? 34:61)
        text(s.title,left,y,12,later ? .secondaryLabelColor:.labelColor,.medium)
        if working {rightText("进行中",card.maxX-12,y+1,11,tint,.semibold)}
        else if !s.detail.isEmpty {symbol(open ? "chevron.up":"chevron.down",card.maxX-17,y+9,10,.secondaryLabelColor)}
        else if s.state == .uncertain {rightText("待核实",card.maxX-12,y+1,11,tint)}
        else if later{rightText(s.state == .skipped ? "未执行":"待开始",card.maxX-12,y+1,11,.secondaryLabelColor)}
        if !open {
            let bodyTint=warning ? NSColor.labelColor:NSColor.secondaryLabelColor
            if bounds.height>=86{
                let body=s.summary.split(separator:"\n").filter{!$0.hasPrefix("#")}.prefix(3).joined(separator:"  ").replacingOccurrences(of:"**",with:"").replacingOccurrences(of:"`",with:"")
                let style=NSMutableParagraphStyle();style.lineBreakMode = .byWordWrapping;style.lineSpacing=2
                (body as NSString).draw(with:CGRect(x:x+13,y:y+25,width:card.width-26,height:37),options:[.usesLineFragmentOrigin,.truncatesLastVisibleLine],attributes:[.foregroundColor:bodyTint,.font:NSFont.systemFont(ofSize:12),.paragraphStyle:style])
            }else{text(summaryLine(s.summary),x+13,y+24,12,bodyTint,.regular,card.width-26)}
        }
    }
    override func resetCursorRects(){
        if step?.detail.isEmpty==false{super.resetCursorRects()}
    }
}
final class Records:Sheet {
    private let list=NSScrollView(),doc=Track()
    private let models=ModelHeading(frame:.zero)
    private let back=HeaderAction(frame:NSRect(x:0,y:0,width:64,height:27)),pin=HeaderAction(frame:NSRect(x:0,y:0,width:27,height:27))
    private var all=[Run](),selected:String?,opened=Set<String>(),isList=false
    var close:(()->Void)?
    var pinned:Bool {pin.active}
    var shownID:String?{current?.id}
    private var current:Run?{all.first(where:{$0.id==selected}) ?? all.first}
    private var now:Double=0,displayedStage=""
    private var frozen=false
    override init(frame:NSRect){
        super.init(frame:frame)
        list.drawsBackground=false;list.hasVerticalScroller=true;list.autohidesScrollers=true
        list.scrollerStyle = .overlay;list.documentView=doc;addSubview(list)
        models.frame=CGRect(x:16,y:77,width:frame.width-32,height:22)
        addSubview(models)
        layoutStrip()
        func action(_ v:HeaderAction,_ x:CGFloat,_ icon:String,_ label:String,_ fn:@escaping ()->Void){
            v.setFrameOrigin(CGPoint(x:x,y:10));v.icon=icon;v.onTap=fn;v.toolTip=label;v.setAccessibilityLabel(label);addSubview(v)
        }
        action(back,frame.width-134,"","历史记录"){[weak self] in
            guard let v=self else{return}
            v.isList.toggle()
            if !v.isList{v.selected=nil;v.frozen=false;v.opened=[]}
            v.render(v.all,force:true,at:v.now)
        }
        action(pin,frame.width-68,"pin","固定流程图，点击聊天时保持展开"){[weak self] in
            guard let v=self else{return}
            v.pin.active.toggle();v.pin.icon=v.pinned ? "pin.fill":"pin"
            v.pin.setAccessibilityLabel(v.pinned ? "取消固定":"固定流程图");v.pin.needsDisplay=true
        }
        action(HeaderAction(frame:NSRect(x:0,y:0,width:27,height:27)),frame.width-38,"xmark","关闭"){[weak self] in self?.close?()}
    }
    required init?(coder:NSCoder){fatalError()}
    func resetPin(){
        pin.active=false;pin.icon="pin";pin.setAccessibilityLabel("固定流程图");pin.needsDisplay=true
    }
    func begin(_ runs:[Run],at stamp:Double=Date().timeIntervalSince1970){
        isList=false;selected=nil;opened=[];frozen=false
        render(runs,force:true,at:stamp)
    }
    override func draw(_ d:NSRect){
        super.draw(d)
        symbol(isList ? "clock.arrow.circlepath":"point.3.connected.trianglepath.dotted",25,24,14,ink(.deep))
        text(isList ? "审查记录":"双审流程",42,13,15,.labelColor,.semibold)
        if isList{
            text("本机最近 15 轮",16,50,12,.secondaryLabelColor)
        }else if let r=current{
            let stage=r.stage(at:now),c=tint(stage)
            text(r.name+"  ·  "+dayClock.string(from:Date(timeIntervalSince1970:r.start ?? r.updated)),16,52,12,.secondaryLabelColor,.medium,bounds.width-203)
            let headline=r.label(stage)
            statusTag(headline,bounds.width-18,48,c)
            let elapsed=r.legacy ? "" : r.elapsed(now)
            if !elapsed.isEmpty {rightText(elapsed,bounds.width-42-CGFloat(headline.count)*11.8,52,11.5,.secondaryLabelColor,.medium)}
        }
        for y in [78+models.strip.height,bounds.height-31] {pill(CGRect(x:15,y:y,width:bounds.width-30,height:0.5),.separatorColor,0)}
        let footer=isList ? "点击记录查看对应流程" : current?.legacy==true ? "旧记录仅显示可核实的步骤" : "点击带箭头的节点展开详情"
        text(footer,16,bounds.height-24,11,.secondaryLabelColor,.regular)
        rightText(!isList && current?.running(now)==true ? "每秒刷新 · 北京时间":"北京时间",bounds.width-17,bounds.height-24,11,.secondaryLabelColor)
    }
    private func layoutStrip() {
        models.update(isList ? nil:current)
        let top=83+models.strip.height
        list.frame=CGRect(x:10,y:top,width:bounds.width-20,height:bounds.height-31-top)
    }
    func render(_ runs:[Run],force:Bool=false,at stamp:Double=Date().timeIntervalSince1970){
        let prev=selected,prior=current,priorAll=all
        now=stamp;all=runs
        let active=all.first(where:{$0.running(now)})
        if !(frozen && all.contains(where:{$0.id==selected})) {
            if let old=all.first(where:{$0.id==selected}),old.running(now) {selected=old.id}
            else {selected=active?.id ?? all.first?.id}
        }
        let switched=prev != selected
        if switched {opened.removeAll()}
        let stage=current?.stage(at:now) ?? ""
        let redraw=force || switched || prior != current || stage != displayedStage || (isList && priorAll != all)
        displayedStage=stage
        if !redraw{
            if current?.running(now)==true || isList{
                for case let v as StepCard in doc.subviews where v.step.state == .working {v.now=now;v.needsDisplay=true}
                for case let v as BranchCard in doc.subviews where v.step.state == .working {v.now=now;v.needsDisplay=true}
                for case let v as HistoryButton in doc.subviews {v.at=now;v.needsDisplay=true}
                needsDisplay=true
            }
            return
        }
        back.title=isList ? "返回最新":"历史记录";back.setAccessibilityLabel(back.title);back.needsDisplay=true
        layoutStrip()
        needsDisplay=true
        drawList(reset:force || switched)
    }
    private func drawList(reset:Bool=false,atTop:String?=nil){
        var pos=reset ? CGPoint.zero : list.contentView.bounds.origin
        doc.subviews.forEach{$0.removeFromSuperview()}
        doc.centers=[];doc.completed=[]
        let w=list.contentSize.width
        var y:CGFloat=5
        if all.isEmpty {
            let empty=NSTextField(wrappingLabelWithString:"还没有双审记录。\n\n在输入框选择「双人协作」「深度会审」或「交叉会审」并发送。主助手启动双审后，这里会自动显示两边的工作进度。")
            empty.textColor = .secondaryLabelColor;empty.frame=CGRect(x:13,y:18,width:w-26,height:140);doc.addSubview(empty)
        } else if isList {
            for run in all {
                let strip=ModelStrip(run)
                let b=HistoryButton(frame:CGRect(x:1,y:y,width:w-2,height:61+strip.height))
                b.run=run;b.at=now;b.strip=strip;b.toolTip=strip.description
                b.setAccessibilityLabel([run.name,run.info,run.label(run.stage(at:now)),String(run.turn.question.prefix(44)),strip.description ?? ""].joined(separator:" "))
                b.onTap={[weak self] in
                    guard let v=self else{return}
                    v.frozen=true;v.selected=run.id;v.opened=[];v.isList=false;v.render(v.all,force:true,at:v.now)
                }
                doc.addSubview(b);y+=b.frame.height+1
            }
        } else if let run=current,run.isCross {
            y=drawParallel(run,width:w-2,start:y,atTop:atTop,position:&pos)
        } else if let run=current {
            let steps=run.steps(now)
            let gap:CGFloat=11
            let h=max(62,min(94,floor((list.bounds.height-10-(CGFloat(steps.count)-1)*gap)/CGFloat(steps.count))))
            for s in steps{
                let open=opened.contains(s.key)
                if atTop==s.key {pos.y=y-5}
                let b=StepCard(frame:CGRect(x:0,y:y,width:w-2,height:h))
                b.step=s;b.now=now;b.open=open
                b.setAccessibilityLabel(s.actor+" "+s.title+" "+(s.state == .working ? "进行中":"")+String(s.summary.prefix(54)))
                if !s.detail.isEmpty {
                    b.onTap={[weak self] in
                        guard let v=self else{return}
                        if v.opened.contains(s.key){v.opened.remove(s.key)}else{v.opened.insert(s.key)}
                        v.drawList(atTop:s.key)
                    }
                }
                doc.centers.append(y+24);doc.completed.append(s.state == .done)
                doc.addSubview(b)
                if s.state == .working {
                    let spinner=NSProgressIndicator(frame:CGRect(x:60,y:y+16,width:16,height:16))
                    spinner.controlSize = .small;spinner.style = .spinning;spinner.isIndeterminate=true
                    doc.addSubview(spinner);spinner.startAnimation(nil)
                }
                if open {
                    let v=NSTextField(wrappingLabelWithString:"");v.isSelectable=true;v.attributedStringValue=reportText(s.detail)
                    let width=w-115
                    v.preferredMaxLayoutWidth=width
                    let ht=ceil(v.sizeThatFits(NSSize(width:width,height:100000)).height)+5
                    b.setFrameSize(NSSize(width:w-2,height:max(h,ht+47)))
                    v.frame=CGRect(x:95,y:y+35,width:width,height:ht);doc.addSubview(v)
                }
                y+=b.frame.height+gap
            }
            y-=gap
        }
        doc.frame=CGRect(x:0,y:0,width:w,height:max(list.contentSize.height,y+5));doc.needsDisplay=true
        pos.y=max(0,min(pos.y,doc.frame.height-list.contentSize.height))
        list.contentView.scroll(to:pos);list.reflectScrolledClipView(list.contentView)
    }
}

// Keep the two providers in fixed columns. The connecting arrows carry each
// draft to the opposite reviewer, then both reviews lead into one answer.
private final class Junction:NSView {
    enum Kind {case split,exchange,join}
    var kind:Kind = .split
    var ready=false,exchanged=false,stopped=false
    override var isFlipped:Bool{true}
    override func hitTest(_ point:NSPoint)->NSView? {nil}
    override func draw(_ dirtyRect:NSRect) {
        let m=bounds.midX,h=bounds.height
        let l=(bounds.width-12)/4,r=bounds.width-l
        let color=ready ? ink(.deep).withAlphaComponent(0.64):NSColor.tertiaryLabelColor
        func arc(_ x:CGFloat,_ to:CGFloat,_ c:NSColor){
            let line=NSBezierPath()
            line.move(to:CGPoint(x:x,y:0))
            line.curve(to:CGPoint(x:to,y:h-2),controlPoint1:CGPoint(x:x,y:h*0.56),controlPoint2:CGPoint(x:to,y:h*0.38))
            c.setStroke();line.lineWidth=1.25
            if !ready {line.setLineDash([3,3],count:2,phase:0)}
            line.stroke()
            let end=NSBezierPath()
            end.move(to:CGPoint(x:to-3,y:h-6));end.line(to:CGPoint(x:to,y:h-2));end.line(to:CGPoint(x:to+3,y:h-6))
            end.lineWidth=1.3;end.stroke()
        }
        switch kind {
        case .split:arc(m,l,color);arc(m,r,color)
        case .join:arc(l,m,color);arc(r,m,color)
        case .exchange:
            arc(l,r,ready ? ink(.pair).withAlphaComponent(0.72):color)
            arc(r,l,ready ? ink(.deep).withAlphaComponent(0.72):color)
            let badge=CGRect(x:m-37,y:h/2-11,width:74,height:22)
            pill(badge,.windowBackgroundColor,10)
            let tint=exchanged ? ink(.cross):NSColor.secondaryLabelColor
            pill(badge,tint.withAlphaComponent(0.08),10,tint.withAlphaComponent(0.25))
            symbol("arrow.left.arrow.right",m-25,h/2,9.5,tint)
            text(exchanged ? "交换初稿":stopped ? "未交换":"等待交稿",m-15,h/2-7.5,11,tint,.medium,50)
        }
    }
}

private final class BranchCard:Touch {
    var step:FlowStep!,now:Double=0,open=false
    var small=false
    override func resetCursorRects(){if step?.detail.isEmpty==false{super.resetCursorRects()}}
    override func draw(_ dirtyRect:NSRect){
        let s=step!,working=s.state == .working
        let warning=s.state == .stopped || s.state == .uncertain
        let later=s.state == .later || s.state == .skipped
        let active=hover && !s.detail.isEmpty
        let tone=warning ? NSColor.systemOrange:later ? NSColor.secondaryLabelColor:actorTone(s.actor)
        let card=bounds.insetBy(dx:1,dy:1)
        let fill=tone.withAlphaComponent(open || active || working ? 0.092:later ? 0.025:0.045)
        pill(card,fill,10,tone.withAlphaComponent(open || working ? 0.78:later ? 0.16:0.32))
        let w=bounds.width
        if !working {
            if later{symbol("circle",18,19,11,.tertiaryLabelColor)}
            else{
                (warning ? NSColor.systemOrange:ink(.deep)).setFill()
                NSBezierPath(ovalIn:CGRect(x:11,y:12,width:14,height:14)).fill()
                symbol(warning ? "exclamationmark":"checkmark",18,19,8,.white,.bold)
            }
        }
        text(s.actor,32,10,13,tone,.semibold)
        let arrow = !s.detail.isEmpty
        let right=arrow ? w-32:w-12
        if arrow{symbol(open ? "chevron.up":"chevron.down",w-17,19,10,.secondaryLabelColor)}
        var timing=s.key=="sent" ? clockText(s.at):s.duration(now)
        if !small && s.key != "sent" && s.at != nil && !timing.isEmpty {timing=clockText(s.at)+" · "+timing}
        if later {timing=s.state == .skipped ? "未执行":"待开始"}
        if warning {timing=s.state == .uncertain ? "待确认":"已停止"}
        rightText(timing,right,11,11,warning || working ? tone:.secondaryLabelColor,.medium)
        let headline=s.state == .working && small ? (s.key.hasSuffix("Draft") ? "正在独立出稿":"正在"+s.title):s.title
        let left:CGFloat=small ? 12:s.actor=="你" ? 55:84
        let tight=small && bounds.height<88
        text(headline,left,small ? (tight ? 32:35):11,12,later ? .secondaryLabelColor:.labelColor,.medium,small ? w-20:138)
        text(summaryLine(s.summary),12,small ? (tight ? 54:60):35,12,warning ? .labelColor:.secondaryLabelColor,.regular,w-24)
    }
}
private extension Records {
    func drawParallel(_ run:Run,width w:CGFloat,start:CGFloat,atTop:String?,position:inout CGPoint)->CGFloat {
        let steps=run.steps(now)
        let gap:CGFloat=12,half=(w-gap)/2
        var y=start
        func junction(_ k:Junction.Kind,_ h:CGFloat,_ ready:Bool){
            let lines=Junction(frame:CGRect(x:1,y:y,width:w,height:h))
            lines.kind=k;lines.ready=ready;lines.exchanged=run.times?["crosschecking"] != nil
            lines.stopped = !run.running(now)
            doc.addSubview(lines);y+=h
        }
        func row(_ items:[FlowStep],_ height:CGFloat){
            let paired=items.count==2,top=y
            if items.contains(where:{$0.key==atTop}) {position.y=top-5}
            for (index,s) in items.enumerated(){
                let x:CGFloat=1+(index==0 ? 0:half+gap)
                let b=BranchCard(frame:CGRect(x:x,y:top,width:paired ? half:w,height:height))
                b.small=paired;b.step=s;b.now=now;b.open=opened.contains(s.key)
                let label=s.actor+" "+s.title+" "+(s.state == .working ? "进行中 ":"")+String(s.summary.prefix(48))
                b.setAccessibilityLabel(label)
                let stamp=s.at==nil ? "":clockText(s.at)+(s.end==nil ? " 开始":" – "+clockText(s.end))
                if !stamp.isEmpty {b.toolTip=s.actor+" · "+s.title+"  "+stamp}
                if !s.detail.isEmpty {
                    b.onTap={[weak self] in
                        guard let v=self else{return}
                        let wasOpen=v.opened.contains(s.key)
                        v.opened.removeAll()
                        if !wasOpen{v.opened.insert(s.key)}
                        v.drawList(atTop:s.key)
                    }
                }
                doc.addSubview(b)
                if s.state == .working{
                    let spin=NSProgressIndicator(frame:CGRect(x:x+10,y:top+11,width:16,height:16))
                    spin.style = .spinning;spin.controlSize = .small;spin.isIndeterminate=true
                    doc.addSubview(spin);spin.startAnimation(nil)
                }
            }
            y+=height
            guard let s=items.first(where:{opened.contains($0.key) && !$0.detail.isEmpty}) else{return}
            let label=NSTextField(wrappingLabelWithString:"");label.isSelectable=true
            label.attributedStringValue=reportText(s.detail)
            let width=w-32
            label.preferredMaxLayoutWidth=width
            let h=ceil(label.sizeThatFits(NSSize(width:width,height:100000)).height)+6
            let box=NSBox(frame:CGRect(x:2,y:y+4,width:w-2,height:h+18))
            box.boxType = .custom;box.borderWidth=1;box.cornerRadius=9
            let tone=actorTone(s.actor)
            box.borderColor=tone.withAlphaComponent(0.21);box.fillColor=tone.withAlphaComponent(0.033)
            doc.addSubview(box)
            label.frame=CGRect(x:15,y:y+13,width:width,height:h)
            doc.addSubview(label);y+=h+24
        }
        let compact=models.strip.height>0
        row([steps[0]],compact ? 60:62)
        junction(.split,compact ? 23:26,steps[1].at != nil || steps[2].at != nil)
        row([steps[1],steps[2]],compact ? 82:88)
        junction(.exchange,46,run.times?["crosschecking"] != nil)
        row([steps[3],steps[4]],compact ? 82:88)
        junction(.join,compact ? 23:28,run.allReturned)
        row([steps[5]],compact ? 60:64)
        return y
    }
}
