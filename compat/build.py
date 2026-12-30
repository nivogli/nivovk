#!/usr/bin/env python3
# Copyright 2026 Sercan Firat, Nivogli. Apache-2.0.
"""Makes the list of how games run (games.json for NivoVK, index.html for people) from this repo's issues.

    build.py <issues.jsonl> <out-dir>      one GitHub issue per line, as the API gives them

known.json next to this file has the games NivoVK's maintainers tested, with the settings to use. It goes into games.json
as "known". A mistake in it stops the build, so the old list stays up.

Left out: issues that don't follow the form, and those closed as "not planned" or with the label "hidden".
One person counts once per game and chip, with the newest report."""
import html, json, os, re, sys, unicodedata
from datetime import date, datetime, timezone

RATINGS = [("good", "Runs well"), ("ok", "Playable with problems"), ("bad", "Starts but not playable"), ("none", "Doesn't start")]
TEXT = dict(RATINGS)
CODE = {t.lower(): c for c, t in RATINGS}
ORDER = [c for c, _ in RATINGS]
LABELS = {"Game": "game", "Game ID": "id", "Rating": "rating", "Chip": "chip", "Memory": "memory", "macOS": "macos",
          "NivoVK": "nivovk", "Wine": "wine", "Settings": "settings", "FPS": "fps", "Notes": "notes"}


KNOWN = os.path.join(os.path.dirname(os.path.abspath(__file__)), "known.json")
# What an entry may set: options that people can see and change on the game's page. NivoVK checks the same (nivoKnownOptions).
ON = {True: "on", False: "off"}
SET = {"retina": ("Full Retina resolution", ON), "dlss_hook": ("Upscaler hook (DLSS / XeSS)", ON), "mako_fg": ("MAKO frame generation", ON), "ray_tracing": ("Ray tracing", ON),
       "gfx_backend": ("Graphics", {"auto": "Vulkan / DX 11 & 12", "d3dmetal": "D3DMetal 4 (DX12)", "wined3d": "Legacy (WineD3D)", "mach9_kk": "Fallback (Stock Vulkan)"}),
       "shader_compiler": ("Shader compiler", {"air": "Fast (AIR)", "msl": "Standard (MSL)"}),
       "cpu_emu": ("Processor translation", {"crossarch": "CrossArch", "fex": "FEX"}),
       "mem_guard": ("Memory Guard", {"auto": "Auto", "off": "Off", "6gb": "6 GB", "8gb": "8 GB", "10gb": "10 GB", "12gb": "12 GB", "16gb": "16 GB"}),
       "spatial_upscale": ("Spatial scaling", {"off": "Off", "metalfx": "MetalFX Spatial", "cas": "Sharp (CAS)"})}
ID = r"(steam|epic|gog|bnet):[A-Za-z0-9_.-]{1,64}"


def key(name):
    """The same game from different stores: letters and digits only. NivoVK does the same (nivoCompatKey)."""
    return "".join(c for c in unicodedata.normalize("NFKD", name).lower() if c.isalnum())


def parse(issue):
    labels = {(l.get("name") if isinstance(l, dict) else l) for l in issue.get("labels") or []}
    if issue.get("pull_request") or issue.get("state_reason") == "not_planned" or "hidden" in labels:
        return None
    f, cur = {}, None
    for line in (issue.get("body") or "").replace("\r", "").split("\n"):
        if line.startswith("### ") and line[4:].strip() in LABELS and LABELS[line[4:].strip()] not in f:
            cur = LABELS[line[4:].strip()]
            f[cur] = ""
        elif cur:
            f[cur] += line + "\n"
    f = {k: " ".join(v.split())[:200 if k == "settings" else 120] for k, v in f.items() if k != "notes"}
    f = {k: "" if v == "_No response_" else v for k, v in f.items()}
    rating = CODE.get(f.get("rating", "").replace("\u2019", "'").lower().rstrip("."))
    chip = re.search(r"\bM(\d{1,2})(?: (Pro|Max|Ultra))?\b", f.get("chip", ""), re.I)
    if not rating or not chip or not key(f.get("game", "")):
        return None
    ident = f.get("id", "")
    return {"name": f["game"], "key": key(f["game"]), "id": ident if re.fullmatch(ID, ident) else "",
            "rating": rating, "family": "M" + chip[1], "chip": "M" + chip[1] + (" " + chip[2].title() if chip[2] else ""),
            "memory": f.get("memory", ""), "macos": f.get("macos", ""), "nivovk": f.get("nivovk", ""), "settings": f.get("settings", ""),
            "fps": f.get("fps", ""), "user": (issue.get("user") or {}).get("id"), "date": (issue.get("created_at") or "")[:10],
            "number": int(issue["number"]), "url": f"https://github.com/nivogli/nivovk-compat/issues/{int(issue['number'])}"}


def verdict(reports):
    """The middle rating; between two, the worse one."""
    r = sorted(ORDER.index(x["rating"]) for x in reports)
    return ORDER[r[len(r) // 2]]


def collect(issues):
    newest = {}
    for r in sorted(filter(None, map(parse, issues)), key=lambda r: r["number"]):
        newest[(r["user"], r["id"] or r["key"], r["chip"])] = r
    games, by_id, by_key = [], {}, {}
    for r in sorted(newest.values(), key=lambda r: r["number"]):
        g = by_id.get(r["id"]) if r["id"] else None
        g = g or by_key.get(r["key"])
        if not g:
            g = {"name": r["name"], "key": r["key"], "ids": [], "reports": []}
            games.append(g)
            by_key[r["key"]] = g
        if r["id"] and r["id"] not in by_id:
            by_id[r["id"]] = g
            g["ids"].append(r["id"])
        g["reports"].append(r)
    return sorted(games, key=lambda g: g["key"])


def known_error(k):
    """What is wrong with an entry of known.json, or None."""
    if not isinstance(k, dict):
        return "is not an object"
    extra = set(k) - {"name", "ids", "rev", "verdict", "set", "note", "tested", "min_nivovk", "macos", "source"}
    if extra:
        return f"has unknown fields: {', '.join(sorted(extra))}"
    if not isinstance(k.get("name"), str) or not key(k["name"]) or len(k["name"]) > 100:
        return "needs a name"
    if not isinstance(k.get("ids"), list) or not all(isinstance(i, str) and re.fullmatch(ID, i) for i in k["ids"]):
        return "needs ids, such as steam:123456"
    if type(k.get("rev")) is not int or k["rev"] < 1:
        return "needs a rev of 1 or more"
    if k.get("verdict") not in ORDER:
        return f"needs a verdict: {', '.join(ORDER)}"
    note = k.get("note", "")
    if not isinstance(note, str) or len(note) > 200 or "://" in note or "\n" in note:
        return "has a note that is not one line of up to 200 characters without links"
    if k["verdict"] != "good" and not note:
        return "needs a note that names the problem"
    t = k.get("tested")
    if not isinstance(t, dict) or set(t) != {"nivovk", "chip", "macos", "date"} or not all(isinstance(v, str) for v in t.values()):
        return "needs tested: nivovk, chip, macos and date"
    if not re.fullmatch(r"\d+(\.\d+)+", t["nivovk"]) or not re.fullmatch(r"M\d{1,2}( (Pro|Max|Ultra))?", t["chip"]) or not re.fullmatch(r"\d+(\.\d+)*", t["macos"]):
        return "has a wrong version or chip under tested"
    try:
        if not re.fullmatch(r"\d{4}-\d\d-\d\d", t["date"]) or date.fromisoformat(t["date"]) > datetime.now(timezone.utc).date():
            return "has a test date in the future or not as YYYY-MM-DD"
    except ValueError:
        return "has a test date that doesn't exist"
    if "min_nivovk" in k and not (isinstance(k["min_nivovk"], str) and re.fullmatch(r"\d+(\.\d+)+", k["min_nivovk"])):
        return "has a wrong min_nivovk"
    if "macos" in k and not (isinstance(k["macos"], list) and k["macos"] and all(type(v) is int for v in k["macos"])):
        return "needs macos as a list of major versions, such as [27]"
    if k.get("source") != "own" and not re.fullmatch(r"https://github\.com/nivogli/nivovk-compat/issues/\d+", str(k.get("source"))):
        return "needs a source: own, or the address of the report that was reproduced"
    if "set" in k:
        if not isinstance(k["set"], dict) or not k["set"]:
            return "has an empty set"
        for o, v in k["set"].items():
            if o == "args":
                if not isinstance(v, list) or not 1 <= len(v) <= 4 or not all(isinstance(a, str) and re.fullmatch(r"[-+][A-Za-z0-9_.=:-]{1,64}", a) for a in v):
                    return "has launch arguments that are not allowed"
            elif o not in SET or not any(type(v) is type(a) and v == a for a in SET[o][1]):
                return f"sets {o} to something NivoVK doesn't offer"
        for o in ("ray_tracing", "shader_compiler"):
            if o in k["set"] and k["set"].get("gfx_backend", "auto") != "auto":
                return f"sets {o}, which only works with gfx_backend auto"
        if "mem_guard" in k["set"]:
            if k["set"].get("gfx_backend", "auto") == "mach9_kk":
                return "sets mem_guard, which is disabled with gfx_backend mach9_kk"
            if not k.get("min_nivovk"):
                return "sets mem_guard without min_nivovk"
    return None


def load_known(path=KNOWN):
    with open(path, encoding="utf-8") as f:
        known = json.load(f)["known"]
    seen = set()
    for n, k in enumerate(known, 1):
        name = k.get("name") if isinstance(k, dict) else None
        err = known_error(k)
        for i in [] if err else [*dict.fromkeys(k["ids"]), key(name)]:
            err = err or (f"is there twice ({i})" if i in seen else None)
            seen.add(i)
        if err:
            raise ValueError(f"known.json: entry {n} ({name}) {err}")
    return [{**{f: v for f, v in k.items() if f != "source"}, "key": key(k["name"])} for k in known]


def settings_text(s):
    out = [f"{t}: {v[s[o]]}" for o, (t, v) in SET.items() if o in s]
    return ", ".join(out + (["Launch arguments: " + " ".join(s["args"])] if "args" in s else []))


def data(games, known=()):
    out = []
    for g in games:
        chips = {}
        for r in g["reports"]:
            chips.setdefault(r["family"], []).append(r)
        out.append({"name": g["name"], "key": g["key"], "ids": g["ids"], "reports": len(g["reports"]), "verdict": verdict(g["reports"]),
                    "chips": {c: {"reports": len(r), "verdict": verdict(r)} for c, r in sorted(chips.items())}})
    return {"version": 1, "updated": datetime.now(timezone.utc).strftime("%Y-%m-%d"), "games": out, "known": list(known)}


def page(games, known=()):
    e = html.escape
    rows, shown, left = [], [], list(known)
    for g in games:
        k = next((k for k in left if set(k["ids"]) & set(g["ids"])), None) or next((k for k in left if k["key"] == g["key"]), None)
        if k:
            left.remove(k)
        shown.append((g, k))
    shown += [({"name": k["name"], "key": k["key"], "reports": []}, k) for k in left]
    for g, k in sorted(shown, key=lambda x: x[0]["key"]):
        v = verdict(g["reports"]) if g["reports"] else k["verdict"]
        own = ""
        if k:
            t = k["tested"]
            own = (f'<p>Tested by NivoVK: <span class="{k["verdict"]}">{TEXT[k["verdict"]]}</span>'
                   + (f'<br>Settings: {e(settings_text(k["set"]))}' if "set" in k else "") + (f'<br>{e(k["note"])}' if k.get("note") else "")
                   + f'<br><small>NivoVK {e(t["nivovk"])}, {e(t["chip"])}, macOS {e(t["macos"])}, {e(t["date"])}</small></p>')
        rep = "".join(
            f'<tr><td class="{r["rating"]}">{TEXT[r["rating"]]}</td><td>{e(r["chip"])}{", " + e(r["memory"]) if r["memory"] else ""}</td>'
            f'<td>{e(r["fps"])}</td><td>{e(r["settings"])}</td><td>{e(r["nivovk"])} / macOS {e(r["macos"])}</td>'
            f'<td><a href="{e(r["url"])}">{e(r["date"])}</a></td></tr>' for r in reversed(g["reports"]))
        n = len(g["reports"])
        count = f'{n} rating{"" if n == 1 else "s"}{", tested by NivoVK" if k else ""}' if n else "Tested by NivoVK"
        table = f"<table><tr><th>Rating<th>Mac<th>FPS<th>Settings<th>NivoVK<th>Report</tr>{rep}</table>" if n else ""
        rows.append(f'<details id="{e(g["key"])}"><summary><b>{e(g["name"])}</b> <span class="{v}">{TEXT[v]}</span> <small>{count}</small></summary>'
                    f'<div>{own}{table}</div></details>')
    return f"""<!DOCTYPE html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'">
<title>Games in NivoVK</title>
<style>
:root {{ color-scheme: light dark; --line: #8884; }}
body {{ font: 15px/1.5 -apple-system, system-ui, sans-serif; max-width: 960px; margin: 0 auto; padding: 24px 16px; }}
input {{ font: inherit; width: 100%; box-sizing: border-box; padding: 8px 12px; border: 1px solid var(--line); border-radius: 8px; margin: 8px 0 16px; }}
details {{ border-top: 1px solid var(--line); padding: 10px 0; }} summary {{ cursor: pointer; }} small {{ opacity: .7; }}
details div {{ overflow-x: auto; }} table {{ border-collapse: collapse; font-size: 13px; margin: 10px 0; }} th, td {{ text-align: left; padding: 4px 14px 4px 0; vertical-align: top; }}
.good {{ color: light-dark(#17702f, #5fd47c); }} .ok {{ color: light-dark(#8a5a00, #f0b54a); }} .bad, .none {{ color: light-dark(#b3261e, #ff8a80); }}
</style>
<h1>Games in NivoVK</h1>
<p>How Windows games run on Apple Silicon Macs, reported by the people who play them. Supports Steam, plus early support for Epic Games, GOG Galaxy, Battle.net, and standalone Windows games. To add yours, choose <b>Rate…</b> next to a game in <a href="https://github.com/nivogli/nivovk">NivoVK</a> (via GitHub or email — no GitHub account required).</p>
<details id="features"><summary><b>Feature Compatibility Matrix</b> <small>Which features work with Vulkan, DX12, DX11 &amp; DLSS (NivoVK 0.5.0)</small></summary><div><table>
<tr><th>Feature<th>Vulkan (Vulkan / DX 11 &amp; 12)<th>DX12 (Vulkan / DX 11 &amp; 12)<th>DX12 (D3DMetal 4)<th>DX11 (DXMT / D3DMetal 4)<th>Legacy (WineD3D) / Fallback (Stock Vulkan)<th>DLSS Requirement<th>Add-on</tr>
<tr><td>Open NivoANE v1.0<td>Yes<td>Yes<td>Yes<td>Yes<td>No<td>Not needed<td>Built-in</tr>
<tr><td>MAKO FG (2× / 4×)<td>Yes<td>Yes<td>Yes<td>Yes<td>No<td>Not needed<td>MAKO FG + toggle ON</tr>
<tr><td>Real FPS Cap<td>Yes<td>Yes<td>Yes<td>Yes<td>No<td>Not needed<td>Built-in</tr>
<tr><td>Fast (AIR) Shaders<td>Yes (default)<td>Yes (default)<td>No (Vulkan only)<td>No (Vulkan only)<td>No<td>Not needed<td>Built-in</tr>
<tr><td>MetalFX Upscaling<td>Yes<td>Yes<td>Yes<td>No<td>No<td>DLSS upscaling + in-game DLSS ON<td>Built-in</tr>
<tr><td>FSR 4 (5.1.3, 4 models)<td>Yes<td>Yes<td>Yes<td>No<td>No<td>DLSS upscaling + in-game DLSS ON<td>FSR 4</tr>
<tr><td>MetalFX 2× (Frame Interp)<td>Yes<td>Yes<td>No (use NivoFG / MAKO)<td>No<td>No<td>DLSS upscaling + in-game DLSS ON<td>Built-in</tr>
<tr><td>NivoFG 2×<td>Yes<td>Yes<td>Yes (Launcher MAKO toggle ON)<td>No<td>No<td>DLSS upscaling + in-game DLSS ON<td>Built-in (GPTK 4 for D3DMetal)</tr>
</table><p><small>Defaults: <b>CrossArch</b> CPU translation (when GPTK 4 is installed, else FEX) and <b>Fast (AIR)</b> Vulkan shader compiler. Store apps (Steam, Epic, GOG, Battle.net) stay lightweight; launch games from NivoVK's sidebar for per-game graphics and Retina settings.</small></p></div></details>
<input id="q" type="search" placeholder="Search games" aria-label="Search games">
{"".join(rows) or "<p>No ratings yet.</p>"}
<script>
const all = [...document.querySelectorAll("details:not(#features)")];
q.oninput = () => all.forEach(d => d.hidden = !d.querySelector("b").textContent.toLowerCase().includes(q.value.toLowerCase().trim()));
const open = () => {{ const d = document.getElementById(decodeURIComponent(location.hash.slice(1))); if (d) {{ d.open = true; d.scrollIntoView(); }} }};
onhashchange = open; open();
</script></html>
"""


def main(src, out):
    with open(src, encoding="utf-8") as f:
        games = collect([json.loads(l) for l in f if l.strip()])
    known = load_known()
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, "games.json"), "w", encoding="utf-8") as f:
        json.dump(data(games, known), f, ensure_ascii=False, separators=(",", ":"))
    with open(os.path.join(out, "index.html"), "w", encoding="utf-8") as f:
        f.write(page(games, known))
    print(f"{len(games)} games, {sum(len(g['reports']) for g in games)} reports, {len(known)} tested")


if __name__ == "__main__":
    main(*sys.argv[1:3])
