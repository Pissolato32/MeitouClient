#!/usr/bin/env python3
"""Resolve the known fork/upstream sync conflicts by union, preserving both sides.

Fails loudly on any conflicted file it does not know, so a future sync with new
conflicts stops instead of silently dropping a customization.
"""
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path.cwd()

def read(p):
    return (ROOT / p).read_text()

def write(p, text):
    (ROOT / p).write_text(text)

def conflict_blocks(text):
    """Yield (ours, theirs) for each conflict block."""
    pattern = re.compile(
        r"<<<<<<<[^\n]*\n(.*?)=======\n(.*?)>>>>>>>[^\n]*\n", re.S
    )
    return pattern

def union(text):
    """Keep both sides of every conflict block, ours first."""
    return conflict_blocks(text).sub(lambda m: m.group(1) + m.group(2), text)

def resolve_docs(path):
    text = read(path)
    # Theirs has the newer keys (vendorStockMult, guardLabLoot); ours adds
    # bossTownRecovery. Take theirs and re-insert the fork key.
    def repl(m):
        theirs = m.group(2)
        return theirs.replace("`bossRespawn`,", "`bossRespawn`, `bossTownRecovery`,", 1)
    write(path, conflict_blocks(text).sub(repl, text))

def resolve_server_config(path):
    text = read(path)
    merged = (
        '        ("--boss-attack-slots", true), ("--boss-respawn", true), '
        '("--boss-town-recovery", false), ("--boss-leash", true), '
        '("--vendor-leash", true), ("--boss-guards", true),\n'
        '        ("--boss-guard-respawn", true), ("--nest-respawn", true), '
        '("--relocate-nests", false), ("--loot-respawn", true), '
        '("--guard-lab-loot", false),\n'
    )
    write(path, conflict_blocks(text).sub(lambda m: merged, text))

def resolve_save_capture(path):
    text = read(path)
    # Keep the fork side (restored-town faction handling); adapt to the
    # upstream `place` local introduced before the conflict.
    def repl(m):
        ours = m.group(1)
        return ours.replace("data.Sites[site].UnknownReplacement", "place.UnknownReplacement") \
                   .replace("data.Sites[site].Town.Faction", "place.Town.Faction")
    write(path, conflict_blocks(text).sub(repl, text))

RESOLVERS = {
    "docs/dedicated-server.md": resolve_docs,
    "src/Meitou.Game/Host/GameOptions.cs": lambda p: write(p, union(read(p))),
    "src/Meitou.Game/Host/ServerConfigFile.cs": resolve_server_config,
    "src/Meitou.Simulation/Saving/SaveCapture.cs": resolve_save_capture,
}

def main():
    conflicted = subprocess.run(
        ["git", "diff", "--name-only", "--diff-filter=U"],
        capture_output=True, text=True, check=True,
    ).stdout.split()
    unknown = [f for f in conflicted if f not in RESOLVERS]
    if unknown:
        print("Unknown sync conflicts, refusing to guess:", *unknown, sep="\n", file=sys.stderr)
        return 1
    for f in conflicted:
        RESOLVERS[f](f)
        text = read(f)
        if "<<<<<<<" in text or ">>>>>>>" in text:
            print(f"Conflict markers remain in {f}", file=sys.stderr)
            return 1
        subprocess.run(["git", "add", f], check=True)
        print(f"resolved {f}")
    return 0

if __name__ == "__main__":
    sys.exit(main())
