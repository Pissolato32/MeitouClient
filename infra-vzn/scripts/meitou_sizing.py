#!/usr/bin/env python3
"""Dimensionamento unico da homologacao Meitou (lab + bots + reserva do host).

Valores padrao: lab 6g (cabe o clone do SaveGame no save final), bots 512m,
reserva inicial de 1,5 GiB para o host -> 8 GiB livres para iniciar,
2 GiB de folga durante o teste. Todos configuraveis por ambiente ou flag,
sem comprometer a producao.
"""
import os
import re
import time
from pathlib import Path

DEFAULT_LAB_MEMORY = "6g"
DEFAULT_BOTS_MEMORY = "512m"
DEFAULT_HOST_RESERVE_GIB = 1.5
DEFAULT_MIN_RUNTIME_GIB = 2.0

_UNITS = {"k": 1 / 1024 ** 2, "m": 1 / 1024, "g": 1.0, "t": 1024.0}


def mem_to_gib(value):
    """Converte um valor de memoria do Docker (ex.: '6g', '512m') para GiB."""
    match = re.fullmatch(r"([\d.]+)\s*([gmkt])?", str(value).strip().lower())
    if not match:
        raise ValueError(f"Valor de memoria invalido: {value}")
    return float(match.group(1)) * _UNITS.get(match.group(2) or "g", 1.0)


def sizing(lab_memory=None, bots_memory=None, host_reserve=None, min_runtime=None):
    """Retorna os limites calculados para preflight e containers do laboratorio."""
    lab = lab_memory or os.environ.get("MEITOU_HOMOLOG_LAB_MEMORY", DEFAULT_LAB_MEMORY)
    bots = bots_memory or os.environ.get("MEITOU_HOMOLOG_BOTS_MEMORY", DEFAULT_BOTS_MEMORY)
    reserve = float(
        host_reserve if host_reserve is not None
        else os.environ.get("MEITOU_HOMOLOG_HOST_RESERVE", DEFAULT_HOST_RESERVE_GIB)
    )
    runtime = float(
        min_runtime if min_runtime is not None
        else os.environ.get("MEITOU_HOMOLOG_MIN_RUNTIME", DEFAULT_MIN_RUNTIME_GIB)
    )
    lab_gib = mem_to_gib(lab)
    bots_gib = mem_to_gib(bots)
    if lab_gib <= 0 or bots_gib <= 0 or reserve < 0 or runtime < 0:
        raise ValueError("Parametros de dimensionamento invalidos")
    return {
        "lab_memory": lab,
        "bots_memory": bots,
        "lab_gib": lab_gib,
        "bots_gib": bots_gib,
        "host_reserve_gib": reserve,
        "min_runtime_gib": runtime,
        "min_start_gib": lab_gib + bots_gib + reserve,
    }

def build_min_gib(build_memory, size):
    return mem_to_gib(build_memory) + max(
        size["host_reserve_gib"], size["min_runtime_gib"]
    )


def available_memory_gib():
    meminfo = Path("/proc/meminfo").read_text()

    return int(re.search(
        r"^MemAvailable:\s+(\d+)",
        meminfo,
        re.M
    )[1]) / 1048576


def wait_for_memory(required, phase, timeout):
    deadline = time.monotonic() + timeout
    consecutive = 0

    while True:
        available = available_memory_gib()

        print(
            f"{phase}: RAM {available:.2f} GiB / "
            f"{required:.2f} GiB requeridos",
            flush=True
        )

        if available >= required:
            consecutive += 1

            if consecutive >= 2:
                print(f"{phase}=PASS", flush=True)
                return True
        else:
            consecutive = 0

        remaining = deadline - time.monotonic()

        if remaining <= 0:
            print(
                f"ADIADO: RAM insuficiente em {phase}",
                flush=True
            )
            return False

        time.sleep(min(10, remaining))
