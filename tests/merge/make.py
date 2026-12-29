"""Isolated copies of the small subset of Orca's desktop and journal schemas used in the test."""
import json, pathlib, sqlite3, sys

d=pathlib.Path(sys.argv[1])
db=sqlite3.connect(d/'data.db')
db.executescript('''
create table agent_session_records(session_id text primary key,record_json text);
create table journal_chat_state(session_id text primary key,epoch text,workspace_id text,last_activity_at int);
create table agent_session_tabs(tab_id text primary key,session_id text);
create table journal_items(session_id text,epoch text,item_id text,ordinal int,kind text,turn_item_id text,turn_id text,root int,hidden int,signed_out int,subagent_row int,unverified_end int,turn_completed_at int,context_clear int,lifecycle_state text,payload_json text,message_role text,assistant_prose int);
create table journal_item_tombstones(session_id text,epoch text,item_id text);
create table journal_removed_turns(session_id text,epoch text,turn_id text);
''')
profile=sqlite3.connect(d/'profile.db')
profile.execute('create table profile_state_document_parts(domain text,part_key text primary key,payload text)')
def part(k,v):
    profile.execute("insert into profile_state_document_parts values('workspaceSession',?,?)",(json.dumps(k,separators=(',',':')),json.dumps(v)))
def sid(n):
    return f'{n:08d}-0000-4000-b000-123456789012'
def tab(n):
    return 'structured-agent-session-'+sid(n)
at=1798495200000
tabs=[]
for i,label,parent in [(0,'第一版训练',None),(1,'优化数据',0),(2,'优化参数',0),(3,'优化架构',0),
                       (4,'模型评测',None),(5,'错误率复查',4),(6,'已关闭的标签',0),
                       (7,'另一个工作区',0),(8,'远程分支',0),(9,'上线方案',None)]:
    w='other' if i==7 else 'w'
    host='remote' if i==8 else 'local'
    record=dict(createdAt=at+i,location=dict(executionHostId=host,workspaceId=w),conversationName='STALE_METADATA')
    if i in (0,1,2):
        title='Other title' if i==2 else label
        record.update(conversationName=title,providerConversationTitle=dict(title=title))
    if parent is not None:
        record['forkedFrom']=dict(sessionId=sid(parent),itemId='3',childBoundary=dict(kind='item',itemId='3'))
    db.execute('insert into agent_session_records values(?,?)',(sid(i),json.dumps(record)))
    db.execute("insert into journal_chat_state values(?,'e',?,1)",(sid(i),w))
    if i!=6:
        db.execute('insert into agent_session_tabs values(?,?)',(tab(i),sid(i)))
    if i!=3:
        tabs.append(dict(id=tab(i),entityId=sid(i),worktreeId='w',executionHostId='local',groupId='g',contentType='agent-session',customLabel=label if i==2 else None,label='OLD' if i in (0,1,2) else label))
for k,v in [('activeWorktreeId','w'),('activeWorkspaceExecutionHostId','local')]:
    part([k],v)
for k,v in [('activeGroupIdByWorktree','g'),('activeTabTypeByWorktree','agent-session'),('unifiedTabs',tabs),('tabGroups',[dict(id='g',worktreeId='w',activeTabId=tab(0),tabOrder=[tab(n) for n in range(10)])])]:
    part([k,'w'],v)
profile.commit()
def add(i,n,t,body='',state='completed',hide=0):
    kind='turn' if n==t else 'message'
    content=dict(observedAt=at+n*60000,body=dict(outcome='success',blocks=[dict(type='text',text=body),dict(type='tool',text='HIDDEN')]))
    db.execute("insert into journal_items values(?,'e',?,?,?,?,?,1,?,0,0,0,?,0,?,?,?,?)",
               (sid(i),str(n),n,kind,str(t),str(t),hide,at+(n+5*i)*60000,state,json.dumps(content),'assistant' if n!=t else None,int(n!=t)))
def turn(i,n,body,state='completed'):
    add(i,n,n,state=state)
    add(i,n+1,n,'PROGRESS')
    add(i,n+2,n,body)
    add(i,n+3,n,'HIDDEN',hide=1)
for i in range(10):
    turn(i,1,'INHERITED')
turn(1,5,'已核对两版数据的样本分布，建议保留第一版作为基线。')
turn(1,9,'清洗后重复样本减少。建议固定训练参数，只替换数据集，对比两版结果。')
turn(1,13,'INCOMPLETE','interrupted')
turn(1,17,'PENDING','running')
turn(1,21,'DELETED')
turn(1,25,'REMOVED')
turn(1,29,'token=FAKE_TEST')
turn(2,9,'建议沿用第一版的数据，把学习率减半，观察验证集表现。')
turn(3,9,'第三条分支')
turn(4,9,'先完成两组对照实验，再进行联合评测。')
turn(5,9,'超时率仍然超过目标，请先修复超时问题。')
turn(9,5,'先验证小流量，再决定是否扩大范围。')
turn(9,9,'建议先做灰度验证，保留回滚方案。')
turn(6,9,'CLOSED')
db.execute("insert into journal_item_tombstones values(?,'e','23')",(sid(1),))
db.execute("insert into journal_removed_turns values(?,'e','25')",(sid(1),))
db.commit()
stub=d/'fake'
stub.write_text('''#!/usr/bin/python3
import pathlib,sys,json
a=sys.argv[1:]
assert a[:4]==['agent','send','orca_session_id:00000000-0000-4000-b000-123456789012','--text'] and a[5:]==['--environment','local','--json']
d=pathlib.Path(__file__).parent
with (d/'calls').open('a') as f:f.write(json.dumps(a[4])+'\\n')
if (d/'lost').exists(): sys.exit(1)
print(json.dumps(dict(ok=True,result=dict(status='accepted',receipt=dict(orcaSessionId=a[2].split(':')[1],requestId='xyz',chat=dict(epoch='e'),delivery='admitted_queued')))))
''')
stub.chmod(0o700)

free=d/'free-cli'
free.write_text(stub.read_text().replace("d/'calls'","d/'free-calls'"))
free.chmod(0o700)
