"""Copy only the Firebase Auth client key into the packaged engine."""
from pathlib import Path
import re
import sys


def bundle(config_dir, engine_data_dir):
    filename = 'firebase-auth-web-key.txt'
    source = config_dir / filename
    destination = engine_data_dir / filename
    if not source.exists():
        destination.unlink(missing_ok=True)
        return
    key = source.read_bytes().strip()
    if not re.fullmatch(rb'AIza[A-Za-z0-9_-]{35}', key):
        raise SystemExit('Invalid publisher Firebase Auth web key in Config.')
    destination.write_bytes(key + b'\n')


if __name__ == '__main__':
    bundle(Path(sys.argv[1]), Path(sys.argv[2]))
