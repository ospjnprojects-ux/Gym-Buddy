"""Run the conformance suite WITHOUT pytest (standard library + httpx only).

    python tests/conformance/run.py [-k substring] [-x] [--list] [files...]

Discovers test_*.py in this folder (alphabetical), runs every `test_*` function in definition order with the shared
`ctx`, prints PASS/FAIL per test and a summary, exits 1 when anything failed. Same tests, same order as pytest."""
import importlib.util
import inspect
import sys
import time
import traceback
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import common  # noqa: E402


def _tests(files):
    for f in files:
        spec = importlib.util.spec_from_file_location(f.stem, f)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        fns = [(n, o) for n, o in vars(mod).items() if n.startswith("test_") and inspect.isfunction(o)
               and o.__module__ == mod.__name__]
        fns.sort(key=lambda t: t[1].__code__.co_firstlineno)
        for n, o in fns:
            yield f"{f.name}::{n}", o


def main(argv) -> int:
    k = None
    stop_first = "-x" in argv
    if "-k" in argv:
        k = argv[argv.index("-k") + 1]
    named = [a for a in argv if a.endswith(".py")]
    files = [HERE / n for n in named] if named else sorted(HERE.glob("test_*.py"))
    tests = [(n, fn) for n, fn in _tests(files) if not k or k in n]
    if "--list" in argv:
        for n, _ in tests:
            print(n)
        print(f"{len(tests)} tests")
        return 0
    t0 = time.time()
    ctx = common.session_ctx()
    print(f"server under test: {ctx.server.kind} at {ctx.base} (data {ctx.data})")
    failed = []
    try:
        for name, fn in tests:
            try:
                fn(ctx)
                print("PASS", name)
            except Exception as e:  # noqa: BLE001
                failed.append(name)
                print("FAIL", name)
                tb = traceback.format_exception(type(e), e, e.__traceback__)
                print("   " + "   ".join(tb[-3:]).rstrip())
                if stop_first:
                    break
    finally:
        common.session_close()
    print(f"\n{len(tests) - len(failed)} passed, {len(failed)} failed, {len(tests)} total in {time.time() - t0:.0f} s")
    for n in failed:
        print("  FAILED", n)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
