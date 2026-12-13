#!/usr/bin/env python3
"""「StepTune」アプリアイコン生成・クリーンアップツール。

元画像 `tools/raw_generated/app_icon_source.webp` の外周ノイズを
フラッドフィルで除去してマスターPNG（1024x1024）を生成し、
Windows用マルチ解像度ICO・Android用レガシーPNGおよびAdaptive Icon一式を出力する。
"""

from __future__ import annotations

import argparse
from collections import deque
from dataclasses import dataclass
from io import BytesIO
from pathlib import Path
import struct
from typing import Iterable

import numpy as np
from PIL import Image


# ---------------------------------------------------------------------------
# 定数・設定データ定義（データとロジックの分離）
# ---------------------------------------------------------------------------

DEFAULT_SOURCE_PATH = Path("tools/raw_generated/app_icon_source.webp")
DEFAULT_MASTER_PATH = Path("assets/icons/app_icon_master.png")
DEFAULT_WINDOWS_ICO_PATH = Path("windows/runner/resources/app_icon.ico")
DEFAULT_ANDROID_RES_DIR = Path("android/app/src/main/res")

# Windows ICO に格納するマルチ解像度一覧
WINDOWS_ICO_SIZES: tuple[tuple[int, int], ...] = (
    (16, 16),
    (24, 24),
    (32, 32),
    (48, 48),
    (64, 64),
    (128, 128),
    (256, 256),
)

# Android レガシーアイコンサイズ (mipmapディレクトリ名, ピクセルサイズ)
ANDROID_LEGACY_MIPMAPS: tuple[tuple[str, int], ...] = (
    ("mipmap-mdpi", 48),
    ("mipmap-hdpi", 72),
    ("mipmap-xhdpi", 96),
    ("mipmap-xxhdpi", 144),
    ("mipmap-xxxhdpi", 192),
)

# Android Adaptive Icon フォアグラウンドサイズ (108dp基準)
ANDROID_ADAPTIVE_MIPMAPS: tuple[tuple[str, int], ...] = (
    ("mipmap-mdpi", 108),
    ("mipmap-hdpi", 162),
    ("mipmap-xhdpi", 216),
    ("mipmap-xxhdpi", 324),
    ("mipmap-xxxhdpi", 432),
)

ADAPTIVE_BG_COLOR_HEX = "#E6E2FA"


@dataclass(frozen=True)
class IconBuildConfig:
    """アイコン生成パラメータ設定。

    @property exterior_alpha_threshold 外周ノイズとみなすアルファ上限値
    @property tight_crop_margin_px マスター画像からレガシー/ICO用にトリミングする外周余白位置
    @property adaptive_safe_ratio Adaptive Icon 108dpキャンバス内でアイコン本体が占める比率
    """

    exterior_alpha_threshold: int = 12
    tight_crop_margin_px: int = 64
    adaptive_inner_crop_bounds: tuple[int, int, int, int] = (130, 130, 894, 894)
    adaptive_safe_ratio: float = 0.66


DEFAULT_CONFIG = IconBuildConfig()


# ---------------------------------------------------------------------------
# マスター画像クリーンアップ・変換処理
# ---------------------------------------------------------------------------


def clean_icon_exterior(
    img: Image.Image,
    alpha_threshold: int = DEFAULT_CONFIG.exterior_alpha_threshold,
) -> Image.Image:
    """アイコン外周4辺からフラッドフィルを行い、角の微細な半透明ノイズを完全透過化する。

    角丸白枠の滑らかなアンチエイリアス境界（alpha > alpha_threshold）は維持したまま、
    WebP圧縮等によって四隅・外周に残った `alpha = 1..12` 程度のゴミ画素を `(0, 0, 0, 0)` にする。

    @param img 入力RGBA画像
    @param alpha_threshold 外周ノイズと判定するアルファ閾値
    @return 外周クリーンアップ済みRGBA画像
    """
    arr = np.array(img.convert("RGBA"), dtype=np.uint8)
    alpha = arr[:, :, 3]
    h, w = alpha.shape

    bg_mask = np.zeros((h, w), dtype=bool)
    queue: deque[tuple[int, int]] = deque()

    def try_push(py: int, px: int) -> None:
        if not bg_mask[py, px] and alpha[py, px] <= alpha_threshold:
            bg_mask[py, px] = True
            queue.append((py, px))

    for x in range(w):
        try_push(0, x)
        try_push(h - 1, x)
    for y in range(h):
        try_push(y, 0)
        try_push(y, w - 1)

    while queue:
        cy, cx = queue.popleft()
        for dy, dx in ((-1, 0), (1, 0), (0, -1), (0, 1)):
            ny, nx = cy + dy, cx + dx
            if 0 <= ny < h and 0 <= nx < w:
                if not bg_mask[ny, nx] and alpha[ny, nx] <= alpha_threshold:
                    bg_mask[ny, nx] = True
                    queue.append((ny, nx))

    arr[bg_mask] = 0
    # 念のため完全にアルファ0の画素もRGBゼロクリア
    arr[arr[:, :, 3] == 0] = 0
    return Image.fromarray(arr, mode="RGBA")


def crop_tight_icon(
    master_img: Image.Image,
    margin_px: int = DEFAULT_CONFIG.tight_crop_margin_px,
) -> Image.Image:
    """Windows ICO・Androidレガシー用に余分な外周透明余白を均等トリミングする。

    @param master_img クリーンアップ済み1024x1024マスター画像
    @param margin_px 左右上下から詰めるピクセル数
    @return 正方形にトリミングされたRGBA画像
    """
    w, h = master_img.size
    m = max(0, min(margin_px, w // 4, h // 4))
    return master_img.crop((m, m, w - m, h - m))


def _encode_bmp_dib_32bpp(rgba_img: Image.Image) -> bytes:
    """32bit BGRA 非圧縮 BMP DIB（BITMAPINFOHEADER + ボトムアップBGRA + 1bpp ANDマスク）を生成する。

    Win32 の `LoadImageW` やリソースコンパイラが小さいアイコンサイズ（16〜64px）を
    タスクバー・ウィンドウタイトルバーで確実に読み込めるよう、PNGではなく標準DIB形式で出力する。

    @param rgba_img 対象サイズへリサイズ済みのRGBA画像
    @return ICOエントリ用DIBバイト列
    """
    rgba = np.array(rgba_img.convert("RGBA"), dtype=np.uint8)
    h, w, _ = rgba.shape

    # 完全透過領域のRGBを0に揃えてから BGRA ボトムアップ順へ変換
    rgba[rgba[:, :, 3] == 0] = 0
    bgra_top_down = rgba[:, :, [2, 1, 0, 3]]
    bgra_bottom_up = np.ascontiguousarray(bgra_top_down[::-1, :, :])
    xor_bytes = bgra_bottom_up.tobytes()

    # 1bpp ANDマスク（ボトムアップ、各行4バイト境界アライン、alpha == 0 のビットを 1）
    alpha_bottom_up = rgba[::-1, :, 3]
    row_stride_bytes = ((w + 31) // 32) * 4
    and_buf = bytearray(row_stride_bytes * h)
    for y in range(h):
        row_offset = y * row_stride_bytes
        for x in range(w):
            if alpha_bottom_up[y, x] == 0:
                and_buf[row_offset + (x >> 3)] |= 0x80 >> (x & 7)

    # BITMAPINFOHEADER (40 bytes): biHeight は XOR + AND のため h * 2
    header = struct.pack(
        "<IiiHHIIiiII",
        40,              # biSize
        w,               # biWidth
        h * 2,           # biHeight
        1,               # biPlanes
        32,              # biBitCount
        0,               # biCompression (BI_RGB)
        len(xor_bytes),  # biSizeImage
        0,               # biXPelsPerMeter
        0,               # biYPelsPerMeter
        0,               # biClrUsed
        0,               # biClrImportant
    )
    return header + xor_bytes + bytes(and_buf)


def _encode_png_payload(rgba_img: Image.Image) -> bytes:
    """高解像度アイコン（128px, 256px）用のPNGバイト列を生成する。

    @param rgba_img 対象サイズへリサイズ済みのRGBA画像
    @return PNG形式バイト列
    """
    buf = BytesIO()
    rgba_img.convert("RGBA").save(buf, format="PNG", optimize=True)
    return buf.getvalue()


def build_windows_ico(
    tight_icon: Image.Image,
    ico_path: Path,
    sizes: tuple[tuple[int, int], ...] = WINDOWS_ICO_SIZES,
) -> Path:
    """Win32標準仕様準拠のマルチ解像度 Windows ICO ファイルを生成する。

    16〜64px は非圧縮 32bit BGRA BMP DIB、128/256px は PNG 圧縮として格納し、
    すべての ICONDIRENTRY に `planes=1, bitCount=32` を明記する。

    @param tight_icon 余白調整済みの正方形RGBA画像
    @param ico_path 出力ICOパス
    @param sizes 格納する解像度タプル一覧
    @return 生成されたICOファイルパス
    """
    ico_path.parent.mkdir(parents=True, exist_ok=True)
    sorted_sizes = tuple(sorted(sizes, key=lambda s: s[0]))

    entries: list[tuple[int, int, bytes]] = []
    for w, h in sorted_sizes:
        resized = tight_icon.resize((w, h), Image.Resampling.LANCZOS)
        if w <= 64:
            payload = _encode_bmp_dib_32bpp(resized)
        else:
            payload = _encode_png_payload(resized)
        entries.append((w, h, payload))

    count = len(entries)
    # ICONDIR (6 bytes) + ICONDIRENTRY (16 bytes * count)
    offset = 6 + 16 * count
    dir_entries = bytearray()
    payload_blobs = bytearray()

    for w, h, payload in entries:
        bw = 0 if w >= 256 else w
        bh = 0 if h >= 256 else h
        dir_entries.extend(
            struct.pack(
                "<BBBBHHII",
                bw,            # bWidth
                bh,            # bHeight
                0,             # bColorCount
                0,             # bReserved
                1,             # wPlanes
                32,            # wBitCount
                len(payload),  # dwBytesInRes
                offset,        # dwImageOffset
            )
        )
        payload_blobs.extend(payload)
        offset += len(payload)

    icon_dir = struct.pack("<HHH", 0, 1, count)
    ico_path.write_bytes(icon_dir + bytes(dir_entries) + bytes(payload_blobs))
    print(f"  -> Windows ICO 生成 (DIB+PNG): {ico_path} (sizes={[s[0] for s in sorted_sizes]})")
    return ico_path


def build_adaptive_foreground_source(
    master_img: Image.Image,
    safe_ratio: float = DEFAULT_CONFIG.adaptive_safe_ratio,
    inner_bounds: tuple[int, int, int, int] = DEFAULT_CONFIG.adaptive_inner_crop_bounds,
) -> Image.Image:
    """Android Adaptive Icon（108dp）用フォアグラウンド原版画像を生成する。

    元画像の白い角丸外枠の内側（キャラクター本体・ヘッドホン・音符・再生ボタン）を切り出し、
    外周部分を滑らかにフェードして `#E6E2FA` の背景色へ自然に溶け込ませたうえで、
    Adaptive Icon のセーフゾーン（中央 66%〜70%）へ配置する。
    これにより丸・角丸いずれのランチャーマスクでも角丸白枠の欠けや角・ヘッドホンの切れを防ぐ。

    @param master_img クリーンアップ済み1024x1024マスター画像
    @param safe_ratio 108dpキャンバス内で角丸内部領域が占める比率（既定 0.66）
    @param inner_bounds 白枠内側の切り出し矩形 `(x0, y0, x1, y1)`
    @return 1024x1024 RGBA フォアグラウンド原版画像
    """
    inner = master_img.crop(inner_bounds)
    arr = np.array(inner).astype(np.float32)
    h, w, _ = arr.shape

    # 上左右 34px・下 18px を滑らかに透過フェードして背景色 #E6E2FA とシームレスに馴染ませる
    yy, xx = np.mgrid[0:h, 0:w]
    d_left = xx / 34.0
    d_right = (w - 1 - xx) / 34.0
    d_top = yy / 34.0
    d_bot = (h - 1 - yy) / 18.0
    fade = np.clip(
        np.minimum(np.minimum(d_left, d_right), np.minimum(d_top, d_bot)),
        0.0,
        1.0,
    )
    fade = fade * fade * (3.0 - 2.0 * fade)
    arr[:, :, 3] = arr[:, :, 3] * fade
    feathered = Image.fromarray(
        np.clip(np.rint(arr), 0, 255).astype(np.uint8),
        mode="RGBA",
    )

    canvas_size = 1024
    inner_size = int(round(canvas_size * safe_ratio))
    resized = feathered.resize((inner_size, inner_size), Image.Resampling.LANCZOS)

    canvas = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    offset = (canvas_size - inner_size) // 2
    canvas.paste(resized, (offset, offset), resized)
    return canvas


def build_android_icons(
    tight_icon: Image.Image,
    adaptive_fg_src: Image.Image,
    res_dir: Path,
) -> list[Path]:
    """Android 用レガシーアイコン・Adaptive Icon リソース一式を生成する。

    @param tight_icon レガシーアイコン用の正方形RGBA画像
    @param adaptive_fg_src Adaptive Icon フォアグラウンド原版画像
    @param res_dir `android/app/src/main/res` ディレクトリパス
    @return 生成された全ファイルパスのリスト
    """
    created: list[Path] = []

    # 1. レガシー ic_launcher.png
    for folder, px in ANDROID_LEGACY_MIPMAPS:
        out_path = res_dir / folder / "ic_launcher.png"
        out_path.parent.mkdir(parents=True, exist_ok=True)
        resized = tight_icon.resize((px, px), Image.Resampling.LANCZOS)
        resized.save(out_path, format="PNG", optimize=True)
        created.append(out_path)
        print(f"  -> Android legacy: {out_path} ({px}x{px})")

    # 2. Adaptive Icon ic_launcher_foreground.png
    for folder, px in ANDROID_ADAPTIVE_MIPMAPS:
        out_path = res_dir / folder / "ic_launcher_foreground.png"
        out_path.parent.mkdir(parents=True, exist_ok=True)
        resized = adaptive_fg_src.resize((px, px), Image.Resampling.LANCZOS)
        resized.save(out_path, format="PNG", optimize=True)
        created.append(out_path)
        print(f"  -> Android foreground: {out_path} ({px}x{px})")

    # 3. values/ic_launcher_background.xml
    bg_xml_path = res_dir / "values" / "ic_launcher_background.xml"
    bg_xml_path.parent.mkdir(parents=True, exist_ok=True)
    bg_xml_path.write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        "<resources>\n"
        f'    <color name="ic_launcher_background">{ADAPTIVE_BG_COLOR_HEX}</color>\n'
        "</resources>\n",
        encoding="utf-8",
    )
    created.append(bg_xml_path)
    print(f"  -> Android background XML: {bg_xml_path}")

    # 4. mipmap-anydpi-v26/ic_launcher.xml
    anydpi_xml_path = res_dir / "mipmap-anydpi-v26" / "ic_launcher.xml"
    anydpi_xml_path.parent.mkdir(parents=True, exist_ok=True)
    anydpi_xml_path.write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@color/ic_launcher_background"/>\n'
        '    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>\n'
        "</adaptive-icon>\n",
        encoding="utf-8",
    )
    created.append(anydpi_xml_path)
    print(f"  -> Android adaptive XML: {anydpi_xml_path}")

    return created


# ---------------------------------------------------------------------------
# CLI エントリポイント
# ---------------------------------------------------------------------------


def parse_args(argv: Iterable[str] | None = None) -> argparse.Namespace:
    """コマンドライン引数を解析する。

    @param argv 引数リスト
    @return 解析済みNamespace
    """
    parser = argparse.ArgumentParser(
        description="StepTune アプリアイコン一括生成・適用ツール"
    )
    parser.add_argument("--source", type=Path, default=DEFAULT_SOURCE_PATH)
    parser.add_argument("--master", type=Path, default=DEFAULT_MASTER_PATH)
    parser.add_argument("--ico", type=Path, default=DEFAULT_WINDOWS_ICO_PATH)
    parser.add_argument("--android-res", type=Path, default=DEFAULT_ANDROID_RES_DIR)
    return parser.parse_args(list(argv) if argv is not None else None)


def main(argv: Iterable[str] | None = None) -> int:
    """メイン処理。

    @param argv 引数リスト
    @return 終了コード
    """
    args = parse_args(argv)
    if not args.source.exists():
        raise FileNotFoundError(f"元画像が見つかりません: {args.source}")

    raw_img = Image.open(args.source)
    print(f"[読込] {args.source} ({raw_img.size[0]}x{raw_img.size[1]}, mode={raw_img.mode})")

    master_img = clean_icon_exterior(raw_img)
    args.master.parent.mkdir(parents=True, exist_ok=True)
    master_img.save(args.master, format="PNG", optimize=True)
    print(f"  -> マスター保存: {args.master} ({master_img.size[0]}x{master_img.size[1]})")

    tight_icon = crop_tight_icon(master_img)
    build_windows_ico(tight_icon, args.ico)

    adaptive_fg_src = build_adaptive_foreground_source(master_img)
    build_android_icons(tight_icon, adaptive_fg_src, args.android_res)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
