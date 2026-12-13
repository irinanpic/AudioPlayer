#!/usr/bin/env python3
"""キャラクタースプライトの切り出し・透過処理・正規化およびドット絵生成ツール。

`スプライトイメージ.png` からのコマ切り出し、外周フラッドフィル＋エッジ色デコンタミネーション
による完全透過PNG化、外部生成画像のサイズ正規化、および最小構成キャラパック
`pixel_runner` のドット絵生成を一括・個別に実行できる。
"""

from __future__ import annotations

import argparse
from collections import deque
from dataclasses import dataclass
import json
from pathlib import Path
from typing import Iterable, Sequence

import numpy as np
from PIL import Image


# ---------------------------------------------------------------------------
# 定数・設定データ定義（データとロジックの分離）
# ---------------------------------------------------------------------------

TARGET_CANVAS_SIZE: int = 256
GRID_COLS: int = 6
GRID_ROWS: int = 5

# スプライトシート各セル (行, 列) と出力ファイル名の対応表
HORN_GIRL_CELL_MAP: tuple[tuple[int, int, str], ...] = (
    # 1行目: 通常走行 (6コマ)
    (0, 0, "run_01.png"),
    (0, 1, "run_02.png"),
    (0, 2, "run_03.png"),
    (0, 3, "run_04.png"),
    (0, 4, "run_05.png"),
    (0, 5, "run_06.png"),
    # 2行目: 待機・休憩 (4コマ)
    (1, 0, "idle_01.png"),
    (1, 1, "sleep_01.png"),
    (1, 2, "tea_01.png"),
    (1, 3, "idle_02.png"),
    # 3行目: つまづき (4コマ)
    (2, 0, "stumble_01.png"),
    (2, 1, "stumble_02.png"),
    (2, 2, "stumble_03.png"),
    (2, 3, "stumble_04.png"),
    # 4行目: 居眠り・慌てて起きる (4コマ)
    (3, 0, "sleep_02.png"),
    (3, 1, "wake_panic_01.png"),
    (3, 2, "wake_panic_02.png"),
    (3, 3, "wake_panic_03.png"),
    # 5行目: ジャンプ・曲送り (4コマ)
    (4, 0, "jump_01.png"),
    (4, 1, "jump_02.png"),
    (4, 2, "jump_03.png"),
    (4, 3, "jump_04.png"),
)


# 外部生成された左右2コマ画像のマッピング
# (元画像名, 左出力名, 右出力名, 高さ比率, 下余白比率, 左半分の内部背景シード, 右半分の内部背景シード)
HORN_GIRL_EXTRA_PAIRS: tuple[
    tuple[
        str,
        str,
        str,
        float,
        float,
        tuple[tuple[int, int], ...],
        tuple[tuple[int, int], ...],
    ],
    ...,
] = (
    ("raw_look.jpg", "look_01.png", "look_02.png", 0.898, 0.035, (), ((235, 477),)),
    ("raw_dash.jpg", "dash_01.png", "dash_02.png", 0.898, 0.035, ((277, 444),), ((267, 440),)),
    ("raw_yawn.jpg", "yawn_01.png", "yawn_02.png", 0.855, 0.031, (), ()),
)


@dataclass(frozen=True)
class AlphaCleanupConfig:
    """透過エッジのクリーンアップ設定。

    @property noise_alpha_threshold 微小な透過ノイズを0にする閾値
    @property solid_alpha_threshold 確実な前景とみなすアルファ閾値
    @property bleed_passes エッジ色伝播の反復回数
    @property bg_color_threshold 外周フラッドフィルで背景とみなすRGB輝度下限
    @property bg_chroma_tolerance 背景の無彩色許容差 (max(RGB) - min(RGB))
    @property feather_distance_px 背景境界からのアンチエイリアス半透明化幅
    """

    noise_alpha_threshold: int = 4
    solid_alpha_threshold: int = 215
    bleed_passes: int = 4
    bg_color_threshold: int = 232
    bg_chroma_tolerance: int = 22
    feather_distance_px: int = 2


DEFAULT_CLEANUP = AlphaCleanupConfig()


# ---------------------------------------------------------------------------
# 透過・エッジ処理ヘルパー
# ---------------------------------------------------------------------------


def decontaminate_edges(
    rgba: np.ndarray,
    cfg: AlphaCleanupConfig = DEFAULT_CLEANUP,
) -> np.ndarray:
    """半透明エッジ画素の背景色フリンジを除去し、完全透過ノイズを消去する。

    元のスプライトシート等では半透明境界画素（0 < alpha < 215）に白や薄灰色の
    背景色が混ざっており、ダークモードUI上で白枠・薄フリンジとして目立つ。
    近傍の不透明画素から前景色（RGB）を段階的に伝播させることで、
    アンチエイリアスの滑らかさを保ったままフリンジのみを除去する。

    @param rgba HxWx4 の uint8 RGBA 配列
    @param cfg クリーンアップ閾値設定
    @return フリンジ除去済み HxWx4 の uint8 RGBA 配列
    """
    out = rgba.copy()
    alpha = out[:, :, 3]

    # 微小ノイズを完全透過化
    noise_mask = alpha <= cfg.noise_alpha_threshold
    out[noise_mask] = 0

    rgb = out[:, :, :3].astype(np.float32)
    valid = alpha >= cfg.solid_alpha_threshold

    # 不透明画素の色を周囲の半透明境界へ近傍伝播（モルフォロジー膨張）
    shifts = (
        (-1, 0),
        (1, 0),
        (0, -1),
        (0, 1),
        (-1, -1),
        (-1, 1),
        (1, -1),
        (1, 1),
    )
    h, w = alpha.shape
    propagated_rgb = rgb.copy()
    propagated_valid = valid.copy()

    for _ in range(cfg.bleed_passes):
        need = (~propagated_valid) & (alpha > cfg.noise_alpha_threshold)
        if not np.any(need):
            break
        acc_rgb = np.zeros_like(propagated_rgb)
        acc_cnt = np.zeros((h, w), dtype=np.float32)

        for dy, dx in shifts:
            src_y0 = max(0, -dy)
            src_y1 = h - max(0, dy)
            src_x0 = max(0, -dx)
            src_x1 = w - max(0, dx)

            dst_y0 = max(0, dy)
            dst_y1 = h - max(0, -dy)
            dst_x0 = max(0, dx)
            dst_x1 = w - max(0, -dx)

            v_slice = propagated_valid[src_y0:src_y1, src_x0:src_x1]
            c_slice = propagated_rgb[src_y0:src_y1, src_x0:src_x1]
            weight = 1.0 if (dy == 0 or dx == 0) else 0.7071
            acc_rgb[dst_y0:dst_y1, dst_x0:dst_x1] += c_slice * (
                v_slice[:, :, None] * weight
            )
            acc_cnt[dst_y0:dst_y1, dst_x0:dst_x1] += v_slice * weight

        fillable = need & (acc_cnt > 0)
        if not np.any(fillable):
            break
        propagated_rgb[fillable] = (
            acc_rgb[fillable] / acc_cnt[fillable, None]
        )
        propagated_valid[fillable] = True

    # 元の半透明領域に対し、伝播色が求まった箇所を差し替える
    semi_mask = (alpha > cfg.noise_alpha_threshold) & (
        alpha < cfg.solid_alpha_threshold
    )
    replace_mask = semi_mask & propagated_valid
    out[:, :, :3][replace_mask] = np.clip(
        np.rint(propagated_rgb[replace_mask]), 0, 255
    ).astype(np.uint8)

    # 完全透過領域のRGBをゼロクリアしてPNG圧縮効率と安全性を向上
    out[out[:, :, 3] == 0] = 0
    return out


def remove_white_background_floodfill(
    img: Image.Image,
    cfg: AlphaCleanupConfig = DEFAULT_CLEANUP,
    extra_seeds: Sequence[tuple[int, int]] = (),
) -> Image.Image:
    """外周フラッドフィルとエッジ半透明処理により単色白背景を完全透過化する。

    キャラクター内部の白（ケープ、ティーカップ、白目など）を保護するため、
    画像外周4辺の背景候補画素（および明示指定された閉じた背景ポケットのシード座標）
    からのみ4近傍フラッドフィルを行う。
    その後、背景と前景の境界画素に対して輝度ベースのアンチエイリアス半透明化と
    エッジ色デコンタミネーションを適用する。

    @param img 入力PIL画像（RGBまたはRGBA）
    @param cfg 背景判定・境界処理設定
    @param extra_seeds 輪郭等に囲まれた背景ポケット用の追加シード座標 `(x, y)` の列
    @return 背景が完全透過されたRGBA画像
    """
    rgba = np.array(img.convert("RGBA"), dtype=np.uint8)
    h, w, _ = rgba.shape
    rgb = rgba[:, :, :3].astype(np.int16)

    # 既に大半が透明な画像の場合は、背景除去をスキップしフリンジ除去のみ行う
    if np.mean(rgba[:, :, 3] <= cfg.noise_alpha_threshold) > 0.20:
        cleaned = decontaminate_edges(rgba, cfg)
        return Image.fromarray(cleaned, mode="RGBA")

    # 外周からフラッドフィルするための背景色サンプル（4隅の中央値）
    corners = np.array(
        [rgb[0, 0], rgb[0, w - 1], rgb[h - 1, 0], rgb[h - 1, w - 1]],
        dtype=np.float32,
    )
    bg_ref = np.median(corners, axis=0)

    max_ch = np.max(rgb, axis=2)
    min_ch = np.min(rgb, axis=2)
    dist_to_ref = np.linalg.norm(rgb.astype(np.float32) - bg_ref[None, None, :], axis=2)

    is_bg_candidate = (
        (min_ch >= cfg.bg_color_threshold - 15)
        & ((max_ch - min_ch) <= cfg.bg_chroma_tolerance + 10)
        & (dist_to_ref <= 45.0)
    )

    bg_mask = np.zeros((h, w), dtype=bool)
    queue: deque[tuple[int, int]] = deque()

    def try_push(py: int, px: int) -> None:
        if not bg_mask[py, px] and is_bg_candidate[py, px]:
            bg_mask[py, px] = True
            queue.append((py, px))

    for x in range(w):
        try_push(0, x)
        try_push(h - 1, x)
    for y in range(h):
        try_push(y, 0)
        try_push(y, w - 1)
    for sx, sy in extra_seeds:
        if 0 <= sy < h and 0 <= sx < w:
            try_push(sy, sx)

    while queue:
        cy, cx = queue.popleft()
        for dy, dx in ((-1, 0), (1, 0), (0, -1), (0, 1)):
            ny, nx = cy + dy, cx + dx
            if 0 <= ny < h and 0 <= nx < w:
                if not bg_mask[ny, nx] and is_bg_candidate[ny, nx]:
                    bg_mask[ny, nx] = True
                    queue.append((ny, nx))

    # 背景領域を alpha=0 に設定
    alpha = rgba[:, :, 3].astype(np.float32)
    alpha[bg_mask] = 0.0

    # 背景マスクを1px・2px膨張させて境界の白混じりピクセルに半透明アルファを付与
    frontier = bg_mask.copy()
    for step in range(1, cfg.feather_distance_px + 1):
        expanded = np.zeros_like(frontier)
        expanded[1:, :] |= frontier[:-1, :]
        expanded[:-1, :] |= frontier[1:, :]
        expanded[:, 1:] |= frontier[:, :-1]
        expanded[:, :-1] |= frontier[:, 1:]
        expanded[1:, 1:] |= frontier[:-1, :-1]
        expanded[:-1, :-1] |= frontier[1:, 1:]
        expanded[1:, :-1] |= frontier[:-1, 1:]
        expanded[:-1, 1:] |= frontier[1:, :-1]

        ring = expanded & (~bg_mask) & (~frontier)
        if not np.any(ring):
            break

        # 背景に近い高輝度・低彩度ほど透明に近づける
        ring_dist = dist_to_ref[ring]
        # step 1 は厳しめ、step 2 はやや緩め
        soft_limit = 75.0 if step == 1 else 40.0
        new_alpha = np.clip((ring_dist - 12.0) / soft_limit, 0.0, 1.0) * 255.0
        alpha[ring] = np.minimum(alpha[ring], new_alpha)
        frontier |= ring

    rgba[:, :, 3] = np.clip(np.rint(alpha), 0, 255).astype(np.uint8)
    cleaned = decontaminate_edges(rgba, cfg)
    return Image.fromarray(cleaned, mode="RGBA")


# ---------------------------------------------------------------------------
# スプライトシート切り出し＆単体正規化
# ---------------------------------------------------------------------------


def normalize_to_canvas(
    img: Image.Image,
    canvas_size: int = TARGET_CANVAS_SIZE,
    bottom_margin_ratio: float = 0.032,
    fill_height_ratio: float = 0.90,
) -> Image.Image:
    """透過済みスプライトを指定サイズの正方形キャンバスに底面基準で正規化する。

    シークバー上を走る際に足元が浮いたりサイズが不揃いになったりしないよう、
    不透明領域のバウンディングボックスを算出し、下端を一定の余白位置に揃えて配置する。

    @param img 透過済みRGBA画像
    @param canvas_size 出力正方形サイズ（px）
    @param bottom_margin_ratio キャンバス下端からの足元余白比率
    @param fill_height_ratio キャラクター高さの目標占有比率
    @return 正規化された正方形RGBA画像
    """
    arr = np.array(img.convert("RGBA"))
    alpha = arr[:, :, 3]
    ys, xs = np.where(alpha > 8)
    if len(ys) == 0:
        return Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))

    x0, x1 = int(xs.min()), int(xs.max()) + 1
    y0, y1 = int(ys.min()), int(ys.max()) + 1
    cropped = img.crop((x0, y0, x1, y1))

    cw, ch = cropped.size
    max_h = int(round(canvas_size * fill_height_ratio))
    max_w = int(round(canvas_size * 0.94))
    scale = min(max_h / ch, max_w / cw)

    new_w = max(1, int(round(cw * scale)))
    new_h = max(1, int(round(ch * scale)))
    resized = cropped.resize((new_w, new_h), Image.Resampling.LANCZOS)

    canvas = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    paste_x = (canvas_size - new_w) // 2
    bottom_margin = int(round(canvas_size * bottom_margin_ratio))
    paste_y = max(0, canvas_size - bottom_margin - new_h)
    canvas.paste(resized, (paste_x, paste_y), resized)
    return canvas


def slice_horn_girl_sheet(
    sheet_path: Path,
    output_dir: Path,
    canvas_size: int = TARGET_CANVAS_SIZE,
) -> list[Path]:
    """`スプライトイメージ.png` を解析して22コマを切り出し、完全透過PNGとして保存する。

    元のセル配置（6x5均等グリッド）の相対位置・接地ライン・ジャンプ高さの差分を
    そのまま維持するため、各セルを共通の正方形トリミング枠で切り出してから
    `canvas_size` にリサイズし、最後にエッジ色デコンタミネーションを適用する。

    @param sheet_path 入力スプライトシートのパス
    @param output_dir 出力先ディレクトリ（`assets/characters/horn_girl`）
    @param canvas_size 出力PNGの一辺ピクセル数
    @return 生成されたPNGファイルパスのリスト
    """
    sheet = Image.open(sheet_path).convert("RGBA")
    width, height = sheet.size
    print(f"[解析] スプライトシート: {sheet_path.name} ({width}x{height}, mode={sheet.mode})")

    output_dir.mkdir(parents=True, exist_ok=True)
    cell_w = width / GRID_COLS
    cell_h = height / GRID_ROWS

    # 各セル内の余白を均等に保ちつつ接地ラインを下端に近づける共通切り出し窓 (360x360)
    # 事前解析により全セルの縦幅が y=15..351、横幅が x=10..361 に収まることを確認済み
    crop_size = 360
    created_files: list[Path] = []

    for row, col, filename in HORN_GIRL_CELL_MAP:
        cx0 = int(round(col * cell_w))
        cy0 = int(round(row * cell_h))
        cx1 = int(round((col + 1) * cell_w))
        cy1 = int(round((row + 1) * cell_h))
        cell_img = sheet.crop((cx0, cy0, cx1, cy1))

        # まず元解像度でフリンジ除去を実施してからリサイズすると細線が綺麗に保たれる
        cleaned_arr = decontaminate_edges(np.array(cell_img), DEFAULT_CLEANUP)
        cleaned_cell = Image.fromarray(cleaned_arr, mode="RGBA")

        cw_px, ch_px = cleaned_cell.size
        left = max(0, (cw_px - crop_size) // 2)
        top = max(0, (ch_px - crop_size) // 2 - 4)
        right = min(cw_px, left + crop_size)
        bottom = min(ch_px, top + crop_size)

        square_cell = cleaned_cell.crop((left, top, right, bottom))
        normalized = square_cell.resize(
            (canvas_size, canvas_size), Image.Resampling.LANCZOS
        )

        # リサイズ後の極小アルファノイズを再クリア
        final_arr = np.array(normalized)
        final_arr[final_arr[:, :, 3] <= 2] = 0
        out_img = Image.fromarray(final_arr, mode="RGBA")

        out_path = output_dir / filename
        out_img.save(out_path, format="PNG", optimize=True)
        created_files.append(out_path)
        print(f"  -> 生成: {out_path.name} ({out_img.size[0]}x{out_img.size[1]})")

    return created_files


def process_generated_frames(
    pairs: Sequence[tuple[Path, Path]],
    canvas_size: int = TARGET_CANVAS_SIZE,
) -> list[Path]:
    """外部生成された単体差分画像群を透過化＆正規化して保存する。

    @param pairs `(入力ファイルパス, 出力ファイルパス)` のシーケンス
    @param canvas_size 出力PNGの一辺ピクセル数
    @return 保存された出力パスのリスト
    """
    saved: list[Path] = []
    for src_path, dst_path in pairs:
        img = Image.open(src_path)
        transparent = remove_white_background_floodfill(img, DEFAULT_CLEANUP)
        normalized = normalize_to_canvas(
            transparent,
            canvas_size=canvas_size,
            bottom_margin_ratio=0.035,
            fill_height_ratio=0.898,
        )
        dst_path.parent.mkdir(parents=True, exist_ok=True)
        normalized.save(dst_path, format="PNG", optimize=True)
        saved.append(dst_path)
        print(f"  -> 正規化保存: {dst_path} ({normalized.size[0]}x{normalized.size[1]})")
    return saved


def process_generated_pair_sheets(
    raw_dir: Path,
    output_dir: Path,
    canvas_size: int = TARGET_CANVAS_SIZE,
) -> list[Path]:
    """左右2コマ横並びの外部生成画像（Nano Banana出力）を切り出し・透過化・正規化する。

    各画像を中央で左右2分割し、外周フラッドフィル＋エッジ色デコンタミネーションと
    `horn_girl` 基準の高さ・接地位置でのキャンバス正規化を行って保存する。

    @param raw_dir 元画像ディレクトリ（`tools/raw_generated`）
    @param output_dir 出力先ディレクトリ（`assets/characters/horn_girl`）
    @param canvas_size 出力PNGの一辺ピクセル数
    @return 保存された出力パスのリスト
    """
    saved: list[Path] = []
    output_dir.mkdir(parents=True, exist_ok=True)

    for (
        src_name,
        left_name,
        right_name,
        fill_h,
        bottom_m,
        left_seeds,
        right_seeds,
    ) in HORN_GIRL_EXTRA_PAIRS:
        src_path = raw_dir / src_name
        if not src_path.exists():
            raise FileNotFoundError(f"追加生成画像が見つかりません: {src_path}")

        sheet = Image.open(src_path)
        w, h = sheet.size
        mid_x = w // 2
        halves = (
            (sheet.crop((0, 0, mid_x, h)), left_name, left_seeds),
            (sheet.crop((mid_x, 0, w, h)), right_name, right_seeds),
        )
        for half_img, out_name, seeds in halves:
            transparent = remove_white_background_floodfill(
                half_img, DEFAULT_CLEANUP, extra_seeds=seeds
            )
            normalized = normalize_to_canvas(
                transparent,
                canvas_size=canvas_size,
                bottom_margin_ratio=bottom_m,
                fill_height_ratio=fill_h,
            )
            out_path = output_dir / out_name
            normalized.save(out_path, format="PNG", optimize=True)
            saved.append(out_path)
            print(f"  -> 追加差分生成: {out_path.name} ({normalized.size[0]}x{normalized.size[1]})")

    return saved


# ---------------------------------------------------------------------------
# 最小構成キャラパック pixel_runner 生成（フォールバック検証用）
# ---------------------------------------------------------------------------


def _draw_pixel_grid(
    grid: Sequence[str],
    palette: dict[str, tuple[int, int, int, int]],
    canvas_size: int = 128,
) -> Image.Image:
    """ドット絵の文字列グリッドからアンチエイリアス無しの鮮明な透過PNGを生成する。

    @param grid 16x16等の文字グリッド
    @param palette 文字とRGBAタプルのマッピング
    @param canvas_size 拡大後の正方形キャンバスサイズ
    @return 拡大されたドット絵RGBA画像
    """
    gh = len(grid)
    gw = len(grid[0])
    small = Image.new("RGBA", (gw, gh), (0, 0, 0, 0))
    px = small.load()
    for y, row in enumerate(grid):
        for x, ch in enumerate(row):
            if ch in palette:
                px[x, y] = palette[ch]
    return small.resize((canvas_size, canvas_size), Image.Resampling.NEAREST)


def _build_pixel_runner_background(
    width: int = 800,
    height: int = 600,
    pixel_scale: int = 4,
) -> Image.Image:
    """深紺〜エメラルドのレトロドット風星空・夜景シルエット背景を生成する。

    UI上のテキスト可読性を損なわない落ち着いた輝度とコントラストに抑え、
    ディザリングされた夜空グラデーション・星々・遠景山並み・夜景ビル群を描く。

    @param width 出力画像幅（px）
    @param height 出力画像高さ（px）
    @param pixel_scale ドット拡大倍率
    @return 生成されたRGB PNG用PIL画像
    """
    gw = max(1, width // pixel_scale)
    gh = max(1, height // pixel_scale)
    img = Image.new("RGB", (gw, gh), (8, 16, 28))
    px = img.load()

    # 深紺〜ダークエメラルドのディザリング夜空グラデーション
    sky_stops: tuple[tuple[int, int, int], ...] = (
        (8, 16, 28),    # #08101C
        (10, 22, 34),
        (12, 30, 38),
        (13, 36, 33),   # #0D2421
        (11, 24, 29),
    )
    for y in range(gh):
        t = (y / max(1, gh - 1)) * (len(sky_stops) - 1)
        idx = min(len(sky_stops) - 2, int(t))
        frac = t - idx
        c0 = sky_stops[idx]
        c1 = sky_stops[idx + 1]
        for x in range(gw):
            # 2x2ベイヤー風ディザリングでレトロドット感を演出
            bayer = ((x & 1) * 2 + (y & 1)) * 0.25 + 0.125
            use_next = frac > bayer
            col = c1 if use_next else c0
            px[x, y] = col

    # 決定論的疑似乱数で星と十字キラ星を配置（輝度は控えめ）
    rng = np.random.default_rng(20261212)
    star_colors = (
        (36, 68, 86),
        (48, 96, 108),
        (26, 128, 106),
        (92, 168, 158),
    )
    for _ in range(95):
        sx = int(rng.integers(2, gw - 2))
        sy = int(rng.integers(2, int(gh * 0.65)))
        sc = star_colors[int(rng.integers(0, len(star_colors)))]
        px[sx, sy] = sc

    # 控えめな十字星（エメラルド／淡シアン）
    for cx, cy, col in (
        (34, 24, (74, 178, 152)),
        (142, 18, (86, 160, 178)),
        (172, 42, (62, 152, 134)),
        (84, 34, (68, 136, 154)),
    ):
        if 1 <= cx < gw - 1 and 1 <= cy < gh - 1:
            px[cx, cy] = (146, 224, 206)
            dim = (col[0] // 2 + 10, col[1] // 2 + 18, col[2] // 2 + 18)
            px[cx - 1, cy] = dim
            px[cx + 1, cy] = dim
            px[cx, cy - 1] = dim
            px[cx, cy + 1] = dim

    # 遠景の暗い山並みシルエット
    for x in range(gw):
        ridge_y = int(
            gh * 0.64
            + np.sin(x * 0.045) * 8.0
            + np.cos(x * 0.11 + 1.2) * 4.0
        )
        for y in range(max(0, ridge_y), gh):
            px[x, y] = (9, 21, 26)

    # 中景のレトロ夜景ビルシルエット（画面下部）
    bx = 0
    while bx < gw:
        bw = int(rng.integers(7, 15))
        bh = int(rng.integers(14, 34))
        top_y = gh - bh
        b_col = (6, 13, 20) if (bx // 9) % 2 == 0 else (7, 16, 22)
        for x in range(bx, min(gw, bx + bw)):
            for y in range(max(0, top_y), gh):
                px[x, y] = b_col
        # さりげないエメラルド／シアン窓明かり
        for wy in range(top_y + 3, gh - 4, 4):
            for wx in range(bx + 2, min(gw - 1, bx + bw - 2), 3):
                if rng.random() < 0.24:
                    px[wx, wy] = (16, 138, 102) if rng.random() < 0.65 else (42, 108, 132)
        bx += bw + int(rng.integers(0, 3))

    # 最前景の地面ライン
    for x in range(gw):
        for y in range(gh - 5, gh):
            px[x, y] = (5, 10, 16)
        if x % 6 < 3:
            px[x, gh - 5] = (12, 48, 42)

    return img.resize((width, height), Image.Resampling.NEAREST)


def optimize_background_image(
    src_path: Path,
    dst_path: Path,
    target_width: int = 1024,
) -> Path:
    """外部生成された背景画像を指定幅へリサイズ・最適化してPNG保存する。

    @param src_path 入力画像パス
    @param dst_path 出力PNGパス
    @param target_width 目標最大幅（px）
    @return 保存された出力パス
    """
    img = Image.open(src_path).convert("RGB")
    w, h = img.size
    if w > target_width:
        new_h = max(1, int(round(h * (target_width / w))))
        img = img.resize((target_width, new_h), Image.Resampling.LANCZOS)
    dst_path.parent.mkdir(parents=True, exist_ok=True)
    img.save(dst_path, format="PNG", optimize=True)
    print(f"  -> 背景最適化保存: {dst_path} ({img.size[0]}x{img.size[1]})")
    return dst_path


def build_pixel_runner_pack(output_dir: Path) -> list[Path]:
    """フォールバック検証兼キャラクター切替用の最小構成パック `pixel_runner` を生成する。

    `run_01.png`〜`run_04.png` と `idle_01.png`〜`idle_02.png`、および
    `variants` / `events` を持たない最小 `character.json` を作成する。

    @param output_dir 出力先ディレクトリ（`assets/characters/pixel_runner`）
    @return 生成された全ファイルパスのリスト
    """
    output_dir.mkdir(parents=True, exist_ok=True)
    palette: dict[str, tuple[int, int, int, int]] = {
        ".": (0, 0, 0, 0),
        "K": (42, 48, 66, 255),      # 輪郭線（視認性の高い濃紺）
        "W": (245, 248, 255, 255),   # ハイライト・目・靴底
        "C": (86, 207, 225, 255),    # シアン（ジャケット・ヘッドホン）
        "D": (52, 138, 178, 255),    # 影シアン
        "S": (255, 214, 175, 255),   # 肌色
        "H": (255, 118, 118, 255),   # スカーフ・アクセント（コーラル）
        "P": (72, 82, 112, 255),     # パンツ
        "Y": (255, 216, 102, 255),   # 音符・アクセント
    }

    # 16x16 ドット絵フレーム定義（右向きランナー、全フレーム14行目接地で統一）
    frames: dict[str, list[str]] = {
        "run_01.png": [
            "......KKKKK.....",
            ".....KCCCCCK....",
            "....KCCWWCCCK...",
            "....KCDSSSSSK...",
            "....KCDSSSKWK...",
            ".....KSSSSSK....",
            "..KKKKHHHHHK....",
            ".KHHHKCCCCCK....",
            "....KCCCCCCKSK..",
            "....KDDCCCCKK...",
            ".....KPPPPK.....",
            "....KPP..PPK....",
            "...KPPK...KPPK..",
            "..KWWK.....KWWK.",
            "..KKK.......KKK.",
            "................",
        ],
        "run_02.png": [
            "................",
            "......KKKKK.....",
            ".....KCCCCCK....",
            "....KCCWWCCCK...",
            "....KCDSSSSSK...",
            "....KCDSSSKWK...",
            ".....KSSSSSK....",
            "...KKKHHHHHK....",
            "..KHHKCCCCCK....",
            ".....KCCCCCK....",
            ".....KPPPPK.....",
            ".....KPPPPK.....",
            "....KPPKKPPK....",
            "....KWWKKWWK....",
            ".....KK..KK.....",
            "................",
        ],
        "run_03.png": [
            "......KKKKK.....",
            ".....KCCCCCK....",
            "....KCCWWCCCK...",
            "....KCDSSSSSK...",
            "....KCDSSSKWK...",
            ".....KSSSSSK....",
            "..KKKKHHHHHK....",
            ".KHHHKCCCCCK....",
            "....KCCCCCCCK...",
            "...KSKCCCCKK....",
            ".....KPPPPK.....",
            "....KPP..PPK....",
            "....KPK...KPPK..",
            "...KWWK....KWWK.",
            "...KKK......KKK.",
            "................",
        ],
        "run_04.png": [
            "................",
            "......KKKKK.....",
            ".....KCCCCCK....",
            "....KCCWWCCCK...",
            "....KCDSSSSSK...",
            "....KCDSSSKWK...",
            ".....KSSSSSK....",
            "...KKKHHHHHK....",
            "..KHHKCCCCCK....",
            ".....KCCCCCK....",
            ".....KPPPPK.....",
            "....KPPPPPPK....",
            "....KPP..PPK....",
            "....KWWK.KWWK...",
            "....KKK...KKK...",
            "................",
        ],
        "idle_01.png": [
            "................",
            ".....KKKKKK.....",
            "....KCCCCCCK....",
            "...KCCWWWWCCK...",
            "...KCDSSSSSCK...",
            "...KCDSSKWKCK...",
            "....KSSSSSSK....",
            "....KHHHHHHK....",
            "...KCCCCCCCCK...",
            "..KSKCCCCCCKSK..",
            "..KKKPPPPPPKKK..",
            "....KPP..PPK....",
            "....KPP..PPK....",
            "...KWWK..KWWK...",
            "...KKK....KKK...",
            "................",
        ],
        "idle_02.png": [
            "............YY..",
            "...........Y..Y.",
            ".....KKKKKK.Y...",
            "....KCCCCCCK....",
            "...KCCWWWWCCK...",
            "...KCDSSSSSCK...",
            "...KCDSSKWKCK...",
            "....KSSSSSSK....",
            "....KHHHHHHK....",
            "...KCCCCCCCCK...",
            "..KSKCCCCCCKSK..",
            "..KKKPPPPPPKKK..",
            "....KPP..PPK....",
            "...KWWK..KWWK...",
            "...KKK....KKK...",
            "................",
        ],
    }

    created: list[Path] = []
    for name, grid in frames.items():
        img = _draw_pixel_grid(grid, palette, canvas_size=128)
        out_path = output_dir / name
        img.save(out_path, format="PNG", optimize=True)
        created.append(out_path)
        print(f"  -> pixel_runner 生成: {out_path.name} ({img.size[0]}x{img.size[1]})")

    bg_img = _build_pixel_runner_background(width=800, height=600, pixel_scale=4)
    bg_path = output_dir / "bg.png"
    bg_img.save(bg_path, format="PNG", optimize=True)
    created.append(bg_path)
    print(f"  -> pixel_runner 背景生成: {bg_path.name} ({bg_img.size[0]}x{bg_img.size[1]})")

    config = {
        "id": "pixel_runner",
        "name": "ドットランナー（軽量）",
        "default_fps": 8,
        "states": {
            "run": {
                "frames": ["run_01.png", "run_02.png", "run_03.png", "run_04.png"],
                "loop": True,
            },
            "idle": {
                "frames": ["idle_01.png", "idle_02.png"],
                "loop": True,
            },
        },
        "background": {
            "image": "bg.png",
            "gradient_colors": ["#08101C", "#0D2421", "#0B101B"],
            "accent_color": "#10D683",
            "dark_overlay_opacity": 0.45,
            "light_overlay_opacity": 0.65,
        },
    }
    json_path = output_dir / "character.json"
    json_path.write_text(
        json.dumps(config, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    created.append(json_path)
    print(f"  -> pixel_runner 設定生成: {json_path}")
    return created


# ---------------------------------------------------------------------------
# CLI エントリポイント
# ---------------------------------------------------------------------------


def parse_args(argv: Iterable[str] | None = None) -> argparse.Namespace:
    """コマンドライン引数を解析する。

    @param argv 引数リスト（テスト時に差し替え可能）
    @return 解析済みNamespace
    """
    parser = argparse.ArgumentParser(
        description="キャラクタースプライト切り出し・背景透過・正規化ツール"
    )
    parser.add_argument(
        "--sheet",
        type=Path,
        default=Path("スプライトイメージ.png"),
        help="切り出し元のスプライトシートPNG",
    )
    parser.add_argument(
        "--horn-dir",
        type=Path,
        default=Path("assets/characters/horn_girl"),
        help="horn_girl の出力先ディレクトリ",
    )
    parser.add_argument(
        "--pixel-dir",
        type=Path,
        default=Path("assets/characters/pixel_runner"),
        help="pixel_runner の出力先ディレクトリ",
    )
    parser.add_argument(
        "--size",
        type=int,
        default=TARGET_CANVAS_SIZE,
        help="horn_girl の出力正方形キャンバスサイズ（px）",
    )
    parser.add_argument(
        "--skip-sheet",
        action="store_true",
        help="スプライトシートの切り出しをスキップする",
    )
    parser.add_argument(
        "--build-pixel-runner",
        action="store_true",
        help="最小構成キャラクター pixel_runner を生成する",
    )
    parser.add_argument(
        "--raw-dir",
        type=Path,
        default=Path("tools/raw_generated"),
        help="追加生成された左右2コマ画像の格納ディレクトリ",
    )
    parser.add_argument(
        "--process-raw-pairs",
        action="store_true",
        help="raw_generated 内の2コマ画像（look/dash/yawn）を切り出し・透過・正規化する",
    )
    parser.add_argument(
        "--process-bg",
        nargs="+",
        metavar="SRC=DST",
        help="背景画像を幅1024pxへリサイズ・最適化してPNG保存する",
    )
    parser.add_argument(
        "--process-extra",
        nargs="+",
        metavar="SRC=DST",
        help="追加生成画像を背景透過＆正規化する（例: raw/look_01.png=assets/characters/horn_girl/look_01.png）",
    )
    return parser.parse_args(list(argv) if argv is not None else None)


def main(argv: Iterable[str] | None = None) -> int:
    """メイン処理。

    @param argv 引数リスト
    @return 終了コード
    """
    args = parse_args(argv)

    if not args.skip_sheet:
        if not args.sheet.exists():
            raise FileNotFoundError(f"スプライトシートが見つかりません: {args.sheet}")
        slice_horn_girl_sheet(args.sheet, args.horn_dir, canvas_size=args.size)

    if args.build_pixel_runner:
        build_pixel_runner_pack(args.pixel_dir)

    if args.process_raw_pairs:
        process_generated_pair_sheets(args.raw_dir, args.horn_dir, canvas_size=args.size)

    if args.process_bg:
        for item in args.process_bg:
            if "=" not in item:
                raise ValueError(f"--process-bg の書式が不正です（SRC=DST）: {item}")
            src_str, dst_str = item.split("=", 1)
            optimize_background_image(Path(src_str), Path(dst_str), target_width=1024)

    if args.process_extra:
        pairs: list[tuple[Path, Path]] = []
        for item in args.process_extra:
            if "=" not in item:
                raise ValueError(f"--process-extra の書式が不正です（SRC=DST）: {item}")
            src_str, dst_str = item.split("=", 1)
            pairs.append((Path(src_str), Path(dst_str)))
        process_generated_frames(pairs, canvas_size=args.size)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
