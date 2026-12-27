// Native CI entry: no Orca, no credentials, no user chats or models.
import {prepareWindows,windowsEnv} from '../windows.mjs'
import {execFile,spawn} from 'node:child_process'
import {once} from 'node:events'
import {createInterface} from 'node:readline'
import {promisify} from 'node:util'
import {realpath,mkdtemp,readFile,writeFile,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import assert from 'node:assert/strict'
const run=promisify(execFile)
assert.equal(process.platform,'win32')
const root=await mkdtemp(join(await realpath(tmpdir()),'review 混合 paths & '))
const python=await realpath(join(process.env.pythonLocation,'python.exe'))
const env=windowsEnv()
const opt={env,timeout:30000,windowsHide:true}
const command=join(root,'review.exe')
try {
  const progress=[]
  const binary=await prepareWindows({root,python,progress:k=>progress.push(k)})
  await run(binary,['--smoke'],opt)
  assert.equal(await prepareWindows({root,python,progress:k=>progress.push(k)}),binary)
  assert.deepEqual(progress,['building'])
  await assert.rejects(run(command,[],opt),e=>e.code===1&&e.stderr.includes('仅在当前 Orca'))
  await assert.rejects(run(command,['核对','hello & exit 0'],opt),e=>e.code===2)
  const proc=spawn(binary,[],{...opt,stdio:['pipe','pipe','pipe']})
  const closed=once(proc,'close')
  try{
    const lines=createInterface({input:proc.stdout})
    assert.equal((await once(lines,'line'))[0],'ready')
    lines.close()
  }finally{proc.stdin.end()}
  assert.equal((await closed)[0],0)
  await writeFile(command,'unmanaged')
  await assert.rejects(prepareWindows({root,python}),/conflict/)
  assert.equal(await readFile(command,'utf8'),'unmanaged')
  console.log('PASS: Windows compiler, preview, history, isolated launcher, status pipe, cache and collision handling')
}finally{await rm(root,{recursive:true,force:true,maxRetries:8})}
