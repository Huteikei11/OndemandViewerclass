"""学会ポスター用の図（SVG）を作る。

    python3 poster_figures/make_figures.py

数値（点の位置・領域の境目・時間）は app/views/videos/player.html.erb の実装（モデル v7）に合わせている。
実装を変えたらここも直して作り直す。文字は PowerPoint 等で編集しやすいよう、すべて <text> 要素で書く。
"""
from pathlib import Path

OUT = Path(__file__).resolve().parent
FONT = "'Yu Gothic UI','Yu Gothic','Meiryo','Hiragino Sans','Noto Sans JP',sans-serif"

# 色: 文字はインク色、領域は分析画面の視線マップと同じ（色覚の多様性の検証済み）
INK = "#0b0b0b"
SUB = "#52514e"
MUTED = "#898781"
LINE = "#c9c8c2"
ACCENT = "#1c5cab"
DOT = "#d6336c"
REGION = {
    "center": "#2a78d6", "top_left": "#eb6834", "top_right": "#1baf7a",
    "bottom_left": "#eda100", "bottom_right": "#e87ba4", "off": "#898781",
}

# 実装の値
CENTER_ZONE = 0.35
OFF_SCREEN = 1.15


def svg(width, height, body):
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="0 0 {width} {height}">
  <style>
    text {{ font-family: {FONT}; fill: {INK}; }}
    .sub {{ fill: {SUB}; }}
    .muted {{ fill: {MUTED}; }}
    .white {{ fill: #ffffff; }}
    .b {{ font-weight: 700; }}
  </style>
  <defs>
    <marker id="arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
      <path d="M0,0 L10,5 L0,10 z" fill="{SUB}"/>
    </marker>
    <marker id="arrowAccent" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">
      <path d="M0,0 L10,5 L0,10 z" fill="{DOT}"/>
    </marker>
  </defs>
  <rect width="{width}" height="{height}" fill="#ffffff"/>
{body}
</svg>
"""


def text(x, y, s, size=22, cls="", anchor="start", weight=None):
    w = f' font-weight="{weight}"' if weight else ""
    c = f' class="{cls}"' if cls else ""
    return f'  <text x="{x:.1f}" y="{y:.1f}" font-size="{size}" text-anchor="{anchor}"{c}{w}>{s}</text>\n'


def lines(x, y, rows, size=22, gap=34, cls="", anchor="start"):
    out = ""
    for i, r in enumerate(rows):
        if isinstance(r, tuple):  # (文字, クラス)
            out += text(x, y + i * gap, r[0], size, r[1], anchor)
        else:
            out += text(x, y + i * gap, r, size, cls, anchor)
    return out


# ---------------------------------------------------------------- 図1: 全体の流れ
def figure1():
    W, H = 1600, 940
    bw, bh = 460, 330
    xs = [40, 570, 1100]
    ys = [40, 560]
    boxes = [
        ("1", "入力", [
            "Webカメラの映像",
            ("（専用の機材は不要）", "sub"),
            "MediaPipe FaceMesh で",
            "顔の 478 点（虹彩を含む）を",
            "約 30 fps で検出",
        ]),
        ("2", "特徴量の計算", [
            ("・目の位置", "b"),
            ("　目頭・目尻を基準にした虹彩の位置", "sub"),
            ("・まぶたの開き（上下の手がかり）", "b"),
            ("・顔の向き（3D の左右・上下）", "b"),
            ("・頭の位置と距離", "b"),
            ("　両目の間隔（約6.3cm）で換算", "sub"),
        ]),
        ("3", "個人別キャリブレーション", [
            "約 45 秒・学習者ごとに実施",
            "・9 点を順に注視",
            "・中央を見たまま顔を 4 方向へ",
            "・確認用の 5 点で精度を評価",
            ("リッジ回帰（左右・上下で別の式）", "b"),
        ]),
        ("4", "画面上の位置の推定", [
            ("(u, v)：画面中央 0・画面の端 ±1", "b"),
            "・画面との距離の変化を補正",
            "・頭の平行移動を補正（cm）",
            "・直近 0.5 秒の中央値で平滑化",
            ("100 ms ごとに更新", "sub"),
        ]),
        ("5", "見ている領域の判定", [
            "画面中央 ／ 左上 ／ 右上",
            "左下 ／ 右下",
            "画面外（上・下・左・右）",
            "顔未検出",
            ("確認画面で推定位置を点で表示", "sub"),
        ]),
        ("6", "記録と分析", [
            ("200 ms ごとに保存", "b"),
            ("　位置・速度・領域・姿勢のずれ", "sub"),
            "・集中度（画面の中を見ていた度合い）",
            "・視線マップ（領域・集中度で色分け）",
            "・「問題パネルを見た」の検出",
        ]),
    ]
    # 1段目は左→右、2段目は右→左（Z ではなく U 字に読む）
    pos = [(xs[0], ys[0]), (xs[1], ys[0]), (xs[2], ys[0]), (xs[2], ys[1]), (xs[1], ys[1]), (xs[0], ys[1])]
    body = ""
    for (num, title, rows), (x, y) in zip(boxes, pos):
        highlight = num in ("3", "5")  # 本研究の中心
        stroke = ACCENT if highlight else LINE
        sw = 3 if highlight else 2
        body += f'  <rect x="{x}" y="{y}" width="{bw}" height="{bh}" rx="12" fill="#ffffff" stroke="{stroke}" stroke-width="{sw}"/>\n'
        body += f'  <path d="M{x},{y + 12} a12,12 0 0 1 12,-12 h{bw - 24} a12,12 0 0 1 12,12 v52 h-{bw} z" fill="{ACCENT}"/>\n'
        body += f'  <circle cx="{x + 34}" cy="{y + 32}" r="18" fill="#ffffff"/>\n'
        body += text(x + 34, y + 40, num, 22, "b", "middle")
        body += f'  <text x="{x + 64}" y="{y + 42}" font-size="26" font-weight="700" fill="#ffffff">{title}</text>\n'
        body += lines(x + 24, y + 108, rows, 22, 40)
    # 矢印
    for (x1, y1, x2, y2) in [
        (xs[0] + bw + 8, ys[0] + bh / 2, xs[1] - 8, ys[0] + bh / 2),
        (xs[1] + bw + 8, ys[0] + bh / 2, xs[2] - 8, ys[0] + bh / 2),
        (xs[2] + bw / 2, ys[0] + bh + 8, xs[2] + bw / 2, ys[1] - 8),
        (xs[2] - 8, ys[1] + bh / 2, xs[1] + bw + 8, ys[1] + bh / 2),
        (xs[1] - 8, ys[1] + bh / 2, xs[0] + bw + 8, ys[1] + bh / 2),
    ]:
        body += f'  <line x1="{x1}" y1="{y1}" x2="{x2}" y2="{y2}" stroke="{SUB}" stroke-width="3" marker-end="url(#arrow)"/>\n'
    body += text(xs[2] + bw / 2 - 18, (ys[0] + bh + ys[1]) / 2 + 8, "学習した式で視聴中に推定", 20, "sub", "end")
    return svg(W, H, body)


# ---------------------------------------------------------------- 図2: キャリブレーションの手順
def screen(x, y, w, h, extra=""):
    return (f'  <rect x="{x}" y="{y}" width="{w}" height="{h}" rx="6" fill="#f8f9fa" stroke="{SUB}" stroke-width="2.5"/>\n'
            f'  <rect x="{x + w / 2 - 50}" y="{y + h}" width="100" height="14" fill="{LINE}"/>\n' + extra)


def figure2():
    W, H = 1600, 900
    pw = 480
    px = [40, 560, 1080]
    sy, sw, sh = 110, 440, 275  # 画面の絵（16:10）
    inset = 22
    body = ""
    titles = ["(a) 9 点の注視", "(b) 顔の向き（4 方向）", "(c) 確認用の 5 点"]
    for i, t in enumerate(titles):
        body += text(px[i], 70, t, 28, "b")

    # (a) 9点。番号は表示順（中央 → 右下 → 右上 → 左下 → 左上 → 上 → 下 → 左 → 右）
    x0 = px[0] + 20
    body += screen(x0, sy, sw, sh)
    order = [(0.5, 0.5), (1, 1), (1, 0), (0, 1), (0, 0), (0.5, 0), (0.5, 1), (0, 0.5), (1, 0.5)]
    for n, (fx, fy) in enumerate(order, 1):
        cx = x0 + inset + fx * (sw - 2 * inset)
        cy = sy + inset + fy * (sh - 2 * inset)
        body += f'  <circle cx="{cx:.1f}" cy="{cy:.1f}" r="17" fill="{DOT}"/>\n'
        body += text(cx, cy + 7, str(n), 19, "white b", "middle")
    body += lines(px[0], 460, [
        ("各点の測定", "b"),
        "① 視線が止まるのを待つ",
        ("　（視線速度が 0.3 秒間しきい値未満）", "sub"),
        "② 1.2 秒間測定",
        "③ まばたき・外れ値を除いて中央値",
        ("姿勢が変わった点（両目の間隔が ±8% 以上", "sub"),
        ("ずれた点）は最後に測り直す", "sub"),
    ], 21, 36)

    # (b) 顔の向き。中央の点を見たまま矢印の方向へ顔を向けて止める
    x1 = px[1] + 20
    body += screen(x1, sy, sw, sh)
    cx, cy = x1 + sw / 2, sy + sh / 2
    body += f'  <circle cx="{cx}" cy="{cy}" r="17" fill="{DOT}"/>\n'
    for (dx, dy, label, anchor, ox, oy) in [
        (-1, 0, "左へ", "middle", -150, 8), (1, 0, "右へ", "middle", 150, 8),
        (0, -1, "あごを上げる", "middle", 0, -82), (0, 1, "あごを引く", "middle", 0, 104),
    ]:
        x_a, y_a = cx + dx * 30, cy + dy * 30
        x_b, y_b = cx + dx * 100, cy + dy * 60
        body += f'  <line x1="{x_a}" y1="{y_a}" x2="{x_b}" y2="{y_b}" stroke="{DOT}" stroke-width="4" marker-end="url(#arrowAccent)"/>\n'
        body += text(cx + ox, cy + oy, label, 20, "b", anchor)
    body += lines(px[1], 460, [
        ("中央の点を見たまま、顔だけを向けて止める", "b"),
        "準備 1.8 秒 → 「そのまま」1.5 秒測定",
        "目標は常に中央 →「顔が向いた分を目が",
        "打ち消す」関係を学習",
        ("動きが小さすぎ・大きすぎは 1 回やり直し", "sub"),
        ("（大きく向けると虹彩の検出が崩れるため）", "sub"),
    ], 21, 36)

    # (c) 確認用の 5 点。判定の境目も薄く描く
    x2 = px[2] + 20
    grid = ""
    gx0, gy0 = x2 + sw / 2, sy + sh / 2
    hw, hh = sw / 2, sh / 2
    grid += f'  <rect x="{gx0 - hw * CENTER_ZONE:.1f}" y="{gy0 - hh * CENTER_ZONE:.1f}" width="{sw * CENTER_ZONE:.1f}" height="{sh * CENTER_ZONE:.1f}" fill="none" stroke="{LINE}" stroke-width="1.5"/>\n'
    grid += f'  <line x1="{gx0}" y1="{sy}" x2="{gx0}" y2="{gy0 - hh * CENTER_ZONE:.1f}" stroke="{LINE}" stroke-width="1.5"/>\n'
    grid += f'  <line x1="{gx0}" y1="{gy0 + hh * CENTER_ZONE:.1f}" x2="{gx0}" y2="{sy + sh}" stroke="{LINE}" stroke-width="1.5"/>\n'
    grid += f'  <line x1="{x2}" y1="{gy0}" x2="{gx0 - hw * CENTER_ZONE:.1f}" y2="{gy0}" stroke="{LINE}" stroke-width="1.5"/>\n'
    grid += f'  <line x1="{gx0 + hw * CENTER_ZONE:.1f}" y1="{gy0}" x2="{x2 + sw}" y2="{gy0}" stroke="{LINE}" stroke-width="1.5"/>\n'
    body += screen(x2, sy, sw, sh, grid)
    for (fx, fy, key, label) in [(0.25, 0.25, "top_left", "左上"), (0.75, 0.25, "top_right", "右上"),
                                 (0.25, 0.75, "bottom_left", "左下"), (0.75, 0.75, "bottom_right", "右下"),
                                 (0.5, 0.5, "center", "中央")]:
        cx = x2 + inset + fx * (sw - 2 * inset)
        cy = sy + inset + fy * (sh - 2 * inset)
        body += f'  <circle cx="{cx:.1f}" cy="{cy:.1f}" r="14" fill="#ffffff" stroke="{REGION[key]}" stroke-width="5"/>\n'
        body += text(cx, cy + 40, label, 19, "sub", "middle")
    body += lines(px[2], 460, [
        ("式で予測した領域が正しいかを確認", "b"),
        "良好：5 点とも正解・平均誤差 ≤ 0.4",
        "やや不安定：1 点外れ",
        "精度低め：2 点以上外れ",
        ("良好でなければやり直しを案内", "sub"),
    ], 21, 36)

    # 下段: 回帰モデル
    by = 716
    body += f'  <rect x="40" y="{by}" width="1520" height="168" rx="12" fill="#f3f7fd" stroke="{ACCENT}" stroke-width="2"/>\n'
    body += text(64, by + 42, "回帰モデル（リッジ回帰、特徴量は 9 点で標準化）", 23, "b")
    body += text(64, by + 80, "左右  u ＝ f（目の位置〔左右〕, 顔の向き〔左右〕）", 22)
    body += text(64, by + 114, "上下  v ＝ f（目の位置〔上下〕, まぶたの開き, 顔の向き〔上下〕, 目の位置〔左右〕）", 22)
    body += text(64, by + 148, "学習データ：9 点（重み 1）＋ 顔の向きの 4 行（重み 0.3）。予測時に画面との距離と頭の平行移動を補正", 20, "sub")
    return svg(W, H, body)


# ---------------------------------------------------------------- 図3: 領域の定義
def figure3():
    W, H = 1600, 960
    cx, cy = 560, 470          # 画面中央 (u, v) = (0, 0)
    ux, vy = 300, 188          # 1 単位あたりの px（画面は 16:10）
    X = lambda u: cx + u * ux
    Y = lambda v: cy + v * vy
    body = ""
    # 画面外の背景
    body += f'  <rect x="{X(-1.7):.1f}" y="{Y(-1.85):.1f}" width="{X(1.7) - X(-1.7):.1f}" height="{Y(1.85) - Y(-1.85):.1f}" rx="10" fill="{REGION["off"]}" fill-opacity="0.12"/>\n'
    # 画面外の境目（点線）
    body += f'  <rect x="{X(-OFF_SCREEN):.1f}" y="{Y(-OFF_SCREEN):.1f}" width="{X(OFF_SCREEN) - X(-OFF_SCREEN):.1f}" height="{Y(OFF_SCREEN) - Y(-OFF_SCREEN):.1f}" fill="#ffffff" stroke="{SUB}" stroke-width="2" stroke-dasharray="10 7"/>\n'
    # 四隅の領域（画面の端と境目の間も、隣の領域として判定する）
    quads = [("top_left", -1, -1), ("top_right", 1, -1), ("bottom_left", -1, 1), ("bottom_right", 1, 1)]
    for key, sx, sy in quads:
        x_a, x_b = sorted([X(0), X(sx * OFF_SCREEN)])
        y_a, y_b = sorted([Y(0), Y(sy * OFF_SCREEN)])
        body += f'  <rect x="{x_a:.1f}" y="{y_a:.1f}" width="{x_b - x_a:.1f}" height="{y_b - y_a:.1f}" fill="{REGION[key]}" fill-opacity="0.16"/>\n'
    # 画面中央の範囲
    body += f'  <rect x="{X(-CENTER_ZONE):.1f}" y="{Y(-CENTER_ZONE):.1f}" width="{X(CENTER_ZONE) - X(-CENTER_ZONE):.1f}" height="{Y(CENTER_ZONE) - Y(-CENTER_ZONE):.1f}" fill="#ffffff"/>\n'
    body += f'  <rect x="{X(-CENTER_ZONE):.1f}" y="{Y(-CENTER_ZONE):.1f}" width="{X(CENTER_ZONE) - X(-CENTER_ZONE):.1f}" height="{Y(CENTER_ZONE) - Y(-CENTER_ZONE):.1f}" fill="{REGION["center"]}" fill-opacity="0.2" stroke="{REGION["center"]}" stroke-width="2.5"/>\n'
    # 上下左右の境目（十字）
    body += f'  <line x1="{X(0)}" y1="{Y(-OFF_SCREEN):.1f}" x2="{X(0)}" y2="{Y(-CENTER_ZONE):.1f}" stroke="{SUB}" stroke-width="1.5"/>\n'
    body += f'  <line x1="{X(0)}" y1="{Y(CENTER_ZONE):.1f}" x2="{X(0)}" y2="{Y(OFF_SCREEN):.1f}" stroke="{SUB}" stroke-width="1.5"/>\n'
    body += f'  <line x1="{X(-OFF_SCREEN):.1f}" y1="{Y(0)}" x2="{X(-CENTER_ZONE):.1f}" y2="{Y(0)}" stroke="{SUB}" stroke-width="1.5"/>\n'
    body += f'  <line x1="{X(CENTER_ZONE):.1f}" y1="{Y(0)}" x2="{X(OFF_SCREEN):.1f}" y2="{Y(0)}" stroke="{SUB}" stroke-width="1.5"/>\n'
    # 画面の枠
    body += f'  <rect x="{X(-1)}" y="{Y(-1)}" width="{X(1) - X(-1)}" height="{Y(1) - Y(-1)}" fill="none" stroke="{INK}" stroke-width="4"/>\n'
    # 領域名
    for key, sx, sy in quads:
        name = {"top_left": "左上", "top_right": "右上", "bottom_left": "左下", "bottom_right": "右下"}[key]
        body += text(X(sx * 0.68), Y(sy * 0.68) + 10, name, 30, "b", "middle")
        body += f'  <circle cx="{X(sx * 0.68) - 46:.1f}" cy="{Y(sy * 0.68):.1f}" r="9" fill="{REGION[key]}"/>\n'
    body += text(X(0), Y(0) + 10, "画面中央", 28, "b", "middle")
    for (u, v, label) in [(0, -1.5, "画面外（上）"), (0, 1.5, "画面外（下）"), (-1.45, 0, "画面外"), (1.45, 0, "画面外")]:
        body += text(X(u), Y(v) + 9, label, 24, "b", "middle")
    body += text(X(-1.45), Y(0) + 40, "（左）", 22, "b", "middle")
    body += text(X(1.45), Y(0) + 40, "（右）", 22, "b", "middle")
    # 寸法の注記（右下の外側）
    body += text(X(1) + 10, Y(1) + 34, "±1：画面の端", 20, "sub")
    body += text(X(OFF_SCREEN) + 10, Y(OFF_SCREEN) + 68, "±1.15：画面外の境目（点線）", 20, "sub")
    body += text(X(CENTER_ZONE) + 10, Y(CENTER_ZONE) + 30, "±0.35", 20, "sub")
    # 軸
    ax, ay = X(-1.7), Y(1.85) + 40
    body += f'  <line x1="{ax}" y1="{ay}" x2="{ax + 120}" y2="{ay}" stroke="{INK}" stroke-width="2.5" marker-end="url(#arrow)"/>\n'
    body += text(ax + 132, ay + 8, "u（右が正）", 21)
    body += f'  <line x1="{ax + 330}" y1="{ay - 18}" x2="{ax + 330}" y2="{ay + 38}" stroke="{INK}" stroke-width="2.5" marker-end="url(#arrow)"/>\n'
    body += text(ax + 344, ay + 22, "v（下が正）", 21)

    # 右側: 判定の規則
    rx = 1150
    body += text(rx, 120, "判定の規則", 28, "b")
    body += lines(rx, 170, [
        ("100 ms ごと、直近 0.5 秒の中央値で判定", "sub"),
        "",
        ("① |u| または |v| ＞ 1.15", "b"),
        "　→ 画面外（はみ出しが大きい向き）",
        ("② |u| ＜ 0.35 かつ |v| ＜ 0.35", "b"),
        "　→ 画面中央",
        ("③ それ以外", "b"),
        "　→ u・v の符号で左上・右上・",
        "　　 左下・右下",
        ("④ 顔が 0.3 秒以上検出されない", "b"),
        "　→ 顔未検出",
        "",
        ("画面の端から 1.15 までは、はみ出しが", "sub"),
        ("小さいので隣の領域として扱う", "sub"),
    ], 22, 40)
    return svg(W, H, body)


# ---------------------------------------------------------------- 図4・図5: 実例（実機のキャリブレーション 1 回分）
# 数値は export_example.rb が実機の記録から書き出した example_data.json を使う
EYE_COLOR = "#2a78d6"   # 目の寄与
HEAD_COLOR = "#eb6834"  # 顔の向きの寄与（2色は色覚の多様性の検証済み）


def load_example():
    import json
    return json.loads((OUT / "example_data.json").read_text(encoding="utf-8"))


def fmt(x, digits=2):
    return f"{x:+.{digits}f}".replace("-", "−")


def figure4():
    data = load_example()
    W, H = 1800, 830
    zero, unit = 1030, 380            # u = 0 の位置と、u = 1 あたりの px
    X = lambda u: zero + u * unit
    body = ""
    # 凡例
    body += f'  <rect x="40" y="34" width="26" height="18" fill="{EYE_COLOR}"/>\n' + text(76, 50, "目の位置の寄与", 22)
    body += f'  <rect x="290" y="34" width="26" height="18" fill="{HEAD_COLOR}"/>\n' + text(326, 50, "顔の向きの寄与", 22)
    body += f'  <path d="M560,43 l11,-11 l11,11 l-11,11 z" fill="{INK}"/>\n' + text(592, 50, "予測した u（＋切片）", 22)
    # 画面中央と判定される範囲と軸
    top, bottom = 110, 640
    body += f'  <rect x="{X(-0.35)}" y="{top}" width="{X(0.35) - X(-0.35)}" height="{bottom - top}" fill="{REGION["center"]}" fill-opacity="0.12"/>\n'
    body += text(X(0), top - 14, "「画面中央」と判定される範囲（|u| ＜ 0.35）", 20, "sub", "middle")
    body += f'  <line x1="{X(0)}" y1="{top}" x2="{X(0)}" y2="{bottom}" stroke="{SUB}" stroke-width="2"/>\n'
    body += f'  <line x1="{X(-1.3)}" y1="{bottom}" x2="{X(1.3)}" y2="{bottom}" stroke="{SUB}" stroke-width="2"/>\n'
    for u in (-1, -0.5, 0, 0.5, 1):
        body += f'  <line x1="{X(u)}" y1="{bottom}" x2="{X(u)}" y2="{bottom + 8}" stroke="{SUB}" stroke-width="2"/>\n'
        body += text(X(u), bottom + 34, fmt(u, 1).replace("+0.0", "0").replace("−0.0", "0") if u == 0 else fmt(u, 1), 20, "sub", "middle")
    body += text(X(-1.3), bottom + 70, "← 画面の左", 20, "sub")
    body += text(X(1.3), bottom + 70, "画面の右 →", 20, "sub", "end")
    body += text(X(0), bottom + 70, "画面上の位置 u（中央 0・端 ±1）", 20, "sub", "middle")

    groups = [("left", "顔を左に向けたまま、中央の点を見る"), ("right", "顔を右に向けたまま、中央の点を見る")]
    names = {"with": ("顔の向きのステップあり", "（本手法）"), "without": ("顔の向きのステップなし", "（9点だけ）")}
    y = 140
    for pose, heading in groups:
        body += text(40, y + 10, heading, 24, "b")
        y += 34
        for model in ("with", "without"):
            c = next(r for r in data["contributions"] if r["pose"] == pose and r["model"] == model)
            n1, n2 = names[model]
            body += text(60, y + 24, n1, 22)
            body += text(60, y + 52, n2, 20, "sub")
            e, h, total = c["eye"], c["head"], c["total"]
            # 目の寄与（0 → e）と顔の寄与（e → e + h）を上下2段の棒で描く（滝グラフ）
            ey, hy, bh = y + 4, y + 34, 22
            x_a, x_b = sorted([X(0), X(e)])
            body += f'  <rect x="{x_a:.1f}" y="{ey}" width="{x_b - x_a:.1f}" height="{bh}" rx="4" fill="{EYE_COLOR}"/>\n'
            x_c, x_d = sorted([X(e), X(e + h)])
            body += f'  <rect x="{x_c:.1f}" y="{hy}" width="{x_d - x_c:.1f}" height="{bh}" rx="4" fill="{HEAD_COLOR}"/>\n'
            body += f'  <line x1="{X(e):.1f}" y1="{ey + bh}" x2="{X(e):.1f}" y2="{hy}" stroke="{SUB}" stroke-width="1.5" stroke-dasharray="3 3"/>\n'
            # 値のラベル（棒の外側）
            body += text(X(e) + (8 if e >= 0 else -8), ey + 18, "目 " + fmt(e), 18, "sub", "start" if e >= 0 else "end")
            hx_label = X(e + h) + (8 if h >= 0 else -8)
            body += text(hx_label, hy + 18, "顔 " + fmt(h), 18, "sub", "start" if h >= 0 else "end")
            # 予測（切片を含む）
            tx = X(total)
            body += f'  <path d="M{tx:.1f},{hy + bh + 2} l11,11 l-11,11 l-11,-11 z" fill="{INK}"/>\n'
            ok = abs(total) < 0.35
            verdict = "中央と判定 ✓" if ok else "中央の外と判定 ✗"
            body += text(1560, y + 30, "u = " + fmt(total), 24, "b")
            body += text(1560, y + 58, verdict, 21, "" if ok else "b")
            y += 96
        y += 26
    body += text(40, 770, "式：u ＝ β₁·z(目の位置) ＋ β₂·z(顔の向き) ＋ c。z は 9 点で標準化した値（顔を左に向けたとき z(顔の向き) ≈ −24）。", 18, "sub")
    body += text(40, 800, "顔の向きのステップがあると「顔が向いた分を目が打ち消す」関係を学習でき、顔を横に向けていても中央を見ていると正しく推定できる。", 18, "sub")
    return svg(W, H, body)


def figure5():
    data = load_example()
    W, H = 1600, 900
    cx, cy, ux, vy = 520, 440, 360, 225   # 画面は 16:10
    X = lambda u: cx + u * ux
    Y = lambda v: cy + v * vy
    body = ""
    # 画面と判定の境目
    body += f'  <rect x="{X(-1)}" y="{Y(-1)}" width="{X(1) - X(-1)}" height="{Y(1) - Y(-1)}" fill="#ffffff" stroke="{INK}" stroke-width="3"/>\n'
    body += f'  <rect x="{X(-CENTER_ZONE):.1f}" y="{Y(-CENTER_ZONE):.1f}" width="{X(CENTER_ZONE) - X(-CENTER_ZONE):.1f}" height="{Y(CENTER_ZONE) - Y(-CENTER_ZONE):.1f}" fill="{REGION["center"]}" fill-opacity="0.1" stroke="{LINE}" stroke-width="1.5"/>\n'
    for (x1, y1, x2, y2) in [(X(0), Y(-1), X(0), Y(-CENTER_ZONE)), (X(0), Y(CENTER_ZONE), X(0), Y(1)),
                             (X(-1), Y(0), X(-CENTER_ZONE), Y(0)), (X(CENTER_ZONE), Y(0), X(1), Y(0))]:
        body += f'  <line x1="{x1:.1f}" y1="{y1:.1f}" x2="{x2:.1f}" y2="{y2:.1f}" stroke="{LINE}" stroke-width="1.5"/>\n'
    for key, sx, sy, name in [("top_left", -1, -1, "左上"), ("top_right", 1, -1, "右上"), ("bottom_left", -1, 1, "左下"), ("bottom_right", 1, 1, "右下")]:
        body += text(X(sx * 0.9), Y(sy * 0.9) + 8, name, 20, "muted", "start" if sx < 0 else "end")
    body += text(X(0), Y(-CENTER_ZONE) + 26, "画面中央", 20, "muted", "middle")
    # 確認5点: 正解（白抜き）→ 予測（塗り）
    for v in data["validation"]:
        color = REGION[v["expect"]]
        tu, tv = v["target"]
        pu, pv = v["steps"]["final"]
        body += f'  <line x1="{X(tu):.1f}" y1="{Y(tv):.1f}" x2="{X(pu):.1f}" y2="{Y(pv):.1f}" stroke="{SUB}" stroke-width="2" stroke-dasharray="5 4"/>\n'
        body += f'  <circle cx="{X(tu):.1f}" cy="{Y(tv):.1f}" r="14" fill="#ffffff" stroke="{color}" stroke-width="5"/>\n'
        body += f'  <circle cx="{X(pu):.1f}" cy="{Y(pv):.1f}" r="10" fill="{color}" stroke="#ffffff" stroke-width="2.5"/>\n'
    # 右上の点の予測の過程（① 式 → ② 距離の補正 → ③ 頭の平行移動の補正）
    tr = next(v for v in data["validation"] if v["expect"] == "top_right")
    st = tr["steps"]
    pts = [st["formula"], st["distance"], st["final"]]
    for i, (pu, pv) in enumerate(pts[:2]):
        body += f'  <circle cx="{X(pu):.1f}" cy="{Y(pv):.1f}" r="6" fill="{SUB}"/>\n'
    for (a, b) in [(pts[1], pts[2])]:  # ① と ② はほぼ同じ位置なので、② → ③ だけ矢印で示す
        body += f'  <line x1="{X(a[0]):.1f}" y1="{Y(a[1]):.1f}" x2="{X(b[0]):.1f}" y2="{Y(b[1]):.1f}" stroke="{INK}" stroke-width="2.5" marker-end="url(#arrow)"/>\n'
    for label, (pu, pv), dx in [("①", pts[0], -26), ("②", pts[1], 14), ("③", pts[2], 16)]:
        body += text(X(pu) + dx, Y(pv) + 6, label, 20, "b")
    # 凡例
    ly = Y(1) + 56
    body += f'  <circle cx="{X(-1) + 14}" cy="{ly - 7}" r="11" fill="#ffffff" stroke="{SUB}" stroke-width="4"/>\n' + text(X(-1) + 34, ly, "確認用の点（正解の位置）", 20)
    body += f'  <circle cx="{X(-1) + 314}" cy="{ly - 7}" r="9" fill="{SUB}"/>\n' + text(X(-1) + 332, ly, "予測した位置（色は正解の領域）", 20)

    # 右側: 右上の点の過程
    rx = 960
    body += text(rx, 90, "「右上」の確認点の予測の過程", 26, "b")
    rows = [
        ("① 式で計算", f"({fmt(st['formula'][0])}, {fmt(st['formula'][1])})"),
        (f"② 距離の補正（×{st['scale']:.2f}）", f"({fmt(st['distance'][0])}, {fmt(st['distance'][1])})"),
        (f"③ 頭の平行移動の補正（{fmt(st['shift'][0])}, {fmt(st['shift'][1])}）", f"({fmt(st['final'][0])}, {fmt(st['final'][1])})"),
    ]
    y = 144
    for label, value in rows:
        body += text(rx, y, label, 22)
        body += text(rx + 40, y + 34, "→ (u, v) ＝ " + value, 22, "b")
        y += 82
    body += text(rx, y + 4, f"正解 ({fmt(tr['target'][0])}, {fmt(tr['target'][1])})・ずれ {tr['error']:.2f} →「右上」✓", 22)
    y += 76
    body += f'  <line x1="{rx}" y1="{y - 30}" x2="1570" y2="{y - 30}" stroke="{LINE}" stroke-width="2"/>\n'
    body += lines(rx, y + 6, [
        (f"確認 {data['hits']}/{data['total']} 点が正解、平均のずれ {data['mean_error']:.2f}", "b"),
        ("（ずれは画面中央〜端を 1 とした距離）", "sub"),
        "上下（v）のずれが左右（u）より大きい傾向",
        ("→ 目の上下の動きは小さく、上下の推定は", "sub"),
        ("　 左右より難しい", "sub"),
    ], 22, 38)
    body += text(40, 860, f"実機のキャリブレーション 1 回分（{data['recorded_at']}、画面 {data['viewport']['w']}×{data['viewport']['h']} px）", 18, "sub")
    return svg(W, H, body)


if __name__ == "__main__":
    for name, fn in [("fig1_system_overview", figure1), ("fig2_calibration", figure2), ("fig3_regions", figure3),
                     ("fig4_example_contributions", figure4), ("fig5_example_validation", figure5)]:
        path = OUT / f"{name}.svg"
        path.write_text(fn(), encoding="utf-8")
        print("wrote", path)
