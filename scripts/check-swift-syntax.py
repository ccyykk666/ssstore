"""Catch App syntax errors before resolving or compiling external dependencies."""
from pathlib import Path
import subprocess

sources = sorted(str(path) for directory in ("ssstore", "Shared", "ShareExtension", "LoopbackTunnel", "StoreWidget")
                 for path in Path(directory).rglob("*.swift"))
subprocess.run(["swiftc", "-frontend", "-parse", *sources], check=True)
