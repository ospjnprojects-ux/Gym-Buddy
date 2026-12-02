"""Wait until free RAM >= need MB (poll every 10 s, give up after max_min minutes). Exit 0 = ok, 1 = timeout."""
import sys
import time

import psutil

need = float(sys.argv[1]) if len(sys.argv) > 1 else 1500
max_min = float(sys.argv[2]) if len(sys.argv) > 2 else 8
t0 = time.time()
while True:
    free = psutil.virtual_memory().available / 1e6
    if free >= need:
        print(f"RAM ok: {free:.0f} MB free", flush=True)
        sys.exit(0)
    if time.time() - t0 > max_min * 60:
        print(f"RAM gate timeout: only {free:.0f} MB free", flush=True)
        sys.exit(1)
    time.sleep(10)
