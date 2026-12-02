"""Stand-in for cloudflared in tests. Never opens a network connection.
FAKE_CF_MODE: ok (default) | nourl | exit | apionly.
FAKE_CF_ARGS_OUT: file the received arguments are written to."""
import os
import sys
import time

mode = os.environ.get("FAKE_CF_MODE", "ok")
err = sys.stderr
if os.environ.get("FAKE_CF_ARGS_OUT"):
    with open(os.environ["FAKE_CF_ARGS_OUT"], "w") as f:
        f.write(" ".join(sys.argv[1:]))
err.write("INF Thank you for trying Cloudflare Tunnel.\n")
err.flush()
if mode == "exit":
    err.write("ERR failed to run\n")
    err.flush()
    sys.exit(3)
err.write("ERR  Failed to fetch https://api.trycloudflare.com/tunnel: retrying\n")
err.flush()
if mode == "ok":
    err.write("INF |  https://fake-words-here.trycloudflare.com  |\n")
    err.flush()
while True:
    err.write("INF heartbeat\n")
    err.flush()
    time.sleep(0.5)
