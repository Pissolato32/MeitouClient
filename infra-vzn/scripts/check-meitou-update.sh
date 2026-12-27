#!/bin/bash
set -euo pipefail

BASE=/mnt/dados/meitou-arm64
CONTAINER=meitou-arm64-test
FAILED="$BASE/.auto-update-failed"

PIPELINE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

cd "$BASE"
CURRENT_BUILD=$(docker inspect     -f '{{index .Config.Labels "br.vzn.build"}}'     "$CONTAINER")

CURRENT_IMAGE=$(docker inspect \
  -f '{{.Config.Image}}' "$CONTAINER")

STATUS=$(docker inspect \
  -f '{{.State.Status}}' "$CONTAINER")

if [[ "$STATUS" != "running" ]]; then
    echo "Meitou nao esta rodando. Atualizacao ignorada."
    exit 0
fi

if [[ "$CURRENT_IMAGE" =~ ^meitou-server:([0-9]+\.[0-9]+\.[0-9]+)-arm64$ ]]; then
    CURRENT="${BASH_REMATCH[1]}"
else
    echo "Imagem inesperada: $CURRENT_IMAGE"
    exit 1
fi

LATEST=$(curl -fsSL \
  --connect-timeout 10 \
  --max-time 30 \
  --retry 2 \
  'https://api.github.com/repos/VlcekM/MeitouClient/releases?per_page=50' |
  python3 -c 'import json,sys,re; print(max((r["tag_name"][1:] for r in json.load(sys.stdin) if not r["prerelease"] and not r["draft"] and re.fullmatch(r"v\d+\.\d+\.\d+",r["tag_name"])),key=lambda v:tuple(map(int,v.split(".")))))')

echo "Versao instalada: $CURRENT"
echo "Versao disponivel: $LATEST"

if [[ "$(printf '%s\n' "$CURRENT" "$LATEST" | sort -V | tail -1)" == "$CURRENT" ]] &&
   [[ "$CURRENT" != "$LATEST" ]]; then
    echo "Versao instalada superior a release disponivel. Downgrade bloqueado."
    exit 0
fi

if [[ "$CURRENT_BUILD" != "official-release-v1" ]]; then
    echo "Build de producao nao oficial. Atualizacao bloqueada."
    exit 1
fi

if [[ "$CURRENT" == "$LATEST" ]]; then
    echo "Servidor oficial atualizado. Nenhuma acao necessaria."
    exit 0
fi

TARGET_ID="$LATEST:official-v1"

echo "Identidade alvo: $TARGET_ID"

if [[ -f "$FAILED" ]] && { [[ "$(cat "$FAILED")" == "$TARGET_ID" ]] ||
      [[ "$(cat "$FAILED")" == "$LATEST" ]]; }; then
    echo "Versao $LATEST bloqueada apos falha anterior."
    exit 0
fi

if [[ "${1:-}" == "--check" ]]; then
    echo "Modo consulta: nenhuma atualizacao executada."
    exit 0
fi

echo "Iniciando atualizacao ARM64 para $LATEST"

if "$PIPELINE_DIR/update-meitou-arm64.sh" "$LATEST" \
    --build-cpus 2 \
    --build-memory 5g \
    --lab-memory 5632m \
    --bots-memory 512m \
    --host-reserve 1.5 \
    --min-runtime 2 \
    --timeout 1800 \
    --timeout-global 3600 \
    --retention-rollbacks 3; then

    rm -f "$FAILED"
    echo "Atualizacao concluida com sucesso."
else
    RC=$?

    if [[ "$RC" -eq 75 ]]; then
        echo "Atualizacao adiada: manutencao ou recursos insuficientes."
        echo "Nova tentativa na proxima verificacao automatica."
        exit 0
    fi

    printf '%s\n' "$TARGET_ID" > "$FAILED"
    echo "Falha. Versao bloqueada ate revisao manual."
    exit 1
fi
