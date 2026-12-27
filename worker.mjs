import {spawn} from 'node:child_process'
import {prepare, childEnv} from './runtime.mjs'
let dispose
const desc={
  building:['双审编译中','accent','首次使用时在本机编译 Swift 界面，请稍候'],
  platform:['仅限 macOS','warning','双 AI 审查需要本机 macOS 桌面版 Orca'],
  toolchain:['双审环境','warning','请确认已安装 Xcode 命令行工具、Swift 与 Python 3.9+，点此重试'],
  conflict:['双审路径冲突','warning','请检查 ~/.local/share/orca-duo/双审，未覆盖已有文件'],
  setup:['双审未就绪','warning','请检查 ~/.local/share/orca-duo 的所有权、权限与可用空间，点此重试'],
  ready:['双审','neutral','打开双审流程和历史记录'],
  waiting:['待复核','neutral','等待主助手提交本轮证据'],
  analyzing:['独立分析','accent','另一方正在独立分析'],
  checking:['复核中','accent','另一方正在复核，请稍候'],
  error:['双审未完成','warning','点此查看具体原因'],
  permission:['双审权限','warning','辅助功能权限不可用，请在系统设置核对 Orca 的辅助功能权限'],
  stopped:['双审离线','warning','点此重新连接输入框按钮']
}
for(const [id,name] of [['codex','Codex'],['agy','反重力']]){
 for(const [stage,label] of [['waiting','准备方案'],['analyzing','独立分析'],['checking','复核中'],['synth','整理回复']]) {
   desc[stage+'-'+id]=[name+' · '+label,'accent','点击查看双审实时流程']
 }
}
for(const [id,name] of [['both','双方'],['codex','Codex'],['agy','反重力']]){
  for(const [stage,label] of [['drafting','独立出稿'],['crosschecking','交叉互审']]){
    const tooltip=id==='both' ? '查看两条并行分支' : '另一方已返回，点击查看详情'
    desc[stage+'-'+id]=[name+' · '+label,'accent',tooltip]
  }
}
export function display(key){
 const [text,tone,tooltip]=desc[key]??desc.stopped
 return {id:'review',text,tone,tooltip,visible:true}
}
export default function activate(orca){
 let child, timer, closed=false, attempt=0, starting=false, pending=false
 const controller=new AbortController()
 const update=k=>void orca.host.call('statusBar.update',display(k)).catch(()=>{})
 async function start(){
   if(closed||child||starting)return
   starting=true
   clearTimeout(timer)
   let binary
   try{
     binary=await prepare({signal:controller.signal,progress:update})
   }catch(e){
     if(!closed){
       const key=['platform','toolchain','conflict'].includes(e.message) ? e.message:'setup'
       update(key);orca.log(desc[key][2])
     }
     return
   }finally{starting=false}
   if(closed)return
   const proc=child=spawn(binary,[],{stdio:['pipe','pipe','ignore'],env:childEnv()})
   let rest=''
   proc.stdout.setEncoding('utf8')
   proc.stdout.on('data',chunk=>{
     if (child!==proc||closed)return
     const lines=(rest+chunk).split('\n')
     rest=lines.pop()
     for(const s of lines) if(Object.hasOwn(desc,s)) {
       attempt=0;update(s)
       if(pending && s!=='permission' && proc.stdin.writable){pending=false;proc.stdin.write('history\n')}
       if(s==='permission')orca.log('未获辅助功能权限')
     }
   })
   proc.stdin.on('error',()=>{})
   proc.once('error',()=>orca.log('输入框按钮启动失败'))
   proc.once('close',()=>{
     if (closed||child!==proc)return
     child=null;update('stopped')
     if(++attempt<=4)timer=setTimeout(start,1000*attempt)
   })
 }
 orca.commands.register('dualReview.show',()=>{
   if (!child) {pending=true;attempt=0;void start();return}
   if(child?.stdin?.writable)child.stdin.write('history\n')
 })
 dispose=()=>{closed=true;controller.abort();clearTimeout(timer);child?.stdin?.end();child=null}
 start()
}
export function deactivate(){dispose?.();dispose=undefined}
