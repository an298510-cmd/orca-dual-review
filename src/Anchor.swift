import Cocoa
import ApplicationServices
let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/orca-duo")
let orcaID = "com.stablyai.orca"
enum Choice: Int, CaseIterable {
    case normal, pair, deep, cross, parallel
    var name:String { ["普通模式","双人协作","深度会审","交叉会审","并行任务"][rawValue] }
    var icon:String { ["bubble.left","person.2","checkmark.shield","arrow.left.arrow.right","arrow.triangle.branch"][rawValue] }
    var compact:String { ["普通","协作","会审","交叉","并行"][rawValue] }
    var togglingParallel:Choice { self == .parallel ? .normal : .parallel }
    var marker:String {
        switch self {
        case .normal: return ""
        case .parallel: return "【并行：用 Orca /orchestration 另派工作者处理下文，原任务继续，全部完成后在此会话汇总】"
        default: return "【\(name)，请先运行 ~/.local/share/orca-duo/双审】"
        }
    }
    static let headLength = allCases.map { $0.prefix.utf16.count }.max() ?? 0
    var prefix:String { self == .normal ? "" : marker + " " }
    static func from(_ value:String) -> Choice {
        let text=value.replacingOccurrences(of:"\u{a0}",with:" ")
        return allCases.first(where:{$0 != .normal && text.hasPrefix($0.marker)}) ?? .normal
    }
    static func removeCount(_ text:String) -> Int {
        let c=from(text)
        if c == .normal{return 0}
        let s=text.dropFirst(c.marker.count)
        return c.marker.utf16.count + ((s.first == " " || s.first == "\u{a0}") ? 1 : 0)
    }
}
func attribute(_ e:AXUIElement,_ name:String)->CFTypeRef? {
    var obj:CFTypeRef?
    guard AXUIElementCopyAttributeValue(e,name as CFString,&obj) == .success else{return nil}
    return obj
}
func str(_ e:AXUIElement,_ name:String)->String {attribute(e,name) as? String ?? ""}
func element(_ e:AXUIElement,_ name:String)->AXUIElement? {
    guard let obj=attribute(e,name), CFGetTypeID(obj)==AXUIElementGetTypeID() else{return nil}
    return (obj as! AXUIElement)
}
func children(_ e:AXUIElement)->[AXUIElement] {attribute(e,"AXChildren") as? [AXUIElement] ?? []}
func has(_ e:AXUIElement,_ name:String)->Bool {(attribute(e,"AXDOMClassList") as? [String] ?? []).contains(name)}
func box(_ e:AXUIElement)->CGRect? {
    var p=CGPoint.zero,s=CGSize.zero
    guard let a=attribute(e,"AXPosition"),let b=attribute(e,"AXSize"), CFGetTypeID(a)==AXValueGetTypeID(),CFGetTypeID(b)==AXValueGetTypeID(),
          AXValueGetValue(a as! AXValue,.cgPoint,&p),AXValueGetValue(b as! AXValue,.cgSize,&s) else{return nil}
    return CGRect(origin:p,size:s)
}
func macRect(_ r:CGRect)->CGRect {
    CGRect(x:r.minX,y:(NSScreen.screens.first?.frame.maxY ?? 0)-r.maxY,width:r.width,height:r.height)
}
func same(_ a:AXUIElement?, _ b:AXUIElement?)->Bool {
    if let a=a,let b=b{return CFEqual(a,b)};return false
}
func hit(_ app:AXUIElement,_ p:CGPoint)->AXUIElement? {
    var el:AXUIElement?
    return AXUIElementCopyElementAtPosition(app,Float(p.x),Float(p.y),&el) == .success ? el : nil
}
func group(of el:AXUIElement?)->AXUIElement? {
    var target=el
    for _ in 0..<7 {
        guard let e=target else {break}
        let role=str(e,"AXRole")
        if role=="AXGroup" && has(e,"max-w-(--chat-content-max-width)") {return e}
        if ["AXWindow","AXWebArea","AXMenu","AXDialog","AXApplication"].contains(role){break}
        target=element(e,"AXParent")
    }
    return nil
}
func editorIn(_ e:AXUIElement, _ depth:Int=0)->AXUIElement? {
    let role=str(e,"AXRole")
    if role=="AXTextArea" && has(e,"ProseMirror") && has(e,"text-chat-foreground-strong") {return e}
    guard role=="AXGroup" && depth<4 else{return nil}
    for c in children(e).prefix(8) {if let result=editorIn(c,depth+1){return result}}
    return nil
}
struct Anchor {
    let window:AXUIElement, group:AXUIElement, editor:AXUIElement, model:AXUIElement
    let frame:CGRect
    let lead:String
    var provider:String {lead=="agy" ? "反重力" : "Codex"}
    var peer:String {lead=="agy" ? "Codex" : "反重力"}
}
// All sizes include only the unobstructed part of the composer row.
let toolbarWidthLimit:CGFloat = 250
struct ToolbarLayout {
    let review:CGFloat, parallel:CGFloat, merge:CGFloat
    var width:CGFloat { review + (parallel > 0 ? 6 + parallel : 0) + (merge > 0 ? 6 + merge : 0) }
    init(available w:CGFloat, mode:Choice) {
        let expanded = mode != .normal && mode != .parallel
        if w >= 224 {
            review = expanded && w >= 250 ? 102 : 76
            parallel = 68; merge = 68
        } else if w >= 182 {
            review = 76; parallel = 68; merge = 26
        } else if w >= 140 {
            review = 76; parallel = 26; merge = 26
        } else {
            review = 26; parallel = w >= 58 ? 26 : 0; merge = w >= 90 ? 26 : 0
        }
    }
}
func controlFrame(in area:CGRect, row:CGRect, obstacles:[CGRect])->CGRect? {
    let extras=obstacles.filter{$0.height>8 && $0.width>5 && $0.maxY>row.midY-6 && $0.minY<row.midY+6}.sorted{$0.minX<$1.minX}
    var left=area.minX+8
    var gaps:[CGRect]=[]
    for r in extras+[CGRect(x:area.maxX-2,y:0,width:0,height:0)] {
        let dx=r.minX-left-8
        if dx>=26 {gaps.append(CGRect(x:left+4,y:(row.midY-13).rounded(),width:dx,height:26))}
        left=max(left,r.maxX)
    }
    guard var g=gaps.max(by:{$0.width<$1.width}) else{return nil}
    g.size.width=min(g.width,toolbarWidthLimit)
    return g
}
func locate(_ root: AXUIElement, _ window:AXUIElement, _ g:AXUIElement)->Anchor? {
    guard let area=box(g), area.width>196,area.height>35,let owner=element(g,"AXWindow"), same(owner,window) else{return nil}
    var editor:AXUIElement?, row:CGRect?, model:AXUIElement?,lead="",obstacles=[CGRect]()
    for c in children(g).prefix(36){
        guard let r=box(c), r.height>5,r.width>5 else{continue}
        let role=str(c,"AXRole")
        if role=="AXGroup" && has(c,"group/suggestion"){editor=editorIn(c);continue}
        if role=="AXButton" || role=="AXPopUpButton" {
            let txt=str(c,"AXDescription").lowercased()
            if ["附加文件","添加附件","attach files","附加檔案"].contains(txt){row=r}
            if role=="AXPopUpButton" {
                if txt.hasSuffix(", codex") || txt=="codex" {lead="codex";model=c}
                if txt.hasSuffix(", antigravity") || txt.hasSuffix(", 反重力") || txt=="antigravity" {lead="agy";model=c}
                if attribute(c,"AXExpanded") as? Bool == true {return nil}
            }
        }
        if r.width<area.width-16 {obstacles.append(r)}
    }
    guard let m=model,let sr=row ?? box(m),let f=controlFrame(in:area,row:sr,obstacles:obstacles),
          let t=editor ?? editorIn(g),attribute(t,"AXEnabled") as? Bool != false,
          let bounds=box(window),bounds.contains(f),area.contains(f),
          same(group(of:hit(root,CGPoint(x:f.midX,y:f.midY))),g) else{return nil}
    return Anchor(window:window,group:g,editor:t,model:m,frame:f,lead:lead)
}
final class Locator {
    var cached:Anchor?
    private var lastPID:pid_t=0, root:AXUIElement?
    private var nextSearch=Date.distantPast, lastFull=Date.distantPast
    func find(fresh:Bool=false)->Anchor? {
        guard let front=NSWorkspace.shared.frontmostApplication,front.bundleIdentifier==orcaID,!front.isHidden else{cached=nil;return nil}
        if lastPID != front.processIdentifier {
            lastPID=front.processIdentifier;root=AXUIElementCreateApplication(lastPID);cached=nil
            AXUIElementSetMessagingTimeout(root!,0.13)
        }
        guard let app=root,let w=element(app,"AXFocusedWindow"),let wr=box(w),wr.width>255,attribute(w,"AXMinimized") as? Bool != true else{return nil}
        let now=Date()
        if !fresh,let a=cached,same(a.window,w),now.timeIntervalSince(lastFull)<1.25,
           let b=box(a.group),b.contains(a.frame),same(group(of:hit(app,CGPoint(x:a.frame.midX,y:a.frame.midY))),a.group),
           let mr=box(a.model),abs(mr.midY-a.frame.midY)<4,mr.minX>a.frame.maxX {
            if let focused=element(app,"AXFocusedUIElement"),str(focused,"AXRole")=="AXTextArea",!same(focused,a.editor),has(focused,"ProseMirror"){}else{return a}
        }
        if !fresh && cached==nil && now<nextSearch{return nil}
        nextSearch=now.addingTimeInterval(0.65);lastFull=now
        var seen=[AXUIElement]()
        func tryGroup(_ g:AXUIElement?)->Anchor? {
            guard let e=g,!seen.contains(where:{same($0,e)}) else{return nil}
            seen.append(e)
            return locate(app,w,e)
        }
        if let a=tryGroup(group(of:element(app,"AXFocusedUIElement"))){cached=a;return a}
        if let a=tryGroup(cached?.group){cached=a;return a}
        cached=nil
        for offset in [84.0,110.0,65.0,140.0] {
            for fraction in [0.45,0.32,0.58,0.72,0.2] {
                if let a=tryGroup(group(of:hit(app,CGPoint(x:wr.minX+fraction*wr.width,y:wr.maxY-offset)))) {cached=a;return a}
            }
        }
        return nil
    }
}
func attrRange(_ e:AXUIElement)->CFRange? {
    var range=CFRange()
    if let v=attribute(e,"AXSelectedTextRange"),CFGetTypeID(v)==AXValueGetTypeID(),AXValueGetValue(v as! AXValue,.cfRange,&range){return range}
    return nil
}
func selectRange(_ e:AXUIElement,_ n:Int,_ len:Int)->Bool {
    var r=CFRange(location:n,length:len)
    return AXUIElementSetAttributeValue(e,"AXSelectedTextRange" as CFString,AXValueCreate(.cfRange,&r)!) == .success
}
func headOf(_ e:AXUIElement)->String {
    let len=(attribute(e,"AXNumberOfCharacters") as? Int) ?? -1
    if len==0{return ""}
    if len>0 {
        var r=CFRange(location:0,length:min(Choice.headLength,len));var v:CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(e,"AXStringForRange" as CFString,AXValueCreate(.cfRange,&r)!,&v) == .success,let s=v as? String{return s}
    }
    return String(str(e,"AXValue").prefix(Choice.headLength))
}
func plainDraft(_ e:AXUIElement)->String? {
    guard let value=attribute(e,"AXValue") as? String else{return nil}
    if value.trimmingCharacters(in:.whitespacesAndNewlines)==str(e,"AXDescription") && children(e).contains(where:{has($0,"is-editor-empty")}){return ""}
    return value
}
// AXSelectedText on Electron's contenteditable can acknowledge without applying.
// Post one marked, Unicode-only event to the checked process. No clipboard or Return.
func replaceVerifiedSelection(_ e:AXUIElement,_ next:String,_ cut:Int,_ previous:String)->Bool {
    var pid:pid_t=0
    guard AXUIElementGetPid(e,&pid) == .success, let app=NSWorkspace.shared.frontmostApplication,
        app.processIdentifier==pid,app.bundleIdentifier==orcaID,
        same(element(AXUIElementCreateApplication(pid),"AXFocusedUIElement"),e),
        let src=CGEventSource(stateID:.privateState),let sel=attrRange(e),
        sel.location==0 && sel.length==cut,plainDraft(e)==previous else{return false}
    if next.isEmpty && cut==0 {return true}
    let units=Array(next.utf16)
    for down in [true,false] {
        guard let event=CGEvent(keyboardEventSource:src,virtualKey:next.isEmpty ? 51:0,keyDown:down) else{return false}
        event.flags=[]
        if !units.isEmpty {event.keyboardSetUnicodeString(stringLength:units.count,unicodeString:units)}
        event.postToPid(pid)
    }
    return true
}
struct DraftChange {
    let cut:Int, prefix:String, suffix:String
    var expected:String { prefix+suffix }
    var isCommand:Bool {
        suffix.trimmingCharacters(in:.whitespacesAndNewlines).hasPrefix("/")
    }
    init(_ content:String, _ mode:Choice) {
        cut=Choice.removeCount(content)
        prefix=mode.prefix
        suffix=(content as NSString).substring(from:cut)
    }
    func matches(_ actual:String) -> Bool {
        if actual==expected{return true}
        if suffix.isEmpty && actual.trimmingCharacters(in:.whitespacesAndNewlines)==prefix.trimmingCharacters(in:.whitespacesAndNewlines){return true}
        return actual.replacingOccurrences(of:"\u{a0}",with:" ")==expected.replacingOccurrences(of:"\u{a0}",with:" ")
    }
}
func selectMode(_ mode:Choice,at a:Anchor)->String? {
    let e=a.editor
    guard attribute(e,"AXExpanded") as? Bool != true else{return "请先关闭输入候选框"}
    if attribute(e,"AXFocused") as? Bool != true {
        guard AXUIElementSetAttributeValue(e,"AXFocused" as CFString,kCFBooleanTrue) == .success else{return "请先点一下输入框"}
        usleep(25000)
    }
    guard attribute(e,"AXFocused") as? Bool == true,let content=plainDraft(e) else{return "输入框已变化，请重试"}
    let old=Choice.from(content)
    if old==mode{return nil}
    let edit=DraftChange(content,mode)
    let cut=edit.cut
    let range=attrRange(e)
    if edit.isCommand && mode != .normal{return "请先退出斜杠命令，再切换模式"}
    guard selectRange(e,0,cut) else{return "无法定位草稿开头，未修改"}
    usleep(17000)
    guard attribute(e,"AXFocused") as? Bool==true,let now=attrRange(e),now.location==0,now.length==cut, plainDraft(e)==content else{return "草稿正在变化，请稍后再试"}
    guard replaceVerifiedSelection(e,mode.prefix,cut,content) else{return "请先点一下输入框再重试"}
    for _ in 0..<10{
        usleep(17000)
        guard let actual=plainDraft(e) else{continue}
        if Choice.from(actual)==mode && edit.matches(actual) {
            if attribute(e,"AXFocused") as? Bool == true {
                let n=max(0,min(actual.utf16.count,(range?.location ?? content.utf16.count)-cut+mode.prefix.utf16.count))
                _=selectRange(e,n,0)
            }
            return nil
        }
    }
    if plainDraft(e)==content,let r=range{_=selectRange(e,r.location,r.length)}
    return "切换未确认，请核对草稿"
}
