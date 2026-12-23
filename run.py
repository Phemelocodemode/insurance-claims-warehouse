"""Run the whole pipeline: python run.py   (add --new-data to make the raw files and the database again)"""
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent


def step(*args):
    subprocess.run([sys.executable, *args], cwd=ROOT, check=True)


if __name__ == "__main__":
    fresh = "--new-data" in sys.argv or not (ROOT / "data" / "raw").exists()
    if fresh:
        step("pipeline/generate.py")
    step("pipeline/load.py", *(["--fresh"] if fresh else []))
    step("pipeline/check_results.py")
    step("analysis/run_analysis.py")
