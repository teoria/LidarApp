#!/usr/bin/env python3
"""Gera o vídeo do tutorial: cenas desenhadas, telas do app, narração e legenda.

uso: gerar.py <pasta com as telas .png> <saida.mp4> [--mudo] [--quadro cena:segundos arquivo.png]

Precisa de ffmpeg e Pillow. A narração usa a voz Luciana do macOS, que a Apple licencia só para uso pessoal:
para divulgar o vídeo, grave outra voz ou gere com --mudo.
"""
import math, os, subprocess, sys, tempfile, wave
from concurrent.futures import ProcessPoolExecutor
from functools import lru_cache
from PIL import Image, ImageDraw, ImageFont

W, H, FPS, S = 1080, 1920, 24, 2
INK, SOFT, PAPER, BLUE, ORANGE, GREEN, RED = "#14181F", "#6B7280", "#F6F7F9", "#0C6C78", "#D9730D", "#1E9E5A", "#D43C3C"
LINE = "#D5DAE1"

# (cena, título, frases da narração)
SCENES = [
    ("abertura", "Do cômodo à planta", ["Com o iPhone, um cômodo vira planta.", "Veja como fazer a sua, e como corrigir quando algo não sai bem."]),
    ("projeto", "1. Prepare", ["Crie um projeto e toque em Escanear cômodo.", "Antes de começar, acenda as luzes, abra as cortinas e confira a bateria."]),
    ("caminho", "2. Dê a volta devagar", ["Ande devagar, a um metro das paredes, com o iPhone virado para elas.", "Pare um instante em cada canto, com as duas paredes na imagem.", "As linhas brancas são só um esboço. A medida vem depois."]),
    ("angulo", "3. Teto e piso, junto com a parede", ["Para o teto, aponte para cima junto com um trecho de parede.", "Faça o mesmo com o piso.", "Só com o teto na imagem, o iPhone se perde."]),
    ("volta", "4. Termine onde começou", ["Enquanto você anda, o iPhone perde alguns centímetros da posição.", "Ao ver de novo as primeiras paredes, o app corrige a diferença.", "Por isso, volte ao início. E não saia do app nem bloqueie a tela."]),
    ("revisao", "5. Revise ainda no local", ["Leia as pendências e as sugestões de ajuste.", "Meça duas paredes com a trena, acima do rodapé.", "O asterisco quer dizer: deduzido, confira no local."]),
    ("continuar", "Faltou uma parede?", ["Na revisão, toque em Continuar gravação.", "Comece por duas paredes prontas, com o canto entre elas.", "Depois siga para o que faltou. O que você já editou fica."]),
    ("consertos", "O que fazer em cada caso", ["Poucos centímetros de diferença? Digite a trena e toque em Ajustar a planta.", "Parede mais baixa que as outras? Toque em Completar até o piso.", "Atualizou o app? Medir de novo refaz a conta, sem escanear.", "A planta saiu torta? Aí sim, escaneie de novo, mais devagar."]),
    ("vidro", "Vidro e espelho", ["Vidro, espelho e tijolo de vidro enganam o sensor.", "Nessas paredes, use a trena."]),
    ("entrega", "Entregue", ["Toque em Concluir revisão e depois em Exportar PDF.", "Ficou com dúvida? Toque em Ajuda, na tela Projetos."]),
]

ROOM = [(0, 0), (4.2, 0), (4.2, 1.8), (2.6, 1.8), (2.6, 3.4), (0, 3.4)]


def ease(x): x = min(1, max(0, x)); return x * x * (3 - 2 * x)
def mix(a, b, k): return tuple(x + (y - x) * k for x, y in zip(a, b))


@lru_cache(None)
def font(size, bold=False):
    for path, index in (("/System/Library/Fonts/HelveticaNeue.ttc", 1 if bold else 0), ("/System/Library/Fonts/Helvetica.ttc", 1 if bold else 0)):
        if os.path.exists(path): return ImageFont.truetype(path, int(size * S), index=index)
    return ImageFont.load_default(int(size * S))


class Pen:
    """Desenha em pontos de 1080 x 1920, com o dobro da resolução por baixo para suavizar as bordas."""
    def __init__(self):
        self.im = Image.new("RGB", (W * S, H * S), PAPER)
        self.d = ImageDraw.Draw(self.im, "RGBA")
    def p(self, q): return (q[0] * S, q[1] * S)
    def line(self, pts, color=INK, width=6, dash=None):
        if dash:
            for a, b in zip(pts, pts[1:]):
                n = max(1, int(math.dist(a, b) / dash))
                for i in range(0, n, 2): self.line([mix(a, b, i / n), mix(a, b, min(1, (i + 1) / n))], color, width)
            return
        self.d.line([self.p(q) for q in pts], fill=color, width=int(width * S), joint="curve")
        for q in (pts[0], pts[-1]): self.dot(q, width / 2, color)
    def dot(self, q, r, color=INK, outline=None, width=0):
        x, y = self.p(q); self.d.ellipse([x - r * S, y - r * S, x + r * S, y + r * S], fill=color, outline=outline, width=int(width * S))
    def poly(self, pts, color): self.d.polygon([self.p(q) for q in pts], fill=color)
    def box(self, a, b, color, radius=0, outline=None, width=0):
        self.d.rounded_rectangle([*self.p(a), *self.p(b)], radius * S, fill=color, outline=outline, width=int(width * S))
    def wide(self, s, size, bold=False): return font(size, bold).getlength(s) / S
    def text(self, s, q, size=40, color=INK, bold=False, anchor="mm"): self.d.text(self.p(q), s, font=font(size, bold), fill=color, anchor=anchor)
    def wrapped(self, s, q, size, width, color=INK, bold=False, gap=1.28):
        lines, row = [], ""
        for w in s.split():
            if row and self.wide(row + " " + w, size, bold) > width: lines.append(row); row = w
            else: row = (row + " " + w).strip()
        lines.append(row)
        for i, l in enumerate(lines): self.text(l, (q[0], q[1] + (i - (len(lines) - 1) / 2) * size * gap), size, color, bold)
        return len(lines)
    def paste(self, im, box, radius=0, crop=0.0):
        """Tela do app dentro de uma moldura; `crop` rola a imagem, de 0 a 1."""
        (x0, y0), (x1, y1) = box
        w, h = int((x1 - x0) * S), int((y1 - y0) * S)
        big = im.resize((w, int(im.height * w / im.width)), Image.LANCZOS)
        top = int(max(0, big.height - h) * crop)
        big = big.crop((0, top, w, top + h))
        mask = Image.new("L", (w, h), 0); ImageDraw.Draw(mask).rounded_rectangle([0, 0, w, h], radius * S, fill=255)
        self.im.paste(big, (int(x0 * S), int(y0 * S)), mask)


def along(points, k):
    """Ponto e direção na fração `k` de um caminho."""
    total = sum(math.dist(a, b) for a, b in zip(points, points[1:])); left = min(1, max(0, k)) * total
    for a, b in zip(points, points[1:]):
        l = math.dist(a, b)
        if left <= l and l > 0: return mix(a, b, left / l), ((b[0] - a[0]) / l, (b[1] - a[1]) / l)
        left -= l
    return points[-1], (1, 0)
def part(points, k):
    total = sum(math.dist(a, b) for a, b in zip(points, points[1:])); left = min(1, max(0, k)) * total; out = [points[0]]
    for a, b in zip(points, points[1:]):
        l = math.dist(a, b)
        if left <= l: out.append(mix(a, b, left / l if l else 0)); break
        out.append(b); left -= l
    return out


def plan(o, k):  # metros para a tela
    return lambda q: (o[0] + q[0] * k, o[1] - q[1] * k)
def phone(p, q, angle, color=BLUE, reach=150, spread=0.5):
    a = [(q[0] + reach * math.cos(angle + s), q[1] + reach * math.sin(angle + s)) for s in [spread * (i / 8 - .5) * 2 for i in range(9)]]
    p.poly([q] + a, color + "38"); p.dot(q, 20, color, "white", 5)


def abertura(p, t, T, shots):
    at = plan((190, 1330), 165); loop = [at(q) for q in ROOM + ROOM[:1]]; k = ease(t / 3)
    p.line(part(loop, k), INK, 14)
    show = ease((t - 2.8) / .8)
    if show > 0:
        a = "%02x" % int(255 * show)
        for i, (u, v) in enumerate(zip(ROOM, ROOM[1:] + ROOM[:1])):
            l = math.dist(u, v); n = ((v[1] - u[1]) / l, -(v[0] - u[0]) / l); m = ((u[0] + v[0]) / 2 + n[0] * .34, (u[1] + v[1]) / 2 + n[1] * .24)
            p.text(("%.2f" % l).replace(".", ","), at(m), 34, SOFT + a)
        p.text("Sala", at((1.3, 1.8)), 54, INK + a, True); p.text("11,72 m²", at((1.3, 1.45)), 40, SOFT + a)


def screen(p, shots, name, x=(270, 810), crop=0.0, y=(400, 1574)):
    p.box((x[0] - 14, y[0] - 14), (x[1] + 14, y[1] + 14), INK, 58); p.paste(shots[name], ((x[0], y[0]), (x[1], y[1])), 46, crop)
def tap(p, q, t, at):
    k = (t - at) / .7
    if 0 <= k <= 1: p.dot(q, 30 + 50 * k, BLUE + "%02x" % int(150 * (1 - k)))
    if -.6 <= t - at <= .7: p.dot(q, 24, BLUE + "aa", "white", 4)


def projeto(p, t, T, shots):
    if t < T * .42: screen(p, shots, "projeto"); tap(p, (540, 1503), t, T * .3)
    else: screen(p, shots, "preparar")


def walkroom(p, o=(215, 1370), k=155, missing=()):
    at = plan(o, k); pts = ROOM + ROOM[:1]
    for i, (a, b) in enumerate(zip(pts, pts[1:])):
        if i in missing: p.line([at(a), at(b)], ORANGE, 7, dash=16)
        else: p.line([at(a), at(b)], INK, 14)
    return at


def caminho(p, t, T, shots):
    at = walkroom(p)
    p.box(at((1.15, 2.1)), at((1.5, 1.4)), LINE, 10)
    # Encosta em cada parede: o cone aponta para fora do cômodo.
    route = [(.75, .75), (3.45, .75), (3.45, 1.05), (1.85, 1.05), (1.85, 2.65), (.75, 2.65), (.75, .75)]
    k = ease(t / (T - 1)); pts = [at(q) for q in route]
    p.line(pts, LINE, 5, dash=14); p.line(part(pts, k), BLUE, 7)
    q, d = along(pts, k); look = math.atan2(d[0], -d[1])  # à direita de quem anda no sentido anti-horário
    phone(p, q, look)
    for c in ROOM:
        near = max(0, 1 - math.dist(q, at(c)) / 190)
        if near > 0: p.dot(at(c), 16 + 26 * near, GREEN + "88")
    p.dot(pts[0], 13, GREEN); p.text("início e fim", (pts[0][0] + 20, pts[0][1] - 42), 30, GREEN, True, "lm")


def angulo(p, t, T, shots):
    L, R, top, bottom = 160, 920, 620, 1370
    p.box((L, top), (R, bottom), "white"); p.line([(R, top), (L, top), (L, bottom), (R, bottom)], INK, 14)
    p.box((L + 7, bottom - 44), (L + 24, bottom - 7), LINE)
    k = t / T
    tilt = -0.62 * ease((k - .05) / .2) if k < .42 else -0.62 + 1.2 * ease((k - .42) / .15) if k < .68 else .58 - 2.1 * ease((k - .68) / .12)
    wrong = k > .74; body = (610, 1080); hand = (520, 1000); c = RED if wrong else BLUE
    p.line([body, (610, 1230)], SOFT, 60); p.line([(595, 1230), (585, bottom - 20)], SOFT, 30); p.line([(625, 1230), (640, bottom - 20)], SOFT, 30); p.dot((610, 985), 44, SOFT); p.line([(605, 1070), hand], SOFT, 24)
    phone(p, hand, math.pi - tilt, c, 430, .38)
    note = "Errado: só o teto" if wrong else "Teto com parede" if k < .42 else "Piso com parede"
    if k > .08: p.text(note, (540, 545), 46, RED if wrong else GREEN, True)


def volta(p, t, T, shots):
    at = walkroom(p); route = [(.75, .75), (3.45, .75), (3.45, 1.05), (1.85, 1.05), (1.85, 2.65), (.75, 2.65), (.75, .9)]
    k = ease(t / (T * .55)); pts = [at(q) for q in route]; p.line(part(pts, k), BLUE, 7); q, d = along(pts, k)
    phone(p, q, math.atan2(d[0], -d[1]))
    p.dot(pts[0], 13, GREEN)
    # A parede vista de novo aparece fora do lugar e volta.
    seen, back = ease((t / T - .42) / .08), ease((t / T - .6) / .12)
    if seen > 0:
        off = 46 * (1 - back); a, b = at((0, 3.2)), at((0, .1)); c = GREEN if back > .95 else ORANGE
        p.line([(a[0] + off, a[1]), (b[0] + off, b[1])], c, 12)
        p.text("no lugar" if back > .95 else "fora do lugar", (a[0] + 60, a[1] - 95), 38, c, True, "lm")


def revisao(p, t, T, shots):
    if t < T * .36: screen(p, shots, "revisao")
    elif t < T * .72: screen(p, shots, "trena")
    else:
        p.text("4,20", (330, 860), 150, INK, True); p.text("medido", (330, 990), 46, SOFT)
        p.text("4,20*", (750, 860), 150, ORANGE, True); p.wrapped("deduzido, conferir no local", (750, 1010), 46, 360, ORANGE)


def continuar(p, t, T, shots):
    if t < T * .24: screen(p, shots, "continuar"); tap(p, (465, 1221), t, T * .14); return
    done = t / T > .9; at = walkroom(p, missing=() if done else (3, 4))
    route = [(.75, 1.9), (.75, .75), (2.1, .75), (3.45, .95), (1.9, 1.1), (1.85, 2.65), (1.0, 2.7)]
    pts = [at(q) for q in route]; k = ease((t / T - .26) / .62); p.line(part(pts, k), BLUE, 7); q, d = along(pts, k)
    phone(p, q, math.atan2(d[0], -d[1]))
    g = ease((t / T - .28) / .1) * (1 - ease((t / T - .62) / .1))
    if g > 0:
        a = "%02x" % int(200 * g); p.line([at((0, 2.2)), at((0, 0)), at((2.2, 0))], GREEN + a, 22); p.text("repasse este canto", (at((0, 0))[0] + 10, at((0, 0))[1] + 62), 38, GREEN + a, True, "lm")
    if not done: p.text("faltou aqui", at((3.3, 2.7)), 38, ORANGE, True)
    else: p.text("fechou", at((3.3, 2.7)), 44, GREEN, True)


def consertos(p, t, T, shots):
    rows = [("Poucos centímetros", "Ajustar a planta pela trena"), ("Parede mais baixa", "Completar até o piso"), ("App atualizado", "Medir de novo"), ("Planta torta", "Escanear de novo")]
    for i, (a, b) in enumerate(rows):
        k = ease((t - T * i * .25) / .5)
        if k <= 0: continue
        y = 520 + i * 245 + 40 * (1 - k); now = T * i * .25 <= t < T * (i + 1) * .25
        p.box((110, y), (970, y + 205), "white", 34, BLUE if now else LINE, 5 if now else 3)
        p.text(a, (160, y + 66), 38, SOFT, anchor="lm"); p.text(b, (160, y + 136), 48, INK, True, "lm")


def vidro(p, t, T, shots):
    p.box((180, 560), (900, 1330), "white", 8, INK, 12)
    for i in range(3):
        for j in range(3): p.box((215 + i * 222, 595 + j * 240), (415 + i * 222, 813 + j * 240), "#BFD9F2" if (i + j) % 2 else "#A9CBEB", 18)
    k = t / T
    if k < .5:
        for i in range(5):
            m = ((t * 1.2 + i * .2) % 1); y = 700 + i * 120; p.line([(970, y + 60), mix((970, y + 60), (560, y), min(1, m * 2))], RED + "cc", 5)
            if m > .5: p.line([(560, y), mix((560, y), (300 + i * 60, y - 190), (m - .5) * 2)], RED + "88", 5, dash=14)
        p.text("o sinal atravessa ou desvia", (540, 1420), 40, RED, True)
    else:
        g = ease((k - .5) / .2); p.line([(195, 1250), (195 + 690 * g, 1250)], "#F2B705", 26)
        for i in range(int(23 * g)): p.line([(210 + i * 30, 1240), (210 + i * 30, 1252 if i % 5 else 1262)], INK, 3)
        p.text("trena: vale a medida dela", (540, 1420), 40, GREEN, True)


def entrega(p, t, T, shots):
    if t < T * .5: screen(p, shots, "revisao"); tap(p, (643, 1503), t, T * .28)
    else: screen(p, shots, "ajuda")


def draw(i, t, durations, shots):
    name, title, lines = SCENES[i]; T = sum(durations); p = Pen(); globals()[name](p, t, T, shots)
    p.wrapped(title, (540, 250), 66, 940, INK, True)
    at = 0
    for line, d in zip(lines, durations):
        if at <= t < at + d or (line is lines[-1] and t >= at): p.wrapped(line, (540, 1690), 46, 900, INK)
        at += d
    done = (i + t / T) / len(SCENES); p.box((0, H - 10), (W * done, H), BLUE)
    return p.im.resize((W, H), Image.BOX)


def load(folder):
    names = ["projeto", "preparar", "revisao", "trena", "continuar", "ajuda"]
    return {n: Image.open(os.path.join(folder, n + ".png")).convert("RGB") for n in names if os.path.exists(os.path.join(folder, n + ".png"))}


def render(job):
    i, durations, folder, out = job; shots = load(folder)
    ff = subprocess.Popen(["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-",
                           "-c:v", "libx264", "-preset", "fast", "-crf", "20", "-pix_fmt", "yuv420p", out], stdin=subprocess.PIPE)
    for f in range(round(sum(durations) * FPS)): ff.stdin.write(draw(i, f / FPS, durations, shots).tobytes())
    ff.stdin.close()
    if ff.wait(): raise SystemExit("ffmpeg falhou na cena " + SCENES[i][0])
    return out


def main():
    if len(sys.argv) < 3: raise SystemExit(__doc__)
    folder, out = sys.argv[1:3]; mute = "--mudo" in sys.argv
    if "--quadro" in sys.argv:  # um quadro só, para conferir o desenho: a duração das frases é estimada
        k = sys.argv.index("--quadro"); name, t = sys.argv[k + 1].split(":"); i = [x[0] for x in SCENES].index(name)
        row = [.6 + len(l) / 15 for l in SCENES[i][2]]
        draw(i, float(t) * sum(row), row, load(folder)).save(sys.argv[k + 2]); return
    with tempfile.TemporaryDirectory() as tmp:
        times, sounds = [], []
        for i, (name, _, lines) in enumerate(SCENES):
            row = []
            for j, line in enumerate(lines):
                f = f"{tmp}/{i}-{j}.wav"
                subprocess.run(["say", "-v", "Luciana", "-r", "178", "-o", f, "--data-format=LEI16@44100", line], check=True)
                with wave.open(f) as w: d = w.getnframes() / w.getframerate()
                # Quadros inteiros: som e imagem não se afastam ao longo do vídeo.
                row.append(math.ceil((d + (.9 if j == len(lines) - 1 else .45)) * FPS) / FPS); sounds.append((f, row[-1]))
            times.append(row)
        jobs = [(i, times[i], folder, f"{tmp}/{i}.mp4") for i in range(len(SCENES))]
        with ProcessPoolExecutor(max_workers=min(6, os.cpu_count() or 2)) as pool: parts = list(pool.map(render, jobs))
        open(f"{tmp}/v.txt", "w").write("".join(f"file '{p}'\n" for p in parts))
        with wave.open(f"{tmp}/voz.wav", "wb") as w:
            w.setparams((1, 2, 44100, 0, "NONE", ""))
            for f, d in sounds:
                with wave.open(f) as r: data = r.readframes(r.getnframes())
                w.writeframes((data + b"\0" * (round(d * 44100) * 2))[:round(d * 44100) * 2])
        audio = [] if mute else ["-i", f"{tmp}/voz.wav", "-c:a", "aac", "-b:a", "96k"]
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-f", "concat", "-safe", "0", "-i", f"{tmp}/v.txt", *audio, "-c:v", "copy", "-movflags", "+faststart", out], check=True)
        print(f"{out}: {sum(map(sum, times)):.0f} s")


if __name__ == "__main__": main()
