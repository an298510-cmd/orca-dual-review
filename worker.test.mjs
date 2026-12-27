import assert from 'node:assert/strict'
import test from 'node:test'
import {display} from './worker.mjs'
test('交叉会审区分并行工作和仅一方尚未返回',()=>{
  for (const [id,name] of [['both','双方'],['codex','Codex'],['agy','反重力']]) {
    for(const [k,label] of [['drafting','独立出稿'],['crosschecking','交叉互审']]){
      const d=display(k+'-'+id)
      assert.equal(d.text,name+' · '+label)
      assert.equal(d.tone,'accent')
    }
  }
})
test('本机提示不暴露任务或会话名称',()=>{
 for (const k of ['ready','analyzing','waiting','checking','error','permission','stopped']) {
  const entry=display(k)
  assert.equal(entry.id,'review');assert(!entry.text.includes('undefined'))
  assert(entry.tooltip.length<=256)
 }
 assert.equal(display('error').tone,'warning')
 assert.equal(display('checking').text,'复核中')
})
test('按实际经办方显示每个活动阶段',()=>{
  for(const [who,name] of [['codex','Codex'],['agy','反重力']]) {
    for(const [stage,desc] of [['waiting','准备方案'],['checking','复核中'],['analyzing','独立分析'],['synth','整理回复']]){
      const state=display(stage+'-'+who)
      assert.equal(state.text,name+' · '+desc)
      assert.equal(state.tone,'accent')
      assert.equal(state.visible,true)
    }
  }
})

import {windowsEnv,pythonPaths} from './windows.mjs'
test('Windows helpers use account folders, never workspace PATH or inherited tokens',()=>{
 const home='C:\\Users\\测试 User'
 const env=windowsEnv({SystemRoot:'C:\\Windows',PATH:'C:\\project',PYTHONPATH:'.',GITHUB_TOKEN:'secret'},home)
 assert.equal(env.PATH,'C:\\Windows\\System32;C:\\Windows')
 assert(!('PYTHONPATH' in env || 'GITHUB_TOKEN' in env))
 assert(pythonPaths(env).includes(home+'\\AppData\\Local\\Programs\\Python\\Python312\\python.exe'))
 assert(pythonPaths(env).every(exe=>exe.endsWith('\\python.exe')&&!exe.includes('project')))
 assert(!display('platform').text.includes('仅限 macOS'))
})
