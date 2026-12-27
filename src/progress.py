"""Read-only JSON lines bridge between Orca's journal and the Windows flow panel."""
import contextlib
from datetime import datetime, timedelta, timezone
import heapq
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
import sys
import time
import unicodedata

sys.path.insert(0, str(Path(__file__).resolve().parent))
import review

if os.name == 'nt':
    import ctypes
    from ctypes import wintypes as w
    import msvcrt

    _kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    _create = _kernel.CreateFileW
    _create.argtypes = [w.LPCWSTR, w.DWORD, w.DWORD, w.LPVOID, w.DWORD, w.DWORD, w.HANDLE]
    _create.restype = w.HANDLE
    _GENERIC_READ, _SHARE_ALL = 0x80000000, 1 | 2 | 4
    _OPEN_EXISTING, _OPEN_REPARSE_POINT = 3, 0x00200000

BEIJING = timezone(timedelta(hours=8))
ACTIVE = {'waiting', 'checking', 'analyzing', 'drafting', 'crosschecking', 'synth'}
LABEL = {
    'waiting': '准备方案中', 'checking': '复核中', 'analyzing': '独立分析中',
    'drafting': '独立出稿中', 'crosschecking': '交叉互审中', 'synth': '整理回复中',
    'finished': '已完成', 'reviewed': '已复核', 'error': '双审失败', 'failed': '主办失败',
    'timeout': '已超时', 'cancelled': '已中断', 'unknown': '待核实', 'incomplete': '未完成',
}
FAILURE = {
    'failed': '主助手本轮执行失败。', 'timeout': '未在时限内返回。',
    'cancelled': '本轮已中断。', 'incomplete': '未收到完整的审查结果。'
}
ACTORS = ('codex', 'agy')
MAX_RUN = 262144
DATA_ERRORS = (OSError, ValueError, TypeError, AttributeError, KeyError,
               OverflowError, RecursionError, sqlite3.Error)

# A rowid is a lookup hint, never proof of identity. Read the prompt only
# after checking the session/epoch/item digest, then verify its full binding.
LINK = """
SELECT u.session_id, u.epoch, u.item_id, t.item_id, t.lifecycle_state,
       t.unverified_end, t.turn_completed_at, t.payload_json
FROM journal_items u JOIN journal_items t ON u.session_id=t.session_id AND u.epoch=t.epoch
JOIN journal_chat_state s ON u.session_id=s.session_id AND u.epoch=s.epoch
WHERE u.rowid=? AND t.rowid=? AND u.kind='message' AND u.message_role='user' AND t.kind='turn'
AND (t.opener_item_id=u.item_id OR u.turn_item_id=t.item_id OR u.turn_id=t.turn_id)
AND u.hidden=0 AND u.signed_out=0 AND u.root=1 AND u.subagent_row=0
AND t.hidden=0 AND t.signed_out=0 AND t.root=1 AND t.subagent_row=0
AND length(t.payload_json)<512000
AND EXISTS(SELECT 1 FROM journal_delivered_prompts p WHERE p.session_id=u.session_id
           AND p.epoch=u.epoch AND p.item_id=u.item_id)
AND NOT EXISTS(SELECT 1 FROM journal_items z WHERE z.session_id=u.session_id AND z.epoch=u.epoch
               AND z.context_clear=1 AND z.ordinal>u.ordinal)
AND NOT EXISTS(SELECT 1 FROM journal_item_tombstones d WHERE d.session_id=u.session_id
               AND d.epoch=u.epoch AND d.item_id IN (u.item_id,t.item_id))
AND NOT EXISTS(SELECT 1 FROM journal_removed_turns r WHERE r.session_id=u.session_id
               AND r.epoch=u.epoch AND r.turn_id IN (u.turn_id,t.turn_id))
"""
ANSWER = """
SELECT CASE WHEN length(a.payload_json)<512000 THEN a.payload_json END
FROM journal_items a JOIN journal_items t
  ON a.session_id=t.session_id AND a.epoch=t.epoch AND a.turn_item_id=t.item_id
WHERE t.rowid=?1 AND a.ordinal>(SELECT ordinal FROM journal_items WHERE rowid=?2)
  AND a.kind='message' AND a.message_role='assistant' AND a.assistant_prose=1
  AND a.root=1 AND a.hidden=0 AND a.signed_out=0 AND a.subagent_row=0
  AND NOT EXISTS(SELECT 1 FROM journal_items n JOIN journal_delivered_prompts p
                 ON p.session_id=n.session_id AND p.epoch=n.epoch AND p.item_id=n.item_id
                 WHERE n.session_id=t.session_id AND n.epoch=t.epoch
                 AND (n.turn_item_id=t.item_id OR n.turn_id=t.turn_id)
                 AND n.ordinal>(SELECT ordinal FROM journal_items WHERE rowid=?2)
                 AND n.kind='message' AND n.message_role='user' AND n.root=1 AND n.hidden=0
                 AND n.signed_out=0 AND n.subagent_row=0)
  AND NOT EXISTS(SELECT 1 FROM journal_item_tombstones d WHERE d.session_id=a.session_id
                 AND d.epoch=a.epoch AND d.item_id=a.item_id)
  AND NOT EXISTS(SELECT 1 FROM journal_removed_turns r WHERE r.session_id=a.session_id
                 AND r.epoch=a.epoch AND r.turn_id=a.turn_id)
ORDER BY a.ordinal DESC LIMIT 1
"""


def timestamp(value):
    return type(value) in (int, float) and 0 < value < 253402214400


def duration(start, end):
    if not start or not end or start > end:
        return ''
    n = int(end - start + 0.5)
    if n < 60:
        return f'{n} 秒' if n else '<1 秒'
    if n < 3600:
        return f'{n // 60} 分 {n % 60} 秒'
    return f'{n // 3600} 小时 {n // 60 % 60} 分'


def prose(payload):
    return '\n'.join(b['text'] for b in payload['body']['blocks'] if b.get('type') == 'text')


def safe(text):
    text = text.strip()
    preview = text[:6000]
    clean = re.sub(r'[\u200b-\u200f\u202a-\u202e\u2060-\u206f\ufeff]',
                   '', unicodedata.normalize('NFKC', text[:12000]))
    if (review.SENSITIVE.search(clean) or review._CROSS_SECRET.search(clean)
            or re.search(r'[\ud800-\udfff]|;base64,|agent-session-attachments\\', preview)):
        return '可能包含敏感信息，已隐藏预览。'
    return preview


def lookup(db, run, details=True):
    if db is None or run['state'] == 'error':
        return {}
    u, t = run.get('userRow'), run.get('turnRow')
    if type(u) is not int or type(t) is not int:
        return {}
    link = db.execute(LINK, (u, t)).fetchone()
    if not link or review.digest(*link[:3])[:24] != run['id']:
        return {}
    source = db.execute('SELECT payload_json FROM journal_items WHERE rowid=? '
                        'AND length(payload_json)<512000', (u,)).fetchone()
    if not source:
        return {}
    prompt = prose(json.loads(source[0]))
    provider = 'codex' if run['lead'] == 'codex' else 'antigravity'
    if review.digest(*link[:4], provider, prompt) != run.get('binding'):
        return {}
    prefix = next((p for p, mode in review.MARKS.items() if mode == run['mode']
                   and prompt[:len(p)].replace('\xa0', ' ') == p), None)
    if not prefix:
        return {}
    state, unverified, end_ms, raw = link[4:]
    outcome = json.loads(raw)['body'].get('outcome')
    ended = end_ms / 1000 if type(end_ms) in (int, float) else None
    turn = dict(state=state if unverified == 0 else 'unverifiable', outcome=outcome,
                ended=ended if timestamp(ended) else None)
    if details:
        turn['question'] = safe(re.sub(r'\[Image #\d+\]', '', prompt[len(prefix):]))
    if (run['state'] != 'done' or turn['state'] != 'completed'
            or outcome != 'success' or not turn['ended']):
        return turn
    reply = db.execute(ANSWER, (t, u)).fetchone()
    if reply and reply[0]:
        data = json.loads(reply[0])
        observed = data.get('observedAt')
        done = run.get('times', {}).get('done', run['updated'])
        # Never treat progress text predating the review, or an explicit
        # commentary block, as the final answer even on a successful turn.
        if (type(observed) in (int, float) and done <= observed / 1000 <= ended
                and data['body'].get('phase') in (None, 'final_answer')
                and data.get('phase') in (None, 'final_answer')):
            text = prose(data).strip()
            if text:
                turn['answer'] = safe(text) if details else True
    return turn


def linked(info):
    return (stat.S_ISLNK(info.st_mode)
            or (getattr(info, 'st_file_attributes', 0) or 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT)


def candidates(root):
    if linked(root.parent.lstat()) or linked(root.lstat()):
        return
    with os.scandir(root) as entries:
        for entry in entries:
            if not re.fullmatch('[0-9a-f]{24}[.]json', entry.name):
                continue
            with contextlib.suppress(OSError):
                info = entry.stat(follow_symlinks=False)
                if not linked(info) and stat.S_ISREG(info.st_mode) and info.st_size < MAX_RUN:
                    yield info.st_mtime_ns, entry.path


def _open_record(path):
    if os.name != 'nt':
        return open(path, 'rb')
    # Never follow a last-moment reparse point. Windows can still reject
    # os.replace on an open destination even with FILE_SHARE_DELETE set.
    handle = _create(str(path), _GENERIC_READ, _SHARE_ALL, None,
                     _OPEN_EXISTING, _OPEN_REPARSE_POINT, None)
    if handle == w.HANDLE(-1).value:
        raise ctypes.WinError(ctypes.get_last_error())
    try:
        fd = msvcrt.open_osfhandle(handle, os.O_RDONLY | os.O_BINARY)
    except OSError:
        _kernel.CloseHandle(w.HANDLE(handle))
        raise
    return os.fdopen(fd, 'rb')


def read_record(path):
    # Keep the handle only for one bounded read. Parsing, validation and all
    # journal queries run after close; the writer retries short sharing races.
    with _open_record(path) as stream:
        info = os.fstat(stream.fileno())
        if (linked(info) or not stat.S_ISREG(info.st_mode) or info.st_nlink != 1
                or not os.path.samestat(info, path.lstat())):
            return None
        return stream.read(MAX_RUN)


def load(path):
    raw = read_record(path)
    if not raw or len(raw) >= MAX_RUN:
        return None
    run = json.loads(raw.decode('utf8'))
    if (run['id'] != path.stem or run['mode'] not in ('pair', 'deep', 'cross')
            or (run['lead'], run['reviewer']) not in review.PROVIDERS.values()
            or run['state'] not in (ACTIVE - {'synth'}) | {'done', 'error'}
            or not timestamp(run['updated'])
            or not all(timestamp(ts) for ts in run.get('times', {}).values())
            or not all(isinstance(run.get(k, ''), str) for k in ('analysis', 'review', 'error'))
            or not all(isinstance(v, str) for v in run.get('cross', {}).values())):
        return None
    return run


def phase(run, turn, now):
    state, mode = run['state'], run['mode']
    life, outcome = turn.get('state'), turn.get('outcome')
    age = now - run['updated']
    if life == 'interrupted' or outcome == 'cancellation':
        return 'cancelled'
    if state == 'error':
        return 'error'
    if outcome == 'failure':
        return 'failed'
    if life == 'unverifiable':
        return 'unknown'
    if state == 'done':
        if mode == 'cross':
            if not all(run.get('cross', {}).get(k, '').strip() for k in review._CROSS_NAMES):
                return 'incomplete'
        elif not run.get('review', '').strip() or (mode == 'deep' and not run.get('analysis', '').strip()):
            return 'incomplete'
        if life in ('pending', 'running'):
            return 'synth' if age <= 7200 else 'unknown'
        return 'finished' if turn.get('answer') else 'reviewed'
    if life == 'completed':
        return 'incomplete'
    if mode == 'cross':
        if state == 'crosschecking' and not all(
                run.get('cross', {}).get(a + 'Draft', '').strip() for a in ACTORS):
            return 'incomplete'
        if state in ('drafting', 'crosschecking'):
            return 'timeout' if now - run.get('times', {}).get(state, run['updated']) > 185 else state
    elif state == 'waiting':
        return 'unknown' if age > 7200 and life != 'running' else state
    elif state == 'checking' or (state == 'analyzing' and mode == 'deep'):
        return 'timeout' if age > 185 else state
    return 'unknown'


def status(run, stage):
    if stage not in ACTIVE:
        return 'ready' if stage in ('finished', 'reviewed') else 'error'
    if stage in ('drafting', 'crosschecking'):
        suffix = 'Draft' if stage == 'drafting' else 'Review'
        pending = [a for a in ACTORS if not run.get('cross', {}).get(a + suffix, '').strip()]
        actor = pending[0] if len(pending) == 1 else 'both'
    else:
        actor = run['reviewer'] if stage in ('checking', 'analyzing') else run['lead']
    return stage + '-' + actor


def start(run):
    times = run.get('times', {})
    return times.get('sent', times.get('started', run['updated']))


def describe(run, turn, stage, now):
    ts = run.get('times', {})
    active = stage in ACTIVE
    failed = not active and stage not in ('reviewed', 'finished', 'unknown')
    stopped = ts.get('error') or turn.get('ended') or run['updated']
    lead, peer = run['lead'], run['reviewer']
    checked = run['state'] == 'done' and stage != 'incomplete'
    reviewed_at = ts.get('done', run['updated']) if checked else None
    reason = FAILURE.get(stage) or safe(run.get('error', '')) or '未收到有效结果。'
    nodes = []

    def node(row, actor, title, state, text, at=None, end=None):
        if state == 'running':
            end = now
        elif state == 'failed':
            end = end or stopped
        clock = datetime.fromtimestamp(at, BEIJING).strftime('%H:%M:%S') if at else ''
        nodes.append(dict(row=row, actor=actor, title=title, state=state, time=clock,
                          duration=duration(at, end), text=text))

    def step(key, actor, title, at, end, pending, busy, result):
        if result:
            flag, body = 'done', result
        elif stage == key:
            flag, body = 'running', busy
        elif failed and not any(n['state'] == 'failed' for n in nodes):
            flag, body = 'failed', reason
        else:
            flag, body = 'waiting', pending if active else '本轮未进入此阶段'
            if key == 'synth' and stage in ('reviewed', 'unknown'):
                body = '未确认本轮最终答复，未计为完成。'
        node(nodes[-1]['row'] + 1, actor, title, flag, body, at, end)

    node(0, 'user', '提交问题', 'done', turn.get('question') or '已提交双审请求', ts.get('sent'))
    if run['mode'] == 'cross':
        for row, suffix, key in ((1, 'Draft', 'drafting'), (2, 'Review', 'crosschecking')):
            draft = row == 1
            for actor in ACTORS:
                branch = actor + suffix
                other = '反重力' if actor == 'codex' else 'Codex'
                title = '独立出稿' if draft else f'审查{other}的方案'
                begin = ts.get(branch + 'Start')
                output = safe(run.get('cross', {}).get(branch, ''))
                if output:
                    flag, body = 'done', output
                elif stage == key and begin:
                    flag, body = 'running', '仅依据本轮问题作答' if draft else '核对依据、漏洞和改法'
                elif active:
                    flag, body = 'waiting', '等待开始' if draft else '等待双方交稿'
                elif failed and (begin or run.get('failedStep') == branch or draft):
                    flag = 'failed'
                    body = '另一方失败，已停止' if run.get('failedStep', branch) != branch else reason
                else:
                    flag, body = 'waiting', '本轮未执行'
                node(row, actor, title, flag, body, begin, ts.get(branch + 'End'))
        pending, busy = '等待两份审查意见', '双方互审结束，正在整理答复'
    else:
        deep = run['mode'] == 'deep'
        if deep:
            step('analyzing', peer, '独立分析', ts.get('analyzing'), ts.get('waiting'),
                 '待独立分析', '正在独立分析问题和风险', safe(run.get('analysis', '')))
        step('waiting', lead, '准备方案', ts.get('waiting'), ts.get('checking'),
             '等待主助手开始', '正在处理需求，准备核对材料',
             '已将方案和依据交给对方复核' if ts.get('checking') or checked else '')
        step('checking', peer, '第二轮复核' if deep else '复核方案', ts.get('checking'), reviewed_at,
             '等待提交材料', '正在核对方案与依据', safe(run.get('review', '')) if checked else '')
        pending, busy = '等待复核意见', '已收到意见，等待主助手完成回复'
    step('synth', lead, '最终答复' if stage == 'finished' else '汇总答复', reviewed_at,
         turn.get('ended'), pending, busy, turn.get('answer') if stage == 'finished' else '')
    first = start(run)
    return dict(id=run['id'], mode=run['mode'], lead=lead, state=LABEL[stage],
                time=datetime.fromtimestamp(first, BEIJING).strftime('%m/%d %H:%M'),
                duration=duration(first, now if active else stopped) if ts else '旧记录',
                active=active, failed=failed, nodes=nodes)


def snapshot(details=True, now=None):
    now = time.time() if now is None else now
    records = []
    with contextlib.suppress(OSError):
        # Allow a few malformed or concurrently replaced files without
        # letting one bad entry evict a valid item from the visible 15.
        for _, name in heapq.nlargest(30, candidates(review.RUNS)):
            with contextlib.suppress(*DATA_ERRORS):
                run = load(Path(name))
                if run:
                    records.append(run)
                    if len(records) == 15:
                        break
    rows, latest, current = [], None, None
    with contextlib.ExitStack() as stack:
        db = None
        if records:
            with contextlib.suppress(*DATA_ERRORS):
                conn = stack.enter_context(contextlib.closing(sqlite3.connect(
                    review.DB.as_uri() + '?mode=ro', uri=True, timeout=0.02)))
                conn.execute('PRAGMA query_only=ON')
                conn.execute('BEGIN')
                db = conn
        for run in sorted(records, key=start, reverse=True):
            # While the flow panel is hidden, skip older terminal runs.
            if not details and latest and run['state'] in ('done', 'error') and now - run['updated'] > 7200:
                continue
            turn = {}
            with contextlib.suppress(*DATA_ERRORS):
                turn = lookup(db, run, details)
            stage = phase(run, turn, now)
            latest = latest or status(run, stage)
            if stage in ACTIVE and not current:
                current = status(run, stage)
            if details:
                rows.append((run, turn, stage))
            elif current:
                break
    # Do not hold a read transaction while laying out and filtering previews.
    return {'status': current or latest or 'ready', 'runs': [describe(*r, now) for r in rows]}


def main():
    for line in sys.stdin:
        command = line.strip().lstrip('\ufeff')
        if command not in ('poll', 'status'):
            continue
        try:
            data = snapshot(command == 'poll')
            payload = json.dumps(data, separators=(',', ':'), ensure_ascii=False)
        except DATA_ERRORS:
            payload = '{"status":"error","runs":[]}'
        print(payload, flush=True)


if __name__ == '__main__':
    main()
