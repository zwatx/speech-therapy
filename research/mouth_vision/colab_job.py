"""VM-side helpers for the Colab weak-stage run (sent with `colab exec -f`).

Usage on the VM (set JOB before sending):
    JOB = "unpack"   -> verify part hashes, join, extract to /content/mv/data
    JOB = "launch"   -> start train.py detached (start_new_session), log to /content/mv/train.log
    JOB = "watch"    -> heartbeat: print the log tail every 60 s until training exits
    JOB = "pack"     -> tar the run directory for download
"""

import hashlib
import os
import pathlib
import subprocess
import sys
import tarfile
import time

ROOT = pathlib.Path("/content/mv")
UP = ROOT / "upload"
DATA = ROOT / "data"
RUN = ROOT / "runs" / "weak"
LOG = ROOT / "train.log"
JOB = globals().get("JOB", os.environ.get("JOB", ""))


def unpack() -> None:
    sums = (UP / "SHA256SUMS").read_text().split("\n")
    parts = []
    for line in sums:
        if not line.strip():
            continue
        digest, name = line.split()
        data = (UP / name).read_bytes()
        assert hashlib.sha256(data).hexdigest() == digest, f"hash mismatch {name}"
        parts.append(name)
    DATA.mkdir(parents=True, exist_ok=True)
    tar_path = ROOT / "weak.tar"
    with open(tar_path, "wb") as out:
        for name in sorted(parts):
            out.write((UP / name).read_bytes())
    with tarfile.open(tar_path) as tar:
        tar.extractall(DATA, filter="data")
    tar_path.unlink()
    n = sum(1 for _ in (DATA / "crops").rglob("*.jpg"))
    print(f"verified {len(parts)} parts; {n} crops")


def launch() -> None:
    RUN.mkdir(parents=True, exist_ok=True)
    args = os.environ.get("TRAIN_ARGS", "").split()
    cmd = [sys.executable, str(UP / "train.py"), "--stage", "weak", "--frames", str(UP / "frames-weak.tsv"),
           "--crop-root", str(DATA / "crops"), "--out", str(RUN), "--amp"] + args
    with open(LOG, "w") as log:
        p = subprocess.Popen(cmd, stdout=log, stderr=subprocess.STDOUT, start_new_session=True, cwd=str(UP))
    (ROOT / "train.pid").write_text(str(p.pid))
    print("launched", p.pid, " ".join(cmd))


def running() -> bool:
    pid = int((ROOT / "train.pid").read_text())
    try:
        os.kill(pid, 0)
    except OSError:
        return False
    stat = pathlib.Path(f"/proc/{pid}/stat")
    return stat.exists() and stat.read_text().split()[2] != "Z"


def watch() -> None:
    limit = float(os.environ.get("WATCH_MINUTES", "120"))
    t0 = time.time()
    while running() and time.time() - t0 < limit * 60:
        lines = LOG.read_text().splitlines()
        print(time.strftime("%H:%M:%S"), lines[-1][:300] if lines else "", flush=True)
        time.sleep(60)
    print("\n".join(LOG.read_text().splitlines()[-15:]))
    print("running" if running() else "finished")


def pack() -> None:
    out = ROOT / "weak-run.tar"
    with tarfile.open(out, "w") as tar:
        tar.add(RUN, arcname="weak")
        tar.add(LOG, arcname="weak/train.log")
    print(out, out.stat().st_size)


{"unpack": unpack, "launch": launch, "watch": watch, "pack": pack}[JOB]()
