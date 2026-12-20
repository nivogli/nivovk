# Copyright 2026 Sercan Firat, Nivogli. Apache-2.0.    python3 -m unittest discover compat/tests
import os, sys, unittest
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


if __name__ == "__main__":
    unittest.main()
