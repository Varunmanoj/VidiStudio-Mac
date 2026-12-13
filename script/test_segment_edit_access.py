"""Use the shared editor test so this standalone check exercises the same guards."""
import subprocess
from pathlib import Path
import sys

if __name__ == "__main__":
    subprocess.run([sys.executable, "-m", "unittest", "tests.test_segment_edit_access"],
                   cwd=Path(__file__).resolve().parents[1], check=True)
