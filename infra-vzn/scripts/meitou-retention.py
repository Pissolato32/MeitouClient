#!/usr/bin/env python3

import datetime
import fcntl
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

BASE = Path("/mnt/dados/meitou-arm64")
NAME = "meitou-arm64-test"
KEEP = 3
MIN_AGE = 1 * 86400
APPLY = "--apply" in sys.argv
NOW = time.time()
CLEANUP_IMAGE = "alpine:3.22"

STAMP = r"\d{8}-\d{6}-[0-9a-f]{6}"
VERSION = r"\d+\.\d+\.\d+"

def docker(*args):
    return subprocess.check_output(
        ["docker", *args], text=True
    ).strip()

def remove(label, action):
    print(f"{'REMOVE' if APPLY else 'DRY-RUN'}: {label}", flush=True)
    if APPLY:
        action()

def remove_build_dir(path):
    """Remove diretorio de build, inclusive arquivos root-owned gerados pelo Docker."""
    try:
        shutil.rmtree(path)
    except PermissionError:
        # O publish em Docker cria obj/ e bin/ como root; ubuntu nao pode unlink.
        subprocess.run(
            ["docker", "run", "--rm", "--network", "none", "--pull", "never",
             "--user", "0", "--mount", f"type=bind,src={path},dst=/target",
             CLEANUP_IMAGE, "find", "/target", "-mindepth", "1", "-maxdepth", "1",
             "-exec", "rm", "-rf", "{}", "+"],
            check=True, timeout=120,
            stdout=subprocess.DEVNULL
        )
        path.rmdir()

lock = open(f"/tmp/meitou-update-{os.getuid()}-{NAME}.lock", "a")

try:
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    print("Atualizacao em andamento. Limpeza ignorada.")
    sys.exit(0)

ids = docker("ps", "-aq").split()
containers = json.loads(docker("inspect", *ids)) if ids else []

current = next(
    (c for c in containers if c["Name"] == "/" + NAME),
    None
)

if not current or not current["State"]["Running"]:
    sys.exit("Servidor principal indisponivel. Nenhuma limpeza.")

rollbacks = sorted(
    (c for c in containers if re.fullmatch(
        "/" + NAME + "-rollback-" + STAMP, c["Name"]
    )),
    key=lambda c: c["Name"],
    reverse=True
)

removed = set()
removed_volumes = set()

# Preserve the three most recent rollbacks.
for c in rollbacks[:KEEP]:
    print("KEEP:", c["Name"])

for c in rollbacks[KEEP:]:
    stamp = c["Name"].split("-rollback-")[1]
    retired = datetime.datetime.strptime(
        stamp[:15], "%Y%m%d-%H%M%S"
    ).timestamp()

    state = c["State"]

    if NOW - retired < MIN_AGE:
        continue

    if state["Status"] != "exited" or state["ExitCode"] != 0:
        continue

    mounts = [
        m for m in c["Mounts"]
        if m["Type"] == "volume" and m["Destination"] == "/data"
    ]

    if len(mounts) != 1:
        continue

    volume = mounts[0]["Name"]

    if not re.fullmatch(
        NAME + "-data-" + VERSION + "-" + STAMP, volume
    ):
        continue

    users = [
        x for x in containers if x["Id"] != c["Id"]
        and any(m.get("Name") == volume for m in x["Mounts"])
    ]

    if users:
        continue

    remove(c["Name"], lambda: docker("rm", c["Id"]))
    removed.add(c["Id"])

    remove(volume, lambda: docker("volume", "rm", volume))
    removed_volumes.add(volume)

# Remove only old, unreferenced Meitou images.
tags = docker(
    "image", "ls", "meitou-server",
    "--format", "{{.Repository}}:{{.Tag}}"
).splitlines()

for tag in tags:
    if not re.fullmatch(
        "meitou-server:" + VERSION + "-arm64(?:-vzn|-r[0-9]+)?", tag
    ):
        continue

    info = json.loads(docker("image", "inspect", tag))[0]

    if any(
        c["Id"] not in removed and
        (c["Image"] == info["Id"] or c["Config"]["Image"] == tag)
        for c in containers
    ):
        continue

    created = datetime.datetime.fromisoformat(
        info["Created"][:19]
    ).replace(tzinfo=datetime.timezone.utc).timestamp()

    if NOW - created < MIN_AGE:
        continue

    remove(tag, lambda: docker("image", "rm", tag))

# Remove old generated build directories without corresponding volumes.
volumes = set(docker("volume", "ls", "-q").split()) - removed_volumes

for p in BASE.iterdir():
    match = re.fullmatch(
        "update-(" + VERSION + ")-(" + STAMP + ")", p.name
    )

    if not match or p.is_symlink() or not p.is_dir():
        continue

    if NOW - p.stat().st_mtime < MIN_AGE:
        continue

    version, stamp = match.groups()
    volume = f"{NAME}-data-{version}-{stamp}"

    if volume in volumes:
        continue

    remove(str(p), lambda: remove_build_dir(p))

print("Retencao finalizada.", flush=True)
