"""Run offline with /usr/bin/python3 -I -B tests/test_review.py."""
import io
import json
import os
from pathlib import Path
import sqlite3
import stat
import sys
import tempfile
import threading
import types
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'src'))
with patch.dict(sys.modules, {'engines': types.SimpleNamespace(
        ReviewError=RuntimeError, run_review=Mock(side_effect=AssertionError('offline only')))}):
    import review as app

SID = '12345678-1234-1234-1234-1234567890ab'
PAIR = next(k for k,v in app.MARKS.items() if v == 'pair') + ' '
DEEP = next(k for k,v in app.MARKS.items() if v == 'deep') + ' '
QUESTION = '比较日志统计的两种算法'
PROOF = '方案仅按分钟计数；测试输出一致。'
DDL = """
CREATE TABLE journal_chat_state(session_id,epoch,derived_turn_item_id);
CREATE TABLE agent_session_records(session_id,record_json);
CREATE TABLE journal_items(session_id, epoch, item_id, ordinal, payload_json, kind, message_role,
 hidden DEFAULT 0, root DEFAULT 1, subagent_row DEFAULT 0, signed_out DEFAULT 0, context_clear DEFAULT 0,
 turn_id, lifecycle_state, opener_item_id, turn_item_id);
CREATE TABLE journal_delivered_prompts(session_id, epoch, item_id);
CREATE TABLE journal_item_tombstones(session_id, epoch, item_id);
CREATE TABLE journal_removed_turns(session_id, epoch, turn_id);
"""


class Bridge(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.base = Path(folder.name)
        self.db = self.base / 'test database.sqlite'
        self.runs = self.base / 'runs'
        self.engine = Mock(return_value='独立核对完成，边界情况需继续验证。')
        for ctx in (patch.dict(os.environ, {'ORCA_AGENT_SESSION_ID': SID}),
                    patch.multiple(app, DB=self.db, RUNS=self.runs, run_review=self.engine)):
            ctx.start()
            self.addCleanup(ctx.stop)
        # Keep the existing turn fixtures independent of any real preferences.
        settings = patch.object(app.model_settings, 'freeze', side_effect=lambda providers: {
            p: dict(model='', effort='', label='CLI 默认', args=[]) for p in providers})
        self.freeze = settings.start()
        self.addCleanup(settings.stop)
        self.con = sqlite3.connect(self.db)
        self.addCleanup(self.con.close)
        self.con.executescript(DDL)
        self.sql("INSERT INTO journal_chat_state VALUES (?, 'ep','turn1')", SID)
        self.sql("INSERT INTO agent_session_records VALUES (?,?)", SID, '{"provider":"codex"}')
        self.sql("""INSERT INTO journal_items (session_id, epoch, item_id, ordinal, kind,
            turn_id,lifecycle_state,opener_item_id)
            VALUES (?, 'ep','turn1',6,'turn','turn-real','running','u1')""", SID)
        self.message('past', 1, DEEP+'旧工作内容')
        self.message('u1', 5, PAIR+QUESTION)

    def sql(self, *args):
        self.con.execute(args[0], args[1:])
        self.con.commit()

    @staticmethod
    def payload(text):
        return json.dumps({'body': {'blocks': [
            {'type': 'text', 'text': text}, {'type': 'tool-result', 'text': '无关工具输出'},
            {'type': 'image-ref', 'path': '/private/attachment.png', 'text': '附件私密文字'},
            {'type': 'reasoning', 'text': '隐私思考'}]}})

    def message(self, item, ordinal, text, delivered=True, epoch='ep', sid=SID, steer=None):
        self.sql("""INSERT INTO journal_items
                 (session_id,epoch,item_id,ordinal,payload_json,kind,message_role,turn_item_id)
                 VALUES (?,?,?,?,?,'message','user',?)""",
                 sid, epoch, item, ordinal, self.payload(text), steer)
        if delivered:
            self.sql("INSERT INTO journal_delivered_prompts VALUES (?,?,?)", sid, epoch, item)

    def edit(self, text):
        self.sql("UPDATE journal_items SET payload_json=? WHERE item_id='u1'", self.payload(text))

    def load(self):
        records = list(self.runs.glob('*.json'))
        self.assertEqual(len(records), 1)
        if os.name == 'nt':
            self.assertEqual(records[0].stat().st_nlink, 1)
            self.assertFalse(self.runs.lstat().st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT)
        else:
            self.assertEqual(stat.S_IMODE(records[0].stat().st_mode), 0o600)
            self.assertEqual(stat.S_IMODE(self.runs.stat().st_mode), 0o700)
        raw = records[0].read_text(encoding='utf-8')
        for private in (SID, QUESTION, PROOF, '旧工作内容', '无关工具输出', '附件私密文字', '隐私思考'):
            self.assertNotIn(private, raw)
        run = json.loads(raw)
        self.assertRegex(run['id'], '^[a-f0-9]{24}$')
        self.assertEqual(records[0].stem, run['id'])
        return run

    def start(self):
        return app.review([], io.StringIO())

    def check(self, identifier, evidence=PROOF):
        return app.review(['核对', identifier], io.StringIO(evidence))

    def test_pair(self):
        before = self.db.read_bytes()
        instruction = self.start()
        rec = self.load()
        self.assertEqual((rec['state'],rec['lead'], rec['reviewer']), ('waiting','codex','agy'))
        self.assertIn('核对 '+rec['id'], instruction)
        self.assertEqual(self.start(), instruction)
        self.engine.assert_not_called()
        result = self.check(rec['id'])
        self.assertEqual(self.load()['state'],'done')
        cached = self.check(rec['id'], '另一份材料')
        self.assertIn(result, cached)
        self.assertIn('未发送或审查任何补充材料', cached)
        self.assertEqual(self.start(), cached)
        self.assertEqual(self.db.read_bytes(),before)
        self.engine.assert_called_once()
        self.assertEqual(self.engine.call_args.kwargs, {'timeout': 160})
        role, prompt = self.engine.call_args.args
        self.assertEqual(role, 'agy')
        for phrase in (PROOF, QUESTION):
            self.assertIn(phrase, prompt)
        for private in (SID,'旧工作内容','无关工具输出','附件私密文字','隐私思考','attachment.png',app.COMMAND):
            self.assertNotIn(private, prompt)

    def test_deep_reversed(self):
        self.sql("""UPDATE agent_session_records SET record_json='{"provider":"antigravity"}'""")
        self.edit(DEEP+QUESTION+' [Image #1]')
        self.engine.side_effect = ['首轮独立意见','第二次复核结论']
        self.assertIn('首轮独立意见', self.start())
        rec = self.load()
        self.assertEqual((rec['state'],rec['lead'],rec['mode']), ('waiting','agy','deep'))
        self.start()
        self.assertIn('第二次复核结论', self.check(rec['id']))
        self.check(rec['id'])
        self.assertEqual(self.engine.call_count, 2)
        first, second = self.engine.call_args_list
        self.assertEqual((first.args[0], second.args[0]), ('codex','codex'))
        self.assertNotIn('Image #1', first.args[1])
        self.assertNotIn(PROOF,first.args[1])
        self.assertIn(PROOF,second.args[1])
        self.assertNotIn('首轮独立意见',second.args[1])
        self.assertEqual(self.load()['review'],'第二次复核结论')

    def test_prefix(self):
        for marker in (PAIR, PAIR.rstrip(), PAIR.replace(' ','\xa0'), DEEP.replace(' ','\xa0')):
            self.edit(marker+QUESTION)
            self.assertEqual(app.current()[1],QUESTION)
        for text in (QUESTION, ' '+PAIR+QUESTION, '引用'+PAIR+QUESTION, PAIR+DEEP+QUESTION,
                     PAIR+'[Image #3]', '【双人协作】 '+QUESTION, PAIR.replace(app.COMMAND,'另一个命令')+QUESTION):
            self.edit(text)
            self.assertRaises(app.Refuse, self.start)
        self.engine.assert_not_called()
        self.assertFalse(self.runs.exists())

    def test_hidden_queued_and_other_scopes(self):
        for idx, mark in enumerate(('hidden=1','root=0','subagent_row=1','signed_out=1')):
            self.message('idx'+str(idx), 10+idx, DEEP+'ignore')
            self.sql('UPDATE journal_items SET '+mark+' WHERE item_id=?','idx'+str(idx))
        self.message('del', 19, 'deleted')
        self.sql("INSERT INTO journal_item_tombstones VALUES (?,'ep','del')", SID)
        self.message('rm', 20, 'removed')
        self.sql("UPDATE journal_items SET turn_id='removed-turn' WHERE item_id='rm'")
        self.sql("INSERT INTO journal_removed_turns VALUES (?,'ep','removed-turn')", SID)
        self.message('unrelated', 21, 'other session', sid=SID[::-1])
        self.message('queued', 22, 'not delivered', delivered=False)
        self.message('old', 23, 'old epoch', epoch='old')
        self.assertEqual(app.current()[1],QUESTION)
        self.sql("UPDATE journal_items SET context_clear=1 WHERE item_id='queued'")
        self.assertRaises(app.Refuse, self.start)
        self.engine.assert_not_called()

    def test_eligible_steer_and_queued_same_turn(self):
        self.sql("UPDATE journal_items SET opener_item_id=NULL WHERE kind='turn'")
        self.assertRaises(app.Refuse, self.start)
        self.sql("UPDATE journal_items SET turn_id='turn-real' WHERE item_id='u1'")
        self.assertEqual(app.current()[1], QUESTION)
        self.message('steer',9,PAIR+'新需求',steer='turn1')
        self.assertEqual(app.current()[1], '新需求')
        self.message('plain',10,'普通追问',steer='turn1')
        self.assertRaises(app.Refuse, self.start)
        self.engine.assert_not_called()

    def test_cross_turn_and_tamper(self):
        self.start()
        key = self.load()['id']
        self.assertRaises(app.Refuse, self.check, '0'*24)
        self.assertRaises(app.Refuse, self.check, '../../something')
        self.edit(PAIR+QUESTION+'编辑')
        self.assertRaises(app.Refuse, self.check, key)
        self.edit(PAIR+QUESTION)
        self.sql("""UPDATE agent_session_records SET record_json='{"provider":"antigravity"}'""")
        self.assertRaises(app.Refuse, self.check, key)
        self.sql("""UPDATE agent_session_records SET record_json='{"provider":"codex"}'""")
        self.sql("UPDATE journal_items SET lifecycle_state='completed' WHERE kind='turn'")
        self.assertRaises(app.Refuse, self.check, key)
        self.sql("UPDATE journal_items SET lifecycle_state='running' WHERE kind='turn'")
        self.message('steer', 8, PAIR+'另一个需求',steer='turn1')
        self.assertRaises(app.Refuse, self.check, key)
        self.engine.assert_not_called()

    def test_decline_unknown_provider_and_missing_env(self):
        with patch.dict(os.environ, {'ORCA_AGENT_SESSION_ID': ''}):
            self.assertRaises(app.Refuse, self.start)
        self.sql("""UPDATE agent_session_records SET record_json='{"provider":"gemini"}'""")
        self.assertRaises(app.Refuse, self.start)
        self.engine.assert_not_called()

    def test_sensitive_inputs(self):
        self.start()
        key = self.load()['id']
        for bad in (SID, 'token=zz', 'password: test', '密钥是abc', '密码：abc',
                     'Authorization: Bearer 123456', 'sk-'+'a'*36, 'ghp_'+'f'*24,
                     'https://user:pw@example.org', '-----BEGIN OPENSSH PRIVATE KEY-----',
                     'data:image/png;base64,abc', 'x'*13000, '', '[Conversation context carried over'):
            with self.subTest(bad=bad[:12]):
                self.assertRaises(app.Refuse, self.check, key, bad)
        self.assertEqual(self.load()['state'],'waiting')
        self.engine.assert_not_called()

    def test_sensitive_request_never_sent(self):
        self.edit(DEEP+'秘密 password=secret')
        self.assertRaises(app.Refuse, self.start)
        self.assertEqual(self.load()['state'],'error')
        self.assertNotIn('password', str(self.load()))
        self.engine.assert_not_called()

    def test_dirty_response(self):
        self.start()
        key = self.load()['id']
        self.engine.return_value = 'token=SECRET'
        self.assertRaises(app.Refuse, self.check, key)
        self.assertEqual(self.load()['state'],'error')
        self.assertNotIn('SECRET',str(self.load()))

    def test_echo_and_exception(self):
        self.edit(DEEP+QUESTION)
        self.engine.side_effect = [QUESTION+' 引用 '+SID, app.ReviewError('调用超时')]
        self.start()
        key = self.load()['id']
        self.assertRaises(app.Refuse, self.check, key)
        self.assertRaises(app.Refuse, self.check, key)
        self.assertEqual(self.engine.call_count, 2)
        self.assertEqual(self.load()['error'],'调用超时')

    def test_late_discard(self):
        self.edit(DEEP+QUESTION)
        def change(*args, **kwargs):
            self.assertEqual(self.load()['state'],'analyzing')
            self.message('steer', 8, '停止',steer='turn1')
            return '过期内容'
        self.engine.side_effect = change
        self.assertRaises(app.Refuse, self.start)
        rec = self.load()
        self.assertEqual((rec['state'],rec['analysis']), ('error',''))
        self.engine.assert_called_once()

    def test_reject_unsafe_cache(self):
        if os.name == 'nt':
            import _winapi
            _winapi.CreateJunction(str(self.base), str(self.runs))
        else:
            self.runs.symlink_to(self.base)
        self.assertRaises(OSError, self.start)
        self.engine.assert_not_called()
        self.assertEqual(list(self.base.glob('*.json')), [])

    def stamp(self, message, observed, started):
        user = json.loads(self.payload(message))
        user['observedAt'] = observed
        self.sql("UPDATE journal_items SET payload_json=? WHERE item_id='u1'", json.dumps(user))
        turn = {'body': {'startedAt': started}}
        self.sql("UPDATE journal_items SET payload_json=? WHERE item_id='turn1'", json.dumps(turn))

    def test_times_and_rowids(self):
        self.stamp(PAIR+QUESTION, 1700000984686, 1700000984728)
        with patch.object(app.time, 'time', side_effect=[1700000985.1, 1700000985.2]):
            self.start()
        first = self.load()
        self.assertEqual(first['times'], dict(sent=1700000984.686, started=1700000985.1, waiting=1700000985.2))
        for field, item in [('userRow','u1'), ('turnRow','turn1')]:
            row, ordinal = self.con.execute("SELECT rowid, ordinal FROM journal_items WHERE item_id=?", (item,)).fetchone()
            self.assertEqual(first[field],row)
            self.assertNotEqual(first[field],ordinal)
        self.stamp(PAIR+QUESTION, 1700000984687, 1700000984729)
        self.start()
        self.assertEqual(first, self.load())
        with patch.object(app.time, 'time', side_effect=[1700000999.7, 1700000999.8, 1700001000.9]):
            self.check(first['id'])
        last = self.load()
        self.assertEqual(last['times'], dict(first['times'], checking=1700000999.8, done=1700001000.9))
        self.assertEqual(last['updated'], last['times']['done'])
        self.assertEqual(last['binding'], first['binding'])
        self.assertEqual(self.engine.call_args.args[1], app.build_prompt(QUESTION, PROOF))
        self.check(first['id'])
        self.assertEqual(self.load(), last)
        self.engine.assert_called_once()

    def test_deep_time_fallback(self):
        self.stamp(DEEP+QUESTION, None, 1700000984728)
        with patch.object(app.time, 'time', side_effect=[1700000990, 1700000991, 1700000992]):
            self.start()
        rec = self.load()
        self.assertEqual(rec['times'], dict(sent=1700000984.728, started=1700000990.0,
                                           analyzing=1700000991.0, waiting=1700000992.0))
        self.assertTrue(all(type(v) is float for v in rec['times'].values()))
        self.assertEqual(self.engine.call_args.args[1],app.build_prompt(QUESTION, ''))
        self.engine.side_effect = app.ReviewError('未完成核对。')
        with patch.object(app.time, 'time', side_effect=[1700001020, 1700001021, 1700001022]):
            self.assertRaises(app.Refuse, self.check, rec['id'])
        failed = self.load()
        self.assertEqual(failed['times'], dict(rec['times'], checking=1700001021.0, error=1700001022.0))
        self.assertRaises(app.Refuse, self.start)
        self.assertEqual(self.load(),failed)

    def test_legacy_waiting_and_done(self):
        self.stamp(PAIR+QUESTION, 1700000984686, None)
        self.start()
        path = next(self.runs.glob('*.json'))
        def legacy():
            data = self.load()
            for field in ('userRow','turnRow','times'):
                data.pop(field)
            path.write_text(json.dumps(data))
            return data
        old = legacy()
        self.start()
        self.assertEqual(self.load(), old)
        self.check(old['id'])
        rec = self.load()
        self.assertEqual(set(rec['times']), {'sent','checking','done'})
        self.assertEqual(rec['times']['sent'],1700000984.686)
        self.assertIsInstance(rec['turnRow'],int)
        previous = legacy()
        self.check(old['id'])
        self.assertEqual(self.load(),previous)
        self.engine.assert_called_once()

    def test_missing_timing_and_rowids(self):
        self.stamp(PAIR+QUESTION, 'not numeric', None)
        self.con.executescript("""
        ALTER TABLE journal_items RENAME TO old_items;
        """ + DDL[DDL.index("CREATE TABLE journal_items"):DDL.index("CREATE TABLE journal_delivered")]
            .replace("turn_item_id);", "turn_item_id, PRIMARY KEY(session_id, epoch, item_id)) WITHOUT ROWID;")
            + "INSERT INTO journal_items SELECT * FROM old_items;")
        self.start()
        rec = self.load()
        self.assertEqual(set(rec['times']), {'started','waiting'})
        self.assertNotIn('turnRow',rec)
        self.assertNotIn('userRow',rec)
        with app.locked():
            app.write(rec,'waiting')
        self.assertEqual(self.load()['times']['waiting'],rec['times']['waiting'])
        self.engine.assert_not_called()

    def test_abandoned_check_never_retried(self):
        self.start()
        item = self.load()
        with app.locked(), patch.object(app.time, 'time', return_value=1):
            app.write(item, 'checking')
        self.assertRaises(app.Refuse, self.check, item['id'])
        self.assertEqual(self.load()['state'],'error')
        self.engine.assert_not_called()

    def test_simultaneous_review(self):
        self.start()
        key = self.load()['id']
        begun, release = threading.Event(), threading.Event()
        def wait(*args, **kwargs):
            begun.set()
            if not release.wait(5):
                raise AssertionError('timeout')
            return 'done'
        self.engine.side_effect = wait
        worker = threading.Thread(target=self.check, args=(key,))
        worker.start()
        try:
            self.assertTrue(begun.wait(3))
            self.assertEqual(self.load()['state'],'checking')
            self.assertRaises(app.Refuse, self.check, key)
        finally:
            release.set()
            worker.join(5)
        self.assertEqual(self.load()['state'],'done')
        self.engine.assert_called_once()


if __name__ == '__main__':
    unittest.main(verbosity=2)
