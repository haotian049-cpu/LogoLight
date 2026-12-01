#!/usr/bin/env python3
"""Hardware-free process smoke tests for the packaged LogoLight.app bundle."""
import os
from pathlib import Path
import subprocess
import sys

binary = str(Path(sys.argv[1] if len(sys.argv) > 1 else "build/LogoLight.app/Contents/MacOS/LogoLight").resolve())

for label, args, simulate in [
    ("default-test-isolation", [], False),
    ("simulation-overrides-hardware", ["--hardware"], True),
]:
    env = dict(os.environ, LOGOLIGHT_SMOKE_TEST="1")
    env.pop("LOGOLIGHT_SIMULATE", None)
    if simulate:
        env["LOGOLIGHT_SIMULATE"] = "1"
    result = subprocess.run([binary, *args], env=env, capture_output=True, text=True, timeout=10)
    print(f"{label}: exit {result.returncode}\n{result.stdout}{result.stderr}", flush=True)
    assert result.returncode == 0
    assert "SIMULATION: start/stop verified; requesting clean quit" in result.stdout

result = subprocess.run([binary, "--lid-guard", "1"], capture_output=True, text=True, timeout=5)
assert result.returncode == 2
print("disabled-lid-guard: rejected (exit 2)", flush=True)

if os.environ.get("LOGOLIGHT_TEST_WINDOW") == "1":
    env = dict(os.environ, LOGOLIGHT_SMOKE_TEST="1", LOGOLIGHT_SMOKE_WINDOW="1", LOGOLIGHT_SIMULATE="1")
    result = subprocess.run([binary], env=env, capture_output=True, text=True, timeout=15)
    print(f"control-window: exit {result.returncode}\n{result.stdout}{result.stderr}", flush=True)
    assert result.returncode == 0
    assert "SIMULATION: native control window opens closes and reopens" in result.stdout
