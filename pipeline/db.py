"""Connect to SQL Server, and run .sql files. Set SQLSERVER to use another server than the PC's own LocalDB."""
import os
import re
from pathlib import Path

import mssql_python

ROOT = Path(__file__).resolve().parent.parent
SERVER = os.environ.get("SQLSERVER", r"Server=(localdb)\insurance;Trusted_Connection=yes;Encrypt=no")
DB = "InsuranceClaims"


def connect(database=DB):
    return mssql_python.connect(f"{SERVER};Database={database};", autocommit=True)


def run_script(cur, path):
    """SQL Server needs a script sent in pieces, split at each GO line."""
    for piece in re.split(r"(?im)^\s*go\s*$", Path(path).read_text(encoding="utf-8")):
        if piece.strip():
            cur.execute(piece)
