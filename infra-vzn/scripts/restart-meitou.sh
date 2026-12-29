#!/bin/bash
set -euo pipefail

cd /mnt/dados/meitou-arm64
CONTAINER=meitou-arm64-test

THREADS="${1:-}"

case "$THREADS" in
    ""|auto|2|3|4) ;;
    *)
        echo "Uso: $0 [auto|2|3|4]"
        exit 1
        ;;
esac

exec 9>>"/tmp/meitou-update-$(id -u)-${CONTAINER}.lock"
flock -n 9 || {
    echo "Outra manutencao Meitou em andamento."
    exit 75
}

POLICY=$(docker inspect -f '{{.HostConfig.RestartPolicy.Name}}' "$CONTAINER")
RETRIES=$(docker inspect -f '{{.HostConfig.RestartPolicy.MaximumRetryCount}}' "$CONTAINER")

if [ "$POLICY" = "on-failure" ] && [ "$RETRIES" -gt 0 ]; then
    POLICY="on-failure:$RETRIES"
fi

MEITOU_RCON_PASSWORD="$(docker inspect \
  -f '{{range .Config.Env}}{{println .}}{{end}}' "$CONTAINER" |
  sed -n 's/^MEITOU_RCON_PASSWORD=//p')"
export MEITOU_RCON_PASSWORD

rcon() {
  sed -n '/^RCON = r"""$/,/^"""$/p' update-meitou-arm64.sh |
  sed '1d;$d' |
  docker run --rm -i \
    --network "container:$CONTAINER" \
    -e MEITOU_RCON_PASSWORD \
    python:3.12-alpine python - "$1" 27016
}

rcon "status"

rcon "say Reinicio programado del servidor en 3 minutos. Por favor, prepara."

sleep 120

rcon "say Reinicio del servidor en 1 minuto."

sleep 60

trap 'docker update --restart="$POLICY" "$CONTAINER"' EXIT

docker update --restart=no "$CONTAINER"

rcon "stop"

EXIT_CODE=$(timeout 300 docker wait "$CONTAINER")
test "$EXIT_CODE" = 0


if [[ -n "$THREADS" ]]; then

    VOLUME=$(docker inspect       -f '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Name}}{{end}}{{end}}'       "$CONTAINER")

    if [[ -z "$VOLUME" ]]; then
        echo "Volume de dados nao localizado."
        docker start "$CONTAINER"
        exit 1
    fi

    if ! docker run --rm -i       --pull never       --network none       --mount "type=volume,src=$VOLUME,dst=/data"       python:3.12-alpine python - "$THREADS" <<'CONFIG'
import json
import os
import shutil
import sys
import tempfile
from datetime import datetime
from pathlib import Path

p = Path("/data/meitou.user.json")
d = json.loads(p.read_text())
st = p.stat()

old = d.get("simThreads")
new = None if sys.argv[1] == "auto" else int(sys.argv[1])

backup = p.with_name(
    p.name + ".bak-" + datetime.now().strftime("%Y%m%d-%H%M%S-%f")
)

shutil.copy2(p, backup)
os.chown(backup, st.st_uid, st.st_gid)

print("Backup:", backup)
print("SimThreads anterior:", old)

d["simThreads"] = new

with tempfile.NamedTemporaryFile(
    mode="w", dir=p.parent, delete=False
) as f:
    tmp = Path(f.name)
    json.dump(d, f, indent=2)
    f.write("\n")

try:
    os.chmod(tmp, st.st_mode & 0o777)
    os.chown(tmp, st.st_uid, st.st_gid)
    json.loads(tmp.read_text())
    os.replace(tmp, p)
finally:
    tmp.unlink(missing_ok=True)

print("Novo SimThreads:", new)
CONFIG
    then
        echo "Falha na configuracao. Reiniciando servidor."
        docker start "$CONTAINER"
        exit 1
    fi
fi

docker start "$CONTAINER"

echo "Restart completed successfully."
