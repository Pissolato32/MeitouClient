from pathlib import Path
import json
import os
import tempfile
import sys

def migrate_0510(server, user):

    for key in ("bedHealRate", "bedrollHealRate"):
        if key in server:
            user[key] = server.pop(key)

    server.setdefault("townPropertyUpkeep", 1)
    server.setdefault("outpostUpkeep", "0")
    server.setdefault("abandonedBuildingDismantle", 0)
    server.setdefault("maxHousesPerTown", 0)
    server.setdefault("pluginsDir", "off")

    if server["pluginsDir"] != "off":
        raise RuntimeError(
            "Plugins ativos exigem revisao antes da implantacao oficial."
        )

    return {
        "bedHealRate": user.get("bedHealRate"),
        "bedrollHealRate": user.get("bedrollHealRate"),
        "squadXp": user.get("squadXp"),
        "townPropertyUpkeep": server["townPropertyUpkeep"],
        "outpostUpkeep": server["outpostUpkeep"],
        "abandonedBuildingDismantle":
            server["abandonedBuildingDismantle"],
        "maxHousesPerTown": server["maxHousesPerTown"],
        "pluginsDir": server["pluginsDir"]
    }

def write_atomic(path, data):
    st = path.stat()

    fd, tmp = tempfile.mkstemp(
        prefix=".migration-",
        dir=path.parent
    )

    try:
        with os.fdopen(fd, "w") as f:
            json.dump(data, f, indent=2)
            f.write("\n")
            f.flush()
            os.fsync(f.fileno())

        os.chmod(tmp, st.st_mode & 0o777)

        if os.geteuid() == 0:
            os.chown(tmp, st.st_uid, st.st_gid)

        os.replace(tmp, path)

    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)

def migrate_directory(directory):
    base = Path(directory)

    sp = base / "meitou.server.json"
    up = base / "meitou.user.json"

    server = json.loads(sp.read_text())
    user = json.loads(up.read_text())

    result = migrate_0510(server, user)

    write_atomic(sp, server)
    write_atomic(up, user)

    print(json.dumps(result, indent=2))
    print("CONFIG_MIGRATION_0510=PASS")

if __name__ == "__main__":
    migrate_directory(sys.argv[1])
