# How games run in NivoVK

Reports from people who play Windows games with [NivoVK](https://github.com/nivogli/nivovk) on their Macs.
The list is at https://nivogli.github.io/nivovk-compat/.

**To add a report**, choose **Rate…** next to a game in NivoVK. It opens a filled-in form here; check it and submit it. Your GitHub name and the report are public. To correct a report, edit your issue. To remove it, close it as "not planned".

Every change to an issue rebuilds the list (`build.py`, run by `.github/workflows/publish.yml`). One person counts once per game and chip, with the newest report. A game's rating is the middle one of its reports.

**For maintainers:** closing an issue as "not planned", or giving it the label `hidden`, takes it out of the list.

`known.json` holds the games NivoVK's maintainers tested, with the settings to use. NivoVK shows them as "Tested by NivoVK" and offers the settings. An entry needs a test with exactly those settings: a cold start, ten minutes of play with one load, and a normal quit. Raise `rev` when the advice changes. Entries state only what the maintainers' own test showed. A mistake in the file stops the build, and the old list stays up.

```json
{"known": [
  {"name": "Example Quest", "ids": ["steam:123456"], "rev": 1, "verdict": "good",
   "set": {"gfx_backend": "auto", "ray_tracing": false, "args": ["-vulkan"]},
   "tested": {"nivovk": "0.5.0", "chip": "M5 Pro", "macos": "27.2", "date": "2026-12-22"}, "source": "own"}
]}
```

`build.py` lists what `set` may hold (`SET`). Optional: `note`, `min_nivovk`, and `macos` (major versions, such as `[27]`).

This folder is kept in NivoVK's repo under `compat/` and is the whole content of `nivogli/nivovk-compat`, whose Pages source is "GitHub Actions".
