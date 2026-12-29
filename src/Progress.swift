import Cocoa
import SQLite3
import CryptoKit

private func timeStyle(_ style:String)->DateFormatter {
    let f=DateFormatter();f.locale=Locale(identifier:"zh_CN")
    f.timeZone=TimeZone(identifier:"Asia/Shanghai");f.dateFormat=style;return f
}
let dayClock=timeStyle("MM/dd HH:mm"),hourClock=timeStyle("HH:mm:ss")
func clockText(_ seconds:Double?) -> String {
    guard let seconds=seconds else{return "—"}
    return hourClock.string(from:Date(timeIntervalSince1970:seconds))
}
func spanText(_ seconds:Double)->String {
    let n=Int(max(0,min(86400000,seconds.rounded())))
    if n<1{return "<1 秒"}
    if n<60{return "\(n) 秒"}
    if n<3600{return "\(n/60) 分 \(n%60) 秒"}
    return "\(n/3600) 小时 \((n%3600)/60) 分"
}
struct TurnInfo:Equatable {
    var state="",outcome="",ended:Double?,answerTime:Double?
    var question="",answer=""
}
// Only the settings requested for this run. Do not infer what a CLI selected
// from the current defaults or copy the bridge's executable arguments.
struct ReviewModelSnapshot:Decodable,Equatable {
    let model:String,effort:String,label:String
    // Absent on older records. Never infer a previous request from today's preferences.
    var fast:Bool?
    var displayName:String {
        if model.isEmpty{return "CLI 默认"}
        let name=label.isEmpty ? model:label
        return String(safeText(name).prefix(96)).components(separatedBy:.newlines).joined(separator:" ")
    }
    func strength(_ key:String)->String {
        if effort.isEmpty {
            if model.isEmpty{return ""}
            return key=="agy" ? "固定":"默认"
        }
        return ["low":"低","medium":"中","high":"高","xhigh":"超高","max":"最高","ultra":"极致","none":"无"][effort] ?? "未知"
    }
}
struct Run:Decodable,Equatable {
    let id:String,mode:String,lead:String,reviewer:String,state:String,updated:Double
    var binding:String?,analysis:String?,review:String?,error:String?
    var userRow:Int64?,turnRow:Int64?,times:[String:Double]?
    var cross:[String:String]?,failedStep:String?
    var models:[String:ReviewModelSnapshot]?,stepTimeout:Int?
    var turn=TurnInfo()
    enum CodingKeys:String,CodingKey {case id,mode,lead,reviewer,state,updated,binding,analysis,review,error,userRow,turnRow,times,cross,failedStep,models,stepTimeout}
    var deep:Bool {mode=="deep"}
    var isCross:Bool {mode=="cross"}
    var name:String {isCross ? "交叉会审":deep ? "深度会审":"双人协作"}
    var host:String {lead=="codex" ? "Codex":"反重力"}
    var peer:String {reviewer=="codex" ? "Codex":"反重力"}
    var start:Double? {times?["sent"] ?? times?["started"]}
    var info:String {dayClock.string(from:Date(timeIntervalSince1970:start ?? updated))+"   "+host+(isCross ? " ⇄ ":" → ")+peer}
    var legacy:Bool {times==nil}
    var phase: String {
        if turn.state=="interrupted" || turn.outcome=="cancellation" {return "cancelled"}
        if state=="error"{return "error"}
        if turn.outcome=="failure" {return "failed"}
        if turn.state=="unverifiable" {return "unknown"}
        if state=="done" {
            if isCross && !allReturned{return "incomplete"}
            if ["running","pending"].contains(turn.state){return "synth"}
            if turn.state=="completed",turn.outcome=="success",turn.ended != nil,turn.answerTime != nil{return "finished"}
            return "reviewed"
        }
        if turn.state=="completed" {return "incomplete"}
        if isCross {
            if state=="crosschecking" && !bothDrafted {return "incomplete"}
            return ["drafting","crosschecking"].contains(state) ? state:"unknown"
        }
        if ["waiting","checking","analyzing"].contains(state) {return state}
        return "unknown"
    }
    func stage(at now:Double)->String{
        let age=now-updated
        let limit:Double=(stepTimeout == 480 ? 480:160)+25
        switch phase {
        case "drafting","crosschecking":return now-(times?[phase] ?? updated)>limit ? "timeout":phase
        case "analyzing","checking":return age>limit ? "timeout":phase
        case "waiting":return age>7200 && turn.state != "running" ? "unknown":phase
        case "synth":return age>7200 ? "unknown":phase
        default:return phase
        }
    }
    var status:String {label(stage(at:Date().timeIntervalSince1970))}
    func label(_ s:String)->String {
        switch s {
        case "analyzing":return "独立分析中"
        case "drafting":return "独立出稿中"
        case "crosschecking":return "交叉互审中"
        case "waiting":return "准备方案中"
        case "checking":return "复核中"
        case "synth":return "整理回复中"
        case "finished":return "已完成"
        case "reviewed":return "已复核"
        case "failed":return "主办失败"
        case "cancelled":return "已中断"
        case "error":return "双审失败"
        case "timeout":return "已超时"
        case "incomplete":return "未完成"
        default:return "待核实"
        }
    }
    func running(_ now:Double)->Bool {["waiting","checking","analyzing","synth","drafting","crosschecking"].contains(stage(at:now))}
    func elapsed(_ now:Double)->String{
        guard let first=start else{return "旧记录"}
        let end=running(now) ? now : (state=="error" ? updated : turn.ended ?? updated)
        return (end>=first) ? spanText(end-first) : "—"
    }
}

// The bridge's opaque ID is a digest of the JSON array [session, epoch, item].
// Check it before reading any message text. Row numbers alone can be reused.
private func fingerprint(_ values:[String])->String {
    let bytes=values.map{value -> String in
        var s="\""
        for n in value.utf16{
            switch n {
            case 34:s+="\\\""
            case 92:s+="\\\\"
            case 8:s+="\\b"
            case 9:s+="\\t"
            case 10:s+="\\n"
            case 12:s+="\\f"
            case 13:s+="\\r"
            case 32...126:s.unicodeScalars.append(Unicode.Scalar(n)!)
            default:s+=String(format:"\\u%04x",n)
            }
        }
        return s+"\""
    }.joined(separator:",")
    return SHA256.hash(data:Data(("["+bytes+"]").utf8)).map{String(format:"%02x",$0)}.joined()
}
private func prose(_ raw:String)->String {
    guard let obj=try? JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [String:Any],
        let body=obj["body"] as? [String:Any],let blocks=body["blocks"] as? [[String:Any]] else {return ""}
    return blocks.compactMap{$0["type"] as? String=="text" ? $0["text"] as? String : nil}.joined(separator:"\n")
}
private func safeText(_ raw:String)->String {
    let t=String(raw.prefix(6000)).trimmingCharacters(in:.whitespacesAndNewlines)
    if t.range(of:#"(?i)(PRIVATE KEY-|\b(?:sk-|gh[pousr]_|github_pat_|AIza|Bearer\s+|eyJ)[A-Za-z0-9_.\-]{8,}|(?:api[ _-]?key|token|secret|password|cookie|密码|密钥|令牌)\s*["']?\s*[:=：]|://[^/\s]+:[^/\s]+@|;base64,|agent-session-attachments/)"#,options:.regularExpression) != nil {
        return "可能包含敏感信息，已隐藏预览。"
    }
    return t
}
private final class LocalJournal {
    var db:OpaquePointer?
    init(_ url:URL){
        if sqlite3_open_v2(url.path,&db,SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX,nil) != SQLITE_OK{
            sqlite3_close(db);db=nil
        }else{sqlite3_busy_timeout(db,20)}
    }
    deinit{sqlite3_close(db)}
    private func row(_ sql:String,_ a:Int64,_ b:Int64)->[String]? {
        var q:OpaquePointer?
        guard let db=db,sqlite3_prepare_v2(db,sql,-1,&q,nil)==SQLITE_OK else{return nil}
        defer{sqlite3_finalize(q)}
        sqlite3_bind_int64(q,1,a);sqlite3_bind_int64(q,2,b)
        guard sqlite3_step(q)==SQLITE_ROW else{return nil}
        return (0..<sqlite3_column_count(q)).map{i in
            guard let ptr=sqlite3_column_text(q,i) else{return ""}
            return String(cString:ptr)
        }
    }
    func lookup(_ run:Run,show:Bool)->TurnInfo {
        var info=TurnInfo()
        guard let u=run.userRow,let t=run.turnRow,let db=db,
              sqlite3_exec(db,"BEGIN",nil,nil,nil)==SQLITE_OK else{return info}
        defer{sqlite3_exec(db,"ROLLBACK",nil,nil,nil)}
        let sql="""
        SELECT u.session_id,u.epoch,u.item_id,t.item_id,t.lifecycle_state,
        json_extract(t.payload_json,'$.body.outcome'),t.turn_completed_at,t.unverified_end
        FROM journal_items u JOIN journal_items t ON u.session_id=t.session_id AND u.epoch=t.epoch
        JOIN journal_chat_state s ON u.session_id=s.session_id AND u.epoch=s.epoch
        WHERE u.rowid=?1 AND t.rowid=?2 AND u.kind='message' AND u.message_role='user' AND t.kind='turn'
        AND (t.opener_item_id=u.item_id OR u.turn_item_id=t.item_id OR u.turn_id=t.turn_id)
        AND u.hidden=0 AND u.signed_out=0 AND u.root=1 AND u.subagent_row=0
        AND t.hidden=0 AND t.signed_out=0 AND t.root=1 AND t.subagent_row=0
        AND EXISTS(SELECT 1 FROM journal_delivered_prompts p WHERE p.session_id=u.session_id AND p.epoch=u.epoch AND p.item_id=u.item_id)
        AND NOT EXISTS(SELECT 1 FROM journal_items z WHERE z.session_id=u.session_id AND z.epoch=u.epoch AND z.context_clear=1 AND z.ordinal>u.ordinal)
        AND NOT EXISTS(SELECT 1 FROM journal_item_tombstones d WHERE d.session_id=u.session_id AND d.epoch=u.epoch AND d.item_id IN (u.item_id,t.item_id))
        AND NOT EXISTS(SELECT 1 FROM journal_removed_turns r WHERE r.session_id=u.session_id AND r.epoch=u.epoch AND r.turn_id IN (u.turn_id,t.turn_id))
        """
        guard let link=row(sql,u,t),String(fingerprint(Array(link.prefix(3))).prefix(24))==run.id else{return info}
        if run.state != "error" {
            guard let source=row("SELECT payload_json FROM journal_items WHERE rowid=?1 AND length(payload_json) < 512000",u,t) else{return info}
            let q=prose(source[0])
            let kind=Choice.from(q)
            guard kind == (run.isCross ? .cross:run.deep ? .deep:.pair),
                run.binding==fingerprint(Array(link.prefix(4))+[run.lead=="agy" ? "antigravity":"codex",q]) else{return info}
            if show{info.question=safeText(String(q.dropFirst(kind.marker.count)))}
        }
        info.state=link[7]=="1" ? "unverifiable":link[4]
        info.outcome=link[5];info.ended=Double(link[6]).map{$0/1000}
        guard run.state=="done", info.state=="completed",info.outcome=="success" else{return info}
        let msg="""
        SELECT json_extract(a.payload_json,'$.observedAt'),\(show ? "CASE WHEN length(a.payload_json)<512000 THEN a.payload_json END":"NULL")
        FROM journal_items a JOIN journal_items t ON a.session_id=t.session_id AND a.epoch=t.epoch AND a.turn_item_id=t.item_id
        WHERE t.rowid=?1 AND a.ordinal>(SELECT ordinal FROM journal_items WHERE rowid=?2)
          AND a.kind IN ('message','tool-call','diff') AND a.kind='message'
          AND a.message_role='assistant' AND a.assistant_prose=1 AND a.root=1 AND a.hidden=0 AND a.signed_out=0 AND a.subagent_row=0
          AND NOT EXISTS(SELECT 1 FROM journal_item_tombstones d WHERE d.session_id=a.session_id AND d.epoch=a.epoch AND d.item_id=a.item_id)
          AND NOT EXISTS(SELECT 1 FROM journal_removed_turns r WHERE r.session_id=a.session_id AND r.epoch=a.epoch AND r.turn_id=a.turn_id)
        ORDER BY a.ordinal DESC LIMIT 1
        """
        if let reply=row(msg,t,u),let ts=Double(reply[0]),ts/1000 >= (run.times?["done"] ?? run.updated) {
            info.answerTime=ts/1000
            if show{info.answer=safeText(prose(reply[1]))}
        }
        return info
    }
}
func records(folder:URL=base,journal:URL?=nil,show:Bool=true)->[Run] {
    let url=folder.appendingPathComponent("runs")
    let files=(try? FileManager.default.contentsOfDirectory(at:url,includingPropertiesForKeys:[.contentModificationDateKey,.isSymbolicLinkKey])) ?? []
    let candidates=files.compactMap{ file -> (URL,Date)? in
        guard file.pathExtension=="json",file.deletingPathExtension().lastPathComponent.count==24,
          let props=try? file.resourceValues(forKeys:[.contentModificationDateKey,.isSymbolicLinkKey]),props.isSymbolicLink==false else{return nil}
        return (file,props.contentModificationDate ?? .distantPast)
    }.sorted{$0.1>$1.1}
    if candidates.isEmpty{return []}
    let sql=LocalJournal(journal ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/orca/agent-session-domain.db"))
    return candidates.prefix(15).compactMap { item -> Run? in
        let file=item.0
        guard let data=try? Data(contentsOf:file),data.count<262144,
              var r=try? JSONDecoder().decode(Run.self,from:data),
              file.lastPathComponent==r.id+".json",["pair","deep","cross"].contains(r.mode),
              Set([r.lead,r.reviewer])==Set(["agy","codex"]) else{return nil}
        if !r.legacy && (show || (r.state != "error" && (r.state != "done" || Date().timeIntervalSince1970-r.updated<7200))){r.turn=sql.lookup(r,show:show)}
        return r
    }.sorted{($0.start ?? $0.updated)>($1.start ?? $1.updated)}
}

enum StepState {case later,working,done,stopped,uncertain,skipped}
struct FlowStep {
    let key:String,actor:String,title:String,summary:String,detail:String,at:Double?,end:Double?,state:StepState
    func duration(_ now:Double)->String {
        guard let since=at,key != "sent" else{return ""}
        guard let until=(state == .working ? now:end),until>=since else{return ""}
        return spanText(until-since)
    }
}
extension Run {
    func steps(_ now:Double)->[FlowStep] {
        let ts=times ?? [:],stage=stage(at:now)
        let message=turn.question
        let checked=state=="done" && (isCross ? allReturned:!(review ?? "").isEmpty)
        let initial=deep && !(analysis ?? "").isEmpty
        let failedAt=ts["error"] ?? (state=="error" ? updated:turn.ended)
        let knownEnd=checked ? ts["done"] ?? updated:nil
        let stopKey:String
        if checked {stopKey="synth"}
        else if ts["checking"] != nil || state=="checking" {stopKey="checking"}
        else if deep && !initial && ts["waiting"]==nil {stopKey="analyzing"}
        else{stopKey="waiting"}
        func flag(_ key:String,_ ok:Bool)->StepState {
            if ok{return .done}
            if stage==key{return .working}
            guard stopKey==key else{return running(now) ? .later:.skipped}
            if ["reviewed","unknown"].contains(stage){return .uncertain}
            return .stopped
        }
        func node(_ k:String,_ who:String,_ title:String,_ at:Double?,_ until:Double?,_ ok:Bool,
                  _ pending:String,_ busy:String,_ complete:String,_ details:String="")->FlowStep {
            let state=flag(k,ok)
            var hint:String,body=details
            switch state {
            case .working:hint=busy
            case .later:hint=pending
            case .skipped:hint="本轮未进入此阶段"
            case .done:hint=complete
            case .stopped:
                switch stage{
                case "cancelled":hint="本轮已中断，未继续审查。"
                case "failed":hint="主助手本轮执行失败。"
                case "timeout":hint="等待超时，尚未收到有效意见。"
                case "incomplete":hint="聊天已结束，未完成双审。"
                default:hint=(error?.isEmpty==false ? error!:"未能完成审查。")
                }
                body=hint
            case .uncertain:
                hint=legacy ? "旧记录未保存主助手的最终状态。" : "未确认本轮最终答复，未计为完成。"
                body=hint
            }
            return FlowStep(key:k,actor:who,title:title,summary:hint,detail:body,at:at,end:state == .stopped ? failedAt:until,state:state)
        }
        var result=[FlowStep]()
        result.append(FlowStep(key:"sent",actor:"你",title:"提交问题",summary:message.isEmpty ? "已提交"+name+"请求":message,detail:message,at:ts["sent"],end:nil,state:.done))
        if isCross {
            result += parallelSteps(now)
            result.append(node("synth",host,stage=="finished" ? "最终答复":"汇总答复",knownEnd,turn.ended,stage=="finished",
                "等待两份审查意见","双方互审结束，正在核对分歧和整理答复",
                turn.answer.isEmpty ? "本轮答复已完成":turn.answer,turn.answer))
            return result
        }
        if deep {
            let body=analysis ?? ""
            result.append(node("analyzing",peer,"独立分析",ts["analyzing"],ts["waiting"],initial,
                "待独立分析","正在独立分析问题和潜在风险",body,body))
        }
        result.append(node("waiting",host,"准备方案",ts["waiting"],ts["checking"],ts["checking"] != nil || checked,
            deep ? "等待"+peer+"的初步分析":"等待主助手开始",
            deep ? "已收到"+peer+"的分析，正在准备方案":"正在处理需求，等待提交核对材料","已将方案和依据交给"+peer+"复核"))
        let notes=review ?? ""
        result.append(node("checking",peer,deep ? "第二轮复核":"复核方案",ts["checking"],knownEnd,checked,
            "等待"+host+"提交材料","正在核对方案与依据",notes,notes))
        result.append(node("synth",host,stage=="finished" ? "最终答复":"汇总答复",knownEnd,turn.ended,stage=="finished",
            "等待复核意见","已收到意见，等待主助手完成回复",
            turn.answer.isEmpty ? "本轮答复已完成":turn.answer,turn.answer))
        return result
    }
    func statusLine(at now:Double)->String {
        let s=stage(at:now)
        guard running(now) else{return ["finished","reviewed"].contains(s) ? "ready":"error"}
        if s=="drafting" || s=="crosschecking" {return s+"-"+parallelActor}
        let actor=["analyzing","checking"].contains(s) ? reviewer:lead
        return s+"-"+actor
    }
}

// A branch is complete only when a validated output exists. End timestamps
// also occur on cancellation and must never count as a successful submission.
extension Run {
    func hasOutput(_ key:String)->Bool {
        guard let value=cross?[key] else{return false}
        return !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
    }
    var bothDrafted:Bool {hasOutput("codexDraft") && hasOutput("agyDraft")}
    var allReturned:Bool {bothDrafted && hasOutput("codexReview") && hasOutput("agyReview")}
    var parallelActor:String {
        let suffix=state=="drafting" ? "Draft":"Review"
        let a=hasOutput("codex"+suffix),b=hasOutput("agy"+suffix)
        return a==b ? "both":a ? "agy":"codex"
    }
    var parallelLabel:String {
        let who=parallelActor
        let name=who=="both" ? "双方":who=="codex" ? "Codex":"反重力"
        return name+" · "+(state=="drafting" ? "独立出稿":"交叉互审")
    }
    func parallelSteps(_ now:Double)->[FlowStep] {
        let ts=times ?? [:],s=stage(at:now)
        let stopped = !running(now)
        let result=["codexDraft","agyDraft","codexReview","agyReview"].map { key -> FlowStep in
            let left=key.hasPrefix("codex"),draft=key.hasSuffix("Draft")
            let actor=left ? "Codex":"反重力",other=left ? "反重力":"Codex"
            let title=draft ? "独立出稿":"审查"+other+"的方案"
            let begin=ts[key+"Start"],end=ts[key+"End"]
            var status:StepState, hint:String, detail=""
            if hasOutput(key) {
                status = .done;detail=cross?[key] ?? "";hint=detail
            }else if !stopped && (draft ? s=="drafting":s=="crosschecking") && begin != nil {
                status = .working;hint=draft ? "仅依据本轮问题作答":"核对依据、漏洞和改法"
            }else if !stopped {
                status = .later;hint=draft ? "等待开始":bothDrafted ? "等待互审":"等待双方交稿"
            }else if begin == nil && failedStep != key && !draft && !bothDrafted {
                status = .skipped;hint="未交换方案"
            }else if failedStep != nil && failedStep != key {
                status = begin == nil ? .skipped:.stopped
                hint=begin == nil ? "本轮未执行":"另一方失败，已停止"
            }else{
                status = s=="unknown" ? .uncertain:.stopped
                switch s {
                case "timeout":hint="未在时限内返回"
                case "cancelled":hint="本轮已中断"
                case "failed":hint="主助手执行失败"
                case "error":hint=error?.isEmpty==false ? error!:"本轮交叉会审已停止"
                default:hint="未收到可验证的结果"
                }
                detail=hint
            }
            return FlowStep(key:key,actor:actor,title:title,summary:hint,detail:detail,at:begin,end:end ?? (status == .stopped ? ts["error"] ?? turn.ended:nil),state:status)
        }
        return result
    }
}
