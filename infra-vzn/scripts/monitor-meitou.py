#!/usr/bin/env python3

import json
import os
import shutil
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

BASE = Path("/mnt/dados/meitou-arm64")
BACKUPS = Path("/mnt/dados/backups/meitou")
STATE = BASE / "monitor-state.json"
CONTAINER = "meitou-arm64-test"

def command(*args):
    return subprocess.check_output(
        args, text=True, timeout=20
    ).strip()

def notify(message):
    url = os.environ["DISCORD_WEBHOOK"]

    data = json.dumps({
        "content": "[VZN | Brasil] " + message,
        "allowed_mentions": {"parse": []}
    }).encode()

    request = urllib.request.Request(
        url,
        data=data,
        headers={
            "Content-Type": "application/json",
            "User-Agent": "MeitouMonitor/1.0"
        }
    )

    try:
        with urllib.request.urlopen(request, timeout=15) as r:
            print("Notificacao enviada:", r.status)
    except Exception as exc:
        raise RuntimeError(
            "Falha na notificacao: " + type(exc).__name__
        ) from None

if "--test" in sys.argv:
    notify("Monitoramento Meitou: teste de notificacao OK.")
    sys.exit(0)

old = json.loads(STATE.read_text()) if STATE.exists() else {}
new = dict(old)

def check(key, level, message):
    previous = old.get(key, "OK")

    print(f"{key}: {level} - {message}")

    if level != previous:
        if level == "OK":
            notify("RECUPERADO: " + message)
        else:
            notify(level + ": " + message)

    new[key] = level

def threshold(value, warning, critical):
    return (
        "CRITICO" if value >= critical
        else "ALERTA" if value >= warning
        else "OK"
    )

def cpu_sample():
    fields = Path("/proc/stat").read_text().splitlines()[0].split()
    values = list(map(int, fields[1:9]))
    return sum(values), values[3] + values[4]

maintenance = command(
    "systemctl", "show", "meitou-update.service",
    "-p", "ActiveState", "--value"
) in ("active", "activating")

total1, idle1 = cpu_sample()
time.sleep(1)
total2, idle2 = cpu_sample()
cpu = 100 * (1 - (idle2-idle1)/(total2-total1))

if not maintenance:
    check("cpu", threshold(cpu, 80, 95),
          f"CPU host: {cpu:.1f}%")

mem = {}

for line in Path("/proc/meminfo").read_text().splitlines():
    key, value = line.split(":", 1)
    mem[key] = int(value.split()[0])

available = mem["MemAvailable"] / 1048576

level = (
    "CRITICO" if available < 2
    else "ALERTA" if available < 4
    else "OK"
)

check("memory", level,
      f"RAM disponivel: {available:.2f} GiB")

for path in ["/", "/mnt/dados"]:
    usage = shutil.disk_usage(path)
    percent = 100 * usage.used / usage.total

    check("disk:" + path,
          threshold(percent, 80, 90),
          f"Disco {path}: {percent:.1f}% utilizado")

mounted = os.path.ismount("/mnt/dados")

check("mount", "OK" if mounted else "CRITICO",
      "Montagem /mnt/dados: " + str(mounted))

if mounted:
    backups = [
        p for p in BACKUPS.glob("meitou-*.tar.zst")
        if Path(str(p) + ".sha256").is_file()
    ]

    if backups:
        age = (time.time() - max(
            p.stat().st_mtime for p in backups
        )) / 3600

        check("backup_age", threshold(age, 26, 30),
              f"Backup mais recente: {age:.1f} horas")
    else:
        check("backup_age", "CRITICO",
              "Nenhum backup encontrado")

try:
    blocked_release = (BASE / ".auto-update-failed").read_text().strip()
except FileNotFoundError:
    blocked_release = ""

check(
    "update_blocked",
    "ALERTA" if blocked_release else "OK",
    f"Atualizacao bloqueada: {blocked_release}"
    if blocked_release else "Nenhuma atualizacao bloqueada"
)

for name in ["update", "backup", "retention"]:
    result = command(
        "systemctl", "show",
        f"meitou-{name}.service",
        "-p", "Result", "--value"
    )
    exit_code = command(
        "systemctl", "show",
        f"meitou-{name}.service",
        "-p", "ExecMainStatus", "--value"
    )

    ok = result == "success" or (result == "exit-code" and exit_code == "0")
    check("service:" + name,
          "OK" if ok else "ALERTA",
          f"Servico {name}: {result} (exit {exit_code})")

    timer = command(
        "systemctl", "show",
        f"meitou-{name}.timer",
        "-p", "ActiveState", "--value"
    )

    check("timer:" + name,
          "OK" if timer == "active" else "ALERTA",
          f"Timer {name}: {timer}")

try:
    status = command(
        "docker", "inspect",
        "-f", "{{.State.Status}}", CONTAINER
    )
except (subprocess.SubprocessError, OSError):
    status = "indisponivel"

check("container",
      "OK" if status == "running" else "CRITICO",
      f"Container Meitou: {status}")

if status == "running":
    print(command(
        "docker", "stats", "--no-stream",
        "--format",
        "{{.Name}} CPU={{.CPUPerc}} RAM={{.MemUsage}}",
        CONTAINER
    ))


# GAME METRICS
def persistent(key, level, message):
    pending = "_pending:" + key
    previous = old.get(pending, {})
    count = previous.get("count", 0)

    if level != previous.get("level"):
        count = 0

    count += 1

    new[pending] = {
        "level": level,
        "count": count
    }

    if level == "OK" or count >= 2:
        check(key, level, message)
    else:
        print("Aguardando confirmacao:", key, level)

if status == "running" or maintenance:
    from meitou_game_metrics import collect

    try:
        game = collect()
    except Exception as exc:
        persistent(
            "rcon", "CRITICO",
            "Falha na coleta Meitou: " + type(exc).__name__
        )
    else:
        persistent("rcon", "OK", "RCON respondendo")

        print("GAME_METRICS:", json.dumps(game))

        tick = game.get("tick_median_ms")

        if (
            tick is not None
            and game.get("tick_samples", 0) >= 6
            and game["players"] > 0
            and not game["paused"]
        ):
            persistent(
                "world_tick",
                threshold(tick, 12.5, 16.67),
                f"World tick mediano: {tick} ms; referencia 2x"
            )


# DAILY REPORTS
from meitou_reports import report

report(
    old, new, notify,
    locals().get("game"),
    cpu, available, maintenance
)


# AUTOMATIC ANNOUNCEMENTS
from meitou_announcements import announce

announce(
    old, new,
    locals().get("game"),
    maintenance
)

tmp = STATE.with_suffix(".tmp")
tmp.write_text(json.dumps(new, indent=2))
os.replace(tmp, STATE)

print("Monitoramento finalizado.")
