"""Compile the Mac app for native tests without launching it or touching the installed copy."""
import fcntl
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "build" / "native-tests"
SWIFTC = ["xcrun", "swiftc", "-target", "arm64-apple-macos26.4", "-swift-version", "5",
          "-enable-bare-slash-regex", "-parse-as-library", "-module-cache-path", str(BUILD / "modules")]


def prepare():
    """Use the actual project types. Rebuild once per toolchain or source change."""
    BUILD.mkdir(parents=True, exist_ok=True)
    sources = sorted((ROOT / "Shared").glob("*.swift")) + sorted((ROOT / "VidiStudio").glob("*.swift"))
    digest = hashlib.sha256(subprocess.check_output(["xcrun", "swiftc", "--version"]))
    digest.update(Path(__file__).read_bytes())
    for source in sources:
        digest.update(source.name.encode())
        digest.update(source.read_bytes())
    stamp = BUILD / "built"
    library = BUILD / "libVidiStudio.dylib"
    module = BUILD / "VidiStudio.swiftmodule"
    with (BUILD / "lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if library.exists() and module.exists() and stamp.exists() and stamp.read_text() == digest.hexdigest():
            return
        stamp.unlink(missing_ok=True)
        app = ROOT / "VidiStudio" / "VidiStudioApp.swift"
        source = app.read_text()
        assert source.count("\n@main\n") == 1
        entry = BUILD / app.name
        entry.write_text(source.replace("\n@main\n", "\n"))
        sources[sources.index(app)] = entry
        # Tests supply connection changes explicitly. Keep the shared service
        # from monitoring or contacting the network in a test executable.
        monitor = ROOT / 'VidiStudio' / 'ConnectivityService.swift'
        service = BUILD / monitor.name
        code = monitor.read_text()
        assert 'static let shared = ConnectivityService()' in code
        service.write_text(code.replace('static let shared = ConnectivityService()',
                                        'static let shared = ConnectivityService(monitoring: false)'))
        sources[sources.index(monitor)] = service
        subprocess.run([*SWIFTC, "-module-name", "VidiStudio", "-enable-testing", "-Onone",
                        "-whole-module-optimization", "-j", "6", "-emit-module",
                        "-emit-module-path", module, "-emit-library", *sources, "-o", library], check=True)
        stamp.write_text(digest.hexdigest())


def run(harness, *args, support=""):
    prepare()
    source = ROOT / "tests" / harness
    with tempfile.TemporaryDirectory(dir=BUILD) as folder:
        entry = Path(folder) / source.name
        binary = entry.with_suffix("")
        entry.write_text("@testable import VidiStudio\n" + support + "\n" + source.read_text())
        subprocess.run([*SWIFTC, "-I", BUILD, "-L", BUILD, "-lVidiStudio",
                        "-Xlinker", "-rpath", "-Xlinker", BUILD, entry, "-o", binary], check=True)
        env = {k: v for k, v in os.environ.items() if not k.upper().endswith(("API_KEY", "TOKEN", "SECRET"))}
        subprocess.run([binary, *args], env=env, check=True)


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit("Pass one or more project folders for read-only verification")
    run("project_history_reader.swift", *sys.argv[1:])
