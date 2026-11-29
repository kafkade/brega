"""Generate the brega brand assets and the preview page.

Run from the repository root (see brand/brand-guidelines.md, "Regenerating"):

    python3 -m venv /tmp/brega-brand
    /tmp/brega-brand/bin/pip install -r brand/requirements.txt
    /tmp/brega-brand/bin/python brand/build.py

Writes SVGs to brand/assets/ and brand/social/, and brand/preview.html.
"""
import math
import pathlib

from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer

ROOT = pathlib.Path(__file__).parent
OUT = ROOT / "assets"
OUT.mkdir(exist_ok=True)
SOCIAL = ROOT / "social"
SOCIAL.mkdir(exist_ok=True)

C = {
    "paper": "#FFFCF0", "paper2": "#F2F0E5", "hair": "#DAD8CE", "ink": "#1C1B1A",
    "ink2": "#282726", "muted": "#6F6E69", "yellow": "#D0A215", "yellowDeep": "#AD8301",
    "ember": "#AF3029", "emberDark": "#D14D41", "night": "#100F0F", "night2": "#1C1B1A",
    "teal": "#24837B", "blue": "#205EA6",
}


def squircle(size=1024, n=5.0, steps=240):
    r = size / 2
    pts = []
    for i in range(steps):
        t = 2 * math.pi * i / steps
        c, s = math.cos(t), math.sin(t)
        x = r + r * math.copysign(abs(c) ** (2 / n), c)
        y = r + r * math.copysign(abs(s) ** (2 / n), s)
        pts.append(f"{x:.1f},{y:.1f}")
    return "M" + " L".join(pts) + " Z"


TILE = squircle()
SHIFT = -10  # optical centring of dot + arrow


def glyph(arrow, dot, arrow_opacity=1.0, shadow=False):
    f = ' filter="url(#lift)"' if shadow else ""
    return (
        f'<g transform="translate({SHIFT} 0)"{f}>'
        f'<circle cx="300" cy="512" r="104" fill="{dot}"/>'
        f'<path d="M516 512H800M650 362L800 512L650 662" fill="none" stroke="{arrow}" '
        f'stroke-width="96" stroke-linecap="round" stroke-linejoin="round" opacity="{arrow_opacity}"/>'
        "</g>"
    )


DEFS_DIM = (
    '<defs><linearGradient id="g" x1="0" y1="0" x2="0" y2="1">'
    '<stop offset="0" stop-color="#E0B42C"/><stop offset="1" stop-color="#C49512"/></linearGradient>'
    '<linearGradient id="hl" x1="0" y1="0" x2="0" y2="1">'
    '<stop offset="0" stop-color="#fff" stop-opacity=".45"/><stop offset=".5" stop-color="#fff" stop-opacity="0"/></linearGradient>'
    '<filter id="lift" x="-20%" y="-20%" width="140%" height="150%">'
    '<feDropShadow dx="0" dy="10" stdDeviation="12" flood-color="#5a4300" flood-opacity=".35"/></filter></defs>'
)

ICONS = {
    "light": f'<path d="{TILE}" fill="{C["yellow"]}"/>' + glyph(C["ink2"], C["ember"]),
    "dark": f'<path d="{TILE}" fill="{C["night2"]}"/>' + glyph(C["yellow"], C["emberDark"]),
    "tinted": f'<path d="{TILE}" fill="#2B2A29"/>' + glyph("#D6D4CC", "#F4F2EA", 0.82),
    "dimensional": DEFS_DIM + f'<path d="{TILE}" fill="url(#g)"/>'
    f'<path d="{TILE}" fill="none" stroke="url(#hl)" stroke-width="6"/>' + glyph(C["ink2"], C["ember"], shadow=True),
}


def svg(body, w=1024, h=1024, extra=""):
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" {extra}>{body}</svg>'


for name, body in ICONS.items():
    (OUT / f"brega-icon-{name}.svg").write_text(svg(body))
(OUT / "brega-glyph.svg").write_text(svg(glyph("#000", "#000"), extra='fill="#000"'))

# --- Outlined wordmark: Space Grotesk 600, tracking -0.02em -----------------
font = TTFont(ROOT / "fonts/space-grotesk-latin.woff2")
if "fvar" in font:
    font = instancer.instantiateVariableFont(font, {"wght": 600})
gs = font.getGlyphSet()
cmap = font.getBestCmap()
upm = font["head"].unitsPerEm
hmtx = font["hmtx"]
os2 = font["OS/2"]
XH, ASC = os2.sxHeight, os2.sCapHeight


def word_path(text, tracking=-0.02):
    pen = SVGPathPen(gs)
    x = 0.0
    for ch in text:
        g = cmap[ord(ch)]
        gs[g].draw(TransformPen(pen, (1, 0, 0, -1, x, 0)))
        x += hmtx[g][0] + tracking * upm
    x -= tracking * upm
    return pen.getCommands(), x


WORD, WORD_W = word_path("brega")
# Bounding box of ascender (b) to descender (g): use font metrics
DESC = -font["hhea"].descent
B_TOP = font["glyf"]["b"].yMax if "glyf" in font else ASC
G_BOT = font["glyf"]["g"].yMin if "glyf" in font else -200


mono = TTFont(ROOT / "fonts/ibm-plex-mono-500-latin.woff2")
mgs, mcmap, mhm, mupm = mono.getGlyphSet(), mono.getBestCmap(), mono["hmtx"], mono["head"].unitsPerEm


def endorse(x, y, size, fill, anchor="start"):
    pen = SVGPathPen(mgs); cx = 0.0; tr = 0.04 * mupm
    for ch in "by kafkade":
        g = mcmap[ord(ch)]
        mgs[g].draw(TransformPen(pen, (1, 0, 0, -1, cx, 0)))
        cx += mhm[g][0] + tr
    cx -= tr
    s = size / mupm
    if anchor == "middle":
        x -= cx * s / 2
    return f'<path d="{pen.getCommands()}" fill="{fill}" transform="translate({x:.1f} {y:.1f}) scale({s:.5f})"/>'


def wordmark(fill, height=100):
    """Wordmark scaled so ascender-to-baseline == height; returns (svg-group, width)."""
    s = height / B_TOP
    g = f'<path d="{WORD}" fill="{fill}" transform="scale({s:.5f})"/>'
    return g, WORD_W * s, s


def lockup(variant, ink, sub=None, stacked=False):
    icon = ICONS[variant]
    if not stacked:
        ih = 220
        wh = ih * 0.62  # ascender height relative to icon
        wm, ww, s = wordmark(ink, wh)
        gap = ih * 0.22
        base = ih / 2 + wh / 2 - (wh * 0.08)
        w = ih + gap + ww
        h = ih + (60 if sub else 0)
        body = (f'<svg x="0" y="0" width="{ih}" height="{ih}" viewBox="0 0 1024 1024">{icon}</svg>'
                f'<g transform="translate({ih + gap:.1f} {base:.1f})">{wm}</g>')
        if sub:
            body += endorse(ih + gap + 4, base + 62, 26, sub)
            h = base + 72
        return svg(body, round(w + 4), round(h))
    ih = 260
    wh = 96
    wm, ww, s = wordmark(ink, wh)
    w = max(ih, ww)
    body = (f'<svg x="{(w - ih) / 2:.1f}" y="0" width="{ih}" height="{ih}" viewBox="0 0 1024 1024">{icon}</svg>'
            f'<g transform="translate({(w - ww) / 2:.1f} {ih + 48 + wh:.1f})">{wm}</g>')
    h = ih + 48 + wh + (-G_BOT * s) + 6
    if sub:
        body += endorse(w / 2, h + 34, 24, sub, "middle")
        h += 46
    return svg(body, round(w), round(h))


LOCKUPS = {
    "horizontal-paper": lockup("light", C["ink"], C["muted"]),
    "horizontal-night": lockup("dark", C["paper"], "#878580"),
    "stacked-paper": lockup("light", C["ink"], C["muted"], stacked=True),
    "stacked-night": lockup("dark", C["paper"], "#878580", stacked=True),
    "horizontal-yellow": lockup("dark", C["ink"], "#5E4700"),
}
for k, v in LOCKUPS.items():
    (OUT / f"brega-lockup-{k}.svg").write_text(v)
wm_ink, ww, _ = wordmark(C["ink"], 100)
(OUT / "brega-wordmark.svg").write_text(svg(f'<g transform="translate(0 100)">{wm_ink}</g>', round(ww), 100 + 40))

# --- App icon sources (full-bleed; the OS applies the mask) ---------------------
APP = OUT / "app-icon"
(APP / "layers").mkdir(parents=True, exist_ok=True)
FULL = {"light": (C["yellow"], C["ink2"], C["ember"], 1.0),
        "dark": (C["night2"], C["yellow"], C["emberDark"], 1.0),
        "tinted": ("#000000", "#D6D4CC", "#F4F2EA", 0.82)}
for name, (bg, arrow, dot, op) in FULL.items():
    (APP / f"brega-appicon-{name}-1024.svg").write_text(
        svg(f'<rect width="1024" height="1024" fill="{bg}"/>' + glyph(arrow, dot, op)))
(APP / "layers" / "dot.svg").write_text(
    svg(f'<circle cx="{300 + SHIFT}" cy="512" r="104" fill="{C["ember"]}"/>'))
(APP / "layers" / "arrow.svg").write_text(
    svg(f'<path d="M{516 + SHIFT} 512H{800 + SHIFT}M{650 + SHIFT} 362L{800 + SHIFT} 512L{650 + SHIFT} 662" fill="none" '
        f'stroke="{C["ink2"]}" stroke-width="96" stroke-linecap="round" stroke-linejoin="round"/>'))

# --- Social banner (GitHub social preview, 1280x640) ---------------------------
sans = TTFont(ROOT / "fonts/ibm-plex-sans-latin.woff2")
if "fvar" in sans:
    sans = instancer.instantiateVariableFont(sans, {"wght": 400})
sgs, scmap, shm, supm = sans.getGlyphSet(), sans.getBestCmap(), sans["hmtx"], sans["head"].unitsPerEm


def sans_line(text, x, y, size, fill):
    pen = SVGPathPen(sgs)
    cx = 0.0
    for ch in text:
        g = scmap[ord(ch)]
        sgs[g].draw(TransformPen(pen, (1, 0, 0, -1, cx, 0)))
        cx += shm[g][0]
    s = size / supm
    return f'<path d="{pen.getCommands()}" fill="{fill}" transform="translate({x - cx * s / 2:.1f} {y:.1f}) scale({s:.5f})"/>'


BW, BH = 1280, 640
ih = 180
wm, ww, _ = wordmark(C["ink"], ih * 0.62)
gap = ih * 0.22
lx = (BW - (ih + gap + ww)) / 2
ly = 190
banner = (
    f'<rect width="{BW}" height="{BH}" fill="{C["paper"]}"/>'
    f'<svg x="{lx:.1f}" y="{ly}" width="{ih}" height="{ih}" viewBox="0 0 1024 1024">{ICONS["light"]}</svg>'
    f'<g transform="translate({lx + ih + gap:.1f} {ly + ih / 2 + ih * 0.31 - ih * 0.05:.1f})">{wm}</g>'
    + sans_line("Capture it, plan it to your capacity, and stay on track.", BW / 2, 470, 30, "#575653")
    + endorse(BW / 2, 545, 22, C["muted"], "middle")
)
(SOCIAL / "banner-github-1280x640.svg").write_text(svg(banner, BW, BH))

# --- Page -----------------------------------------------------------------------
def inline(name):
    return (OUT / name).read_text()


def icon_img(name, px, alt):
    return f'<img src="assets/brega-icon-{name}.svg" width="{px}" height="{px}" alt="{alt}">'


sizes = "".join(
    f'<li><span class="sz" style="--s:{p}px">{icon_img("light", p, f"brega icon at {p} points")}</span><code>{p}</code></li>'
    for p in (180, 120, 64, 40, 29, 20, 16)
)

swatches = [
    ("Signal yellow", C["yellow"], "Light tile, dark arrow", "ink"),
    ("Ember", C["ember"], "The kafkade dot · light", "paper"),
    ("Ember, dark", C["emberDark"], "The kafkade dot · dark", "paper"),
    ("Ink", C["ink2"], "Arrow · wordmark", "paper"),
    ("Night", C["night2"], "Dark tile", "paper"),
    ("Paper", C["paper"], "Ground · wordmark on dark", "ink"),
]
sw = "".join(
    f'<li><span class="chip" style="background:{h}"></span><b>{n}</b><code>{h}</code><small>{r}</small></li>'
    for n, h, r, _ in swatches
)

tints = [("Graphite", "#D6D4CC", "#2B2A29"), ("Ember", "#E8857B", "#2E1513"),
         ("Teal", "#6FC5BC", "#0F2826"), ("Ochre", "#E8C25A", "#2A2108"), ("Blue", "#8FB4E8", "#111C2C")]
tint_btns = "".join(
    f'<button type="button" data-fg="{fg}" data-bg="{bg}" aria-pressed="{str(i == 0).lower()}">'
    f'<span style="background:{fg}"></span>{n}</button>' for i, (n, fg, bg) in enumerate(tints)
)

tinted_inline = svg(
    f'<path d="{TILE}" style="fill:var(--tbg,#2B2A29)"/>'
    f'<g transform="translate({SHIFT} 0)"><circle cx="300" cy="512" r="104" style="fill:var(--tfg,#D6D4CC);filter:brightness(1.12)"/>'
    '<path d="M516 512H800M650 362L800 512L650 662" fill="none" style="stroke:var(--tfg,#D6D4CC)" stroke-width="96" '
    'stroke-linecap="round" stroke-linejoin="round" opacity=".82"/></g>',
    extra='role="img" aria-label="brega icon, tinted appearance" class="tinted-svg"')

clear_inline = svg(
    f'<path d="{TILE}" fill="rgba(255,255,255,.16)" stroke="rgba(255,255,255,.55)" stroke-width="5"/>'
    + glyph("rgba(255,252,240,.95)", "rgba(255,252,240,.95)"),
    extra='role="img" aria-label="brega icon, clear appearance"')

html = f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>brega · icon and wordmark</title>
<link rel="icon" href="assets/brega-icon-light.svg">
<link rel="stylesheet" href="fonts/fonts.css">
<style>
:root {{
  --paper:{C["paper"]}; --paper2:{C["paper2"]}; --hair:{C["hair"]}; --ink:{C["ink"]};
  --ink2:#575653; --muted:#5F5E59; --yellow:{C["yellow"]}; --ember:{C["ember"]};
  --night:{C["night"]}; --night2:{C["night2"]};
  --display:"Space Grotesk",ui-sans-serif,sans-serif; --body:"IBM Plex Sans",ui-sans-serif,sans-serif;
  --mono:"IBM Plex Mono",ui-monospace,monospace;
}}
* {{ box-sizing:border-box }}
html {{ background:var(--paper); color:var(--ink); scrollbar-color:var(--hair) transparent }}
body {{ margin:0; font:16px/1.6 var(--body); -webkit-font-smoothing:antialiased }}
::selection {{ background:var(--yellow); color:var(--ink) }}
:focus-visible {{ outline:2px solid var(--ember); outline-offset:3px; border-radius:4px }}
a {{ color:inherit; text-underline-offset:.2em; text-decoration-color:var(--ember) }}
code {{ font:500 12px/1 var(--mono); color:var(--muted); font-variant-numeric:tabular-nums }}
.wrap {{ max-width:1120px; margin:0 auto; padding:0 32px }}
section {{ padding:88px 0; border-top:1px solid var(--hair) }}
h1,h2 {{ font-family:var(--display); font-weight:600; letter-spacing:-.02em; text-wrap:balance; margin:0 }}
h2 {{ font-size:30px; line-height:1.15; margin-bottom:12px }}
.lead {{ color:var(--ink2); max-width:62ch; margin:0 0 40px }}

/* hero */
.hero {{ display:grid; grid-template-columns:minmax(0,1.1fr) minmax(0,1fr); gap:64px; align-items:center; padding:96px 0 104px }}
.hero-icon {{ width:min(100%,420px); aspect-ratio:1; justify-self:center; filter:drop-shadow(0 28px 40px rgba(90,67,0,.22)) drop-shadow(0 4px 8px rgba(28,27,26,.12)) }}
.hero h1 img {{ height:clamp(64px,9vw,112px); width:auto; display:block }}
.hero p {{ font-size:19px; line-height:1.55; color:var(--ink2); max-width:40ch; margin:28px 0 0 }}
.hero .by {{ font:500 13px var(--mono); color:var(--muted); letter-spacing:.04em; margin-top:20px }}
.hero .by b {{ color:var(--ember); font-weight:500 }}

/* appearances */
.appear {{ display:grid; grid-template-columns:repeat(4,minmax(0,1fr)); gap:16px }}
.pane {{ border-radius:16px; padding:36px 24px 22px; display:flex; flex-direction:column; align-items:center; gap:22px; min-height:300px; justify-content:space-between }}
.pane svg, .pane img {{ width:min(100%,148px); height:auto; filter:drop-shadow(0 12px 18px rgba(0,0,0,.18)) }}
.pane figcaption {{ text-align:center }}
.pane figcaption b {{ display:block; font:600 16px var(--display) }}
.pane figcaption small {{ font-size:13px }}
.p-light {{ background:var(--paper2) }} .p-light small {{ color:var(--muted) }}
.p-dark {{ background:var(--night); color:#CECDC3 }} .p-dark small {{ color:#878580 }}
.p-tint {{ background:#161514; color:#CECDC3; transition:background .5s cubic-bezier(.16,1,.3,1) }} .p-tint small {{ color:#878580 }}
.p-clear {{ color:var(--paper); background:
   radial-gradient(120% 90% at 15% 10%, #205EA6 0, transparent 55%),
   radial-gradient(90% 80% at 90% 90%, #AF3029 0, transparent 60%),
   linear-gradient(160deg,#1C6C66,#100F0F) }}
.p-clear svg {{ backdrop-filter:blur(18px) saturate(1.4); -webkit-backdrop-filter:blur(18px) saturate(1.4); border-radius:23% }}
.p-clear small {{ color:rgba(255,252,240,.75) }}
.tints {{ display:flex; flex-wrap:wrap; gap:6px; justify-content:center }}
.tints button {{ all:unset; cursor:pointer; display:inline-flex; align-items:center; gap:6px; font:500 11.5px var(--mono); color:#B7B5AC; padding:5px 9px; border-radius:999px; border:1px solid #343331; transition:border-color .2s, color .2s }}
.tints button span {{ width:9px; height:9px; border-radius:50% }}
.tints button:hover {{ color:#fff }}
.tints button[aria-pressed=true] {{ color:#fff; border-color:#878580 }}
.tints button:focus-visible {{ outline:2px solid var(--ember) }}
.tinted-svg path, .tinted-svg circle {{ transition:fill .5s cubic-bezier(.16,1,.3,1), stroke .5s cubic-bezier(.16,1,.3,1) }}

/* finish */
.finish {{ display:grid; grid-template-columns:1fr 1fr; gap:16px }}
.finish figure {{ margin:0; background:var(--paper2); border-radius:16px; padding:48px 32px 28px; text-align:center }}
.finish img {{ width:min(100%,240px); height:auto }}
.finish figcaption {{ margin-top:24px }} .finish b {{ font:600 16px var(--display); display:block }} .finish small {{ color:var(--muted); font-size:13.5px }}

/* sizes */
.sizes {{ list-style:none; padding:0; margin:0; display:flex; align-items:flex-end; gap:36px 28px; flex-wrap:wrap }}
.sizes li {{ display:flex; flex-direction:column; align-items:center; gap:12px }}
.sizes .sz {{ display:grid; place-items:end center }}
.sizes .sz img {{ width:var(--s); height:var(--s) }}

/* glyph + construction */
.construct {{ display:grid; grid-template-columns:minmax(0,1fr) minmax(0,1fr); gap:48px; align-items:center }}
.construct figure {{ margin:0 }}
.construct svg {{ width:100%; height:auto; display:block }}
.rules {{ margin:0; padding:0; list-style:none; display:grid; gap:18px }}
.rules li {{ padding-top:18px; border-top:1px solid var(--hair) }}
.rules b {{ font:600 16px var(--display); display:block; margin-bottom:2px }}
.rules span {{ color:var(--ink2); font-size:15px }}
.glyphs {{ display:flex; gap:16px; margin-top:28px }}
.glyphs div {{ flex:1; border-radius:12px; display:grid; place-items:center; padding:26px 0 }}
.glyphs img {{ width:72px }}

/* lockups */
.lockups {{ display:grid; grid-template-columns:1.4fr 1fr; gap:16px }}
.lk {{ border-radius:16px; display:grid; place-items:center; padding:64px 40px; min-height:300px }}
.lk img {{ max-width:100%; height:auto }}
.lk.h img {{ width:min(100%,460px) }} .lk.s img {{ width:min(100%,210px) }}
.lk.paper {{ background:var(--paper2) }} .lk.night {{ background:var(--night) }} .lk.yellow {{ background:var(--yellow) }}
.lk-wide {{ grid-column:1/-1; display:grid; grid-template-columns:1fr 1fr; gap:16px }}
.lk.wm img {{ width:min(100%,300px) }}

/* palette */
.palette {{ list-style:none; padding:0; margin:0; display:grid; grid-template-columns:repeat(6,minmax(0,1fr)); gap:16px }}
.palette li {{ display:flex; flex-direction:column; gap:4px }}
.chip {{ aspect-ratio:1.2; border-radius:12px; box-shadow:inset 0 0 0 1px rgba(28,27,26,.08); margin-bottom:10px }}
.palette b {{ font:600 15px var(--display) }}
.palette small {{ color:var(--muted); font-size:13px }}

/* downloads */
.dl {{ columns:3; gap:32px; padding:0; margin:0; list-style:none }}
.dl li {{ break-inside:avoid; padding:10px 0; border-top:1px solid var(--hair); font-size:15px }}
footer {{ padding:40px 0 64px; border-top:1px solid var(--hair); font:13px var(--mono); color:var(--muted) }}

@media (max-width:900px) {{
  .hero, .construct {{ grid-template-columns:1fr }} .hero {{ padding-top:56px; gap:40px }}
  .appear {{ grid-template-columns:1fr 1fr }} .palette {{ grid-template-columns:repeat(3,1fr) }}
  .lockups, .lk-wide {{ grid-template-columns:1fr }} .dl {{ columns:1 }}
}}
@media (max-width:520px) {{ .appear, .finish {{ grid-template-columns:1fr }} .wrap {{ padding:0 20px }} .sizes {{ gap:20px }} }}

@media (prefers-reduced-motion:no-preference) {{
  .hero-icon {{ animation:arrive 1.1s cubic-bezier(.16,1,.3,1) both }}
  @keyframes arrive {{ from {{ transform:translateY(14px) scale(.97); filter:blur(6px) }} }}
}}
</style>
</head>
<body>
<div class="wrap">

<header class="hero">
  <div>
    <h1><img src="assets/brega-wordmark.svg" alt="brega"></h1>
    <p>Capture what comes in, plan it against your real capacity, and keep moving to the next thing. The mark is that last part: you are here, this is next.</p>
    <p class="by">a kafkade app · the <b>ember dot</b> is the family signature</p>
  </div>
  <img class="hero-icon" src="assets/brega-icon-light.svg" alt="brega app icon: an ember dot followed by a charcoal arrow on a yellow tile">
</header>

<section>
  <h2>iOS 26 appearances</h2>
  <p class="lead">One mark, four renderings. Light is the default. Dark swaps the arrow to signal yellow so the tile can recede. Tinted is drawn by the system from luminance, so the dot stays the brightest element; pick a tint to see it. Clear sits on the wallpaper as glass.</p>
  <div class="appear">
    <figure class="pane p-light">{icon_img("light", 148, "Light appearance")}<figcaption><b>Light</b><small>yellow tile · ink arrow</small></figcaption></figure>
    <figure class="pane p-dark">{icon_img("dark", 148, "Dark appearance")}<figcaption><b>Dark</b><small>night tile · yellow arrow</small></figcaption></figure>
    <figure class="pane p-tint" id="tintPane">{tinted_inline}<div class="tints" role="group" aria-label="Tint colour">{tint_btns}</div><figcaption><b>Tinted</b><small>dot carries the highlight</small></figcaption></figure>
    <figure class="pane p-clear">{clear_inline}<figcaption><b>Clear</b><small>glass over the wallpaper</small></figcaption></figure>
  </div>
</section>

<section>
  <h2>Finish</h2>
  <p class="lead">Flat is the master and the source for every other size. The dimensional finish adds a soft top light and a short lift under the glyph, the way Apple's own icons sit on the Home Screen; use it only for the full-colour app icon.</p>
  <div class="finish">
    <figure>{icon_img("light", 240, "Flat finish")}<figcaption><b>Flat</b><small>master · marketing · small sizes</small></figcaption></figure>
    <figure>{icon_img("dimensional", 240, "Dimensional finish")}<figcaption><b>Dimensional</b><small>Home Screen · Dock · App Store</small></figcaption></figure>
  </div>
</section>

<section>
  <h2>Sizes</h2>
  <p class="lead">Two shapes and one stroke weight, so nothing collapses as the icon shrinks. Sizes in points, from App Store down to the menu bar.</p>
  <ul class="sizes">{sizes}</ul>
</section>

<section>
  <div class="construct">
    <figure>
      <svg viewBox="0 0 1024 1024" role="img" aria-label="Construction grid of the brega glyph">
        <path d="{TILE}" fill="{C["paper2"]}" stroke="{C["hair"]}" stroke-width="3"/>
        <g stroke="{C["ember"]}" stroke-width="2" stroke-dasharray="8 8" opacity=".7" fill="none">
          <line x1="0" y1="512" x2="1024" y2="512"/><line x1="512" y1="0" x2="512" y2="1024"/>
          <rect x="186" y="362" width="652" height="300"/>
        </g>
        {glyph(C["ink2"], C["ember"])}
        <g font-family="IBM Plex Mono" font-size="26" fill="{C["muted"]}">
          <text x="186" y="285">dot r 104</text><text x="838" y="285" text-anchor="end">stroke 96 · 90° head</text><text x="186" y="755">gap 64</text>
        </g>
      </svg>
    </figure>
    <div>
      <h2>Construction</h2>
      <ul class="rules">
        <li><b>The dot</b><span>The kafkade signature. Diameter is about twice the arrow's stroke, so it always leads.</span></li>
        <li><b>The arrow</b><span>One 96-unit stroke with round caps and a right-angle head. Never filled, never doubled.</span></li>
        <li><b>Optical centre</b><span>The pair is nudged 10 units left so the arrowhead's visual weight sits on centre.</span></li>
        <li><b>Clear space</b><span>Keep at least one dot-diameter clear around any lockup.</span></li>
      </ul>
      <div class="glyphs">
        <div style="background:var(--paper2)"><img src="assets/brega-glyph.svg" alt="Glyph in black, for menu bar and template use"></div>
        <div style="background:var(--night)"><img src="assets/brega-glyph.svg" alt="Glyph reversed" style="filter:invert(1)"></div>
      </div>
    </div>
  </div>
</section>

<section>
  <h2>Wordmark lockups</h2>
  <p class="lead">Space Grotesk semibold, lowercase, tracked tight at -0.02em: the same voice as kafkade.com. The wordmark is outlined, so it renders the same everywhere. "by kafkade" is the endorsement line, set in IBM Plex Mono.</p>
  <div class="lockups">
    <div class="lk h paper"><img src="assets/brega-lockup-horizontal-paper.svg" alt="Horizontal lockup on paper"></div>
    <div class="lk s paper"><img src="assets/brega-lockup-stacked-paper.svg" alt="Stacked lockup on paper"></div>
    <div class="lk h night"><img src="assets/brega-lockup-horizontal-night.svg" alt="Horizontal lockup on night"></div>
    <div class="lk s night"><img src="assets/brega-lockup-stacked-night.svg" alt="Stacked lockup on night"></div>
    <div class="lk-wide">
      <div class="lk h yellow"><img src="assets/brega-lockup-horizontal-yellow.svg" alt="Horizontal lockup on signal yellow, dark icon"></div>
      <div class="lk wm paper"><img src="assets/brega-wordmark.svg" alt="Wordmark only"></div>
    </div>
  </div>
</section>

<section>
  <h2>Palette</h2>
  <p class="lead">Taken from kafkade's Flexoki colours. Signal yellow belongs to brega, ember belongs to kafkade, and everything else stays neutral.</p>
  <ul class="palette">{sw}</ul>
</section>

<section>
  <h2>Files</h2>
  <p class="lead">Every asset on this page is a standalone SVG in <code>assets/</code>, drawn on a 1024-unit grid. Usage rules: <a href="brand-guidelines.md">brand-guidelines.md</a>.</p>
  <ul class="dl">
    {"".join(f'<li><a href="{p.relative_to(ROOT).as_posix()}" download>{p.relative_to(ROOT).as_posix()}</a></li>' for p in sorted([*OUT.rglob("*.svg"), *SOCIAL.glob("*")]))}
  </ul>
</section>

</div>
<footer><div class="wrap">brega · a kafkade app</div></footer>
<script>
const pane = document.getElementById('tintPane');
pane.querySelectorAll('.tints button').forEach(b => b.addEventListener('click', () => {{
  pane.querySelectorAll('.tints button').forEach(x => x.setAttribute('aria-pressed', x === b));
  pane.style.setProperty('--tfg', b.dataset.fg);
  pane.style.setProperty('--tbg', b.dataset.bg);
  pane.style.background = `color-mix(in oklab, ${{b.dataset.bg}} 70%, #000)`;
}}));
</script>
</body>
</html>
"""
(ROOT / "preview.html").write_text(html)
print("ok", sorted(p.name for p in OUT.glob("*.svg")))
