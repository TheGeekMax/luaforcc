#!/usr/bin/env python3
"""
ccimg - images subpixel pour CC:Tweaked (interface graphique + serveur HTTP)
==========================================================================

Lancer :
  python ccimg.py            interface graphique
  python ccimg.py --nogui    serveur seul (port/token lus dans data/config.json)

Dépendances : pip install pillow numpy      (tkinter est fourni avec Python)

Dans l'interface : ouvre une image, rogne-la (carré, format de l'écran ou libre),
choisis l'écran cible, regarde l'aperçu, puis « Publier » et démarre le serveur.
En jeu : ccimg pull <nom> -m auto

Format CCI1 (texte 100 % ASCII, transmissible partout)
-----------------------------------------------------
  ligne 1 : CCI1
  ligne 2 : <largeur> <hauteur>            (en caractères)
  ligne 3 : 16 couleurs RRGGBB séparées par des espaces (palette 0..f)
  puis <hauteur> lignes de 3*<largeur> caractères :
     - motif subpixel en base32 (0-9a-v)  -> glyphe 0x80 + valeur
     - couleur de texte (hex 0-f, format blit)
     - couleur de fond  (hex 0-f, format blit)

Routes HTTP (ajouter k=TOKEN si un token est défini)
----------------------------------------------------
  GET  /ccimg.lua                       le programme Lua (installation via wget)
  GET  /list                            images et textes stockés
  GET  /convert?name=x.png&w=51&h=19    convertit une image stockée (cc=1, save=nom)
  GET  /convert?url=https://...&w=&h=   télécharge puis convertit
  GET  /cci/<nom>                       récupère un texte publié
  POST /cci/<nom>                       publie un texte (corps = texte CCI1)
  GET  /preview/<nom>                   texte publié -> PNG (navigateur)
  POST /upload?name=x.png               dépose une image (corps = fichier brut)
"""
import io
import json
import os
import queue
import re
import secrets
import socket
import sys
import threading
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import numpy as np
from PIL import Image, ImageEnhance

B32 = "0123456789abcdefghijklmnopqrstuv"
HEX = "0123456789abcdef"
MAX_W, MAX_H = 400, 200          # taille max en caractères
MAX_BODY = 10 * 1024 * 1024      # 10 Mo
NAME_RE = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}$")
HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(HERE, "data")
CONFIG = os.path.join(DATA, "config.json")

# Palette par défaut de CC:Tweaked, dans l'ordre blit 0..f
CC_PALETTE = [
    0xF0F0F0, 0xF2B233, 0xE57FD8, 0x99B2F2, 0xDEDE6C, 0x7FCC19, 0xF2B2CC, 0x4C4C4C,
    0x999999, 0x4C99B2, 0xB266E5, 0x3366CC, 0x7F664C, 0x57A64E, 0xCC4C4C, 0x111111,
]


# ==========================================================================
# Couleurs
# ==========================================================================
def hex_to_rgb(values):
    return np.array([[(c >> 16) & 255, (c >> 8) & 255, c & 255] for c in values], float) / 255


def srgb_to_oklab(rgb):
    """rgb : tableau (..., 3) en 0..1 -> Oklab (perceptuellement uniforme)."""
    lin = np.where(rgb <= 0.04045, rgb / 12.92, ((rgb + 0.055) / 1.055) ** 2.4)
    m1 = np.array([[0.4122214708, 0.5363325363, 0.0514459929],
                   [0.2119034982, 0.6806995451, 0.1073969566],
                   [0.0883024619, 0.2817188376, 0.6299787005]])
    m2 = np.array([[0.2104542553, 0.7936177850, -0.0040720468],
                   [1.9779984951, -2.4285922050, 0.4505937099],
                   [0.0259040371, 0.7827717662, -0.8086757660]])
    return np.cbrt(lin @ m1.T) @ m2.T


def pick_palette(img, rgb, lab, n=16, iters=8):
    """Median cut (Pillow) puis quelques passes de k-means en Oklab."""
    q = img.quantize(colors=n, method=Image.Quantize.MEDIANCUT)
    raw = (q.getpalette() or [])[: n * 3]
    raw += [0] * (n * 3 - len(raw))
    pal = np.array(raw, float).reshape(n, 3) / 255
    flat_rgb, flat_lab = rgb.reshape(-1, 3), lab.reshape(-1, 3)
    for _ in range(iters):
        dist = ((flat_lab[:, None, :] - srgb_to_oklab(pal)[None]) ** 2).sum(-1)
        nearest = dist.argmin(1)
        for k in range(n):
            members = nearest == k
            if members.any():
                pal[k] = flat_rgb[members].mean(0)
    return pal


# ==========================================================================
# Image -> texte CCI1
# ==========================================================================
def load_image(data: bytes) -> Image.Image:
    img = Image.open(io.BytesIO(data))
    img.seek(0)                                   # 1re image d'un GIF animé
    img = img.convert("RGBA")
    background = Image.new("RGBA", img.size, (0, 0, 0, 255))
    return Image.alpha_composite(background, img).convert("RGB")


def fit(img, cols, rows):
    """Redimensionne pour tenir dans cols x rows caractères (2x3 subpixels chacun)."""
    pw, ph = cols * 2, rows * 3
    s = min(pw / img.width, ph / img.height)
    nw = max(2, int(img.width * s) // 2 * 2)
    nh = max(3, int(img.height * s) // 3 * 3)
    return img.resize((nw, nh), Image.LANCZOS)


def image_to_cci(img, cols=51, rows=19, cc_palette=False):
    img = fit(img, cols, rows)
    rgb = np.asarray(img, float) / 255
    lab = srgb_to_oklab(rgb)
    pal = hex_to_rgb(CC_PALETTE) if cc_palette else pick_palette(img, rgb, lab)
    pal_lab = srgb_to_oklab(pal)

    ph, pw = rgb.shape[:2]
    r, c = ph // 3, pw // 2
    # Blocs 2x3 -> (r, c, 6, 3), ordre : HG, HD, MG, MD, BG, BD
    blocks = lab.reshape(r, 3, c, 2, 3).transpose(0, 2, 1, 3, 4).reshape(r, c, 6, 3)
    dist = ((blocks[..., None, :] - pal_lab) ** 2).sum(-1)          # (r, c, 6, 16)

    # Meilleure paire de couleurs par caractère (120 paires testées)
    ia, ib = np.triu_indices(16, 1)
    cost = np.minimum(dist[..., ia], dist[..., ib]).sum(2)           # (r, c, 120)
    best = cost.argmin(-1)
    a, b = ia[best], ib[best]
    da = np.take_along_axis(dist, a[:, :, None, None], axis=3)[..., 0]
    db = np.take_along_axis(dist, b[:, :, None, None], axis=3)[..., 0]
    use_b = db < da                                                  # (r, c, 6)

    # Le pixel bas-droite impose la couleur de fond
    br = use_b[..., 5]
    bg = np.where(br, b, a)
    fg = np.where(br, a, b)
    is_fg = use_b != br[..., None]
    code = (is_fg[..., :5] * np.array([1, 2, 4, 8, 16])).sum(-1)
    fg = np.where(code == 0, bg, fg)

    pal_int = np.clip(np.round(pal * 255), 0, 255).astype(int)
    lines = ["CCI1", f"{c} {r}",
             " ".join(f"{p[0]:02x}{p[1]:02x}{p[2]:02x}" for p in pal_int)]
    for y in range(r):
        lines.append("".join(B32[v] for v in code[y])
                     + "".join(HEX[v] for v in fg[y])
                     + "".join(HEX[v] for v in bg[y]))
    return "\n".join(lines) + "\n"


# ==========================================================================
# Texte CCI1 -> image
# ==========================================================================
def parse_cci(text):
    lines = text.replace("\r", "").split("\n")
    if not lines or lines[0].strip() != "CCI1":
        raise ValueError("en-tête CCI1 manquant")
    w, h = map(int, lines[1].split())
    if not (1 <= w <= MAX_W and 1 <= h <= MAX_H):
        raise ValueError("taille invalide")
    pal = [int(x, 16) for x in lines[2].split()]
    if len(pal) != 16:
        raise ValueError("la palette doit contenir 16 couleurs")
    rows = lines[3:3 + h]
    pattern = re.compile(f"[0-9a-v]{{{w}}}[0-9a-f]{{{2 * w}}}")
    if len(rows) < h or not all(pattern.fullmatch(row[:3 * w]) for row in rows):
        raise ValueError("lignes manquantes ou invalides")
    return w, h, pal, rows


def render_cci(text, scale=4):
    w, h, pal, rows = parse_cci(text)
    idx = np.empty((h * 3, w * 2), np.uint8)
    for y, row in enumerate(rows):
        for x in range(w):
            v, f, b = B32.index(row[x]), int(row[w + x], 16), int(row[2 * w + x], 16)
            cell = [f if (v >> bit) & 1 else b for bit in range(5)] + [b]
            idx[y * 3:y * 3 + 3, x * 2:x * 2 + 2] = np.array(cell).reshape(3, 2)
    colors = np.array([[(c >> 16) & 255, (c >> 8) & 255, c & 255] for c in pal], np.uint8)
    img = Image.fromarray(colors[idx], "RGB")
    if scale > 1:
        img = img.resize((img.width * scale, img.height * scale), Image.NEAREST)
    return img


# ==========================================================================
# Serveur HTTP
# ==========================================================================
def check_name(name):
    name = urllib.parse.unquote(name)
    if not NAME_RE.match(name):
        raise ValueError("nom invalide (lettres, chiffres, _ . -, 64 max)")
    return name


def fetch(url):
    if not url.startswith(("http://", "https://")):
        raise ValueError("URL http(s) uniquement")
    req = urllib.request.Request(url, headers={"User-Agent": "ccimg/1"})
    with urllib.request.urlopen(req, timeout=15) as resp:
        data = resp.read(MAX_BODY + 1)
    if len(data) > MAX_BODY:
        raise ValueError("image trop grosse")
    return data


def clamp_int(value, default, lo, hi):
    try:
        return max(lo, min(hi, int(value)))
    except (TypeError, ValueError):
        return default


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, addr, token, root, on_request=None):
        super().__init__(addr, Handler)
        self.token = token
        self.on_request = on_request
        self.img_dir = os.path.join(root, "images")
        self.cci_dir = os.path.join(root, "cci")
        os.makedirs(self.img_dir, exist_ok=True)
        os.makedirs(self.cci_dir, exist_ok=True)


class Handler(BaseHTTPRequestHandler):
    server_version = "ccimg/1"

    def log_message(self, fmt, *args):
        if self.server.on_request:
            self.server.on_request(f"{self.client_address[0]} {fmt % args}")
        elif sys.stderr:                       # None sous pythonw (Windows)
            super().log_message(fmt, *args)

    def reply(self, status, body, ctype="text/plain; charset=utf-8"):
        if isinstance(body, str):
            body = body.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def parse(self):
        u = urllib.parse.urlparse(self.path)
        q = {k: v[0] for k, v in urllib.parse.parse_qs(u.query).items()}
        return u.path, q

    def authorized(self, q):
        if self.server.token and q.get("k") != self.server.token:
            self.reply(403, "token invalide\n")
            return False
        return True

    def read_body(self):
        n = int(self.headers.get("Content-Length", 0) or 0)
        if n <= 0 or n > MAX_BODY:
            raise ValueError("corps vide ou trop gros")
        return self.rfile.read(n)

    def do_GET(self):
        path, q = self.parse()
        if path == "/ccimg.lua":
            lua = os.path.join(HERE, "ccimg.lua")
            if os.path.exists(lua):
                with open(lua, "rb") as f:
                    return self.reply(200, f.read())
            return self.reply(404, "ccimg.lua absent à côté de ccimg.py\n")
        if not self.authorized(q):
            return
        try:
            if path in ("/", "/help"):
                self.reply(200, __doc__)
            elif path == "/list":
                out = [f"img {n}" for n in sorted(os.listdir(self.server.img_dir))]
                out += [f"cci {n}" for n in sorted(os.listdir(self.server.cci_dir))]
                self.reply(200, "\n".join(out) + "\n")
            elif path == "/convert":
                self.reply(200, self.convert(q))
            elif path.startswith("/cci/"):
                with open(os.path.join(self.server.cci_dir, check_name(path[5:])), "rb") as f:
                    self.reply(200, f.read())
            elif path.startswith("/preview/"):
                with open(os.path.join(self.server.cci_dir, check_name(path[9:])), encoding="ascii") as f:
                    img = render_cci(f.read(), clamp_int(q.get("scale"), 4, 1, 16))
                buf = io.BytesIO()
                img.save(buf, "PNG")
                self.reply(200, buf.getvalue(), "image/png")
            else:
                self.reply(404, "route inconnue\n")
        except FileNotFoundError:
            self.reply(404, "fichier introuvable\n")
        except Exception as e:  # noqa: BLE001
            self.reply(400, f"erreur: {e}\n")

    def do_POST(self):
        path, q = self.parse()
        if not self.authorized(q):
            return
        try:
            data = self.read_body()
            if path == "/upload":
                name = check_name(q.get("name", ""))
                load_image(data)
                with open(os.path.join(self.server.img_dir, name), "wb") as f:
                    f.write(data)
                self.reply(200, "ok\n")
            elif path.startswith("/cci/"):
                name = check_name(path[5:])
                text = data.decode("ascii")
                parse_cci(text)
                with open(os.path.join(self.server.cci_dir, name), "w", encoding="ascii") as f:
                    f.write(text)
                self.reply(200, "ok\n")
            else:
                self.reply(404, "route inconnue\n")
        except Exception as e:  # noqa: BLE001
            self.reply(400, f"erreur: {e}\n")

    def convert(self, q):
        w = clamp_int(q.get("w"), 51, 1, MAX_W)
        h = clamp_int(q.get("h"), 19, 1, MAX_H)
        if "url" in q:
            data = fetch(q["url"])
        elif "name" in q:
            with open(os.path.join(self.server.img_dir, check_name(q["name"])), "rb") as f:
                data = f.read()
        else:
            raise ValueError("paramètre name ou url requis")
        text = image_to_cci(load_image(data), w, h, cc_palette=q.get("cc") == "1")
        if "save" in q:
            with open(os.path.join(self.server.cci_dir, check_name(q["save"])), "w", encoding="ascii") as f:
                f.write(text)
        return text


# ==========================================================================
# Utilitaires interface
# ==========================================================================
def load_config():
    try:
        with open(CONFIG, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def save_config(cfg):
    os.makedirs(DATA, exist_ok=True)
    with open(CONFIG, "w", encoding="utf-8") as f:
        json.dump(cfg, f, indent=2)


def lan_ip():
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("10.255.255.255", 1))
        ip = s.getsockname()[0]
        s.close()
        return ip
    except OSError:
        return "127.0.0.1"


def monitor_chars(blocks_w, blocks_h, scale):
    """Taille en caractères d'un moniteur CC:Tweaked (formule du mod)."""
    return (max(1, round((64 * blocks_w - 20) / (6 * scale))),
            max(1, round((64 * blocks_h - 20) / (9 * scale))))


TARGETS = {
    "Moniteur": None,
    "Terminal (ordinateur)": (51, 19),
    "Ordinateur de poche": (26, 20),
    "Turtle": (39, 13),
    "Personnalisé": None,
}


def safe_name(stem):
    name = re.sub(r"[^A-Za-z0-9_.-]", "_", stem).strip("._")[:40]
    return name or "image"


# ==========================================================================
# Interface graphique
# ==========================================================================
def run_gui():
    import tkinter as tk
    from tkinter import filedialog, messagebox, ttk
    from PIL import ImageTk

    def iget(var, default):
        try:
            return int(var.get())
        except (tk.TclError, ValueError):
            return default

    def fget(var, default):
        try:
            return float(str(var.get()).replace(",", "."))
        except (tk.TclError, ValueError):
            return default

    class App(tk.Tk):
        PW, PH = 340, 160            # zone d'aperçu
        HANDLE = 10                  # rayon de prise des coins (px écran)

        def __init__(self):
            super().__init__()
            self.title("ccimg — images pour CC:Tweaked")
            self.geometry("1120x740")
            self.minsize(980, 680)

            cfg = load_config()
            self.img = None              # image source (PIL RGB)
            self.disp = None             # copie à l'échelle de la zone d'édition
            self.s = 1.0                 # échelle source -> écran
            self.off = (0, 0)            # position de l'image dans le canevas
            self.crop = None             # [x0, y0, x1, y1] en pixels source
            self.drag = None
            self.text = None             # dernier texte CCI1 généré
            self.server = None
            self.public_ip = None
            self.jobs = {}
            self.q = queue.Queue()       # retours des threads vers l'interface
            self.hits = 0

            self.mode = tk.StringVar(value="carre")
            self.target = tk.StringVar(value="Moniteur")
            self.bw, self.bh = tk.IntVar(value=3), tk.IntVar(value=3)
            self.mscale = tk.StringVar(value="0.5")
            self.cols, self.rows = tk.IntVar(value=51), tk.IntVar(value=19)
            self.cc = tk.BooleanVar(value=False)
            self.name = tk.StringVar(value="image")
            self.url = tk.StringVar()
            self.port = tk.IntVar(value=cfg.get("port", 8888))
            self.token = tk.StringVar(value=cfg.get("token") or secrets.token_urlsafe(6))
            self.status = tk.StringVar(value="Ouvre une image pour commencer.")
            self.info = tk.StringVar(value="")
            self.srv_state = tk.StringVar(value="Serveur arrêté")

            self.build()
            self.update_target()
            for v in (self.bw, self.bh, self.mscale, self.target):
                v.trace_add("write", lambda *_: self.update_target())
            for v in (self.cols, self.rows, self.mode):
                v.trace_add("write", lambda *_: self.size_changed())
            self.cc.trace_add("write", lambda *_: self.later("preview", 150, self.update_preview))
            for v in (self.port, self.token, self.name):
                v.trace_add("write", lambda *_: self.update_commands())
            self.update_commands()
            self.protocol("WM_DELETE_WINDOW", self.on_close)
            self.after(100, self.poll)

        # ------------------------------------------------------------ UI
        def build(self):
            ttk.Label(self, textvariable=self.status, anchor="w", padding=(10, 3),
                      relief="sunken").pack(side="bottom", fill="x")
            root = ttk.Frame(self, padding=10)
            root.pack(fill="both", expand=True)
            right = ttk.Frame(root, width=360)
            right.pack(side="right", fill="y", padx=(10, 0))
            left = ttk.Frame(root)
            left.pack(side="left", fill="both", expand=True)

            # --- source + rognage
            bar = ttk.Frame(left)
            bar.pack(fill="x", pady=(0, 6))
            ttk.Button(bar, text="Ouvrir une image…", command=self.open_file).pack(side="left")
            e = ttk.Entry(bar, textvariable=self.url)
            e.pack(side="left", fill="x", expand=True, padx=6)
            e.bind("<Return>", lambda _: self.open_url())
            ttk.Button(bar, text="Charger l'URL", command=self.open_url).pack(side="left")

            self.canvas = tk.Canvas(left, bg="#1b1b1f", highlightthickness=0, cursor="crosshair")
            self.canvas.pack(fill="both", expand=True)
            self.canvas.bind("<Configure>", lambda _: self.later("layout", 60, self.layout))
            self.canvas.bind("<ButtonPress-1>", self.on_press)
            self.canvas.bind("<B1-Motion>", self.on_motion)
            self.canvas.bind("<ButtonRelease-1>", self.on_release)
            self.canvas.bind("<MouseWheel>", self.on_wheel)
            self.canvas.bind("<Button-4>", self.on_wheel)
            self.canvas.bind("<Button-5>", self.on_wheel)

            crop = ttk.Frame(left)
            crop.pack(fill="x", pady=(6, 0))
            ttk.Label(crop, text="Rognage :").pack(side="left")
            for label, val in (("Carré", "carre"), ("Format de l'écran", "ecran"), ("Libre", "libre")):
                ttk.Radiobutton(crop, text=label, value=val, variable=self.mode).pack(side="left", padx=4)
            ttk.Button(crop, text="Tout prendre", command=self.full_crop_and_draw).pack(side="right")
            ttk.Label(left, foreground="#777",
                      text="Glisser le cadre : déplacer · coins : redimensionner · "
                           "molette : zoom · clic hors du cadre : nouveau cadre").pack(anchor="w")

            # --- écran cible
            f = ttk.LabelFrame(right, text="Écran cible", padding=8)
            f.pack(fill="x")
            ttk.Combobox(f, textvariable=self.target, values=list(TARGETS),
                         state="readonly", width=24).grid(row=0, column=0, columnspan=5, sticky="we")
            ttk.Label(f, text="Blocs").grid(row=1, column=0, sticky="w", pady=(6, 0))
            self.sp_bw = ttk.Spinbox(f, from_=1, to=8, textvariable=self.bw, width=4)
            self.sp_bw.grid(row=1, column=1, pady=(6, 0))
            ttk.Label(f, text="×").grid(row=1, column=2, pady=(6, 0))
            self.sp_bh = ttk.Spinbox(f, from_=1, to=6, textvariable=self.bh, width=4)
            self.sp_bh.grid(row=1, column=3, pady=(6, 0))
            self.cb_scale = ttk.Combobox(f, textvariable=self.mscale, width=5,
                                         values=[str(x / 2) for x in range(1, 11)])
            self.cb_scale.grid(row=1, column=4, padx=(6, 0), pady=(6, 0))
            ttk.Label(f, text="Caractères").grid(row=2, column=0, sticky="w", pady=(4, 0))
            self.sp_cols = ttk.Spinbox(f, from_=1, to=MAX_W, textvariable=self.cols, width=4)
            self.sp_cols.grid(row=2, column=1, pady=(4, 0))
            ttk.Label(f, text="×").grid(row=2, column=2, pady=(4, 0))
            self.sp_rows = ttk.Spinbox(f, from_=1, to=MAX_H, textvariable=self.rows, width=4)
            self.sp_rows.grid(row=2, column=3, pady=(4, 0))
            ttk.Label(f, text="échelle", foreground="#777").grid(row=2, column=4, pady=(4, 0))

            # --- aperçu + export
            f = ttk.LabelFrame(right, text="Aperçu sur l'écran CC", padding=8)
            f.pack(fill="x", pady=(8, 0))
            self.preview = tk.Canvas(f, width=self.PW, height=self.PH, bg="#101012", highlightthickness=0)
            self.preview.pack()
            ttk.Label(f, textvariable=self.info, foreground="#777").pack(anchor="w", pady=(4, 0))
            ttk.Checkbutton(f, text="Palette CC d'origine (si plusieurs images sur un écran)",
                            variable=self.cc).pack(anchor="w", pady=(2, 6))
            row = ttk.Frame(f)
            row.pack(fill="x")
            ttk.Label(row, text="Nom").pack(side="left")
            ttk.Entry(row, textvariable=self.name).pack(side="left", fill="x", expand=True, padx=6)
            ttk.Button(row, text="Publier", command=self.publish).pack(side="left")
            row = ttk.Frame(f)
            row.pack(fill="x", pady=(6, 0))
            ttk.Button(row, text="Exporter .cci…", command=self.export_cci).pack(side="left", fill="x", expand=True)
            ttk.Button(row, text="Exporter PNG…", command=self.export_png).pack(side="left", fill="x",
                                                                                 expand=True, padx=(6, 0))

            # --- serveur
            f = ttk.LabelFrame(right, text="Serveur", padding=8)
            f.pack(fill="both", expand=True, pady=(8, 0))
            row = ttk.Frame(f)
            row.pack(fill="x")
            ttk.Label(row, text="Port").pack(side="left")
            ttk.Spinbox(row, from_=1, to=65535, textvariable=self.port, width=6).pack(side="left", padx=(4, 10))
            ttk.Label(row, text="Token").pack(side="left")
            ttk.Entry(row, textvariable=self.token, width=12).pack(side="left", fill="x", expand=True, padx=4)
            ttk.Button(row, text="↻", width=3,
                       command=lambda: self.token.set(secrets.token_urlsafe(6))).pack(side="left")
            row = ttk.Frame(f)
            row.pack(fill="x", pady=(6, 0))
            self.srv_btn = ttk.Button(row, text="Démarrer", command=self.toggle_server)
            self.srv_btn.pack(side="left")
            ttk.Label(row, textvariable=self.srv_state).pack(side="left", padx=8)
            row = ttk.Frame(f)
            row.pack(fill="x", pady=(6, 0))
            self.ip_label = ttk.Label(row, text=f"IP locale : {lan_ip()}")
            self.ip_label.pack(side="left")
            ttk.Button(row, text="Mon IP publique", command=self.find_public_ip).pack(side="right")
            row = ttk.Frame(f)
            row.pack(fill="x", pady=(6, 2))
            ttk.Label(row, text="À taper dans l'ordinateur CC :").pack(side="left")
            ttk.Button(row, text="Copier", command=self.copy_commands).pack(side="right")
            self.cmd_box = tk.Text(f, height=4, width=40, font=("Consolas", 9), wrap="none",
                                   bg="#101012", fg="#d8d8d8", relief="flat", padx=6, pady=4)
            self.cmd_box.pack(fill="both", expand=True)

        def later(self, key, ms, fn):
            if key in self.jobs:
                self.after_cancel(self.jobs[key])
            self.jobs[key] = self.after(ms, lambda: (self.jobs.pop(key, None), fn()))

        def poll(self):
            try:
                while True:
                    self.q.get_nowait()()
            except queue.Empty:
                pass
            self.after(100, self.poll)

        def in_thread(self, work, done, fail):
            def run():
                try:
                    result = work()
                    self.q.put(lambda: done(result))
                except Exception as e:  # noqa: BLE001
                    self.q.put(lambda e=e: fail(e))
            threading.Thread(target=run, daemon=True).start()

        # ------------------------------------------------------- cible
        def update_target(self):
            t = self.target.get()
            mon, fixed = t == "Moniteur", TARGETS.get(t)
            for w in (self.sp_bw, self.sp_bh, self.cb_scale):
                w.state(["!disabled"] if mon else ["disabled"])
            for w in (self.sp_cols, self.sp_rows):
                w.state(["!disabled"] if t == "Personnalisé" else ["disabled"])
            if mon:
                fixed = monitor_chars(min(8, max(1, iget(self.bw, 1))), min(6, max(1, iget(self.bh, 1))),
                                      min(5.0, max(0.5, fget(self.mscale, 0.5))))
            if fixed and (iget(self.cols, 0), iget(self.rows, 0)) != fixed:
                self.cols.set(fixed[0])
                self.rows.set(fixed[1])

        def size(self):
            return (min(MAX_W, max(1, iget(self.cols, 51))), min(MAX_H, max(1, iget(self.rows, 19))))

        def ratio(self):
            m = self.mode.get()
            if m == "carre":
                return 1.0
            if m == "ecran":
                c, r = self.size()
                return (c * 2) / (r * 3)
            return None

        def size_changed(self):
            if self.crop:
                x0, y0, x1, y1 = self.crop
                self.conform((x0 + x1) / 2, (y0 + y1) / 2, x1 - x0, y1 - y0, keep_area=True)
                self.draw_overlay()
            self.later("preview", 200, self.update_preview)

        # ----------------------------------------------------- image
        def open_file(self):
            path = filedialog.askopenfilename(filetypes=[
                ("Images", "*.png *.jpg *.jpeg *.gif *.bmp *.webp *.tif *.tiff"), ("Tous", "*.*")])
            if not path:
                return
            try:
                with open(path, "rb") as f:
                    self.set_image(f.read(), os.path.splitext(os.path.basename(path))[0])
            except Exception as e:  # noqa: BLE001
                messagebox.showerror("ccimg", f"Impossible d'ouvrir l'image :\n{e}")

        def open_url(self):
            url = self.url.get().strip()
            if not url:
                return
            self.status.set("Téléchargement…")
            stem = os.path.splitext(os.path.basename(urllib.parse.urlparse(url).path))[0]
            self.in_thread(lambda: fetch(url), lambda data: self.set_image(data, stem),
                           lambda e: (self.status.set("Échec du téléchargement."),
                                      messagebox.showerror("ccimg", f"Téléchargement impossible :\n{e}")))

        def set_image(self, data, stem):
            try:
                img = load_image(data)
            except Exception as e:  # noqa: BLE001
                messagebox.showerror("ccimg", f"Ce n'est pas une image lisible :\n{e}")
                return
            img.thumbnail((3000, 3000))
            self.img = img
            self.name.set(safe_name(stem))
            self.full_crop()
            self.layout()
            self.status.set(f"Image {img.width}×{img.height} chargée. Ajuste le cadre puis publie.")
            self.later("preview", 10, self.update_preview)

        def full_crop(self):
            W, H = self.img.size
            r = self.ratio()
            if r is None:
                self.crop = [0, 0, W, H]
                return
            w = min(W, H * r)
            h = w / r
            self.crop = [(W - w) / 2, (H - h) / 2, (W + w) / 2, (H + h) / 2]

        def full_crop_and_draw(self):
            if self.img:
                self.full_crop()
                self.draw_overlay()
                self.later("preview", 10, self.update_preview)

        def conform(self, cx, cy, w, h, keep_area=False):
            """Applique le ratio, garde le cadre dans l'image, centré sur (cx, cy)."""
            W, H = self.img.size
            r = self.ratio()
            if r:
                if keep_area:
                    w = (w * h * r) ** 0.5
                h = w / r
            k = min(1.0, W / w, H / h)
            w, h = max(2.0, w * k), max(2.0, h * k)
            x0 = min(max(cx - w / 2, 0), W - w)
            y0 = min(max(cy - h / 2, 0), H - h)
            self.crop = [x0, y0, x0 + w, y0 + h]

        def cropped(self):
            x0, y0, x1, y1 = (round(v) for v in self.crop)
            return self.img.crop((x0, y0, max(x0 + 1, x1), max(y0 + 1, y1)))

        # ----------------------------------------------- canevas d'édition
        def layout(self):
            c = self.canvas
            c.delete("all")
            if not self.img:
                c.create_text(c.winfo_width() // 2, c.winfo_height() // 2, fill="#666",
                              text="Ouvre une image ou colle une URL", font=("Segoe UI", 12))
                return
            cw, ch = max(50, c.winfo_width() - 20), max(50, c.winfo_height() - 20)
            W, H = self.img.size
            s = min(cw / W, ch / H, 6.0)
            dw, dh = max(1, round(W * s)), max(1, round(H * s))
            self.s = dw / W
            self.disp = self.img.resize((dw, dh), Image.LANCZOS if s < 1 else Image.NEAREST)
            self.off = ((c.winfo_width() - dw) // 2, (c.winfo_height() - dh) // 2)
            self.dark_photo = ImageTk.PhotoImage(ImageEnhance.Brightness(self.disp).enhance(0.3))
            c.create_image(*self.off, image=self.dark_photo, anchor="nw")
            self.draw_overlay()

        def to_canvas(self, x, y):
            return self.off[0] + x * self.s, self.off[1] + y * self.s

        def to_img(self, x, y):
            W, H = self.img.size
            return (min(max((x - self.off[0]) / self.s, 0), W),
                    min(max((y - self.off[1]) / self.s, 0), H))

        def draw_overlay(self):
            c = self.canvas
            c.delete("ov")
            if not (self.img and self.crop and self.disp):
                return
            x0, y0 = self.to_canvas(self.crop[0], self.crop[1])
            x1, y1 = self.to_canvas(self.crop[2], self.crop[3])
            ox, oy = self.off
            box = (int(x0 - ox), int(y0 - oy), max(int(x0 - ox) + 1, int(x1 - ox)),
                   max(int(y0 - oy) + 1, int(y1 - oy)))
            self.crop_photo = ImageTk.PhotoImage(self.disp.crop(box))
            c.create_image(ox + box[0], oy + box[1], image=self.crop_photo, anchor="nw", tags="ov")
            for i in (1, 2):                                   # règle des tiers
                gx, gy = x0 + (x1 - x0) * i / 3, y0 + (y1 - y0) * i / 3
                c.create_line(gx, y0, gx, y1, fill="#ffd84a", dash=(2, 4), tags="ov")
                c.create_line(x0, gy, x1, gy, fill="#ffd84a", dash=(2, 4), tags="ov")
            c.create_rectangle(x0, y0, x1, y1, outline="#ffd84a", width=2, tags="ov")
            for hx, hy in ((x0, y0), (x1, y0), (x0, y1), (x1, y1)):
                c.create_rectangle(hx - 5, hy - 5, hx + 5, hy + 5, fill="#ffd84a",
                                   outline="#1b1b1f", tags="ov")
            w, h = self.crop[2] - self.crop[0], self.crop[3] - self.crop[1]
            c.create_text(x0 + 4, y0 - 4, anchor="sw", fill="#ffd84a", tags="ov",
                          text=f"{round(w)}×{round(h)} px", font=("Segoe UI", 9))

        def on_press(self, e):
            if not self.img:
                return
            x0, y0, x1, y1 = self.crop
            for (cx, cy), anchor in (((x0, y0), (x1, y1)), ((x1, y0), (x0, y1)),
                                     ((x0, y1), (x1, y0)), ((x1, y1), (x0, y0))):
                px, py = self.to_canvas(cx, cy)
                if abs(e.x - px) <= self.HANDLE and abs(e.y - py) <= self.HANDLE:
                    self.drag = ("resize", anchor)
                    return
            ix, iy = self.to_img(e.x, e.y)
            if x0 <= ix <= x1 and y0 <= iy <= y1:
                self.drag = ("move", ix - x0, iy - y0)
                self.canvas.config(cursor="fleur")
            else:
                self.drag = ("resize", (ix, iy))

        def on_motion(self, e):
            if not (self.img and self.drag):
                return
            W, H = self.img.size
            ix, iy = self.to_img(e.x, e.y)
            x0, y0, x1, y1 = self.crop
            if self.drag[0] == "move":
                w, h = x1 - x0, y1 - y0
                nx = min(max(ix - self.drag[1], 0), W - w)
                ny = min(max(iy - self.drag[2], 0), H - h)
                self.crop = [nx, ny, nx + w, ny + h]
            else:
                ax, ay = self.drag[1]
                dx, dy = ix - ax, iy - ay
                max_w = W - ax if dx >= 0 else ax
                max_h = H - ay if dy >= 0 else ay
                r = self.ratio()
                if r:
                    w = min(max(abs(dx), abs(dy) * r), max_w, max_h * r)
                    h = w / r
                else:
                    w, h = min(abs(dx), max_w), min(abs(dy), max_h)
                w, h = max(w, 2), max(h, 2)
                sx, sy = (1 if dx >= 0 else -1), (1 if dy >= 0 else -1)
                xa, xb = sorted((ax, ax + sx * w))
                ya, yb = sorted((ay, ay + sy * h))
                self.crop = [max(0, xa), max(0, ya), min(W, xb), min(H, yb)]
            self.draw_overlay()
            self.later("preview", 350, self.update_preview)

        def on_release(self, _):
            self.canvas.config(cursor="crosshair")
            if self.drag:
                self.drag = None
                self.later("preview", 30, self.update_preview)

        def on_wheel(self, e):
            if not self.img:
                return
            zoom_in = e.num == 4 or getattr(e, "delta", 0) > 0
            f = 0.9 if zoom_in else 1 / 0.9
            x0, y0, x1, y1 = self.crop
            self.conform((x0 + x1) / 2, (y0 + y1) / 2, (x1 - x0) * f, (y1 - y0) * f)
            self.draw_overlay()
            self.later("preview", 250, self.update_preview)

        # --------------------------------------------------- aperçu
        def update_preview(self):
            if not self.img:
                return
            cols, rows = self.size()
            try:
                self.text = image_to_cci(self.cropped(), cols, rows, self.cc.get())
            except Exception as e:  # noqa: BLE001
                self.status.set(f"Erreur de conversion : {e}")
                return
            w, h = map(int, self.text.split("\n", 2)[1].split())
            shot = render_cci(self.text, 1)
            screen = Image.new("RGB", (cols * 2, rows * 3), shot.getpixel((0, 0)))
            screen.paste(shot, (max(0, (cols - w) // 2) * 2, max(0, (rows - h) // 2) * 3))
            k = min(self.PW / screen.width, self.PH / screen.height)
            if k >= 3:
                k = int(k)                     # pixels nets quand l'écran est petit
            size = (max(1, round(screen.width * k)), max(1, round(screen.height * k)))
            screen = screen.resize(size, Image.NEAREST if k >= 1 else Image.BOX)
            self.prev_photo = ImageTk.PhotoImage(screen)
            p = self.preview
            p.delete("all")
            px, py = (self.PW - size[0]) // 2, (self.PH - size[1]) // 2
            p.create_rectangle(px - 3, py - 3, px + size[0] + 2, py + size[1] + 2, outline="#3a3a40", width=2)
            p.create_image(px, py, image=self.prev_photo, anchor="nw")
            used = 100 * (w * h) / (cols * rows)
            self.info.set(f"{w}×{h} car. sur un écran {cols}×{rows} · {used:.0f} % rempli · "
                          f"{len(self.text) / 1024:.1f} Ko")

        # --------------------------------------------------- sorties
        def publish(self):
            if not self.text:
                messagebox.showinfo("ccimg", "Ouvre d'abord une image.")
                return
            try:
                name = check_name(self.name.get().strip())
                check_name(name + ".png")
            except ValueError as e:
                messagebox.showerror("ccimg", str(e))
                return
            os.makedirs(os.path.join(DATA, "images"), exist_ok=True)
            os.makedirs(os.path.join(DATA, "cci"), exist_ok=True)
            self.cropped().save(os.path.join(DATA, "images", name + ".png"))
            with open(os.path.join(DATA, "cci", name), "w", encoding="ascii") as f:
                f.write(self.text)
            msg = f"« {name} » publié."
            if not self.server:
                msg += " Démarre le serveur pour que CC puisse le récupérer."
            self.status.set(msg)

        def export_cci(self):
            if not self.text:
                return
            path = filedialog.asksaveasfilename(defaultextension=".cci", initialfile=self.name.get() + ".cci",
                                                filetypes=[("Texte CCI1", "*.cci"), ("Tous", "*.*")])
            if path:
                with open(path, "w", encoding="ascii") as f:
                    f.write(self.text)
                self.status.set(f"Exporté : {path}")

        def export_png(self):
            if not self.text:
                return
            path = filedialog.asksaveasfilename(defaultextension=".png", initialfile=self.name.get() + ".png",
                                                filetypes=[("PNG", "*.png")])
            if path:
                render_cci(self.text, 4).save(path)
                self.status.set(f"Exporté : {path}")

        # --------------------------------------------------- serveur
        def toggle_server(self):
            if self.server:
                srv, self.server = self.server, None
                srv.shutdown()
                srv.server_close()
                self.srv_btn.config(text="Démarrer")
                self.srv_state.set("Serveur arrêté")
                return
            port, token = iget(self.port, 8888), self.token.get().strip()
            try:
                srv = Server(("0.0.0.0", port), token, DATA,
                             on_request=lambda line: self.q.put(lambda: self.on_hit(line)))
            except OSError as e:
                messagebox.showerror("ccimg", f"Impossible d'ouvrir le port {port} :\n{e}")
                return
            threading.Thread(target=srv.serve_forever, daemon=True).start()
            self.server = srv
            self.hits = 0
            save_config({"port": port, "token": token})
            self.srv_btn.config(text="Arrêter")
            self.srv_state.set(f"En écoute sur le port {port}" + ("" if token else " — sans token !"))

        def on_hit(self, line):
            self.hits += 1
            self.status.set(f"Requête n°{self.hits} : {line}")

        def find_public_ip(self):
            self.status.set("Recherche de l'IP publique…")

            def done(ip):
                self.public_ip = ip
                self.ip_label.config(text=f"IP publique : {ip}")
                self.status.set("IP publique trouvée — commandes mises à jour.")
                self.update_commands()

            self.in_thread(lambda: urllib.request.urlopen("https://api.ipify.org", timeout=8)
                           .read().decode().strip(), done,
                           lambda e: self.status.set(f"IP publique introuvable : {e}"))

        def update_commands(self):
            if not hasattr(self, "cmd_box"):
                return
            ip = self.public_ip or lan_ip()
            base = f"http://{ip}:{iget(self.port, 8888)}"
            lines = [f"wget {base}/ccimg.lua ccimg.lua", f"set ccimg.server {base}"]
            if self.token.get().strip():
                lines.append(f"set ccimg.token {self.token.get().strip()}")
            lines.append(f"ccimg pull {self.name.get().strip() or 'image'} -m auto")
            self.cmd_box.config(state="normal")
            self.cmd_box.delete("1.0", "end")
            self.cmd_box.insert("1.0", "\n".join(lines))
            self.cmd_box.config(state="disabled")

        def copy_commands(self):
            self.clipboard_clear()
            self.clipboard_append(self.cmd_box.get("1.0", "end").strip())
            self.status.set("Commandes copiées.")

        def on_close(self):
            if self.server:
                self.server.shutdown()
                self.server.server_close()
            save_config({"port": iget(self.port, 8888), "token": self.token.get().strip()})
            self.destroy()

    App().mainloop()


def run_headless():
    cfg = load_config()
    port, token = cfg.get("port", 8888), cfg.get("token", "")
    if not token:
        print("Attention : aucun token, le port est ouvert à tout le monde.")
    srv = Server(("0.0.0.0", port), token, DATA)
    print(f"ccimg écoute sur le port {port} (données : {DATA})")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    if "--nogui" in sys.argv:
        run_headless()
    else:
        run_gui()