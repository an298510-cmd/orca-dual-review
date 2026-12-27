// Build with Microsoft's inbox .NET Framework compiler. No PATH lookup, shell,
// package manager, precompiled helper download, or project startup scripts.
import {execFile} from 'node:child_process'
import {createHash} from 'node:crypto'
import {lstat, mkdir, mkdtemp, readFile, rename, rm, writeFile, realpath} from 'node:fs/promises'
import {join,dirname,win32} from 'node:path'
import {userInfo} from 'node:os'
import {fileURLToPath} from 'node:url'
import {promisify} from 'node:util'

const run=promisify(execFile)
const src=join(dirname(fileURLToPath(import.meta.url)),'src')
const hash=data=>createHash('sha256').update(data).digest('hex')
const ui=['Modes.cs','Anchor.cs','Picker.cs','History.cs','App.cs']
const references=['System','System.Core','System.Drawing','System.Windows.Forms','System.Web.Extensions',
                  'WindowsBase','UIAutomationClient','UIAutomationTypes']
export function windowsEnv(env=process.env,home=userInfo().homedir){
  const root=env.SystemRoot||env.SYSTEMROOT||'C:\\Windows'
  const local=env.LOCALAPPDATA||win32.join(home,'AppData','Local')
  const temp=win32.join(local,'Temp')
  return {SystemRoot:root,WINDIR:root,USERPROFILE:home,LOCALAPPDATA:local,
    APPDATA:env.APPDATA||win32.join(home,'AppData','Roaming'),
    TEMP:temp,TMP:temp,PATH:win32.join(root,'System32')+';'+root}
}
export function pythonPaths(env){
  const choices=[]
  for(let m=15;m>=10;m--){
    const local=env.LOCALAPPDATA
    for(const dir of [win32.join(local,'Programs','Python','Python3'+m),
                      win32.join(local,'Python','pythoncore-3.'+m+'-64'),
                      win32.join(local,'Python','pythoncore-3.'+m+'-arm64'),
                      win32.join(local,'Python','pythoncore-3.'+m),
                      win32.join(win32.parse(env.SystemRoot).root,'Program Files','Python3'+m)]){
      choices.push(win32.join(dir,'python.exe'))
    }
  }
  return choices
}
async function exists(p){
  try{return await lstat(p)}catch(e){if(e.code!=='ENOENT')throw e}
}
async function folder(path){
  await mkdir(path,{recursive:true})
  const info=await lstat(path)
  if(!info.isDirectory()||info.isSymbolicLink()||path.toLowerCase()!==(await realpath(path)).toLowerCase())throw Error('setup')
}
async function digest(path){
  const file=await exists(path)
  if(!file)return ''
  if(!file.isFile()||file.nlink!==1||file.size>8388608)throw Error('conflict')
  return hash(await readFile(path))
}
async function findPython(candidates,opts){
  for(const exe of candidates){
    if(!(await exists(exe))?.isFile())continue
    if((await realpath(exe)).toLowerCase()!==exe.toLowerCase())continue
    try{
      const code="import sys,sqlite3,ctypes; assert sys.version_info>=(3,10); print('ok')"
      const r=await run(exe,['-IB','-X','utf8','-c',code],{...opts,timeout:10000})
      if(r.stdout.trim()==='ok')return exe
    }catch{if(opts.signal?.aborted)throw Error('aborted')}
  }
  throw Error('python')
}
// Test code can select a disposable root and Python via JS arguments only.
export async function prepareWindows({signal,progress=()=>{},root,python}={}){
  const env=windowsEnv()
  root??=join(env.LOCALAPPDATA,'OrcaDualReview')
  await folder(root)
  const cache=join(root,'build')
  await folder(cache)
  const opts={env,signal,cwd:cache,windowsHide:true,timeout:90000}
  const exe=await findPython(python?[python]:pythonPaths(env),opts)
  const fx=join(env.SystemRoot,'Microsoft.NET','Framework64','v4.0.30319')
  const csc=join(fx,'csc.exe')
  if(!(await exists(csc))?.isFile())throw Error('framework')
  const uiFiles=ui.map(f=>join(src,'windows',f))
  const launcher=join(src,'windows','Launcher.cs')
  const command=join(root,'review.exe'), receipt=join(root,'build.json')
  const args=['/nologo','/noconfig','/langversion:5','/codepage:65001','/optimize+','/platform:anycpu']
  const signature=createHash('sha256').update(JSON.stringify([args,references,src,exe]))
  for(const p of [launcher,...uiFiles])signature.update(await readFile(p))
  const key=signature.digest('hex').slice(0,24)
  const binary=join(cache,'Review-'+key+'.exe')
  let previous={}
  if(await digest(receipt))previous=JSON.parse(await readFile(receipt,'utf8'))
  const installed=await digest(command)
  if(installed && previous.command!==installed)throw Error('conflict')
  if(installed && previous.key===key && previous.ui && previous.ui===await digest(binary))return binary
  progress('building')
  const temp=await mkdtemp(join(cache,'compile-'))
  try{
    const names=join(temp,'Paths.cs')
    // A C# verbatim literal preserves Unicode paths with spaces and shell characters.
    const literal=s=>'@"'+s.replaceAll('"','""')+'"'
    await writeFile(names,'static class Paths { public const string Python='+literal(exe)+
      '; public const string Source='+literal(src)+'; }\n',{flag:'wx'})
    const app=join(temp,'Review.exe'), cli=join(temp,'Bridge.exe')
    await run(csc,[...args,'/target:winexe','/out:'+app,'/lib:'+join(fx,'WPF'),
      ...references.map(name=>'/r:'+name+'.dll'),names,...uiFiles],opts)
    await run(csc,[...args,'/target:exe','/r:System.dll','/out:'+cli,names,launcher],opts)
    await run(app,['--test'],opts)
    await run(cli,['--test'],opts)
    if(signal?.aborted)throw Error('aborted')
    const state={key,ui:await digest(app),command:await digest(cli)}
    const meta=join(temp,'build.json')
    await writeFile(meta,JSON.stringify(state),{flag:'wx'})
    if((await digest(command))!==installed)throw Error('conflict')
    await rename(app,binary)
    await rename(cli,command)
    await rename(meta,receipt)
    return binary
  }finally{
    await rm(temp,{recursive:true,force:true,maxRetries:3}).catch(()=>{})
  }
}
