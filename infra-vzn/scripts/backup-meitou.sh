#!/bin/bash
set -euo pipefail
umask 077

BASE=/mnt/dados/meitou-arm64
DEST=/mnt/dados/backups/meitou
CONTAINER=meitou-arm64-test
STAMP=$(date +%Y%m%d-%H%M%S)
SAVE="backup-auto-$STAMP"
ARCHIVE="meitou-$STAMP.tar.zst"

cd "$BASE"

mountpoint -q /mnt/dados
test -d "$DEST"

LOCK_PATH="/tmp/meitou-update-$(id -u)-${CONTAINER}.lock"

if [[ -n "${MEITOU_PARENT_LOCK_FD:-}" ]]; then
    LOCK_FD="$MEITOU_PARENT_LOCK_FD"

    if [[ ! "$LOCK_FD" =~ ^[0-9]+$ ]] ||
       [[ ! "/proc/$$/fd/$LOCK_FD" -ef "$LOCK_PATH" ]]; then
        echo "Lock herdado invalido. Abortando."
        exit 1
    fi
else
    exec 9>>"$LOCK_PATH"
    LOCK_FD=9
fi

flock -n "$LOCK_FD" || {
    echo "Manutencao em andamento. Backup adiado."
    exit 75
}

CID=$(docker inspect -f '{{.Id}}' "$CONTAINER")
test "$(docker inspect -f '{{.State.Running}}' "$CID")" = true

VOLUME=$(docker inspect -f \
'{{range .Mounts}}{{if eq .Destination "/data"}}{{if eq .Type "volume"}}{{.Name}}{{end}}{{end}}{{end}}' \
"$CID")

case "$VOLUME" in
    meitou-arm64-test-data|meitou-arm64-test-data-*) ;;
    *) echo "Volume inesperado. Abortando."; exit 1 ;;
esac

MEITOU_RCON_PASSWORD="$(docker inspect \
  -f '{{range .Config.Env}}{{println .}}{{end}}' "$CID" |
  sed -n 's/^MEITOU_RCON_PASSWORD=//p')"
export MEITOU_RCON_PASSWORD

test -n "$MEITOU_RCON_PASSWORD"

rcon() {
    sed -n '/^RCON = r"""$/,/^"""$/p' update-meitou-arm64.sh |
    sed '1d;$d' |
    docker run --rm -i \
      --network "container:$CID" \
      -e MEITOU_RCON_PASSWORD \
      python:3.12-alpine python - "$1" 27016
}

STAGE=$(mktemp -d "$DEST/.stage.XXXXXX")
trap 'rm -rf -- "$STAGE"' EXIT

mkdir -p "$STAGE/data/save"

echo "Gerando save online: $SAVE"

RESULT=$(rcon "save $SAVE")
echo "$RESULT"

grep -Fxq "saved ($SAVE)" <<< "$RESULT"

docker cp "$CID:/data/save/$SAVE" "$STAGE/data/save/"

test -s "$STAGE/data/save/$SAVE/quick.save"

for FILE in meitou.user.json meitou.server.json __tutorials.data
do
    docker cp "$CID:/data/$FILE" "$STAGE/data/"
done

docker cp "$CID:/data/terrain" "$STAGE/data/"

echo "Gerando snapshot consistente do SQLite..."

docker run --rm -i \
  --network none \
  --pull never \
  --user "$(id -u):$(id -g)" \
  --mount "type=volume,src=$VOLUME,dst=/source,readonly" \
  --mount "type=bind,src=$STAGE/data,dst=/backup" \
  python:3.12-alpine python - <<'PY'
import sqlite3
from contextlib import closing

from pathlib import Path

source = Path("/source")
target = Path("/backup")

databases = sorted(source.glob("*.sqlite3"))

if source / "characters.sqlite3" not in databases:
    raise RuntimeError("characters.sqlite3 ausente")

for database in databases:
    if database.is_symlink() or not database.is_file():
        raise RuntimeError(f"Banco inesperado: {database.name}")

    with closing(sqlite3.connect(
        database.as_uri() + "?mode=ro",
        uri=True,
        timeout=30
    )) as src:
        with closing(sqlite3.connect(
            str(target / database.name)
        )) as dst:
            src.backup(dst, pages=128, sleep=0.05)
            dst.execute("PRAGMA journal_mode=DELETE")

            result = dst.execute(
                "PRAGMA integrity_check"
            ).fetchall()

            if result != [("ok",)]:
                raise RuntimeError(
                    f"SQLite integrity check failed: {database.name}"
                )

    print(f"SQLite integrity_check: OK - {database.name}")

print(f"Total de bancos copiados: {len(databases)}")
PY

docker inspect -f '{{.Config.Image}}' "$CID" \
  > "$STAGE/data/image.txt"

docker inspect -f '{{json .Config.Cmd}}' "$CID" \
  > "$STAGE/data/container-args.json"

echo "Compactando backup..."

tar -I 'zstd -T1 -3' \
  -cf "$STAGE/$ARCHIVE" \
  -C "$STAGE/data" .

echo "Validando arquivo compactado..."

zstd -t "$STAGE/$ARCHIVE"
tar -I zstd -tf "$STAGE/$ARCHIVE" >/dev/null

mv "$STAGE/$ARCHIVE" "$DEST/$ARCHIVE"

(
    cd "$DEST"
    sha256sum "$ARCHIVE" > "$ARCHIVE.sha256"
    sha256sum -c "$ARCHIVE.sha256"
)

echo "Removendo apenas o save temporario deste backup..."

docker exec "$CID" sh -ec '
case "$1" in
    backup-auto-*) rm -rf -- "/data/save/$1" ;;
    *) exit 1 ;;
esac
' sh "$SAVE"

echo "Backup concluido:"
ls -lh "$DEST/$ARCHIVE"


if [[ "${1:-}" != "--no-retention" ]]; then
    python3 "$BASE/backup-retention-meitou.py" --apply
fi

printf "BACKUP_ARCHIVE=%s\n" "$DEST/$ARCHIVE"
