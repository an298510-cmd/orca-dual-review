import Cocoa
import ApplicationServices

func signalHost(_ state:String) {
    FileHandle.standardOutput.write(Data((state+"\n").utf8))
}
final class DualApp:NSObject,NSApplicationDelegate {
    let locator=Locator()
    let toolbar=ModeToolbar()
    var chip:Chip { toolbar.review }
    private var displayedMode=Choice.normal
    let merger=MergePanel()
    lazy var mergeWindow=FloatWindow(merger,shadow:true)
    let picker=Picker(frame:CGRect(origin:.zero,size:Picker.size))
    let models=ModelPicker(frame:CGRect(origin:.zero,size:ModelPicker.size))
    lazy var options=FloatWindow(models,shadow:true)
    let recordsView=Records(frame:CGRect(x:0,y:0,width:414,height:530))
    lazy var button=FloatWindow(toolbar,shadow:false)
    lazy var popup=FloatWindow(picker,shadow:true)
    lazy var history=FloatWindow(recordsView,shadow:true)
    var anchor:Anchor?,last=Date.distantPast,notice=Date.distantPast
    var previous="";var event:Any?
    var checking=false
    private let readQueue=DispatchQueue(label:"local.dual-review.progress",qos:.utility)
    private var readBusy=false,generation=0,restorePinned=false
    private var idleStamp:Date?
    private let runsFolder=base.appendingPathComponent("runs")
    override init(){super.init()}
    func closeFlow(){
        restorePinned=false;recordsView.resetPin()
        generation+=1;history.orderOut(nil)
    }
    func dismiss(){
        closeFlow()
        if mergeWindow.isVisible {mergeWindow.orderOut(nil);merger.reset()}
        if options.isVisible {models.invalidate();options.orderOut(nil)}
        picker.clearHover();popup.orderOut(nil)
        chip.open=false;chip.hover=false;chip.needsDisplay=true
    }
    func disappear(){
        if button.isVisible{button.orderOut(nil)}
        if history.isVisible && recordsView.pinned {
            restorePinned=true;history.orderOut(nil);generation+=1
        }
        if options.isVisible || popup.isVisible || history.isVisible || mergeWindow.isVisible{dismiss()}
        anchor=nil
    }
    func frameFor(_ p:NSPanel)->CGRect {
        let r=button.frame
        let screen=(NSScreen.screens.first{$0.frame.contains(CGPoint(x:r.midX,y:r.midY))} ?? NSScreen.main)?.visibleFrame ?? r
        var f=p.frame
        f.origin.x=max(screen.minX+5,min(r.minX,screen.maxX-f.width-6))
        f.origin.y=max(screen.minY+10,min(r.maxY+7,screen.maxY-f.height-6))
        return f
    }
    func positionFlow(){
        if button.isVisible {
            let f=frameFor(history)
            if history.frame != f {history.setFrame(f,display:true)}
        }else if let screen=NSScreen.main?.visibleFrame {
            history.setFrameOrigin(CGPoint(x:screen.maxX-history.frame.width-15,y:screen.minY+40))
        }
    }
    func showHistory(){
        dismiss()
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier==orcaID else{return}
        positionFlow()
        recordsView.begin(records())
        history.orderFrontRegardless()
        last=Date.distantPast
    }
    func refreshProgress(_ force:Bool){
        let date=Date()
        guard !readBusy && (force || date.timeIntervalSince(last)>0.86) else{return}
        last=date;readBusy=true
        let visible=history.isVisible, token=generation
        let stamp=(try? runsFolder.resourceValues(forKeys:[.contentModificationDateKey]))?.contentModificationDate
        if !force && !visible && stamp==idleStamp && !previous.isEmpty && previous != "permission" {
            readBusy=false;return
        }
        readQueue.async{[weak self] in
            let data=records(show:visible)
            DispatchQueue.main.async {
                guard let o=self else{return}
                o.readBusy=false
                guard token==o.generation else{return}
                let now=Date().timeIntervalSince1970
                if visible && o.history.isVisible{o.recordsView.render(data,at:now)}
                let active=data.filter{$0.running(now)}
                let current=active.first
                let next=current?.statusLine(at:now) ?? data.first?.statusLine(at:now) ?? "ready"
                if AXIsProcessTrusted(){o.updateStatus(next)}
                o.chip.busy=(current != nil)
                var label=""
                if let run=current {
                    let actor=["analyzing","checking"].contains(run.phase) ? run.peer:run.host
                    let phase=["waiting":"准备方案","analyzing":"独立分析","checking":"复核中","synth":"整理回复"][run.phase] ?? ""
                    label=(run.isCross && run.phase != "synth" ? run.parallelLabel : actor+" · "+phase)+"  "+run.elapsed(now)
                }
                if active.count>1 {label="有 "+String(active.count)+" 轮双审正在进行"}
                // A known terminal result cannot make further progress. The bridge
                // uses atomic replacements, so new activity changes this stamp.
                let needsFollowUp=data.contains{ r in
                    r.running(now) || (!r.legacy && r.state=="done" && r.turn.state.isEmpty && now-r.updated<180)
                }
                o.idleStamp=needsFollowUp ? nil:stamp
                o.picker.live=label
            }
        }
    }
    func toggleMerge(){
        let open=mergeWindow.isVisible
        dismiss()
        guard !open,button.isVisible,let a=anchor,let fresh=locator.find(fresh:true),
              same(a.editor,fresh.editor),same(a.window,fresh.window),fresh.frame==a.frame else{return}
        merger.begin()
        mergeWindow.setFrame(frameFor(mergeWindow),display:true)
        mergeWindow.orderFrontRegardless()
    }
    func toggle(){
        if mergeWindow.isVisible {dismiss()}
        if options.isVisible || popup.isVisible || history.isVisible{dismiss();return}
        guard let a=anchor, let fresh=locator.find(fresh:true),same(a.editor,fresh.editor) else{tick(true);return}
        let c=Choice.from(headOf(a.editor))
        picker.refresh(fresh,c);chip.open=true;chip.needsDisplay=true
        popup.setFrame(frameFor(popup),display:true);popup.orderFrontRegardless()
    }
    func openSettings(){
        guard popup.isVisible else{return}
        picker.clearHover();popup.orderOut(nil)
        models.begin()
        options.setFrame(frameFor(options),display:true);options.orderFrontRegardless()
    }
    func returnToModes(saved:Bool) {
        guard options.isVisible else{return}
        models.invalidate();options.orderOut(nil)
        guard let a=anchor,let fresh=locator.find(fresh:true),same(a.editor,fresh.editor),fresh.lead==a.lead else{dismiss();return}
        picker.refresh(fresh,Choice.from(headOf(fresh.editor)))
        if saved && !picker.warn {
            notice=Date().addingTimeInterval(3.0)
            picker.explanation="模型设置已保存，下轮双审生效"
            picker.needsDisplay=true
        }
        popup.setFrame(frameFor(popup),display:true);popup.orderFrontRegardless()
    }
    func toggleParallel(){
        if mergeWindow.isVisible {dismiss()}
        guard let a=anchor,let fresh=locator.find(fresh:true),
              same(a.editor,fresh.editor),fresh.lead==a.lead,fresh.frame==a.frame,
              Choice.from(headOf(fresh.editor))==displayedMode else{dismiss();tick(true);return}
        choose(displayedMode.togglingParallel)
    }
    func choose(_ m:Choice){
        picker.clearHover()
        guard !checking,let a=anchor,let actual=locator.find(fresh:true),same(a.editor,actual.editor),actual.lead==a.lead else{dismiss();return}
        checking=true
        let error=selectMode(m,at:actual)
        checking=false
        if let error=error{
            picker.refresh(actual,Choice.from(headOf(actual.editor)),error)
            notice=Date().addingTimeInterval(3.5)
            chip.open=true;chip.needsDisplay=true
            popup.setFrame(frameFor(popup),display:true);popup.orderFrontRegardless()
            return
        }
        dismiss();tick(true)
    }
    func updateStatus(_ status:String){
        if status != previous{signalHost(status);previous=status}
    }
    func tick(_ force:Bool=false){
        if checking{return}
        guard AXIsProcessTrusted() else{disappear();updateStatus("permission");return}
        let now=Date()
        refreshProgress(force)
        guard let f=NSWorkspace.shared.frontmostApplication,f.bundleIdentifier==orcaID,!f.isHidden else{disappear();return}
        guard let a=locator.find(fresh:force) else{
            if history.isVisible && (!button.isVisible || recordsView.pinned){
                button.orderOut(nil);anchor=nil;return
            }
            disappear();return
        }
        let sameHost=same(anchor?.editor,a.editor) && anchor?.lead==a.lead
        if !sameHost || anchor?.frame.origin != a.frame.origin {
            if options.isVisible || popup.isVisible || mergeWindow.isVisible{dismiss()}
            if history.isVisible && !recordsView.pinned && !sameHost{dismiss()}
        }
        anchor=a
        let mode=Choice.from(headOf(a.editor))
        var frame=macRect(a.frame)
        let layout=ToolbarLayout(available:frame.width,mode:mode)
        frame.size.width=layout.width
        if displayedMode != mode || !sameHost || !button.isVisible || button.frame != frame || force{
            displayedMode=mode
            if button.frame != frame{button.setFrame(frame,display:true)}
            toolbar.refresh(mode,layout,a.provider,a.peer)
            if !button.isVisible{button.orderFrontRegardless()}
        }
        if restorePinned && recordsView.pinned{
            restorePinned=false;positionFlow();history.orderFrontRegardless();last=Date.distantPast
        }
        if history.isVisible{positionFlow()}
        if popup.isVisible && notice > Date.distantPast && now>notice{
            notice=Date.distantPast;picker.refresh(a,mode)
        }
    }
    func applicationDidFinishLaunching(_ n:Notification){
        button.title="双审、并行与合并";popup.title="本轮模式";history.title="双审流程"
        chip.onTap={[weak self] in self?.toggle()}
        mergeWindow.title="合并分支"
        merger.close={[weak self] in self?.dismiss()}
        toolbar.merge.onTap={[weak self] in self?.toggleMerge()}
        picker.merge=toolbar.merge.onTap
        toolbar.parallel.onTap={[weak self] in self?.toggleParallel()}
        options.title="后台审查模型"
        picker.settings={[weak self] in self?.openSettings()}
        models.back={[weak self] saved in self?.returnToModes(saved:saved)}
        picker.pick={[weak self] m in self?.choose(m)}
        picker.history={[weak self] in self?.showHistory()}
        recordsView.close={[weak self] in self?.dismiss()}
        event=NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown]){[weak self] _ in
            if let o=self,o.mergeWindow.isVisible || o.options.isVisible || o.popup.isVisible || (o.history.isVisible && !o.recordsView.pinned){o.dismiss()}
        }
        let center=NSWorkspace.shared.notificationCenter
        center.addObserver(forName:NSWorkspace.didActivateApplicationNotification,object:nil,queue:.main){[weak self] _ in self?.tick(true)}
        center.addObserver(forName:NSWorkspace.activeSpaceDidChangeNotification,object:nil,queue:.main){[weak self] _ in self?.disappear()}
        center.addObserver(forName:NSWorkspace.screensDidSleepNotification,object:nil,queue:.main){[weak self] _ in self?.disappear()}
        Timer.scheduledTimer(withTimeInterval:0.33,repeats:true){[weak self] _ in self?.tick()}.tolerance=0.06
        tick(true)
        DispatchQueue.global(qos:.utility).async{
            while let cmd=readLine(){
                if cmd=="history" {DispatchQueue.main.async{[weak self] in self?.showHistory()}}
            }
            DispatchQueue.main.async{NSApp.terminate(nil)}
        }
    }
}
if CommandLine.arguments.contains("--test") {
    for mode in Choice.allCases {
        let rest="请比较\n第四轮 🧭"
        let val=mode.prefix+rest
        precondition(Choice.from(val)==mode && (val as NSString).substring(from:Choice.removeCount(val))==rest)
        precondition(Choice.from(rest+mode.marker) == .normal)
    }
    for msg in ["分两行\n第二行 🐳", "带附件的文字\u{fffc}", "原始空格   结尾  ", "💡 第一行\n\n第三行", ""] {
        for mode in Choice.allCases {
            let marker=mode.prefix.replacingOccurrences(of:" ",with:"\u{a0}")
            let full=marker+msg
            precondition(Choice.from(full)==mode)
            precondition((full as NSString).substring(from:Choice.removeCount(full))==msg)
        }
    }
    precondition(Choice.parallel.togglingParallel == .normal)
    precondition(Choice.normal.togglingParallel == .parallel)
    precondition(Choice.parallel.marker.contains("/orchestration") && !Choice.parallel.marker.contains("双审"))
    precondition(DraftChange("  /fork", .parallel).isCommand)
    for old in Choice.allCases {
        for next in Choice.allCases {
            for msg in ["", "检查网络 🐳\n  再汇总  ", " \n\u{fffc}附件", "📚 另一个任务"] {
                let source=(old.prefix+msg).replacingOccurrences(of:" ",with:"\u{a0}")
                let change=DraftChange(source,next)
                precondition(change.matches(next.prefix+msg))
                precondition(!change.matches(next.prefix+msg+"x"))
                precondition(Choice.from(String(change.expected.prefix(Choice.headLength)))==next)
            }
        }
        for w in 26...380 {
            let layout=ToolbarLayout(available:CGFloat(w),mode:old)
            precondition(layout.width <= CGFloat(w) && layout.review >= 26)
            precondition((w<58) == (layout.parallel==0))
            precondition((w<90) == (layout.merge==0))
        }
    }
    precondition(reportText("**结论**").string=="结论")
    for i in 0...260 {
        let a=CGRect(x:10,y:10,width:410,height:120),b=CGRect(x:12,y:80,width:34,height:34),c=CGRect(x:46+i,y:85,width:120,height:24)
        if let r=controlFrame(in:a,row:b,obstacles:[b,c,CGRect(x:166+i,y:80,width:244-i,height:34)]) {
            precondition(a.contains(r) && !r.intersects(b) && !r.intersects(c))
        }
    }
    print("PASS markers, parallel draft transitions and adaptive button placement");exit(0)
}
let app=NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate=DualApp()
app.delegate=delegate
app.run()
