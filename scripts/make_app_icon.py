#!/usr/bin/env python3
"""由同一份矢量定义（与 frontend/web/favicon.svg 同款「叠层」图形）生成各平台应用图标。

产物：
  - iOS 15–25 平面 PNG：frontend/ios/Runner/Assets.xcassets/AppIcon.appiconset/*
  - iOS 26 分层图标源：frontend/ios/Runner/AppIcon.icon（背景渐变 + 前景分层 PNG，由系统渲染 Liquid Glass 高光）
  - Android 24/25 旧版图标：frontend/android/app/src/main/res/mipmap-*/ic_launcher.png
  （Android 26+ 自适应图标是手写的矢量 XML，不由本脚本生成。）
  iosbranch / androidbranch 已有 worktree 时，同样写入其 ios/Runner 与 android/app/src/main/res；
  找不到 worktree 时会提示手动同步。

依赖：Pillow（仅开发期使用，运行时与构建都不需要）。用法：python3 scripts/make_app_icon.py
"""
import json
import os
import re
import shutil
import subprocess
import tempfile
from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
IOS = os.path.join(ROOT, "frontend/ios/Runner")
AND = os.path.join(ROOT, "frontend/android/app/src/main/res")

TOP = (0x41, 0x7F, 0x64)
BOTTOM = (0x12, 0x46, 0x33)
SS = 4  # 超采样倍数

# favicon.svg 中三层菱形的顶点（64x64 坐标系）与不透明度
LAYERS = [
    ([(32, 12), (52, 22), (32, 32), (12, 22)], 1.0),
    ([(12, 31), (32, 41), (52, 31), (48.5, 32.75), (32, 42), (15.5, 32.75)], 0.72),
    ([(12, 40), (32, 50), (52, 40), (48.5, 41.75), (32, 51), (15.5, 41.75)], 0.45),
]
CENTER = (32.0, 31.5)
GLYPH_W = 40.0


def gradient(size):
    img = Image.new("RGB", (size, size))
    px = img.load()
    for y in range(size):
        for x in range(size):
            t = (x + y) / (2.0 * (size - 1))
            px[x, y] = tuple(round(TOP[i] + (BOTTOM[i] - TOP[i]) * t) for i in range(3))
    return img


def glyph(size, ratio):
    """透明底的白色叠层图形，宽度占画布 ratio。"""
    big = size * SS
    k = big * ratio / GLYPH_W
    layer = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    for pts, alpha in LAYERS:
        one = Image.new("RGBA", (big, big), (0, 0, 0, 0))
        d = ImageDraw.Draw(one)
        d.polygon(
            [(big / 2 + (x - CENTER[0]) * k, big / 2 + (y - CENTER[1]) * k) for x, y in pts],
            fill=(255, 255, 255, round(255 * alpha)),
        )
        layer = Image.alpha_composite(layer, one)
    return layer.resize((size, size), Image.LANCZOS)


def flat(size, ratio=0.62, rounded=False):
    bg = gradient(size).convert("RGBA")
    out = Image.alpha_composite(bg, glyph(size, ratio))
    if rounded:  # 旧版 Android 圆角方形
        m = Image.new("L", (size * SS, size * SS), 0)
        ImageDraw.Draw(m).rounded_rectangle(
            [0, 0, size * SS - 1, size * SS - 1], radius=size * SS * 0.22, fill=255
        )
        out.putalpha(m.resize((size, size), Image.LANCZOS))
        return out
    return out.convert("RGB")  # iOS 图标不允许透明通道


def ios_flat_icons(d):
    """按 Contents.json 生成全部条目：缺文件名的补上，缺失的文件补画，清单外的旧图标删掉。
    先写到临时目录，全部成功后再替换，中途失败不会留下一半新一半旧的图标。"""
    contents_path = os.path.join(d, "Contents.json")
    with open(contents_path, encoding="utf-8") as f:
        contents = json.load(f)
    tmp = tempfile.mkdtemp(prefix="appicon-")
    try:
        wanted = set()
        for img in contents.get("images", []):
            size, scale = img.get("size"), img.get("scale")
            if not size or not scale:
                continue
            m = re.fullmatch(r"([\d.]+)x([\d.]+)", size)
            k = re.fullmatch(r"(\d)x", scale)
            if not m or not k:
                raise SystemExit(f"Contents.json 条目格式不认识：{img}")
            name = img.setdefault("filename", f"Icon-App-{size}@{scale}.png")
            wanted.add(name)
            flat(round(float(m.group(1)) * int(k.group(1)))).save(os.path.join(tmp, name))
        for name in os.listdir(d):
            if name.endswith(".png") and name not in wanted:
                os.remove(os.path.join(d, name))
        for name in wanted:
            shutil.move(os.path.join(tmp, name), os.path.join(d, name))
        with open(contents_path, "w", encoding="utf-8") as f:
            json.dump(contents, f, ensure_ascii=False, indent=2)
            f.write("\n")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def branch_worktree(branch):
    """返回已检出该分支的 worktree 路径，没有则返回 None。"""
    try:
        out = subprocess.run(["git", "-C", ROOT, "worktree", "list", "--porcelain"],
                             capture_output=True, text=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError):
        return None
    path = None
    for line in out.splitlines():
        if line.startswith("worktree "):
            path = line[len("worktree "):]
        elif line == f"branch refs/heads/{branch}":
            return path
    return None


def write_ios(ios):
    # iOS 平面图标：以 Contents.json 为准
    ios_flat_icons(os.path.join(ios, "Assets.xcassets/AppIcon.appiconset"))

    # iOS 26 分层图标（Icon Composer 格式）
    icon = os.path.join(ios, "AppIcon.icon")
    os.makedirs(os.path.join(icon, "Assets"), exist_ok=True)
    glyph(1024, 0.56).save(os.path.join(icon, "Assets/glyph.png"))

    def srgb(c):
        return "srgb:%.5f,%.5f,%.5f,1.00000" % tuple(v / 255 for v in c)

    spec = {
        "fill": {
            "linear-gradient": [srgb(TOP), srgb(BOTTOM)],
            "orientation": {"start": {"x": 0.5, "y": 0}, "stop": {"x": 0.5, "y": 0.7}},
        },
        "groups": [
            {
                "layers": [{"glass": True, "image-name": "glyph.png", "name": "glyph"}],
                "shadow": {"kind": "neutral", "opacity": 0.5},
                "translucency": {"enabled": True, "value": 0.5},
            }
        ],
        "supported-platforms": {"circles": ["watchOS"], "squares": "shared"},
    }
    with open(os.path.join(icon, "icon.json"), "w", encoding="utf-8") as f:
        json.dump(spec, f, ensure_ascii=False, indent=2)
        f.write("\n")


def write_android(res):
    # Android 旧版（API 24/25）图标
    for dpi, px in {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}.items():
        os.makedirs(os.path.join(res, f"mipmap-{dpi}"), exist_ok=True)
        flat(px, rounded=True).save(os.path.join(res, f"mipmap-{dpi}/ic_launcher.png"))


def main():
    write_ios(IOS)
    write_android(AND)
    for branch, sub, writer in (("iosbranch", "ios/Runner", write_ios),
                                ("androidbranch", "android/app/src/main/res", write_android)):
        wt = branch_worktree(branch)
        target = os.path.join(wt, sub) if wt else None
        if target and os.path.isdir(target):
            writer(target)
            print(f"已写入 {branch}：{target}（请在该 worktree 提交）")
        else:
            print(f"警告：未找到 {branch} 的 worktree，图标只更新了 main，请手动同步到 {branch} 的 {sub}")
    print("done")


if __name__ == "__main__":
    main()
