"""更准的单字高亮检测（v2）

v1 的失败教训：按 bbox min/max 算宽度，只要行首和行尾各有 1 个抗锯齿像素误命中，
宽度就会虚报成整行。这里改成**按列统计实心像素高度**：
高亮块是一个 60~90px 高的实心矩形，而文字边缘不会有连续这么高的同色像素。

输出：每帧高亮块所在的 x 区间（只保留连续 >= 40px 高的列段）。
"""
import subprocess
import sys
import time

from PIL import Image

DEVICE = sys.argv[1] if len(sys.argv) > 1 else "JRQ8E6YLNBAIFEHQ"
FRAMES = int(sys.argv[2]) if len(sys.argv) > 2 else 10
INTERVAL = float(sys.argv[3]) if len(sys.argv) > 3 else 0.25

TARGET = (101, 85, 143)
TOL = 10


def grab(path: str) -> bool:
    r = subprocess.run(
        ["adb", "-s", DEVICE, "exec-out", "screencap", "-p"], capture_output=True
    )
    if r.returncode != 0 or not r.stdout:
        return False
    with open(path, "wb") as f:
        f.write(r.stdout)
    return True


def blocks(path: str):
    im = Image.open(path).convert("RGB")
    w, h = im.size
    px = im.load()
    y0, y1 = int(h * 0.08), int(h * 0.80)

    # 每列统计深紫像素**总数**（不是连续高度：字块里被白字挖空，
    # 同一列上下的深色只有 20~30px，用"连续 >= 40px"会全部漏掉）
    col_counts = []
    for x in range(w):
        n = 0
        for y in range(y0, y1, 2):
            r, g, b = px[x, y]
            if (
                abs(r - TARGET[0]) <= TOL
                and abs(g - TARGET[1]) <= TOL
                and abs(b - TARGET[2]) <= TOL
            ):
                n += 1
        col_counts.append(n * 2)  # 还原成像素高度口径

    # 连续 >= 35px 的列段 = 一个字块
    segs = []
    start = None
    for x, c in enumerate(col_counts):
        if c >= 35:
            if start is None:
                start = x
        else:
            if start is not None:
                segs.append((start, x - 1))
                start = None
    if start is not None:
        segs.append((start, len(col_counts) - 1))
    return [s for s in segs if 15 <= s[1] - s[0] <= 200]


def main():
    print(f"抓 {FRAMES} 帧，间隔 {INTERVAL}s（只报实心高亮块）")
    for i in range(FRAMES):
        p = f"D:/dsh/_v2_{i}.png"
        if not grab(p):
            print(f"{i:2d}: 截图失败")
            continue
        segs = blocks(p)
        if not segs:
            print(f"{i:2d}: 无实心高亮块")
        else:
            desc = " | ".join(f"x={a}..{b}(宽{b-a+1})" for a, b in segs[:3])
            print(f"{i:2d}: {desc}")
        time.sleep(INTERVAL)


if __name__ == "__main__":
    main()
