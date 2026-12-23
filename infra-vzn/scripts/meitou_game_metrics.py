import json
import os
import re
import statistics
import subprocess
from pathlib import Path

BASE = Path("/mnt/dados/meitou-arm64")
CONTAINER = "meitou-arm64-test"

def run(*args):
    return subprocess.check_output(
        args, text=True, timeout=25,
        stderr=subprocess.STDOUT
    )

def rcon_status():
    info = json.loads(
        run("docker", "inspect", CONTAINER)
    )[0]

    settings = dict(
        x.split("=", 1)
        for x in info["Config"]["Env"]
        if "=" in x
    )

    helper = (BASE / "update-meitou-arm64.sh").read_text()

    match = re.search(
        r'^RCON = r"""\n(.*?)^"""',
        helper, re.M | re.S
    )

    if not match:
        raise RuntimeError("RCON helper ausente")

    env = os.environ.copy()
    env.pop("DISCORD_WEBHOOK", None)
    env["MEITOU_RCON_PASSWORD"] = settings[
        "MEITOU_RCON_PASSWORD"
    ]

    result = subprocess.run(
        [
            "docker", "run", "--rm", "-i",
            "--pull", "never",
            "--network", "container:" + info["Id"],
            "-e", "MEITOU_RCON_PASSWORD",
            "python:3.12-alpine", "python",
            "-", "status --json", "27016"
        ],
        input=match.group(1),
        env=env,
        capture_output=True,
        text=True,
        timeout=25,
        check=True
    )

    data = json.loads(result.stdout)

    return {
        "version": data["version"],
        "players": len(data["players"]),
        "day": data["day"],
        "clock": data["clock"],
        "paused": data["paused"]
    }

def collect():
    data = rcon_status()

    logs = run(
        "docker", "logs",
        "--since", "5m",
        "--tail", "1000",
        CONTAINER
    )

    ticks = re.findall(
        r"tickprof\s+(\d+) ticks,\s+([\d.]+) ms a tick",
        logs
    )

    if ticks:
        values = [float(ms) for count, ms in ticks]

        data.update({
            "tick_samples": len(values),
            "tick_median_ms": round(
                statistics.median(values), 2
            ),
            "tick_max_ms": max(values),
            "ticks_per_second_est": round(
                statistics.median(
                    int(count) for count, ms in ticks
                ) / 10, 1
            )
        })

    hubs = [
        line for line in logs.splitlines()
        if re.search(r"\bhub\s+\d+ clients", line)
    ]

    if hubs:
        last = hubs[-1]

        patterns = {
            "network_kbs": r"([\d.]+) KB/s total",
            "per_player_kbs": r"([\d.]+) KB/s a client",
            "capture_ms": r"capture ([\d.]+) ms",
            "encode_ms": r"encode ([\d.]+) ms",
            "hub_tick_ms": r"world tick ([\d.]+) ms"
        }

        for key, pattern in patterns.items():
            match = re.search(pattern, last)

            if match:
                data[key] = float(match.group(1))

        for key, pattern in {
            "skipped_delta": r"(\d+) skipped",
            "abandoned_delta": r"(\d+) abandoned",
            "dropped_delta": r"(\d+) dropped"
        }.items():
            values = []

            for line in hubs:
                match = re.search(pattern, line)
                if match:
                    values.append(int(match.group(1)))

            if len(values) >= 2:
                if all(b >= a for a, b in zip(
                    values, values[1:]
                )):
                    data[key] = values[-1] - values[0]

    return data

if __name__ == "__main__":
    print(json.dumps(collect(), indent=2))
