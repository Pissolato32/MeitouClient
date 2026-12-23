#!/usr/bin/env python3

import argparse
import fcntl
import os
import re
import subprocess
import sys
from pathlib import Path
import sys

BASE = Path("/mnt/dados/meitou-arm64")
BACKUPS = Path("/mnt/dados/backups/meitou")
LOCK = f"/tmp/meitou-update-{os.getuid()}-meitou-arm64-test.lock"
sys.path.insert(0, str(BASE))
from meitou_sizing import sizing

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--image", required=True)
    parser.add_argument("--expected-image-id", required=True)
    parser.add_argument("--duration", type=int, default=900)
    parser.add_argument("--bots", type=int, default=8)
    parser.add_argument("--lab-memory", help="Memoria do laboratorio (default: 6g)")
    parser.add_argument("--bots-memory", help="Memoria dos bots (default: 512m)")
    parser.add_argument("--host-reserve", type=float, help="Reserva do host em GiB (default: 1.5)")
    parser.add_argument("--min-runtime", type=float, help="Folga durante o teste em GiB (default: 2)")
    args = parser.parse_args()
    size = sizing(args.lab_memory, args.bots_memory, args.host_reserve, args.min_runtime)

    inherited = os.environ.get("MEITOU_PARENT_LOCK_FD")

    if inherited is not None:
        fd = int(inherited)

        if not os.path.samestat(os.fstat(fd), os.stat(LOCK)):
            raise RuntimeError("Lock herdado invalido")

        lock = os.fdopen(os.dup(fd), "a")
    else:
        lock = open(LOCK, "a")

    with lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("ADIADO: manutencao em andamento")
            return 75

        fd = lock.fileno()
        env = os.environ.copy()
        env["MEITOU_PARENT_LOCK_FD"] = str(fd)

        def image_id():
            return subprocess.check_output(
                ["docker", "image", "inspect",
                 "--format", "{{.Id}}", args.image],
                text=True
            ).strip()

        if image_id() != args.expected_image_id:
            raise RuntimeError("Imagem candidata divergente")

        meminfo = Path("/proc/meminfo").read_text()
        available = int(re.search(
            r"^MemAvailable:\s+(\d+)",
            meminfo,
            re.M
        )[1]) / 1048576

        if available < size["min_start_gib"]:
            print(f"ADIADO: RAM disponivel {available:.2f} GiB")
            return 75

        print("===== GERANDO BACKUP =====", flush=True)

        result = subprocess.run(
            ["bash", str(BASE / "backup-meitou.sh"),
             "--no-retention"],
            env=env,
            pass_fds=(fd,),
            stdout=subprocess.PIPE,
            text=True
        )

        print(result.stdout, end="", flush=True)

        if result.returncode != 0:
            return 75 if result.returncode == 75 else 1

        archives = [
            line.split("=", 1)[1]
            for line in result.stdout.splitlines()
            if line.startswith("BACKUP_ARCHIVE=")
        ]

        if len(archives) != 1:
            raise RuntimeError("Backup nao identificado")

        archive = Path(archives[0]).resolve(strict=True)

        if archive.parent != BACKUPS:
            raise RuntimeError("Diretorio de backup invalido")

        if not Path(str(archive) + ".sha256").is_file():
            raise RuntimeError("Checksum do backup ausente")

        print("===== HOMOLOGACAO =====", flush=True)

        result = subprocess.run(
            [
                sys.executable,
                str(BASE / "meitou-homologation.py"),
                "--image", args.image,
                "--expected-image-id", args.expected_image_id,
                "--archive", str(archive),
                "--duration", str(args.duration),
                "--bots", str(args.bots),
                "--lab-memory", size["lab_memory"],
                "--bots-memory", size["bots_memory"],
                "--host-reserve", str(size["host_reserve_gib"]),
                "--min-runtime", str(size["min_runtime_gib"])
            ],
            env=env,
            pass_fds=(fd,)
        )

        if result.returncode != 0:
            print("IMPLANTACAO NAO AUTORIZADA", flush=True)
            return 75 if result.returncode == 75 else 1

        if image_id() != args.expected_image_id:
            raise RuntimeError("Imagem mudou durante homologacao")

        print("PREDEPLOY PASS: imagem homologada", flush=True)
        return 0

if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print("PREDEPLOY INTERROMPIDO", file=sys.stderr)
        sys.exit(1)
    except Exception as exc:
        print("PREDEPLOY FAILED:", type(exc).__name__,
              file=sys.stderr)
        sys.exit(1)
