"""Run every question in questions.sql and save the answers to results.md."""
import sys
from decimal import Decimal
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "pipeline"))
from db import connect  # noqa: E402


def main():
    cur = connect().cursor()
    out = ["# Query results", "", "Made by `analysis/run_analysis.py` from `questions.sql`. Synthetic data."]
    for block in (HERE / "questions.sql").read_text(encoding="utf-8").split("-- Q")[1:]:
        title, sql = block.split("\n", 1)
        cur.execute(sql.strip().rstrip(";"))
        cols = [d[0] for d in cur.description]
        out += ["", f"## Q{title.strip()}", "", "| " + " | ".join(cols) + " |", "|" + "---|" * len(cols)]
        out += ["| " + " | ".join(f"{v:,}" if isinstance(v, (int, float, Decimal)) else str(v) for v in r) + " |" for r in cur.fetchall()]
    (HERE / "results.md").write_text("\n".join(out) + "\n", encoding="utf-8", newline="\n")
    print("analysis: wrote analysis/results.md")


if __name__ == "__main__":
    main()
