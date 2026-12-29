"""Run offline. No client command or live settings are used."""
from pathlib import Path
import json
import sys
import tempfile
import unittest
from unittest.mock import patch
ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT/'src'))
import model_settings as m
import engines


class SettingsTest(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        path = Path(root.name)
        swap = patch.multiple(m, SETTINGS=path/'settings.json', CATALOG=path/'catalog.json')
        swap.start()
        self.addCleanup(swap.stop)
        self.catalog = dict(version=1,
            codex=[dict(id="test-astra",label="Test Astra",efforts=["", *m.LEVELS])],
            agy=[dict(id="test-neon",label="Test Neon",efforts=["low","medium","high","xhigh"]),
                 dict(id="test-carbon",label="Test Carbon",efforts=["medium","high"]),
                 dict(id="fixed",label="Fixed",efforts=[""])])
        fake = patch.multiple(engines, _find_cli=lambda p: Path("/fake")/p, _SANDBOX=Path(sys.executable))
        fake.start()
        self.addCleanup(fake.stop)
        m._write(m.CATALOG, self.catalog)

    def current_chat(self):
        return dict(provider="codex", model=self.catalog["codex"][0]["id"], effort="low", serviceTier="priority")

    def test_absent_and_reset_follow_current_chat(self):
        for _ in range(2):
            with self.assertRaisesRegex(m.SettingsError, "当前 Orca 会话"):
                m.freeze(m.PROVIDERS)
            for p, snapshot in m.freeze(m.PROVIDERS, self.current_chat()).items():
                self.assertEqual(snapshot["model"], self.catalog[p][0]["id"])
                self.assertEqual(snapshot["effort"], "low")
                self.assertEqual(snapshot.get("fast"),True if p=="codex" else None)
            m.save(m.defaults())
            self.assertEqual(m.SETTINGS.stat().st_mode & 0o777, 0o600)

    def test_each_supported_variant_roundtrips_and_constructs_args(self):
        n = 0
        for p in m.PROVIDERS:
            for row in self.catalog[p]:
                for effort in row['efforts']:
                    n += 1
                    prefs = m.defaults()
                    prefs[p] = dict(model=row['id'], effort=effort)
                    with self.subTest(p=p, item=prefs[p]), tempfile.TemporaryDirectory() as work:
                        m.save(prefs)
                        frozen = m.freeze([p])[p]
                        args, _ = engines._prepare(p,'offline',Path(work),160,selection=frozen)
                        slug = row['id']
                        if p=='agy' and effort:
                            slug+='-'+effort
                        self.assertEqual(args[args.index('--model')+1],slug)
                        if p=='codex':
                            self.assertEqual(args.count("--service-tier"),1)
                            self.assertEqual(args[args.index("--service-tier")+1],"fast")
                        else:
                            self.assertNotIn("--service-tier",args)
                        if p=='codex' and effort:
                            self.assertEqual(args[args.index('--effort')+1],effort)
                        else:
                            self.assertNotIn('--effort',args)
        print(n,'supported model/effort combinations')

    def test_filter_and_group(self):
        raw = "fixed\tFixed\n" + "".join("test-"+e+"\tTest ("+e+")\n" for e in ("high","low","medium"))
        rows = m.agy_rows(raw)
        self.assertEqual(len(rows),2)
        self.assertEqual(rows[1]['efforts'],['low','medium','high'])
        self.assertEqual(m.agy_rows('--bad\tName\nfoo-low\tFoo (High)'), [])
        item = dict(slug='test-astra',display_name='Astra',visibility='list',
                    supported_reasoning_levels=[{'effort':'ultra'},{'effort':'persistent'}])
        self.assertEqual(m.codex_rows(json.dumps(dict(models=[item,dict(item,visibility="hide")]))),
                         [dict(id=item['slug'],label='Astra',efforts=['','ultra'])])

    def test_reject_unlisted_invalid_and_preserve_previous(self):
        prefs = m.defaults()
        m.save(prefs)
        for model, effort in [('test-carbon','xhigh'),('test-neon',''),('','low'),
                              ('--dangerous','high'),('bad/id','medium'),('missing','low')]:
            with self.assertRaises(m.SettingsError):
                m.save(dict(prefs,agy=dict(model=model,effort=effort)))
            self.assertEqual(json.loads(m.SETTINGS.read_text()),prefs)
        m.SETTINGS.write_text('[]')
        with self.assertRaises(m.SettingsError):
            m.freeze(['codex'])

    def test_unavailable_choice_blocks_only_the_affected_provider(self):
        m.SETTINGS.write_text(json.dumps(dict(m.defaults(),agy=dict(model='removed',effort="low"))))
        snapshot=m.freeze(['codex'],self.current_chat())['codex']
        self.assertEqual(snapshot['args'][-2:],['--service-tier','fast'])
        with self.assertRaises(m.SettingsError):
            m.freeze(['agy'])

    def test_legacy_preferences_fast_and_opt_out(self):
        prefs = dict(version=1, codex=dict(model="test-astra",effort="ultra"),
                     agy=dict(model="test-neon", effort="high"))
        m.SETTINGS.write_text(json.dumps(prefs))
        old = m.freeze(m.PROVIDERS)
        self.assertTrue(old["codex"]["fast"])
        flags=["--model","test-astra","--effort","ultra"]
        self.assertEqual(old["codex"]["args"],flags+["--service-tier","fast"])
        prefs["codex"]["fast"]=False
        m.save(prefs)
        normal = m.freeze(m.PROVIDERS)
        self.assertFalse(normal["codex"]["fast"])
        self.assertEqual(normal["codex"]["args"],flags)
        self.assertEqual(old["agy"],normal["agy"])
        self.assertEqual(m.cli_args("codex",old["codex"]),flags+["--service-tier","fast"])
        # A saved v1.2.5 round has no fast field and must not be upgraded retroactively.
        legacy=dict(model="test-astra",effort="ultra",args=flags)
        self.assertEqual(m.cli_args("codex",legacy),flags)
        self.assertEqual(json.loads(m.SETTINGS.read_text()),prefs)

    def test_invalid_flags_rejected_before_execution(self):
        for invalid in ("false", 0, 1, None, "fast", ["--service-tier"]):
            prefs=m.defaults()
            prefs["codex"]["fast"]=invalid
            with self.assertRaises(m.SettingsError): m.save(prefs)
        bad=m.defaults()
        bad["agy"]["fast"]=True
        with self.assertRaises(m.SettingsError): m.save(bad)
        snapshot=m.freeze(["codex"],self.current_chat())["codex"]
        with self.assertRaises(m.SettingsError):
            m.cli_args("codex",dict(snapshot,fast=False))
        self.assertFalse(m.SETTINGS.exists())

    def test_tier_catalog_and_unavailable_fast(self):
        row = dict(slug="test-model",display_name="A",visibility="list",service_tiers=[])
        rows=m.codex_rows(json.dumps(dict(models=[row, dict(row,slug='b',additional_speed_tiers=['fast']),
                                                    dict(row,slug='c',service_tiers=[{'id':'priority'}])])))
        self.assertEqual([r["supportsFast"] for r in rows],[False, True, True])
        m._write(m.CATALOG,dict(self.catalog,codex=rows))
        prefs=m.defaults()
        prefs["codex"]["model"]="test-model"
        with self.assertRaisesRegex(m.SettingsError,"普通速度"):m.save(prefs)
        prefs["codex"]["fast"]=False
        m.save(prefs)
        self.assertNotIn("--service-tier",m.freeze(["codex"])["codex"]["args"])

    def test_fresh_install_and_missing_cli(self):
        m.CATALOG.unlink()
        m.save(m.defaults())
        with self.assertRaisesRegex(m.SettingsError, "刷新列表"):
            m.freeze(["codex"], self.current_chat())
        with patch.object(engines,"_find_cli",side_effect=engines.ReviewError("missing")), \
             patch.object(m.subprocess,"check_output") as launch:
            self.assertEqual(m.refresh(),["Codex","反重力"])
            launch.assert_not_called()
        self.assertFalse(m.CATALOG.exists())

    def test_refresh_without_network(self):
        def fake(p):
            if p=='agy':
                raise OSError()
            return self.catalog['codex'][:1]
        with patch.object(m,'fetch',side_effect=fake):
            self.assertEqual(m.refresh(),['反重力'])
        now=json.loads(m.CATALOG.read_text())
        self.assertEqual(now['agy'],self.catalog['agy'])
        self.assertEqual(len(now['codex']),1)
        with patch.object(m,'fetch',side_effect=OSError()):
            self.assertEqual(m.refresh(),['Codex','反重力'])
        self.assertEqual(json.loads(m.CATALOG.read_text()),now)

if __name__ == '__main__':
    unittest.main()
