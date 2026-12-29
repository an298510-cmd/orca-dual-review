import Cocoa
import SQLite3
_ = NSApplication.shared
NSApp.setActivationPolicy(.prohibited)
let dir=URL(fileURLWithPath:CommandLine.arguments[1])
func file(_ n:String)->URL {dir.appendingPathComponent(n)}
let store=MergeStore(file:file("data.db"),ledger:file("ledger"),cli:file("fake"),profile:file("profile.db"))
var db:OpaquePointer?,ui:OpaquePointer?
precondition(sqlite3_open(store.file.path,&db)==SQLITE_OK && sqlite3_open(store.profile.path,&ui)==SQLITE_OK)
func sql(_ q:String){precondition(sqlite3_exec(db,q,nil,nil,nil)==SQLITE_OK)}
func view(_ q:String){precondition(sqlite3_exec(ui,q,nil,nil,nil)==SQLITE_OK)}
func sid(_ i:Int)->String{String(format:"%08d-0000-4000-b000-123456789012",i)}
func focus(_ i:Int){view("update profile_state_document_parts set payload=json_set(payload,'$[0].activeTabId','structured-agent-session-\(sid(i))') where part_key like '%tabGroups%'")}
func denied(_ desc:String,_ block:()throws->Void){do{try block();fatalError("Unexpected success: "+desc)}catch{}}
func verify(_ check:@autoclosure ()throws->Bool,line:UInt = #line)throws{let ok=try check();precondition(ok,"verification at line \(line)")}
let scope=try store.scope()
try Data(#"{"windows":[{"kind":"main"},{"kind":"extra"}]}"#.utf8).write(to:file("window-list.json"))
denied("multiple desktop windows"){_=try store.scope()}
try Data(#"{"windows":[{"kind":"main"}]}"#.utf8).write(to:file("window-list.json"))
let links=scope.links
precondition(scope.active==sid(0) && scope.parent==sid(0) && scope.destination=="第一版训练")
precondition(links.map{$0.source}==["优化数据","优化参数"])
let groups=try store.results(scope,links)
let rows=groups[0].replies
let choices=rows.filter{$0.unavailable.isEmpty}
precondition(choices.count==2 && rows.count==3 && choices.first!.body.hasPrefix("清洗后"))
let keys=Set(groups.compactMap{$0.latest})
let draft=MergeDraft(scope:scope,branches:groups.map{$0.picking(keys)})
precondition(draft.valid && draft.branches.count==2)
precondition(!MergeDraft(scope:scope,branches:[draft.branches[0]]).valid)
precondition(!MergeDraft(scope:scope,branches:[draft.branches[0],draft.branches[0]]).valid)
let root=NSView(frame:CGRect(x:0,y:0,width:504,height:540))
let window=NSWindow(contentRect:root.bounds,styleMask:.borderless,backing:.buffered,defer:false)
window.contentView=root;root.wantsLayer=true
let panel=MergePanel()
panel.store=store;panel.setFrameOrigin(CGPoint(x:12,y:50));root.addSubview(panel)
let bar=ModeToolbar()
func showBar(_ mode:Choice,_ width:CGFloat) {
    let layout=ToolbarLayout(available:width,mode:mode)
    bar.frame=CGRect(x:14,y:12,width:layout.width,height:26)
    bar.refresh(mode,layout,"Codex","反重力")
    precondition(bar.subviews.count==2 && !bar.review.isHidden && bar.merge.isHidden==(width<58))
    precondition(bar.bounds.contains(bar.review.frame) && bar.review.mode==mode)
    if width>=58 {precondition(bar.bounds.contains(bar.merge.frame) && bar.merge.frame.minX==bar.review.frame.maxX+6)}
}
for mode in Choice.allCases {
    for width in [26,57,58,90,107,108,149,150,175,176,350] {showBar(mode,CGFloat(width))}
}
let menu=Picker(frame:CGRect(origin:.zero,size:Picker.size))
var draftText="第二项工作"
menu.pick={draftText=DraftChange(draftText,$0).expected}
menu.rows.first{$0.mode == .parallel}!.fire()
precondition(Choice.from(draftText) == .parallel && draftText.hasSuffix("第二项工作"))
menu.rows.first{$0.mode == .normal}!.fire()
precondition(draftText=="第二项工作")
showBar(.normal,150)
print("PASS two controls, compact widths and parallel selection/cancellation in menu")
root.addSubview(bar)
precondition(NSImage(systemSymbolName:"arrow.triangle.merge",accessibilityDescription:nil) != nil)
func render(_ name:String)throws{
    root.layoutSubtreeIfNeeded()
    let bitmap=root.bitmapImageRepForCachingDisplay(in:root.bounds)!
    root.cacheDisplay(in:root.bounds,to:bitmap)
    try bitmap.representation(using:.png,properties:[:])!.write(to:file(name+".png"))
}
func buttons(_ view:NSView)->[Touch] {view.subviews.compactMap{$0 as? Touch}+view.subviews.flatMap{buttons($0)}}
func enabled(_ title:String)->Bool{buttons(panel).contains{$0.title==title && !$0.isHidden && $0.isEnabled}}
func tap(_ name:String){
    let matches=buttons(panel).filter{!$0.isHidden && $0.isEnabled && ($0.title==name || ($0.toolTip ?? "").contains(name))}
    precondition(matches.count==1,"button "+name)
    matches[0].fire()
}
func waitFor(_ title:String){
    let until=Date().addingTimeInterval(5)
    while Date()<until {
        if enabled(title){return}
        RunLoop.current.run(until:Date().addingTimeInterval(0.02))
    }
    fatalError("timeout "+title)
}
bar.merge.onTap={panel.begin()}
func familyTree(){
    bar.merge.fire();waitFor("分支合并")
    tap("分支合并");waitFor("刷新")
}
func familyPreview(){
    familyTree();tap("查看合并内容");waitFor("确认合并")
}
func previewTextValue()->String?{
    panel.subviews.compactMap{($0 as? NSScrollView)?.documentView?.subviews.first as? NSTextField}.first?.stringValue
}
// The free target stays on the active tab even if that tab is a child.
// Only the local, open tabs in this workspace may appear.
let (free,availability)=try store.overview(.free)
precondition(free.parent==sid(0) && free.tree.map{$0.node.child}==[0,1,2,4,5,9].map(sid))
precondition(free.tree.map{$0.rails}==[[],[true],[false],[],[false],[]])
precondition(availability.count==5 && availability.values.allSatisfy{$0.enabled})
precondition(!free.accepts([]) && !free.accepts([free.target]) && !free.accepts([links[0],links[0]]))
let selected=free.links.filter{[sid(1),sid(5),sid(9)].contains($0.child)}
precondition(free.accepts(selected) && free.accepts(free.links) && !scope.accepts(selected))
let results=try store.results(free,selected)
let selection=Set(results.compactMap{$0.latest})
let freeDraft=MergeDraft(scope:free,branches:results.map{$0.picking(selection)})
precondition(freeDraft.valid && freeDraft.replies.count==3 && freeDraft.message.contains("【会话 3 · 上线方案】"))
precondition(!freeDraft.message.contains("INHERITED") && !freeDraft.message.contains("FAKE_TEST"))
precondition(freeDraft.message.contains("清洗后") && freeDraft.message.contains("超时率") && freeDraft.message.contains("灰度"))
let allGroups=try store.results(free,free.links)
precondition(allGroups.count==5 && allGroups.allSatisfy{$0.latest != nil})
focus(5)
let leaf=try store.scope(.free)
precondition(leaf.parent==sid(5) && leaf.links.contains{$0.child==sid(4)})
denied("stale target"){_=try store.submit(freeDraft)}
focus(0)
sql("update agent_session_records set record_json=json_set(record_json,'$.forkedFrom.sessionId','\(sid(1))') where session_id='\(sid(5))'")
let deep=try store.scope(.free)
precondition(deep.tree[2].node.child==sid(5) && deep.tree[2].rails==[true,false])
denied("source moved to other branch"){_=try store.submit(freeDraft)}
bar.merge.fire();waitFor("刷新");try render("nested")
sql("update agent_session_records set record_json=json_set(record_json,'$.forkedFrom.sessionId','\(sid(5))') where session_id='\(sid(1))'")
denied("cycle"){_=try store.scope(.free)}
sql("update agent_session_records set record_json=json_set(record_json,'$.forkedFrom.sessionId','\(sid(0))') where session_id='\(sid(1))'")
sql("update agent_session_records set record_json=json_set(record_json,'$.forkedFrom.sessionId','\(sid(4))') where session_id='\(sid(5))'")
sql("delete from agent_session_tabs where session_id='\(sid(4))'")
let orphan=try store.scope(.free)
precondition(orphan.tree.contains{$0.node.child==sid(5) && $0.rails.isEmpty && $0.node.branch})
try verify(store.results(orphan,orphan.links.filter{$0.child==sid(5)})[0].replies.count==1)
sql("insert into agent_session_tabs values('structured-agent-session-\(sid(4))','\(sid(4))')")
sql("update journal_items set hidden=1 where session_id='\(sid(5))' and ordinal=3")
try verify(store.overview(.free).1[sid(5)]?.enabled==false)
denied("invalid boundary"){_=try store.submit(freeDraft)}
sql("update journal_items set hidden=0 where session_id='\(sid(5))' and ordinal=3")
sql("update journal_items set context_clear=1 where session_id='\(sid(9))' and ordinal=8")
try verify(store.results(free,[selected.last!])[0].replies.count==1)
sql("update journal_items set context_clear=0 where session_id='\(sid(9))' and ordinal=8")
bar.merge.fire();waitFor("刷新")
precondition(!enabled("查看合并内容"));try render("free")
tap("优化数据");tap("错误率复查");tap("上线方案");try render("tree")
window.appearance=NSAppearance(named:.darkAqua)
try render("tree-dark")
window.appearance=NSAppearance(named:.aqua)
tap("刷新");waitFor("查看合并内容")
tap("查看合并内容");waitFor("确认合并")
precondition(previewTextValue()==freeDraft.message);try render("free-preview")
tap("选回复");tap("‹ 会话树");waitFor("查看合并内容")
tap("查看合并内容");waitFor("确认合并")
tap("‹ 会话树");waitFor("查看合并内容")
tap("上线方案");tap("查看合并内容");waitFor("确认合并")
precondition(previewTextValue()?.contains("灰度")==false && !FileManager.default.fileExists(atPath:file("calls").path))
var sandbox=store
sandbox.ledger=file("free-ledger")
sandbox.cli=file("free-cli")
panel.store=sandbox
bar.merge.fire();waitFor("刷新")
tap("优化数据");tap("错误率复查");tap("上线方案");tap("查看合并内容");waitFor("确认合并")
tap("确认合并");waitFor("完成")
let sent=try JSONDecoder().decode(String.self,from:Data(contentsOf:file("free-calls")))
precondition(sent==freeDraft.message)
denied("repeat free submission"){_=try sandbox.submit(freeDraft)}
denied("repeat between modes"){_=try sandbox.submit(draft)}
try verify(sandbox.overview(.free).1[sid(5)]?.status=="已提交")
focus(4)
try verify(sandbox.overview(.free).1[sid(5)]?.enabled==true)
focus(0)
panel.store=store
print("PASS full tree, nested and orphan branches, free target, distinct roots, single 3-source delivery, selection restore, per-target duplicate protection")

sql("update agent_session_records set record_json=json_set(record_json,'$.conversationName','新标签名','$.providerConversationTitle.title','新标签名') where session_id='\(sid(1))'")
try verify(store.scope().links.first?.source=="新标签名")
denied("stale name"){_=try store.submit(draft)}
sql("update agent_session_records set record_json=json_set(record_json,'$.conversationName','优化数据','$.providerConversationTitle.title','优化数据') where session_id='\(sid(1))'")
focus(9)
try verify(store.scope().links.isEmpty)
familyTree();precondition(!enabled("查看合并内容"));try render("empty")
focus(1)
let branchScope=try store.scope()
precondition(branchScope.parent==scope.parent && branchScope.links==links)
denied("switched to child"){_=try store.submit(draft)}
focus(4)
let other=try store.scope()
precondition(other.links.map{$0.child}==[sid(5)])
denied("other parent"){_=try store.submit(draft)}
denied("cross-parent pair"){_=try store.results(scope,[links[0],other.links[0]])}
focus(0)
view("update profile_state_document_parts set payload='\"remote\"' where part_key like '%activeWorkspaceExecutionHostId%'")
denied("remote desktop"){_=try store.scope()}
view("update profile_state_document_parts set payload='\"local\"' where part_key like '%activeWorkspaceExecutionHostId%'")
focus(99)
denied("unknown selected tab"){_=try store.scope()}
focus(0)
sql("delete from agent_session_tabs where session_id='\(sid(2))'")
try verify(store.scope().links.map{$0.child}==[sid(1)])
denied("closed sibling"){_=try store.submit(draft)}
familyPreview();try render("single")
sql("insert into agent_session_tabs values('structured-agent-session-\(sid(2))','\(sid(2))')")
view("update profile_state_document_parts set payload=json_insert(payload,'$[#]',json_set(json_extract(payload,'$[1]'),'$.entityId','\(sid(3))','$.id','structured-agent-session-\(sid(3))','$.label','优化架构')) where part_key like '%unifiedTabs%'")
familyTree()
tap("优化数据");tap("优化参数");tap("优化架构");try render("choose")
tap("查看合并内容");waitFor("确认合并");tap("‹ 会话树");waitFor("刷新")
precondition(enabled("查看合并内容"))
view("update profile_state_document_parts set payload=json_remove(payload,'$[#-1]') where part_key like '%unifiedTabs%'")
sql("update journal_items set lifecycle_state='running' where session_id='\(sid(2))' and ordinal=9")
familyTree();precondition(!enabled("查看合并内容"))
precondition(!enabled("确认合并"))
denied("one side is unfinished"){_=try store.submit(draft)}
sql("update journal_items set lifecycle_state='completed' where session_id='\(sid(2))' and ordinal=9")
print("PASS active parent and child, excluded unrelated, closed, missing and remote tabs, single fork, 3-way picker, unfinished sibling")
familyPreview();try render("preview")
let previewText=panel.subviews.compactMap{($0 as? NSScrollView)?.documentView?.subviews.first as? NSTextField}.first
precondition(previewText?.stringValue==draft.message)
tap("选回复");tap("已核对");try render("select")
tap("建议沿用");precondition(!enabled("预览合并"));tap("建议沿用");tap("预览合并")
precondition(!enabled("确认合并"))
waitFor("确认合并")
focus(4)
tap("确认合并");waitFor("重新检查")
precondition(!FileManager.default.fileExists(atPath:file("calls").path))
focus(0)
familyPreview()
tap("确认合并");waitFor("完成")
let actual=try JSONDecoder().decode(String.self,from:Data(contentsOf:file("calls")))
precondition(actual==draft.message && actual.contains("清洗后") && actual.contains("学习率减半"))
for skip in ["HIDDEN","PROGRESS","INHERITED","OTHER_CHAT","DELETED","PENDING","REMOVED","INCOMPLETE","CLOSED","FAKE_TEST","已核对","STALE_METADATA","第三条分支"] {
    precondition(!actual.contains(skip))
}
let again=try store.results(scope,links)
precondition(again.allSatisfy{$0.replies.filter{$0.unavailable=="已提交"}.count==1})
denied("duplicate"){_=try store.submit(draft)}
var second=store
second.ledger=file("other")
sql("update journal_chat_state set epoch='different' where session_id='\(sid(0))'")
denied("stale parent"){_=try second.submit(draft)}
sql("update journal_chat_state set epoch='e'")
sql("update journal_items set hidden=1 where ordinal=11 and session_id='\(sid(2))'")
denied("stale reply"){_=try second.submit(draft)}
sql("update journal_items set hidden=0 where ordinal=11")
sql("insert into journal_item_tombstones values('\(sid(0))','e','3')")
denied("invalidated parent fork point"){_=try second.submit(draft)}
sql("delete from journal_item_tombstones where session_id='\(sid(0))'")
try Data().write(to:file("lost"))
denied("lost receipt"){_=try second.submit(draft)}
denied("resent after lost receipt"){_=try second.submit(draft)}
let lines=try String(contentsOf:file("calls"),encoding:.utf8).split(separator:"\n")
precondition(lines.count==2)
print("PASS both replies → single parent submission, no automatic send, stale preview, duplicate guard, stale epoch or fork point, lost receipt")
