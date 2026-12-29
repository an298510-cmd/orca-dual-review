import Cocoa

private enum Backend: String, CaseIterable {
    case codex, agy
    var name: String { self == .codex ? "Codex" : "反重力" }
    var tint: NSColor { ink(self == .codex ? .pair : .deep) }
}

private let strengthNames = ["":"默认", "none":"无", "low":"低", "medium":"中", "high":"高",
                             "xhigh":"超高", "max":"最大", "ultra":"极致"]
private struct ModelOption: Decodable {
    let id: String, label: String, efforts: [String]
    var supportsFast: Bool? = nil
    static let follow = ModelOption(id:"@chat",label:"跟随当前会话",efforts:[""])
}
private struct ModelList: Decodable {
    var version = 1
    var codex = [ModelOption](), agy = [ModelOption]()
    subscript(_ side: Backend) -> [ModelOption] {
        let items = side == .codex ? codex : agy
        return [.follow] + items.filter { !$0.id.isEmpty && !$0.efforts.isEmpty &&
            $0.efforts.count <= strengthNames.count && $0.efforts.allSatisfy {strengthNames[$0] != nil} }
    }
}
private struct Preference: Codable, Equatable {
    var model = ModelOption.follow.id, effort = ""
    // The key is absent in pre-1.2.6 preferences and on the other provider.
    var fast: Bool? = nil
    mutating func select(_ row: ModelOption) {
        let current = effort
        if row.id == ModelOption.follow.id && model != row.id {fast=nil}
        model = row.id
        // A concrete Antigravity variant always carries a supported level.
        if row.efforts.contains(current) { return }
        effort = row.efforts.contains("") ? "" :
            (row.efforts.contains("high") ? "high" : row.efforts.first ?? "")
    }
}
private struct Preferences: Codable, Equatable {
    var version = 1
    var codex = Preference(), agy = Preference()
    subscript(_ side: Backend) -> Preference {
        get { side == .codex ? codex : agy }
        set { if side == .codex {codex=newValue} else {agy=newValue} }
    }
}

private final class ModelAction: Touch {
    var paint: ((CGRect,Bool)->Void)?
    override func draw(_ rect: NSRect) { paint?(bounds, isEnabled && (hover || isHighlighted)) }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else {return false}
        fire();return true
    }
}

// The settings page and both lists are part of the same non-activating window.
// A native drop-down would open a separate tracking window over the composer.
final class ModelPicker: Sheet {
    private static let speedHeight:CGFloat = 43
    static let size = CGSize(width:374,height:352+speedHeight)
    private var wantsFast:Bool {draft.codex.fast ?? true}
    private var blockedFast:Bool {wantsFast && current(.codex)?.supportsFast == false}
    private func groupTop(_ side:Backend) -> CGFloat {side == .codex ? 65:170+Self.speedHeight}
    var back: ((Bool)->Void)?
    var selectedChat:(()->String?)?
    private struct Resolved:Decodable {let label:String,effort:String,fast:Bool?}
    private var preview=[String:Resolved]()
    private let directory = base
    private var catalog = ModelList()
    private var draft = Preferences()
    private var choosing: Backend?
    private var note = "", warning = false, job = "", revision = 0
    private var loading: Bool { !job.isEmpty }
    private let work = DispatchQueue(label:"local.dual-review.model-options",qos:.userInitiated)

    func begin() {
        invalidate()
        note="";warning=false;choosing=nil
        readCatalog()
        draft=Preferences()
        let file=directory.appendingPathComponent("model-settings.json")
        if FileManager.default.fileExists(atPath:file.path) {
            if let data=try? Data(contentsOf:file), data.count<=4096,
               let prefs=try? JSONDecoder().decode(Preferences.self,from:data),prefs.version==1 {
                draft=prefs
                for side in Backend.allCases {
                    let id = draft[side].model
                    if id.isEmpty || (side == .agy && id == "@agy") {
                        draft[side].model = ModelOption.follow.id
                    }
                }
            } else { notify("设置文件有误，请重新选择并保存",true) }
        }
        preview=[:]
        if selectedChat != nil {submit("preview")} else {rebuild()}
    }
    func invalidate() { revision+=1;job="" }
    private func readCatalog() {
        let file=directory.appendingPathComponent("model-catalog.json")
        if let data=try? Data(contentsOf:file),data.count<=131072,
           let rows=try? JSONDecoder().decode(ModelList.self,from:data),rows.version==1 {
            catalog=rows
        } else {
            catalog=ModelList()
            if FileManager.default.fileExists(atPath:file.path) { notify("模型列表不可用，请点击刷新",true) }
            else { notify("首次使用请点「刷新列表」") }
        }
    }
    private func current(_ side:Backend) -> ModelOption? {
        catalog[side].first{$0.id==draft[side].model}
    }
    private var valid:Bool {
        !blockedFast && Backend.allCases.allSatisfy{current($0)?.efforts.contains(draft[$0].effort)==true}
    }
    private func notify(_ message:String,_ alert:Bool=false) {note=message;warning=alert}

    private struct Reply:Decodable {let failed:[String];let preview:[String:Resolved]?}
    private func submit(_ command:String) {
        guard !loading else{return}
        let isSave=command=="save",isPreview=command=="preview",reader=selectedChat
        guard let script=ProcessInfo.processInfo.environment["ORCA_REVIEW_SETTINGS_SCRIPT"],script.hasPrefix("/") else {
            notify("未找到设置程序，请重新启用双审",true);rebuild();return
        }
        let token=revision
        let payload=isSave ? try? JSONEncoder().encode(draft) : nil
        job=command
        if !isPreview {notify(isSave ? "正在保存…" : "正在读取两边的模型列表…")}
        rebuild()
        work.async { [weak self] in
            let proc=Process(), input=Pipe(), output=Pipe()
            proc.executableURL=URL(fileURLWithPath:"/usr/bin/python3")
            proc.arguments=["-I","-B","-X","utf8",script,command]
            proc.standardInput=input;proc.standardOutput=output;proc.standardError=FileHandle.nullDevice
            var result:Reply?
            do {
                let body=isPreview ? reader?().map{Data($0.utf8)}:payload
                try proc.run()
                if let data=body {try input.fileHandleForWriting.write(contentsOf:data)}
                try input.fileHandleForWriting.close()
                let data=output.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                if proc.terminationStatus==0 {result=try? JSONDecoder().decode(Reply.self,from:data)}
            } catch {try? input.fileHandleForWriting.close()}
            let response=result
            DispatchQueue.main.async {
                guard let o=self, o.revision==token else{return}
                o.job=""
                if isPreview {
                    o.preview=response?.preview ?? [:];o.rebuild();return
                }
                if let response=response {
                    if isSave {o.back?(true);return}
                    o.readCatalog()
                    if response.failed.isEmpty {o.notify("模型列表已更新")}
                    else {o.notify(response.failed.joined(separator:"、")+" 刷新失败，请检查 CLI 和登录状态",true)}
                } else {o.notify(isSave ? "保存失败，请重新选择后再试" : "刷新失败，已保留原列表",true)}
                if response != nil && !isSave && o.selectedChat != nil {o.submit("preview")}
                else {o.rebuild()}
            }
        }
    }

    @discardableResult private func action(_ container:NSView, _ rect:CGRect, _ label:String,
                 _ draw:@escaping (CGRect,Bool)->Void, _ tap:@escaping ()->Void) -> ModelAction {
        let b=ModelAction(frame:rect)
        b.setAccessibilityLabel(label);b.toolTip=label;b.paint=draw;b.onTap=tap;b.isEnabled = !loading
        container.addSubview(b);return b
    }
    private func rebuild() {
        subviews.forEach{$0.removeFromSuperview()}
        needsDisplay=true
        if let side=choosing { buildList(side);return }
        action(self,CGRect(x:9,y:8,width:30,height:28),"返回本轮模式，不保存修改",{r,on in
            if on {pill(r,NSColor.labelColor.withAlphaComponent(0.06))}
            symbol("chevron.left",15,14,12,.secondaryLabelColor,.semibold)
        },{[weak self] in self?.back?(false)})
        action(self,CGRect(x:271,y:8,width:91,height:28),"刷新模型列表",{r,on in
            if on {pill(r,NSColor.labelColor.withAlphaComponent(0.06))}
            symbol("arrow.clockwise",13,14,11,.secondaryLabelColor)
            text("刷新列表",26,5,12,.secondaryLabelColor,.medium)
        },{[weak self] in self?.submit("refresh")})
            .toolTip="通过 Codex 和反重力命令行读取可选模型，仅更新本机列表"
        for side in Backend.allCases { buildGroup(side) }
        buildSpeed()
        action(self,CGRect(x:12,y:bounds.height-45,width:91,height:32),"恢复默认",{r,on in
            if on {pill(r,NSColor.labelColor.withAlphaComponent(0.06))}
            symbol("arrow.counterclockwise",14,16,11,.secondaryLabelColor)
            text("恢复默认",27,7,12,.secondaryLabelColor,.medium)
        },{[weak self] in
            self?.draft=Preferences();self?.notify("保存后模型、推理强度和速度将跟随会话");self?.rebuild()
        })
        let ready=valid && !loading
        let save=action(self,CGRect(x:277,y:bounds.height-45,width:81,height:32),"保存模型设置",{r,on in
            pill(r,ready ? accent.withAlphaComponent(on ? 0.84:1) : NSColor.quaternaryLabelColor,8)
            text("保存",28,7,12.5,ready ? .white:.disabledControlTextColor,.semibold)
        },{[weak self] in self?.submit("save")})
        save.isEnabled=ready
        action(self,CGRect(x:210,y:bounds.height-45,width:59,height:32),"取消",{r,on in
            if on {pill(r,NSColor.labelColor.withAlphaComponent(0.06))}
            text("取消",17,7,12.5,.secondaryLabelColor,.medium)
        },{[weak self] in self?.back?(false)})
    }

    private func buildGroup(_ side:Backend) {
        let y=groupTop(side)
        let row=current(side)
        let value=draft[side]
        let label=row?.label ?? "原模型不可用，请重选"
        let button=action(self,CGRect(x:110,y:y+9,width:237,height:31),side.name+" 模型，"+label,{r,on in
            pill(r.insetBy(dx:0.5,dy:0.5),NSColor.controlBackgroundColor,7,
                 on ? side.tint.withAlphaComponent(0.55):.separatorColor)
            text(label,10,7,12.5,row == nil ? .systemOrange:.labelColor,.medium,r.width-38)
            symbol("chevron.up.chevron.down",r.maxX-15,15,10,.secondaryLabelColor)
        },{[weak self] in self?.choosing=side;self?.rebuild()})
        button.setAccessibilityHelp(value.model==ModelOption.follow.id ? summary(side):"点按选择后台审查使用的模型")
        guard let options=row?.efforts,options.count>1 else{return}
        let width=319/CGFloat(options.count)
        for (n,level) in options.enumerated(){
            let selected=level==value.effort
            let name=strengthNames[level] ?? level
            let btn=action(self,CGRect(x:27+CGFloat(n)*width,y:y+59,width:width,height:28),
                    side.name+" 推理强度 "+name+(selected ? "，已选":""),
                    {r,on in
                if selected || on {pill(r.insetBy(dx:1,dy:1),selected ? side.tint.withAlphaComponent(0.13):NSColor.labelColor.withAlphaComponent(0.055),6)}
                let font=NSFont.systemFont(ofSize:12,weight:selected ? .semibold:.regular)
                let w=(name as NSString).size(withAttributes:[.font:font]).width
                text(name,floor((r.width-w)/2),6,12,selected ? side.tint:.secondaryLabelColor,selected ? .semibold:.regular)
            },{[weak self] in
                guard let o=self else{return}
                o.draft[side].effort=level;o.notify("");o.rebuild()
            })
            btn.toolTip=level.isEmpty ? "使用模型默认强度" : name+" · "+level
        }
    }
    private func buildSpeed() {
        let automatic=draft.codex.model==ModelOption.follow.id
        let available=current(.codex)?.supportsFast != false
        let choices:[Bool?]=automatic ? [nil,false,true]:[false,true]
        let x:CGFloat=automatic ? 124:179
        let width=(347-x)/CGFloat(choices.count)
        for (index,fast) in choices.enumerated() {
            let selected = automatic ? draft.codex.fast==fast : wantsFast==fast
            let title=fast.map{$0 ? "Fast":"普通"} ?? "跟随"
            let disabled = fast==true && !available
            let rect=CGRect(x:x+CGFloat(index)*width,y:groupTop(.codex)+101,width:width,height:28)
            let button=action(self,rect,"Codex 运行速度 "+title+(selected ? "，已选":""),{r,on in
                let tint=ink(.pair)
                if selected || on {
                    pill(r.insetBy(dx:1,dy:1),selected ? tint.withAlphaComponent(0.13):NSColor.labelColor.withAlphaComponent(0.055),6)
                }
                let c:NSColor = disabled ? .disabledControlTextColor:(selected ? tint:.secondaryLabelColor)
                if fast==true {symbol("bolt.fill",r.midX-16,14,11,c,.semibold)}
                text(title,r.midX+(fast==true ? -7:-12),6,12,c,selected ? .semibold:.medium)
            },{[weak self] in
                guard let o=self else{return}
                o.draft.codex.fast=fast;o.notify("");o.rebuild()
            })
            button.isEnabled = !loading && !disabled
            button.toolTip=disabled ? "当前模型不支持 Fast" : fast==nil ? "随当前会话切换普通或 Fast" :
                (fast==true ? "请求 Codex 快速处理，保留所选推理强度" : "后台 Codex 使用普通速度")
        }
    }

    private func summary(_ side:Backend)->String {
        guard let item=preview[side.rawValue] else {
            if job=="preview" {return "正在读取当前会话…"}
            return catalog[side].count<=1 ? "请先刷新模型列表":"未能预览，请核对聊天或刷新模型列表"
        }
        var parts=[item.label]
        if let strength=strengthNames[item.effort],!item.effort.isEmpty {
            let code=["xhigh":"XHigh","max":"Max","ultra":"Ultra"][item.effort] ?? item.effort.capitalized
            parts.append(strength+" ("+code+")")
        }
        if side == .codex,let fast=draft.codex.fast ?? item.fast {
            parts.append(fast ? "Fast":"普通")
        }
        return parts.joined(separator:"  ·  ")
    }

    private func buildList(_ side:Backend) {
        action(self,CGRect(x:10,y:8,width:32,height:28),"返回模型设置",{r,on in
            if on {pill(r,NSColor.labelColor.withAlphaComponent(0.06))}
            symbol("chevron.left",16,14,12,.secondaryLabelColor,.semibold)
        },{[weak self] in self?.choosing=nil;self?.rebuild()})
        let choices=catalog[side], selected=draft[side].model
        let listHeight=bounds.height-54
        let scroll=NSScrollView(frame:CGRect(x:8,y:45,width:358,height:listHeight))
        scroll.drawsBackground=false;scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true
        scroll.scrollerStyle = .overlay
        let doc=ModelRows(frame:CGRect(x:0,y:0,width:358,height:max(listHeight,CGFloat(choices.count)*29.5)))
        scroll.documentView=doc;addSubview(scroll)
        var target=CGRect.zero
        for (index,item) in choices.enumerated() {
            let checked=item.id==selected
            let frame=CGRect(x:2,y:CGFloat(index)*29.5,width:348,height:29)
            if checked {target=frame}
            let count=item.efforts.filter{!$0.isEmpty}.count
            let hint=item.id==ModelOption.follow.id ? "每轮更新" : (count==0 ? "固定强度" : String(count)+" 档强度")
            let b=action(doc,frame,item.label+(checked ? "，已选":""),{r,on in
                if checked || on {pill(r,checked ? side.tint.withAlphaComponent(0.09):NSColor.labelColor.withAlphaComponent(0.06),6)}
                text(item.label,13,6,12.5,checked ? side.tint:.labelColor,checked ? .semibold:.regular,237)
                text(hint,251,7,11,.secondaryLabelColor)
                if checked {symbol("checkmark",330,14.5,11,side.tint,.bold)}
            },{ [weak self] in
                guard let o=self else{return}
                o.draft[side].select(item);o.choosing=nil;o.notify("");o.rebuild()
            })
            b.toolTip=item.id==ModelOption.follow.id ? "按发起审查的会话选择模型和强度" : item.label+" · "+item.id
        }
        if !target.isEmpty {doc.scrollToVisible(target)}
    }

    override func draw(_ dirtyRect:NSRect) {
        super.draw(dirtyRect)
        if let side=choosing {
            text("选择"+(side == .codex ? " Codex " : "反重力")+"模型",45,12,14,.labelColor,.semibold)
            pill(CGRect(x:15,y:41,width:344,height:0.5),.separatorColor,0)
            return
        }
        text("后台审查模型",43,12,14,.labelColor,.semibold)
        text("仅影响后台出稿和复核，最终答复沿用当前聊天设置。",18,39,12,.secondaryLabelColor)
        for side in Backend.allCases {
            let y=groupTop(side)
            pill(CGRect(x:14.5,y:y+0.5,width:345,height:96+(side == .codex ? Self.speedHeight:0)),NSColor.controlBackgroundColor.withAlphaComponent(0.54),10,.separatorColor)
            pill(CGRect(x:27,y:y+21,width:7,height:7),side.tint,3.5)
            text(side.name,41,y+15,13,side.tint,.semibold)
            let auto=draft[side].model==ModelOption.follow.id
            text(auto ? "当前预览":"推理强度",28,y+42,10.5,.secondaryLabelColor,.medium)
            let levels=current(side)?.efforts ?? []
            if levels.count>1 {
                pill(CGRect(x:26,y:y+58,width:321,height:30),NSColor.labelColor.withAlphaComponent(0.047),7)
            } else {
                let explanation=auto ? summary(side) :
                    (levels.isEmpty ? "请重新选择模型":"此模型使用固定强度")
                text(explanation,28,y+62,12,auto ? side.tint:.secondaryLabelColor,auto ? .medium:.regular,319)
            }
        }
        let y=groupTop(.codex)+100
        pill(CGRect(x:27,y:y-5,width:320,height:0.5),.separatorColor,0)
        text("运行速度",28,y+7,12,.labelColor,.medium)
        let start:CGFloat=draft.codex.model==ModelOption.follow.id ? 123:178
        pill(CGRect(x:start,y:y,width:348-start,height:30),NSColor.labelColor.withAlphaComponent(0.047),7)
        let invalid=blockedFast ? "此模型不支持 Fast，请选普通速度或更换模型" : "当前组合不可用，请重选模型或强度"
        let msg=valid ? (note.isEmpty ? "每轮开始时读取设置，本轮内保持不变":note) : invalid
        text(msg,18,bounds.height-76,11.5,warning || !valid ? .systemOrange:.secondaryLabelColor,.regular,338)
        pill(CGRect(x:16,y:bounds.height-54,width:342,height:0.5),.separatorColor,0)
    }
}
private final class ModelRows:NSView {override var isFlipped:Bool{true}}
