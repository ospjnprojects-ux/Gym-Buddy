"""GymBuddy database access layer (ADDENDUM C1 / P1.1).

This is the ONLY module of the server that imports sqlite3 or opens the database file. Everything else asks
this module for a connection, a transaction, a backup or the schema helpers. The SQL itself stays in the
SQLite dialect for now, but because it is only reachable through here, swapping the engine later (PostgreSQL,
see P6) touches this one file. tests/test_control_layer.py fails if any other server/*.py imports sqlite3.

Behaviour is deliberately identical to the code that used to live in main.py / mcp_tools.py / service.py: same
default timeout, same row factory, same transaction semantics, same file format. Nothing here logs SQL or
parameters (they can hold tokens and personal data)."""
import sqlite3
from contextlib import contextmanager
from pathlib import Path
from typing import Callable, Iterator, List, Optional, Union

# Names callers need for `except` clauses and type hints, so they never have to import sqlite3 themselves.
Error = sqlite3.Error
OperationalError = sqlite3.OperationalError
IntegrityError = sqlite3.IntegrityError
Row = sqlite3.Row
Connection = sqlite3.Connection

PathLike = Union[str, Path]


def connect(path: PathLike, *, read_only: bool = False, autocommit: bool = False, row: bool = True,
            timeout: float = 5.0, busy_timeout_ms: Optional[int] = None) -> sqlite3.Connection:
    """Open the database.

    read_only   open the file with mode=ro (a URI open); the file must already exist.
    autocommit  isolation_level=None: no implicit transactions; the caller issues BEGIN/COMMIT itself
                (the migration runner works this way).
    row         use sqlite3.Row so columns are readable by name and by index.
    busy_timeout_ms  optional extra `PRAGMA busy_timeout`.
    Using the connection as a context manager (`with connect(p) as c:`) commits on success and rolls back on
    an exception, exactly like sqlite3; it does NOT close it (the same as before this layer existed)."""
    p = Path(path)
    if read_only:
        conn = sqlite3.connect(p.resolve().as_uri() + "?mode=ro", uri=True, timeout=timeout)
    elif autocommit:
        conn = sqlite3.connect(p, timeout=timeout, isolation_level=None)
    else:
        conn = sqlite3.connect(p, timeout=timeout)
    if row:
        conn.row_factory = sqlite3.Row
    if busy_timeout_ms is not None:
        conn.execute(f"PRAGMA busy_timeout={int(busy_timeout_ms)}")
    return conn


@contextmanager
def transaction(conn: sqlite3.Connection, immediate: bool = False) -> Iterator[sqlite3.Connection]:
    """One explicit transaction on `conn`: COMMIT when the block ends, ROLLBACK when it raises.
    On an autocommit connection (isolation_level=None) it issues BEGIN [IMMEDIATE] itself; on a normal
    connection sqlite3 opens the transaction with the first write and this only commits / rolls back."""
    own = conn.isolation_level is None
    if own:
        conn.execute("BEGIN IMMEDIATE" if immediate else "BEGIN")
    try:
        yield conn
    except BaseException:
        if conn.in_transaction:
            conn.execute("ROLLBACK")
        raise
    else:
        if conn.in_transaction:
            conn.execute("COMMIT")


@contextmanager
def session(path: PathLike, *, immediate: bool = True, row: bool = True) -> Iterator[sqlite3.Connection]:
    """Open, run one transaction, close. For code that wants a self-contained unit of work."""
    conn = connect(path, autocommit=True, row=row)
    try:
        with transaction(conn, immediate=immediate):
            yield conn
    finally:
        conn.close()


def columns(conn: sqlite3.Connection, table: str) -> List[str]:
    """Column names of `table` (empty list when the table does not exist). `table` is a code constant,
    never user input."""
    return [r[1] for r in conn.execute(f"PRAGMA table_info({table})")]


def table_exists(conn: sqlite3.Connection, table: str) -> bool:
    return conn.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", (table,)).fetchone() is not None


def add_column(conn: sqlite3.Connection, table: str, name: str, decl: str) -> bool:
    """Additive migration step: ALTER TABLE ... ADD COLUMN when the column is missing. True if it was added."""
    if name in columns(conn, table):
        return False
    conn.execute(f"ALTER TABLE {table} ADD COLUMN {name} {decl}")
    return True


def migrate(conn: sqlite3.Connection, steps: List[Callable[[sqlite3.Connection], None]]) -> None:
    """Schema runner for additive steps: every step is `fn(conn)` and is expected to be idempotent
    (CREATE TABLE IF NOT EXISTS, add_column). The caller owns the surrounding transaction."""
    for step in steps:
        step(conn)


def backup(src_path: PathLike, dest_path: PathLike) -> None:
    """SQLite online backup of the database at `src_path` into `dest_path` (safe while the server writes).
    The caller decides the destination name (service.py writes to a .part file and renames it)."""
    src = sqlite3.connect(str(src_path))
    dst = sqlite3.connect(str(dest_path))
    try:
        src.backup(dst)
    finally:
        dst.close()
        src.close()
