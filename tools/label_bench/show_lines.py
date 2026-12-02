"""Debug: print rebuilt lines for one raw OCR file.  usage: show_lines.py <engine> <variant> <photo>"""
import json
import os
import sys

from parse_label import build_lines

HERE = os.path.dirname(os.path.abspath(__file__))
e, v, p = sys.argv[1:4]
d = json.load(open(os.path.join(HERE, "raw", f"{e}__{v}__{p}.json"), encoding="utf-8"))
for ln in build_lines(d["items"]):
    b = ln["boxes"][0]
    print(f"x={b['lx']:5.0f} y={b['ly']:5.0f} h={b['h']:3.0f} | " + " || ".join(x["text"] for x in ln["boxes"]))
