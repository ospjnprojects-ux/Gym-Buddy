"""pytest glue: one server for the whole session (see harness.py for how it is started)."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import pytest  # noqa: E402

import common  # noqa: E402


@pytest.fixture(scope="session")
def ctx():
    c = common.session_ctx()
    yield c
    common.session_close()
