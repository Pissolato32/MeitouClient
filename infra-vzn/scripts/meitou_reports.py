import json
import time
import statistics
import shutil
from pathlib import Path
from datetime import datetime

BASE = Path("/mnt/dados/meitou-arm64")
BACKUPS = Path("/mnt/dados/backups/meitou")
HISTORY = BASE / "monitor-history.json"

def report(old, new, notify, game, cpu, available, maintenance):

    now = time.time()
    today = datetime.now().date().isoformat()

    history = (
        json.loads(HISTORY.read_text())
        if HISTORY.exists()
        else []
    )

    history = [
        x for x in history
        if now - x["time"] <= 86400
    ]

    history.append({
        "time": now,
        "cpu": round(cpu, 2),
        "ram_available": round(available, 2),
        "game": game
    })

    tmp = HISTORY.with_suffix(".tmp")
    tmp.write_text(json.dumps(history))
    tmp.replace(HISTORY)

    if game and not maintenance:
        version = game["version"]
        previous = old.get("_reported_version")

        if previous and previous != version:
            notify(
                "VERSAO ALTERADA E RCON OK\n"
                f"Anterior: {previous}\n"
                f"Atual: {version}"
            )

        new["_reported_version"] = version

    backups = sorted(
        p for p in BACKUPS.glob("meitou-*.tar.zst")
        if Path(str(p) + ".sha256").is_file()
    )

    latest = backups[-1] if backups else None

    if latest and new.get("service:backup") == "OK":
        previous = old.get("_reported_backup")

        if previous != latest.name:
            size = latest.stat().st_size / 1048576

            notify(
                "BACKUP CONCLUIDO\n"
                f"Arquivo: {latest.name}\n"
                f"Tamanho: {size:.2f} MiB"
            )

            new["_reported_backup"] = latest.name

    if datetime.now().hour < 8:
        return

    if old.get("_daily_report_date") == today:
        return

    games = [
        x["game"] for x in history if x.get("game")
    ]

    peak = max(
        (g["players"] for g in games), default=0
    )

    ticks = [
        g["tick_median_ms"]
        for g in games
        if "tick_median_ms" in g
        and g["players"] > 0
        and not g["paused"]
    ]

    tick_text = (
        f"{statistics.mean(ticks):.2f} ms"
        if ticks else "Sem amostras"
    )

    cpu_avg = statistics.mean(
        x["cpu"] for x in history
    )

    disk = shutil.disk_usage("/mnt/dados")
    disk_percent = 100 * disk.used / disk.total

    notify(
        "RESUMO DIARIO DO SERVIDOR\n"
        f"Amostras: {len(history)}\n"
        f"Pico de jogadores observado: {peak}\n"
        f"World tick medio das amostras: {tick_text}\n"
        f"CPU media amostrada: {cpu_avg:.1f}%\n"
        f"RAM disponivel atual: {available:.2f} GiB\n"
        f"Disco de dados: {disk_percent:.1f}%\n"
        f"RCON atual: {'OK' if game else 'Sem resposta nesta coleta'}"
    )

    new["_daily_report_date"] = today
