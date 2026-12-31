# SPDX-License-Identifier: MIT
# Copyright (c) 2026 HaloLab Z30 contributors
"""Generate 8 calibrated 33x33x33 N-Log / HLG / SDR video .cube LUTs (pure stdlib math)."""
from pathlib import Path
import math

SIZE = 33
OUT_DIR = Path(__file__).resolve().parent.parent / 'app' / 'assets' / 'presets' / 'video_lut'

# ARIB STD-B67 HLG constants
HLG_A = 0.17883277
HLG_B = 0.28466892
HLG_C = 0.55991073


def clamp01(x: float) -> float:
    return 0.0 if x < 0.0 else (1.0 if x > 1.0 else x)


def nlog_eotf(y: float) -> float:
    if y < 328.0 / 1023.0:
        lin = (y / (650.0 / 1023.0)) ** 3 - 0.0075
    else:
        lin = math.exp((y - 619.0 / 1023.0) / (150.0 / 1023.0))
    return max(0.0, lin)


def hlg_inv_oetf(y: float) -> float:
    y = clamp01(y)
    if y <= 0.5:
        return (y * y) / 3.0
    return (math.exp((y - HLG_C) / HLG_A) + HLG_B) / 12.0


def bt2020_to_rec709(r: float, g: float, b: float) -> tuple[float, float, float]:
    r709 = 1.6605 * r - 0.5876 * g - 0.0728 * b
    g709 = -0.1246 * r + 1.1329 * g - 0.0083 * b
    b709 = -0.0182 * r - 0.1006 * g + 1.1187 * b
    return max(0.0, r709), max(0.0, g709), max(0.0, b709)


def aces_filmic(x: float) -> float:
    """Narkowicz ACES filmic tone curve: anchors 18% grey cleanly with deep blacks and smooth roll-off."""
    x = max(0.0, x)
    return clamp01((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14))


def rec709_oetf(lin: float) -> float:
    lin = clamp01(lin)
    if lin < 0.018:
        return 4.5 * lin
    return clamp01(1.099 * (lin ** 0.45) - 0.099)


def apply_saturation(r: float, g: float, b: float, sat: float) -> tuple[float, float, float]:
    luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
    return (
        clamp01(luma + (r - luma) * sat),
        clamp01(luma + (g - luma) * sat),
        clamp01(luma + (b - luma) * sat),
    )


def s_curve(x: float, strength: float) -> float:
    x = clamp01(x)
    sc = x * x * (3.0 - 2.0 * x)
    return clamp01(x + (sc - x) * strength)


def base_convert(r_in: float, g_in: float, b_in: float, is_hlg: bool, ev: float = 0.0):
    fn = hlg_inv_oetf if is_hlg else nlog_eotf
    # +0.32 EV anchors Nikon N-Log 18% grey (~0.35 code) onto Rec.709 ~41.5% instead of washed-out 70%.
    gain = (2.0 ** (ev + (0.15 if is_hlg else 0.32)))
    rl = fn(r_in) * gain
    gl = fn(g_in) * gain
    bl = fn(b_in) * gain
    r7, g7, b7 = bt2020_to_rec709(rl, gl, bl)
    rf = aces_filmic(r7)
    gf = aces_filmic(g7)
    bf = aces_filmic(b7)
    return rec709_oetf(rf), rec709_oetf(gf), rec709_oetf(bf)


def look_std(r, g, b):
    ro, go, bo = base_convert(r, g, b, is_hlg=False)
    ro, go, bo = s_curve(ro, 0.18), s_curve(go, 0.18), s_curve(bo, 0.18)
    return apply_saturation(ro, go, bo, 1.08)


def look_kodak_2383(r, g, b):
    ro, go, bo = base_convert(r, g, b, is_hlg=False, ev=0.08)
    ro, go, bo = s_curve(ro, 0.42), s_curve(go, 0.42), s_curve(bo, 0.42)
    luma = 0.2126 * ro + 0.7152 * go + 0.0722 * bo
    hi = max(0.0, luma - 0.48) * 2.0
    sh = max(0.0, 0.48 - luma) * 2.0
    ro = clamp01(ro + 0.055 * hi - 0.035 * sh)
    go = clamp01(go + 0.025 * hi + 0.008 * sh)
    bo = clamp01(bo - 0.055 * hi + 0.045 * sh)
    return apply_saturation(ro, go, bo, 1.15)


def look_teal_orange(r, g, b):
    ro, go, bo = base_convert(r, g, b, is_hlg=False)
    ro, go, bo = s_curve(ro, 0.38), s_curve(go, 0.38), s_curve(bo, 0.38)
    luma = 0.2126 * ro + 0.7152 * go + 0.0722 * bo
    sh = clamp01((0.55 - luma) / 0.55)
    mid = math.exp(-((luma - 0.55) / 0.28) ** 2)
    ro = clamp01(ro - 0.075 * sh + 0.095 * mid)
    go = clamp01(go + 0.028 * sh + 0.02 * mid)
    bo = clamp01(bo + 0.105 * sh - 0.075 * mid)
    return apply_saturation(ro, go, bo, 1.16)


def look_jp_clean(r, g, b):
    ro, go, bo = base_convert(r, g, b, is_hlg=False, ev=0.35)
    ro, go, bo = apply_saturation(ro, go, bo, 0.88)
    luma = 0.2126 * ro + 0.7152 * go + 0.0722 * bo
    hi = max(0.0, luma - 0.42) / 0.58
    ro = clamp01(ro - 0.025 * hi + 0.012)
    go = clamp01(go + 0.018 * hi + 0.02)
    bo = clamp01(bo + 0.06 * hi + 0.025)
    return ro, go, bo


def look_warm_vintage(r, g, b):
    ro, go, bo = base_convert(r, g, b, is_hlg=False, ev=-0.05)
    ro, go, bo = s_curve(ro, 0.28), s_curve(go, 0.28), s_curve(bo, 0.28)
    ro = clamp01(0.035 + ro * 0.96 + 0.06)
    go = clamp01(0.03 + go * 0.94 + 0.02)
    bo = clamp01(0.025 + bo * 0.86 - 0.055)
    return apply_saturation(ro, go, bo, 0.96)


def look_hlg_soft(r, g, b):
    ro, go, bo = base_convert(r, g, b, is_hlg=True)
    ro, go, bo = s_curve(ro, 0.22), s_curve(go, 0.22), s_curve(bo, 0.22)
    return apply_saturation(ro, go, bo, 1.05)


def look_sdr_kodak_2383(r, g, b):
    """Direct Rec.709 cinematic Kodak 2383 look for standard SDR MOV clips."""
    ro, go, bo = s_curve(r, 0.45), s_curve(g, 0.45), s_curve(b, 0.45)
    luma = 0.2126 * ro + 0.7152 * go + 0.0722 * bo
    sh = clamp01((0.52 - luma) / 0.52)
    hi = clamp01((luma - 0.45) / 0.55)
    ro = clamp01(ro - 0.06 * sh + 0.075 * hi)
    go = clamp01(go + 0.018 * sh + 0.025 * hi)
    bo = clamp01(bo + 0.085 * sh - 0.075 * hi)
    return apply_saturation(ro, go, bo, 1.18)


def look_sdr_fuji_classic(r, g, b):
    """Direct Rec.709 Fujifilm Classic Chrome / JP airy film look for standard SDR MOV clips."""
    ro, go, bo = s_curve(r, 0.26), s_curve(g, 0.26), s_curve(b, 0.26)
    luma = 0.2126 * ro + 0.7152 * go + 0.0722 * bo
    sh = clamp01((0.50 - luma) / 0.50)
    hi = clamp01((luma - 0.45) / 0.55)
    ro = clamp01(0.025 + ro * 0.95 - 0.045 * sh + 0.02 * hi)
    go = clamp01(0.025 + go * 0.97 + 0.015 * sh + 0.022 * hi)
    bo = clamp01(0.03 + bo * 0.96 + 0.045 * sh + 0.035 * hi)
    return apply_saturation(ro, go, bo, 0.86)


LOOKS = (
    ('01_nlog_rec709_std.cube', 'Nikon N-Log to Rec.709 Std', look_std),
    ('02_nlog_kodak_2383.cube', 'N-Log Kodak 2383 Film', look_kodak_2383),
    ('03_nlog_teal_orange.cube', 'N-Log Teal & Orange', look_teal_orange),
    ('04_nlog_jp_clean.cube', 'N-Log JP Clean Airy', look_jp_clean),
    ('05_nlog_warm_vintage.cube', 'N-Log Warm Vintage', look_warm_vintage),
    ('06_hlg_rec709_soft.cube', 'Nikon HLG to Rec.709 Soft', look_hlg_soft),
    ('07_sdr_kodak_2383.cube', 'SDR Cinema Kodak 2383', look_sdr_kodak_2383),
    ('08_sdr_fuji_classic.cube', 'SDR Fuji Classic Film', look_sdr_fuji_classic),
)


def write_cube(path: Path, title: str, fn):
    lines = [
        f'# Generated by HaloLab Z30 Studio generate_video_luts.py',
        f'TITLE "{title}"',
        f'LUT_3D_SIZE {SIZE}',
        'DOMAIN_MIN 0.0 0.0 0.0',
        'DOMAIN_MAX 1.0 1.0 1.0',
        '',
    ]
    inv = 1.0 / (SIZE - 1)
    for bi in range(SIZE):
        b = bi * inv
        for gi in range(SIZE):
            g = gi * inv
            for ri in range(SIZE):
                r = ri * inv
                ro, go, bo = fn(r, g, b)
                lines.append(f'{ro:.6f} {go:.6f} {bo:.6f}')
    path.write_text('\n'.join(lines) + '\n', encoding='utf-8')


def main():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for filename, title, fn in LOOKS:
        out_path = OUT_DIR / filename
        write_cube(out_path, title, fn)
        print(f'[OK] {out_path.name} ({out_path.stat().st_size} bytes)')


if __name__ == '__main__':
    main()
