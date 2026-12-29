"""Offline model routing checks. All turns, responses and journals are synthetic."""
from pathlib import Path
import json
import sys
import tempfile
import unittest
from unittest.mock import patch

QA = Path(__file__).resolve().parent
sys.path[:0] = [str(QA), str(QA.parent / 'src')]
import engines
import model_settings
import test_review as suite

app = suite.app
real_freeze = model_settings.freeze
CROSS = next(k for k,v in app.MARKS.items() if v == 'cross') + ' '
CODEX = dict(model='test-astra', label='Test Astra', effort='ultra', fast=True,
             args=['--model', 'test-astra', '--effort', 'ultra', '--service-tier','fast'])
AGY = dict(model='test-neon', label='Test Neon', effort='medium',
           args=['--model', 'test-neon-medium'])
BOTH = {'codex': CODEX, 'agy': AGY}


class FakeClients:
    def setUp(self):
        super().setUp()
        fake = patch.multiple(engines, _find_cli=lambda p: Path("/fake")/p, _SANDBOX=Path(sys.executable))
        fake.start()
        self.addCleanup(fake.stop)


@unittest.skipIf(sys.platform == "win32", "macOS model preferences")
class Routing(FakeClients, suite.Bridge):
    def choose(self, **selections):
        self.freeze.side_effect = lambda providers: {p: selections[p] for p in providers}

    def test_absent_chat_does_not_fall_back_to_cli(self):
        self.sql("""UPDATE agent_session_records SET record_json='{"provider":"antigravity"}'""")
        self.freeze.side_effect = real_freeze
        with patch.multiple(model_settings, SETTINGS=self.base / 'prefs.json', CATALOG=self.base / 'catalog.json'):
            with self.assertRaisesRegex(app.Refuse, "当前 Orca 会话"):
                self.start()
            self.engine.assert_not_called()

    def test_session_switch_and_legacy_preferences(self):
        catalog = dict(version=1,
            codex=[dict(id="c",label="C",efforts=["","low","max"])],
            agy=[dict(id="a",label="A",efforts=["low","high"]),
                 dict(id="b",label="B",efforts=["low","medium","high","xhigh"])])
        record = dict(provider="codex",options=dict(model="c",effort="max"),
                      providerSwitchDivider=dict(fromAgent="antigravity",toAgent="codex",
                                                 fromModel="b-low",ignored="DO_NOT_COPY"))
        prefs = dict(version=1,codex=dict(model="",effort=""),agy=dict(model="@agy",effort=""))
        with patch.multiple(model_settings, SETTINGS=self.base/"prefs", CATALOG=self.base/"catalog"):
            model_settings._write(model_settings.CATALOG,catalog)
            model_settings._write(model_settings.SETTINGS,prefs)
            chat = model_settings.chat_options(record)
            self.assertNotIn("DO_NOT_COPY",json.dumps(chat))
            pinned=real_freeze(("codex","agy"),chat)
            self.assertEqual(pinned["agy"]["args"],["--model","b-xhigh"])
            self.assertEqual(pinned["codex"]["args"],["--model","c","--effort","max"])
            model_settings.save(prefs)
            self.assertEqual(json.loads(model_settings.SETTINGS.read_text()),model_settings.defaults())
            for switch in (None, {}, dict(fromAgent="codex",toAgent="codex",fromModel="b"),
                           dict(fromAgent="antigravity",toAgent="unrelated",fromModel="b")):
                current = model_settings.chat_options(dict(record,providerSwitchDivider=switch))
                self.assertEqual(real_freeze(("agy",),current)["agy"]["args"],["--model","a-high"])
            with self.assertRaises(model_settings.SettingsError):
                model_settings.save(dict(prefs,codex=dict(model="@agy",effort="")))

    def test_follow_source_chat_and_pin_across_review(self):
        self.freeze.side_effect = real_freeze
        record = dict(provider='codex',options=dict(model='test-astra',effort='max',
                      serviceTier='priority',ignored='NEVER_COPY_THIS'),
                      providerSwitchDivider=dict(fromAgent='antigravity',toAgent='codex',fromModel='test-neon'))
        self.sql("UPDATE agent_session_records SET record_json=?",json.dumps(record))
        self.edit(CROSS + suite.QUESTION)
        catalog = dict(version=1,
            codex=[dict(id="test-astra",label="Test Astra",efforts=["","low","max","ultra"])],
            agy=[dict(id="test-neon",label="Test Neon",efforts=["low","medium","high","xhigh"])])
        def respond(provider, prompt, **kwargs):
            self.freeze.side_effect = AssertionError("re-read mid-round")
            return ("复核" if "匿名方案" in prompt else "独立方案") + ("甲" if provider=="codex" else "乙")
        self.engine.side_effect=respond
        with patch.multiple(model_settings,SETTINGS=self.base/"prefs",CATALOG=self.base/"catalog"):
            model_settings._write(model_settings.CATALOG,catalog)
            self.start()
            rec = self.load()
            self.assertEqual(rec["state"],"done")
            self.assertNotIn("NEVER_COPY_THIS",json.dumps(rec))
            self.assertNotIn("chat",rec)
            self.assertEqual(rec["models"]["codex"]["args"],["--model","test-astra","--effort","max","--service-tier","fast"])
            self.assertEqual(rec["models"]["agy"]["args"],["--model","test-neon-xhigh"])
            self.assertEqual(self.engine.call_count,4)
            for call in self.engine.call_args_list:
                provider=call.args[0]
                self.assertEqual(call.kwargs["selection"],rec["models"][provider])
                self.assertEqual(call.kwargs["timeout"],480)
            current=model_settings.chat_options(record)
            current.update(effort="low",serviceTier="default")
            changed=real_freeze(("codex","agy"),current)
            self.assertEqual(changed["codex"]["args"],["--model","test-astra","--effort","low"])
            self.assertEqual(changed["agy"]["args"],["--model","test-neon-low"])
            self.assertEqual(rec["models"]["codex"]["effort"],"max")

    def test_follow_other_direction_fixed_model_and_manual_precedence(self):
        catalog = dict(version=1,
            codex=[dict(id="test-astra",label="Test Astra",efforts=["","low","medium","high","xhigh","max"])],
            agy=[dict(id="test-neon",label="Test Neon",efforts=["low","medium","high","xhigh"])])
        with patch.multiple(model_settings,SETTINGS=self.base/"prefs",CATALOG=self.base/"catalog"):
            model_settings._write(model_settings.CATALOG,catalog)
            current=model_settings.chat_options({"provider":"antigravity","options":{"model":"test-neon-medium"},
                        "providerSwitchDivider":{"fromAgent":"codex","toAgent":"antigravity","fromModel":"test-astra"}})
            # The variant suffix is the effective effort when there is no separate field.
            other=real_freeze(("agy","codex"),current)
            self.assertEqual(other["agy"]["args"],["--model","test-neon-medium"])
            self.assertEqual(other["codex"]["args"],["--model","test-astra","--effort","medium"])
            prefs=model_settings.defaults()
            prefs["codex"]["fast"]=False
            prefs["agy"]=dict(model="test-neon",effort="high")
            model_settings.save(prefs)
            chosen=real_freeze(("agy","codex"),dict(provider="codex",model="test-astra",effort="max",serviceTier="priority"))
            self.assertEqual(chosen["agy"]["args"],["--model","test-neon-high"])
            self.assertNotIn("--service-tier",chosen["codex"]["args"])
            with self.assertRaises(model_settings.SettingsError):
                real_freeze(("codex",),dict(provider="codex",model="--not-an-id",effort="max"))

    def test_pair_keeps_initial_choice(self):
        self.choose(agy=AGY)
        self.start()
        rec = self.load()
        self.assertEqual(rec['models'], dict(agy=AGY))
        self.assertEqual(rec['stepTimeout'], 160)
        self.freeze.side_effect = AssertionError('must not re-read on resume')
        self.check(rec['id'])
        self.assertEqual(self.engine.call_args.kwargs, dict(timeout=160, selection=AGY))
        self.assertEqual(self.load()['models'], rec['models'])
        self.freeze.assert_called_once_with(('agy',))

    def test_real_save_to_launch_contract_and_reload_during_cross(self):
        """Run the whole bridge up to Popen, with no external process or user files."""
        self.edit(CROSS + suite.QUESTION)
        self.freeze.side_effect = real_freeze
        prefs, catalog = model_settings.defaults(), dict(version=1)
        for p, choice in BOTH.items():
            prefs[p] = dict(model=choice['model'], effort=choice['effort'])
            catalog[p] = [dict(id=choice['model'], label=choice['label'], efforts=[choice['effort']])]

        def fake_exchange(proc, provider, body, *args):
            if '匿名方案' not in body.decode():
                # Simulate changing preferences and refreshing the catalog
                # between draft and review. Neither should re-route this run.
                if provider == 'codex':
                    other = model_settings.defaults()
                    other['codex']['fast'] = False
                    model_settings.save(other)
                    model_settings.CATALOG.write_text('{}')
                return '独立方案' + ('甲' if provider == 'codex' else '乙')
            return '已完成互审'

        with patch.multiple(model_settings, SETTINGS=self.base / 'prefs.json', CATALOG=self.base / 'catalog.json'), \
             patch.object(app, 'run_review', engines.run_review), \
             patch.object(engines.subprocess, 'Popen') as launch, \
             patch.object(engines, '_stop'), patch.object(engines, '_exchange', side_effect=fake_exchange):
            model_settings.CATALOG.write_text(json.dumps(catalog))
            model_settings.save(prefs)
            self.start()
        self.assertEqual(self.load()['state'], 'done')
        self.assertEqual(launch.call_count, 4)
        for p, expected in BOTH.items():
            programs = [c.args[0] for c in launch.call_args_list if
                        str(engines._find_cli(p)) in c.args[0]]
            self.assertEqual(len(programs), 2)
            for cmd in programs:
                idx = cmd.index('--model')
                self.assertEqual(cmd[idx:idx+len(expected['args'])], expected['args'])

    def test_deep_keeps_model_and_effort(self):
        self.sql("""UPDATE agent_session_records SET record_json='{"provider":"antigravity"}'""")
        self.edit(suite.DEEP + suite.QUESTION)
        self.choose(codex=CODEX)
        self.start()
        rec = self.load()
        self.assertEqual(rec['stepTimeout'], 480)
        self.freeze.side_effect = AssertionError('must not re-read after analysis')
        self.check(rec['id'])
        self.freeze.assert_called_once_with(('codex',))
        self.assertEqual(self.engine.call_count, 2)
        for call in self.engine.call_args_list:
            self.assertEqual(call.args[0], 'codex')
            self.assertNotIn(CODEX['model'], call.args[1])
            self.assertEqual(call.kwargs, dict(timeout=480, selection=CODEX))

    def test_cross_pins_both_and_uses_per_provider_timeout(self):
        self.edit(CROSS + suite.QUESTION)
        self.choose(**BOTH)

        def respond(provider, prompt, **kwargs):
            self.freeze.side_effect = AssertionError('must not re-read after draft')
            answer = '核对完成' if '匿名方案' in prompt else '独立方案'
            return answer + ('甲' if provider == 'codex' else '乙')

        self.engine.side_effect = respond
        self.start()
        rec = self.load()
        self.freeze.assert_called_once_with(('codex', 'agy'))
        self.assertEqual(rec['stepTimeout'], 480)
        self.assertEqual(rec['state'], 'done')
        self.assertEqual(rec['models'], BOTH)
        calls = self.engine.call_args_list
        self.assertEqual(sorted(call.args[0] for call in calls), ['agy', 'agy', 'codex', 'codex'])
        for call in calls:
            provider, prompt = call.args
            for choice in BOTH.values():
                self.assertNotIn(choice['model'], prompt)
                self.assertNotIn(choice['label'], prompt)
            self.assertEqual(call.kwargs['selection'], BOTH[provider])
            self.assertEqual(call.kwargs['timeout'], 480 if provider == 'codex' else 160)
            self.assertIn('cancel_event', call.kwargs)

    def test_bad_settings_declined_before_either_draft(self):
        self.edit(CROSS + suite.QUESTION)
        self.freeze.side_effect = app.model_settings.SettingsError('请重新选择推理强度。')
        self.assertRaisesRegex(app.Refuse, '推理强度', self.start)
        self.engine.assert_not_called()
        self.assertEqual(self.load()['state'], 'error')

    def test_legacy_without_snapshot_keeps_cli_defaults(self):
        self.start()
        rec = self.load()
        del rec['models'], rec['stepTimeout']
        next(self.runs.glob('*.json')).write_text(json.dumps(rec))
        self.freeze.side_effect = AssertionError('legacy turns predate model settings')
        self.check(rec['id'])
        self.assertEqual(self.engine.call_args.kwargs, {'timeout': 160})

    def test_corrupt_snapshot_never_uses_defaults(self):
        self.choose(agy=AGY)
        self.start()
        rec = self.load()
        rec['models'] = {}
        next(self.runs.glob('*.json')).write_text(json.dumps(rec))
        self.assertRaises(app.Refuse, self.check, rec['id'])
        self.engine.assert_not_called()

    def test_long_step_not_prematurely_abandoned(self):
        self.choose(agy=dict(AGY, effort='high', args=['--model','test-neon-high']))
        self.start()
        rec = self.load()
        self.assertEqual(rec['stepTimeout'], 480)
        with app.locked(), patch.object(app.time, 'time', return_value=100):
            app.write(rec, 'checking')
        with patch.object(app.time, 'time', return_value=420):
            self.assertRaisesRegex(app.Refuse, '进行中', self.start)
        self.assertEqual(self.load()['state'], 'checking')
        with patch.object(app.time, 'time', return_value=680):
            self.assertRaisesRegex(app.Refuse, '中断', self.start)
        self.assertEqual(self.load()['state'], 'error')
        self.engine.assert_not_called()


@unittest.skipIf(sys.platform == "win32", "macOS model preferences")
class EnginePins(FakeClients, unittest.TestCase):
    def test_pinned_arguments_are_separate_from_material(self):
        for provider, selection in BOTH.items():
            with self.subTest(provider=provider), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                cmd, data = engines._prepare(provider, '假设输入 A', root, 480, selection=selection)
                idx = cmd.index('--model')
                self.assertEqual(cmd[idx:idx+len(selection['args'])], selection['args'])
                self.assertEqual(cmd.count('--model'), 1)
                self.assertNotIn('假设输入 A', ' '.join(cmd))
                self.assertNotIn(selection['model'], data.decode())
                if provider == 'codex':
                    self.assertIn('--ignore-user-config', cmd)
                    self.assertEqual(cmd[-2:], ['--json', '-'])
                else:
                    self.assertEqual(cmd[cmd.index('--print-timeout') + 1], '480s')
                    self.assertIn('--sandbox', cmd)

    def test_invalid_stored_flags_blocked_before_launch(self):
        for provider, choice in BOTH.items():
            with self.subTest(provider=provider), patch.object(engines.subprocess, 'Popen') as launch:
                bad = dict(choice, args=choice['args'] + ['--dangerously-skip-permissions'])
                with self.assertRaises(engines.ReviewError):
                    engines.run_review(provider, '离线验证', selection=bad)
                launch.assert_not_called()

    def test_speed_error_is_safe_and_actionable(self):
        reply=engines._Reply('codex')
        reply.accept(b'{"type":"turn.failed","error":{"message":"service_tier unavailable test-secret"}}')
        with self.assertRaisesRegex(engines.ReviewError, '普通速度') as ctx:
            reply.finish(1,b"")
        self.assertNotIn('test-secret',str(ctx.exception))
        self.assertIn('普通速度',app.cross_error(app.ReviewError(str(ctx.exception))))

    def test_invalid_model_message_does_not_echo_input(self):
        err = engines._error(b'unknown model: private-value')
        self.assertIn('模型', err)
        self.assertNotIn('private-value', err)


if __name__ == '__main__':
    unittest.main(verbosity=2)
