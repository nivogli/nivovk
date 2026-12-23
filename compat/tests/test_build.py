# Copyright 2026 Sercan Firat, Nivogli. Apache-2.0.    python3 -m unittest discover compat/tests
import json, os, sys, tempfile, unittest
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import build


def issue(n, game="Über Quest", rating="Runs well", chip="Apple M5 Pro", ident="steam:1", user=None, **kw):
    body = f"### Game\n\n{game}\n\n### Game ID\n\n{ident or '_No response_'}\n\n### Rating\n\n{rating}\n\n### Chip\n\n{chip}\n\n### FPS\n\n_No response_\n\n### Notes\n\n{kw.pop('notes', 'x')}\n"
    return {"number": n, "body": body, "user": {"id": user or n}, "created_at": "2026-12-20T10:00:00Z", "labels": [], **kw}


class Test(unittest.TestCase):
    def test_groups_and_counts(self):
        g = build.data(build.collect([issue(1), issue(2, ident="epic:abc", game="UBER quest!", rating="doesn’t start", chip="M3"), issue(3, ident=""), issue(4, game="Other", ident="steam:2"), issue(5, game="Hearthstone", ident="bnet:hs_beta")]))["games"]
        self.assertEqual([(x["name"], x["reports"], x["ids"]) for x in g], [("Hearthstone", 1, ["bnet:hs_beta"]), ("Other", 1, ["steam:2"]), ("Über Quest", 3, ["steam:1", "epic:abc"])])
        self.assertEqual(g[2]["verdict"], "good")
        self.assertEqual(g[2]["chips"], {"M3": {"reports": 1, "verdict": "none"}, "M5": {"reports": 2, "verdict": "good"}})

    def test_one_person_counts_once_with_the_newest(self):
        g = build.collect([issue(5, user=9, rating="Doesn't start"), issue(1, user=9)])
        self.assertEqual([r["number"] for r in g[0]["reports"]], [5])
        self.assertEqual(len(build.collect([issue(1, user=9), issue(2, user=9, chip="M4")])[0]["reports"]), 2)

    def test_middle_rating_is_the_worse_of_two(self):
        self.assertEqual(build.verdict([{"rating": "good"}, {"rating": "ok"}]), "ok")

    def test_left_out(self):
        self.assertEqual(build.collect([issue(1, rating="great"), issue(2, chip="Intel"), issue(3, state_reason="not_planned"), issue(4, labels=[{"name": "hidden"}]),
                                        issue(5, pull_request={}) | {"pull_request": {"url": "x"}}, issue(6, game="!!"), {"number": 7, "body": None}]), [])

    def test_a_heading_in_the_notes_changes_nothing(self):
        g = build.collect([issue(1, notes="### Rating\n\nDoesn't start")])
        self.assertEqual(g[0]["reports"][0]["rating"], "good")

    def test_page_shows_what_people_wrote_as_text(self):
        p = build.page(build.collect([issue(1, game='<script>alert(1)</script>"x', ident='steam:1"><b>')]))
        self.assertNotIn("<script>alert", p)
        self.assertNotIn('"><b>', p)

    def test_long_settings_are_kept(self):
        i = issue(1)
        i["body"] += "### Settings\n\n" + "x" * 180 + "\n"
        self.assertEqual(len(build.collect([i])[0]["reports"][0]["settings"]), 180)


def entry(**kw):
    e = {"name": "Über Quest", "ids": ["steam:1"], "rev": 1, "verdict": "good", "set": {"gfx_backend": "auto", "ray_tracing": False, "args": ["-dx12"]},
         "tested": {"nivovk": "0.5.0", "chip": "M5 Pro", "macos": "27.2", "date": "2026-12-20"}, "source": "own"} | kw
    return {k: v for k, v in e.items() if v is not None}


class Known(unittest.TestCase):
    def load(self, *entries):
        with tempfile.NamedTemporaryFile("w", suffix=".json", encoding="utf-8") as f:
            json.dump({"known": entries}, f)
            f.flush()
            return build.load_known(f.name)

    def test_the_file_in_the_repo(self):
        build.load_known()

    def test_published_with_key_and_without_source(self):
        k = build.data([], self.load(entry()))["known"][0]
        self.assertEqual((k["key"], k["set"]["ray_tracing"], "source" in k), (build.key("Über Quest"), False, False))
        self.assertEqual(build.data([], [k])["version"], 1)   # NivoVK 0.5.0 reads version 1 only

    def test_mistakes_stop_the_build(self):
        t = entry()["tested"]
        for bad in (dict(name="!!"), dict(ids=["1"]), dict(ids=None), dict(rev=0), dict(rev=True), dict(rev=None), dict(verdict="great"), dict(verdict="ok"),
                    dict(note="x" * 201), dict(note="see https://x.y"), dict(tested=None), dict(tested=t | {"date": "2999-01-01"}), dict(tested=t | {"date": "2026-02-30"}),
                    dict(tested=t | {"chip": "Intel"}), dict(min_nivovk="new"), dict(macos=27), dict(macos=[]), dict(source=None), dict(source="https://example.com/1"),
                    dict(set={}), dict(set={"env": "X=1"}), dict(set={"gfx_backend": "dxvk"}), dict(set={"ray_tracing": 0}), dict(set={"ray_tracing": "off"}), dict(set={"ray_tracing": False, "gfx_backend": "d3dmetal"}),
                    dict(set={"args": []}), dict(set={"args": ["-a b"]}), dict(set={"args": ["dx12"]}), dict(set={"args": ['-x"']}), dict(set={"args": ["-a"] * 5}), dict(typo=1)):
            with self.subTest(bad), self.assertRaisesRegex(ValueError, "entry 1"):
                self.load(entry(**bad))
        for twice in (entry(name="Other"), entry(ids=["gog:2"])):
            with self.assertRaisesRegex(ValueError, "twice"):
                self.load(entry(), twice)

    def test_page(self):
        k = self.load(entry(verdict="ok", note='<b>"Slow"</b> menus'), entry(name="Alone", ids=[]))
        p = build.page(build.collect([issue(1, game="Uber Quest II")]), k)
        self.assertEqual(p.count("<details id="), 3)   # the feature table and two games
        self.assertIn("1 rating, tested by NivoVK", p)
        self.assertIn("Ray tracing: off, Graphics: Vulkan / DX 11 &amp; 12, Launch arguments: -dx12", p)
        self.assertNotIn('<b>"Slow"', p)


if __name__ == "__main__":
    unittest.main()
