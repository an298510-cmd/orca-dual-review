"""Synthetic journal only. Run with python -IB -X utf8 tests/test_progress.py."""
import io
import json
import os
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'src'))
import progress
import review

NOW = 1704067200  # January 1, 2024 08:00 in Beijing
SID = '12345678-1234-1234-1234-1234567890ab'
SCHEMA = """
CREATE TABLE journal_chat_state(session_id,epoch,derived_turn_item_id);
CREATE TABLE journal_items(session_id,epoch,item_id,ordinal,payload_json,kind,message_role,
 hidden DEFAULT 0,root DEFAULT 1,subagent_row DEFAULT 0,signed_out DEFAULT 0,context_clear DEFAULT 0,
 turn_id,lifecycle_state,opener_item_id,turn_item_id,turn_completed_at,unverified_end DEFAULT 0,
 assistant_prose DEFAULT 0);
CREATE TABLE journal_delivered_prompts(session_id,epoch,item_id);
CREATE TABLE journal_item_tombstones(session_id,epoch,item_id);
CREATE TABLE journal_removed_turns(session_id,epoch,turn_id);
"""


def message(text, seconds, **fields):
    blocks = [{'type': 'text', 'text': text}, {'type': 'tool-result', 'text': '工具私密数据'},
              {'type': 'image-ref', 'path': '私密附件'}]
    return json.dumps(dict(body=dict(blocks=blocks, **fields), observedAt=seconds * 1000))


class Progress(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name)
        paths = patch.multiple(review, RUNS=root / '合成 records', DB=root / 'journal 测试 #1.sqlite')
        paths.start()
        self.addCleanup(paths.stop)
        review.RUNS.mkdir()
        self.db = sqlite3.connect(review.DB, isolation_level=None)
        self.addCleanup(self.db.close)
        self.db.executescript(SCHEMA)
        self.sql("INSERT INTO journal_chat_state VALUES (?,'e','t')", SID)
        self.sql("INSERT INTO journal_delivered_prompts VALUES (?,'e','u')", SID)
        self.sql("""INSERT INTO journal_items(session_id,epoch,item_id,ordinal,kind,message_role)
                    VALUES (?,'e','u',1,'message','user')""", SID)
        self.sql("""INSERT INTO journal_items(session_id,epoch,item_id,ordinal,kind,turn_id,
                    opener_item_id,lifecycle_state,payload_json,turn_completed_at)
                    VALUES (?,'e','t',2,'turn','turn','u','completed',?,?)""",
                 SID, '{"body":{"outcome":"success"}}', (NOW - 1) * 1000)
        self.answer('最终建议')
        self.configure()

    def sql(self, command, *args):
        return self.db.execute(command, args)

    def answer(self, text, seconds=NOW - 2, **fields):
        self.sql("""INSERT INTO journal_items(session_id,epoch,item_id,ordinal,kind,message_role,
                    assistant_prose,turn_item_id,payload_json) VALUES
                    (?,'e','a',3,'message','assistant',1,'t',?)""", SID, message(text, seconds, **fields))

    def configure(self, mode='pair', lead='codex'):
        marker = next(k for k, v in review.MARKS.items() if v == mode)
        question = marker.replace(' ', '\xa0') + ' 示例问题 [Image #1]'
        self.sql("UPDATE journal_items SET payload_json=? WHERE item_id='u'", message(question, NOW - 60))
        provider = 'codex' if lead == 'codex' else 'antigravity'
        self.run = dict(id=review.digest(SID, 'e', 'u')[:24], mode=mode,
                        lead=lead, reviewer=review.PROVIDERS[provider][1], state='done',
                        userRow=1, turnRow=2, updated=NOW - 4,
                        binding=review.digest(SID, 'e', 'u', 't', provider, question),
                        times=dict(sent=NOW - 60, waiting=NOW - 40, checking=NOW - 15, done=NOW - 4),
                        review='复核意见')
        if mode == 'deep':
            self.run['analysis'] = '独立意见'
            self.run['times']['analyzing'] = NOW - 58
        if mode == 'cross':
            self.run['cross'] = {k: '结果 ' + k for k in review._CROSS_NAMES}
            self.run['times'].update(drafting=NOW - 52, crosschecking=NOW - 24)
            for key in self.run['cross']:
                self.run['times'][key+'Start'] = NOW - (52 if key.endswith('Draft') else 24)
                self.run['times'][key+'End'] = NOW - (25 if key.endswith('Draft') else 5)
        self.path = review.RUNS / (self.run['id'] + '.json')

    def record(self, expected='ready'):
        self.path.write_text(json.dumps(self.run, ensure_ascii=False), encoding='utf8')
        data = progress.snapshot(now=NOW)
        self.assertEqual(data['status'], expected)
        self.assertEqual(progress.snapshot(False, NOW), {'status': expected, 'runs': []})
        self.assertEqual(len(data['runs']), 1)
        return data['runs'][0]

    def test_complete_pair(self):
        before = review.DB.read_bytes()
        row = self.record()
        self.assertEqual(row['state'], '已完成')
        self.assertEqual(row['time'], '01/01 07:59')
        self.assertEqual(row['duration'], '59 秒')
        self.assertFalse(row['active'] or row['failed'])
        self.assertEqual([n['row'] for n in row['nodes']], [0, 1, 2, 3])
        self.assertEqual(row['nodes'][0]['text'], '示例问题')
        self.assertEqual(row['nodes'][-1]['text'], '最终建议')
        self.assertEqual(row['nodes'][-1]['duration'], '3 秒')
        for private in (SID, 'binding', 'userRow', '核对材料正文', '工具私密数据', '私密附件'):
            self.assertNotIn(private, str(row))
        self.assertEqual(review.DB.read_bytes(), before)

    def test_deep_and_running(self):
        self.configure('deep', 'agy')
        self.assertEqual([n['actor'] for n in self.record()['nodes']],
                         ['user', 'codex', 'agy', 'codex', 'agy'])
        self.sql("UPDATE journal_items SET lifecycle_state='running' WHERE item_id='t'")
        self.assertEqual(self.record('synth-agy')['state'], '整理回复中')
        self.run.update(state='checking', review='')
        self.assertEqual(self.record('checking-codex')['nodes'][3]['state'], 'running')
        self.run.update(state='waiting')
        self.run['times'].pop('checking')
        self.assertEqual(self.record('waiting-agy')['nodes'][2]['state'], 'running')
        self.run.update(state='analyzing', analysis='')
        self.run['times'].pop('waiting')
        self.assertEqual(self.record('analyzing-codex')['nodes'][1]['state'], 'running')

    def test_cross_columns_partial_and_cancelled_peer(self):
        self.configure('cross', 'agy')
        row = self.record()
        self.assertEqual([n['row'] for n in row['nodes']], [0, 1, 1, 2, 2, 3])
        self.assertEqual([n['actor'] for n in row['nodes']], ['user', 'codex', 'agy', 'codex', 'agy', 'agy'])
        self.assertEqual(row['nodes'][3]['duration'], '19 秒')
        self.run['cross'].pop('agyReview')
        self.assertEqual(self.record('error')['state'], '未完成')
        self.sql("UPDATE journal_items SET lifecycle_state='running' WHERE item_id='t'")
        self.run.update(state='crosschecking')
        self.assertEqual(self.record('crosschecking-agy')['nodes'][4]['state'], 'running')
        self.run['cross'].pop('codexReview')
        self.assertTrue(self.record('crosschecking-both')['active'])
        self.run['cross'].pop('codexDraft')
        self.assertTrue(self.record('error')['failed'])
        self.run.update(state='drafting')
        self.assertEqual(self.record('drafting-codex')['nodes'][1]['state'], 'running')
        self.run['cross'].clear()
        self.run.update(state='error', failedStep='agyDraft', error='调用已停止')
        row = self.record('error')
        self.assertNotIn('示例问题', str(row))
        self.assertEqual(row['nodes'][1]['state'], 'failed')
        self.assertIn('另一方', row['nodes'][1]['text'])

    def test_binding_and_erasure(self):
        self.run['binding'] = 'mismatch'
        self.assertNotIn('最终建议', str(self.record()))
        self.configure()
        for statement in (
                "UPDATE journal_items SET item_id='reused' WHERE item_id='t'",
                "UPDATE journal_items SET turn_completed_at=NULL WHERE item_id='t'",
                "UPDATE journal_items SET payload_json='{}' WHERE item_id='u'",
                "UPDATE journal_items SET hidden=1 WHERE item_id='a'",
                "UPDATE journal_items SET root=0 WHERE item_id='a'",
                "UPDATE journal_items SET subagent_row=1 WHERE item_id='a'",
                "UPDATE journal_items SET signed_out=1 WHERE item_id='a'",
                "UPDATE journal_items SET context_clear=1 WHERE item_id='t'",
                "UPDATE journal_chat_state SET epoch='new'",
                "DELETE FROM journal_delivered_prompts",
                "INSERT INTO journal_item_tombstones SELECT session_id,epoch,item_id FROM journal_items",
                "INSERT INTO journal_removed_turns SELECT session_id,epoch,turn_id FROM journal_items"):
            with self.subTest(statement=statement):
                self.sql('BEGIN')
                self.sql(statement)
                self.sql('COMMIT')
                row = self.record()
                self.assertNotEqual(row['state'], '已完成')
                self.assertNotIn('最终建议', str(row))
                self.sql("UPDATE journal_items SET item_id='t',turn_completed_at=?,context_clear=0 WHERE kind='turn'",
                         (NOW - 1) * 1000)
                self.sql("UPDATE journal_items SET hidden=0,root=1,subagent_row=0,signed_out=0 WHERE item_id='a'")
                self.sql("UPDATE journal_chat_state SET epoch='e'")
                self.sql("DELETE FROM journal_delivered_prompts")
                self.sql("INSERT INTO journal_delivered_prompts VALUES (?,'e','u')", SID)
                self.sql("DELETE FROM journal_item_tombstones")
                self.sql("DELETE FROM journal_removed_turns")
                self.configure()

    def test_absent_early_late_or_commentary_answer(self):
        for raw in (message('提前说明', NOW - 12), message('结束后', NOW), message('  ', NOW - 2),
                    message('过程说明', NOW - 2, phase='commentary'), '{}'):
            self.sql("UPDATE journal_items SET payload_json=? WHERE item_id='a'", raw)
            self.assertEqual(self.record()['state'], '已复核')
        self.sql("DELETE FROM journal_items WHERE item_id='a'")
        self.assertEqual(self.record()['state'], '已复核')
        self.run.update(review='  ')
        self.assertTrue(self.record('error')['failed'])

    def test_unverified_failure_cancellation(self):
        self.sql("UPDATE journal_items SET unverified_end=1 WHERE item_id='t'")
        self.assertEqual(self.record('error')['state'], '待核实')
        self.sql("""UPDATE journal_items SET unverified_end=0,payload_json='{"body":{"outcome":"failure"}}'
                    WHERE item_id='t'""")
        self.assertEqual(self.record('error')['state'], '主办失败')
        self.sql("UPDATE journal_items SET lifecycle_state='interrupted' WHERE item_id='t'")
        self.assertEqual(self.record('error')['state'], '已中断')

    def test_missing_db_and_legacy(self):
        missing = review.DB.parent / 'missing.db'
        with patch.object(review, 'DB', missing):
            self.run.pop('times')
            self.assertEqual(self.record()['duration'], '旧记录')
            self.run.update(state='checking', updated=NOW - 200)
            self.assertEqual(self.record('error')['state'], '已超时')
            self.assertFalse(missing.exists())

    def test_sensitive_previews(self):
        self.run['review'] = '密码：测试值'
        self.sql("UPDATE journal_items SET payload_json=? WHERE item_id='a'",
                 message('password=mock-only', NOW - 2))
        row = self.record()
        for secret in ('测试值', 'mock-only'):
            self.assertNotIn(secret, str(row))
        self.assertIn('已隐藏预览', row['nodes'][-1]['text'])

    def test_bad_files_and_history_limit(self):
        for data in ('not json', '{}' * 150000, '{"id":"wrong"}',
                     json.dumps(dict(self.run, updated=float('nan'))), json.dumps(dict(self.run, times=None))):
            self.path.write_text(data, encoding='utf8')
            self.assertEqual(progress.snapshot(now=NOW)['runs'], [])
        for i in range(20):
            name = f'{i:024x}'
            path = review.RUNS / (name + '.json')
            record = dict(self.run, id=name, updated=NOW + i, times={'sent': NOW + i})
            path.write_text(json.dumps(record), encoding='utf8')
            os.utime(path, (NOW + i + 100, NOW + i + 100))
        rows = progress.snapshot(now=NOW)['runs']
        self.assertEqual(len(rows), 15)
        self.assertEqual([r['id'] for r in rows], [f'{i:024x}' for i in reversed(range(5, 20))])

    def test_reading_allows_atomic_replace(self):
        self.record()
        new = self.path.with_suffix('.tmp')
        new.write_text(json.dumps(dict(self.run, review='替换结果')), encoding='utf8')
        decode = json.loads

        def replace_while_decoding(raw):
            # An open destination may block os.replace on Windows. Replace
            # at the first instruction after the read, before parsing starts.
            os.replace(new, self.path)
            return decode(raw)

        with patch.object(progress.json, 'loads', side_effect=replace_while_decoding):
            self.assertEqual(progress.load(self.path)['review'], '复核意见')
        self.assertIn('替换结果', str(progress.snapshot(now=NOW)))

    def test_newer_user_message_in_same_turn(self):
        self.sql("""INSERT INTO journal_items(session_id,epoch,item_id,ordinal,kind,message_role,
                    turn_item_id,payload_json) VALUES (?,'e','later',4,'message','user','t',?)""",
                 SID, message('插话', NOW - 3))
        self.sql("INSERT INTO journal_delivered_prompts VALUES (?,'e','later')", SID)
        self.assertEqual(self.record()['state'], '已复核')

    def test_status_prefers_active_over_newer_completed_run(self):
        self.record()
        older = '5' * 24
        run = dict(self.run, id=older, state='waiting', times={'sent': NOW - 100}, review='')
        (review.RUNS / (older + '.json')).write_text(json.dumps(run), encoding='utf8')
        data = progress.snapshot(now=NOW)
        self.assertEqual(data['status'], 'waiting-codex')
        self.assertEqual([r['active'] for r in data['runs']], [False, True])
        self.assertEqual(progress.snapshot(False, NOW)['status'], data['status'])

    def test_skip_hardlinked_record(self):
        self.record()
        try:
            os.link(self.path, review.RUNS / 'other.json')
        except OSError:
            self.skipTest('Temporary filesystem does not support hard links')
        self.assertEqual(progress.snapshot(now=NOW), {'status': 'ready', 'runs': []})

    def test_line_protocol(self):
        self.record()
        with patch.object(sys, 'stdin', io.StringIO('\ufeffpoll\r\nstatus\npoll\n')), \
             patch.object(sys, 'stdout', io.StringIO()) as out:
            progress.main()
        first, second, last = map(json.loads, out.getvalue().splitlines())
        self.assertEqual(first, last)
        self.assertEqual(second, {'status': 'ready', 'runs': []})


if __name__ == '__main__':
    unittest.main()
