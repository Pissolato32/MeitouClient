#!/usr/bin/env bash
# Run from Linux/WSL with access to the Docker daemon, NOT inside Meitou.
set -euo pipefail

command -v docker >/dev/null || { echo 'Docker CLI not found.' >&2; exit 1; }
command -v python3 >/dev/null || { echo 'Install python3 first.' >&2; exit 1; }

exec python3 - "$@" <<'PY'
import argparse, datetime, fcntl, json, os, re, secrets, shutil, subprocess, sys, time, urllib.request
from pathlib import Path

# ============================================================
# Argumentos de linha de comando
# ============================================================
parser = argparse.ArgumentParser(description="Update Meitou without destroying the original world.")
parser.add_argument("version", help="Pinned stable version, e.g. 0.37.0")
parser.add_argument("--container", default="meitou-arm64-test")
parser.add_argument("--base", default="/mnt/dados/meitou-arm64")
parser.add_argument("--sdk", default="mcr.microsoft.com/dotnet/sdk:11.0")
parser.add_argument("--build-memory", default="5g")
parser.add_argument("--build-cpus", default="4")
parser.add_argument("--public-name", help="Opt in to public server list with this name")
parser.add_argument("--public-port", type=int, default=27015)
parser.add_argument("--timeout", type=int, default=900, help="Seconds to wait for startup (default 900)")
# --- Melhorias: novos argumentos ---
parser.add_argument("--dry-run", action="store_true", help="Validate only, make no changes")
parser.add_argument("--max-retries", type=int, default=3, help="Max retries for transient failures")
parser.add_argument("--retry-delay", type=int, default=30, help="Base delay between retries (seconds)")
parser.add_argument("--retention-rollbacks", type=int, default=3, help="Max rollback containers/volumes to keep")
parser.add_argument("--timeout-global", type=int, default=3600, help="Global timeout for the whole update (seconds)")
parser.add_argument("--lab-memory", help="Homologation lab memory (default: 6g)")
parser.add_argument("--bots-memory", help="Homologation bots memory (default: 512m)")
parser.add_argument("--host-reserve", type=float, help="Host reserve in GiB (default: 1.5)")
parser.add_argument("--min-runtime", type=float, help="Minimum free RAM during test in GiB (default: 2)")
parser.add_argument("--vzn", action="store_true")
parser.add_argument("--build-only", action="store_true")
args = parser.parse_args()

if args.vzn:
    parser.error("Production accepts official releases only.")
if not re.fullmatch(r"\d+\.\d+\.\d+", args.version):
    parser.error("use a numeric pinned version")
if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.-]*", args.container):
    parser.error("invalid container name")
if not 1 <= args.public_port <= 65535:
    parser.error("public port must be between 1 and 65535")
if args.public_name is not None and not args.public_name.strip():
    parser.error("public name must not be blank")
if args.timeout < 30:
    parser.error("timeout must be at least 30 seconds")
if args.max_retries < 0:
    parser.error("max-retries must be >= 0")
if args.retry_delay < 1:
    parser.error("retry-delay must be >= 1")
if args.retention_rollbacks < 1:
    parser.error("retention-rollbacks must be >= 1")
if args.timeout_global < 300:
    parser.error("timeout-global must be >= 300 seconds")

BASE = Path(args.base).resolve()
CONTAINER = args.container
DRY_RUN = args.dry_run
MAX_RETRIES = args.max_retries
RETRY_BASE_DELAY = args.retry_delay
RETENTION_ROLLBACKS = args.retention_rollbacks
TIMEOUT_GLOBAL = args.timeout_global
GLOBAL_DEADLINE = time.monotonic() + TIMEOUT_GLOBAL

name = args.container
image = f"meitou-server:{args.version}-arm64" + ("-vzn" if args.vzn else "")
manifest = None
patch_path = None

if args.vzn:
    import hashlib
    manifest_path = BASE / "vzn-manifest.json"
    manifest = json.loads(manifest_path.read_text())
    if manifest["schema"] != 1 or manifest["enabled"] is not True:
        sys.exit("Invalid VZN manifest.")
    if manifest["policy"] != "fail-closed":
        sys.exit("Invalid VZN policy.")
    patch_path = manifest_path.parent / manifest["patch"]
    if hashlib.sha256(patch_path.read_bytes()).hexdigest() != manifest["patch_sha256"]:
        sys.exit("VZN patch checksum mismatch.")

copy_img, rcon_img = "alpine:3.22", "python:3.12-alpine"
stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S") + "-" + secrets.token_hex(3)
backup = f"{name}-rollback-{stamp}"
candidate = f"{name}-next-{stamp}"
failed = f"{name}-failed-{stamp}"
volume = f"{name}-data-{args.version}-{stamp}"
LOCK_PATH = f"/tmp/meitou-update-{os.getuid()}-{name}.lock"
BACKUPS = Path("/mnt/dados/backups/meitou")

# Tuning P1-P5 (host ARM Neoverse-N1, 4 cores, 23 GiB RAM)
TUNING_MEMORY = "18g"
TUNING_MEMORY_SWAP = "20g"
TUNING_GC_HEAPS = "4"
TUNING_GC_NOAFFINITIZE = "0"
TUNING_NAV_PREBAKE = "towns"
TUNING_MAX_PLAYERS = "0"
TUNING_SIM_THREADS = 1
sys.path.insert(0, str(Path(args.base).resolve()))
from meitou_sizing import sizing, build_min_gib
SIZE = sizing(args.lab_memory, args.bots_memory, args.host_reserve, args.min_runtime)

# ============================================================
# Melhoria 5: Notificações Discord para o processo de atualização
# ============================================================
def notify_discord(message):
    """Envia notificação via Discord webhook, se configurado."""
    webhook = os.environ.get("DISCORD_WEBHOOK")
    if not webhook:
        print("(DISCORD_WEBHOOK not set; skipping notification)")
        return
    data = json.dumps({
        "content": "[VZN | Atualizacao] " + message,
        "allowed_mentions": {"parse": []}
    }).encode()
    request = urllib.request.Request(
        webhook,
        data=data,
        headers={
            "Content-Type": "application/json",
            "User-Agent": "MeitouUpdater/1.0"
        }
    )
    try:
        with urllib.request.urlopen(request, timeout=15) as r:
            print("Notificacao Discord enviada:", r.status)
    except Exception as exc:
        print("Falha na notificacao Discord:", type(exc).__name__)

def notify_update_start(target_version):
    notify_discord(f"Atualizacao iniciada para v{target_version} no container {CONTAINER}")

def notify_update_success(target_version):
    notify_discord(f"Atualizacao concluida com sucesso para v{target_version} no container {CONTAINER}")

def notify_update_failure(target_version, reason):
    notify_discord(f"FALHA na atualizacao para v{target_version}: {reason}")

def notify_update_defer(target_version, reason):
    notify_discord(f"Atualizacao adiara para v{target_version}: {reason}")

# ============================================================
# Lock compartilhado via flock no mesmo inode (nunca unlink)
# ============================================================
def acquire_lock():
    """Abre o lock compartilhado e adquire flock exclusivo no mesmo inode.

    Outros scripts (backup, retention, restart, announcements, predeploy,
    homologation) usam flock no mesmo caminho. Nunca se deve remover ou
    recriar o arquivo: isso trocaria o inode e quebraria a exclusao mutua.
    """
    fd = os.open(LOCK_PATH, os.O_RDWR | os.O_CREAT, 0o644)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        os.close(fd)
        return None
    # Metadados de diagnostico escritos no MESMO fd/inode, sem unlink
    try:
        meta = (
            f"PID={os.getpid()}\n"
            f"STARTED={datetime.datetime.now().isoformat()}\n"
            f"CONTAINER={CONTAINER}\n"
            f"VERSION={args.version}\n"
        ).encode()
        os.ftruncate(fd, 0)
        os.pwrite(fd, meta, 0)
    except OSError:
        pass
    return fd

# ============================================================
# Melhoria 4: Timeout global da operacao
# ============================================================
def check_global_timeout(step_name):
    """Verifica se o timeout global foi excedido."""
    if time.monotonic() > GLOBAL_DEADLINE:
        raise TimeoutError(
            f"Tempo global esgotado ({TIMEOUT_GLOBAL}s) durante: {step_name}"
        )

# ============================================================
# Melhoria 11: Retry com backoff exponencial
# ============================================================
def retry_with_backoff(func, *func_args, **func_kwargs):
    """Executa func com retry e backoff exponencial para falhas transitórias."""
    last_exc = None
    for attempt in range(MAX_RETRIES + 1):
        try:
            return func(*func_args, **func_kwargs)
        except (BlockingIOError, TimeoutError, subprocess.TimeoutExpired) as exc:
            last_exc = exc
            if attempt < MAX_RETRIES:
                delay = RETRY_BASE_DELAY * (2 ** attempt)
                print(f"Tentativa {attempt+1}/{MAX_RETRIES} após {delay}s: {type(exc).__name__}: {exc}")
                time.sleep(delay)
            else:
                raise
    raise last_exc

# ============================================================
# Funções Docker / RCON existentes (mantidas)
# ============================================================
def docker(*a, capture=False, env=None, input=None, timeout=None):
    # Never print command arguments/environment: they may contain credentials.
    result = subprocess.run(["docker", *map(str, a)], text=True, check=True,
                            env=env, input=input, timeout=timeout,
                            stdout=subprocess.PIPE if capture else None)
    return result.stdout.strip() if capture else None

def inspect(container):
    return json.loads(docker("inspect", "--type", "container", container, capture=True))[0]

def image_inspect(ref):
    return json.loads(docker("image", "inspect", ref, capture=True))[0]

def env_dict(items):
    return dict(x.split("=", 1) for x in items or [] if "=" in x)

def restart_policy(policy):
    p = policy.get("Name") or "no"
    if p == "on-failure" and policy.get("MaximumRetryCount"):
        return f"on-failure:{policy['MaximumRetryCount']}"
    return p

RCON = r"""
import os, socket, struct, sys
command, port = sys.argv[1], int(sys.argv[2])
def read_exact(s,n):
    v=b""
    while len(v)<n:
        b=s.recv(n-len(v))
        if not b: raise EOFError("RCON connection closed")
        v+=b
    return v
def send(s, i, t, text):
    p=struct.pack("<ii", i,t)+text.encode("utf-8")+b"\0\0"
    s.sendall(struct.pack("<i",len(p))+p)
def recv(s):
    n=struct.unpack("<i",read_exact(s,4))[0]
    if not 10 <= n <= 1048576: raise ValueError("Invalid RCON packet")
    p=read_exact(s,n)
    return (*struct.unpack("<ii",p[:8]),p[8:-2].decode("utf-8",errors="replace"))
with socket.create_connection(("127.0.0.1",port),timeout=8) as s:
    s.settimeout(12)
    send(s,11,3,os.environ["MEITOU_RCON_PASSWORD"])
    for _ in range(8):
        i,t,msg=recv(s)
        if i==-1: raise PermissionError("RCON auth rejected")
        if i==11 and t==2: break
    else: raise RuntimeError("Missing RCON auth response")
    if command.strip().lower().split()[:1] == ["save"]:
        s.settimeout(120)
    send(s,12,2,command)
    if command=="stop":
        print("Authenticated stop sent.")
        try:
            s.settimeout(3)
            recv(s)
        except (EOFError, socket.timeout, ConnectionResetError):
            pass
    else:
        for _ in range(8):
            i,t,msg=recv(s)
            if i==12:
                print(msg)
                break
        else: raise RuntimeError("Missing RCON command response")
"""

# ============================================================
# Melhoria 6: Chamadas RCON reutilizáveis (múltiplos comandos em uma sessão)
# ============================================================
RCON_MULTI = r"""
import os, socket, struct, sys
argv = sys.argv[1:]
port = 27016
cmds = []
for a in argv:
    if a.isdigit() and not cmds:
        continue
    if a.isdigit() and a == argv[-1]:
        port = int(a)
    else:
        cmds.append(a)
def read_exact(s,n):
    v=b""
    while len(v)<n:
        b=s.recv(n-len(v))
        if not b: raise EOFError("RCON connection closed")
        v+=b
    return v
def send(s, i, t, text):
    p=struct.pack("<ii", i,t)+text.encode("utf-8")+b"\0\0"
    s.sendall(struct.pack("<i",len(p))+p)
def recv(s):
    n=struct.unpack("<i",read_exact(s,4))[0]
    if not 10 <= n <= 1048576: raise ValueError("Invalid RCON packet")
    p=read_exact(s,n)
    return (*struct.unpack("<ii",p[:8]),p[8:-2].decode("utf-8",errors="replace"))
with socket.create_connection(("127.0.0.1",port),timeout=8) as s:
    s.settimeout(12)
    send(s,11,3,os.environ["MEITOU_RCON_PASSWORD"])
    for _ in range(8):
        i,t,msg=recv(s)
        if i==-1: raise PermissionError("RCON auth rejected")
        if i==11 and t==2: break
    else: raise RuntimeError("Missing RCON auth response")
    for cmd in cmds:
        send(s,12,2,cmd)
        for _ in range(8):
            i,t,msg=recv(s)
            if i==12:
                print(f">>> {cmd}")
                print(msg)
                break
        else:
            print(f">>> {cmd}")
            print("ERRO: sem resposta do RCON")
"""

def rcon(container, command, password, port=27016):
    env = dict(os.environ, MEITOU_RCON_PASSWORD=password)
    return docker("run", "--rm", "-i", "--network", f"container:{container}",
                  "-e", "MEITOU_RCON_PASSWORD", rcon_img, "python", "-", command, str(port),
                  capture=True, env=env, input=RCON,
                  timeout=150 if command.strip().lower().split()[:1] == ["save"] else 35)

def rcon_multi(container, commands, password, port=27016):
    """Executa múltiplos comandos RCON em uma única sessão (menos overhead de container)."""
    env = dict(os.environ, MEITOU_RCON_PASSWORD=password)
    cmdline = list(commands) + [str(port)]
    return docker("run", "--rm", "-i", "--network", f"container:{container}",
                  "-e", "MEITOU_RCON_PASSWORD", rcon_img, "python", "-", *cmdline,
                  capture=True, env=env, input=RCON_MULTI, timeout=60)

def wait_stopped(ref):
    end = time.monotonic() + 300
    while time.monotonic() < end:
        s = inspect(ref)["State"]
        if not s["Running"] and not s["Restarting"]:
            if s["ExitCode"] != 0 or s["OOMKilled"]:
                raise RuntimeError(f"Unexpected server exit: {s['ExitCode']}")
            return
        time.sleep(2)
    raise RuntimeError("Meitou did not shut down within five minutes. No forced stop of the old server.")

def option(cmd, flag, default=None):
    for i, x in enumerate(cmd):
        if x == flag:
            if i+1 >= len(cmd): raise RuntimeError(f"Missing argument for {flag}")
            return cmd[i+1]
        if x.startswith(flag+"="): return x.split("=",1)[1]
    return default

def set_cmd_flag(cmd, flag, value):
    """Remove uma flag (e seu valor) e a readiciona com o valor de tuning."""
    clean, i = [], 0
    while i < len(cmd):
        f = cmd[i]
        if f == flag: i += 2
        elif f.startswith(flag + "="): i += 1
        else: clean.append(f); i += 1
    return clean + [flag, str(value)]

# ============================================================
# Melhoria 12: Limpeza de rollbacks orfãos
# ============================================================
def cleanup_rollbacks(keep_n):
    """Retencao centralizada no meitou-retention.service."""
    print("Retencao delegada ao meitou-retention.timer.", flush=True)

# ============================================================
# Melhoria 7: Teste de integridade do backup (listagem + verificação de arquivos)
# ============================================================
def test_backup_integrity(archive_path):
    """Verifica SHA-256, listagem, quick.save e bancos SQLite do backup."""
    import hashlib
    archive = Path(archive_path)
    checksum = Path(str(archive) + ".sha256")
    fields = checksum.read_text().strip().split(maxsplit=1)
    if len(fields) != 2 or fields[1].lstrip("*") != archive.name or not re.fullmatch("[0-9a-fA-F]{64}", fields[0]):
        raise RuntimeError("Checksum do backup invalido")
    h = hashlib.sha256()
    with archive.open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    if h.hexdigest() != fields[0].lower():
        raise RuntimeError("SHA-256 do backup divergente")
    listing = subprocess.run(
        ["tar", "-I", "zstd", "-tf", str(archive)],
        check=True, capture_output=True, text=True, timeout=120
    ).stdout
    files = listing.splitlines()
    has_save = any("quick.save" in f for f in files)
    has_db = any(f.endswith(".sqlite3") for f in files)
    if not has_save:
        raise RuntimeError("Backup nao contem quick.save")
    if not has_db:
        raise RuntimeError("Backup nao contem bancos SQLite")
    print(f"Backup integrity: OK ({len(files)} arquivos, save={has_save}, db={has_db})")

# ============================================================
# Melhoria 9: Senhas via arquivo (--env-file) em vez de variáveis de ambiente expostas
# ============================================================
def write_env_file(passwords):
    """Escreve um arquivo temporário com as variáveis de ambiente sensíveis."""
    env_path = Path(f"/tmp/meitou-env-{stamp}.env")
    lines = [f"{k}={v}" for k, v in passwords.items()]
    env_path.write_text("\n".join(lines) + "\n")
    os.chmod(env_path, 0o600)
    return env_path

# ============================================================
# Melhoria 10: Validação de compatibilidade do world
# ============================================================
def validate_world_compatibility(data_volume_name):
    """Valida arquivos essenciais diretamente no volume, somente leitura."""
    docker("volume", "inspect", data_volume_name, capture=True, timeout=30)
    result = docker("run", "--rm", "--pull", "never", "--network", "none",
        "--mount", f"type=volume,src={data_volume_name},dst=/data,readonly",
        copy_img, "sh", "-ec",
        "test -s /data/meitou.user.json && "
        "test -s /data/meitou.server.json && "
        "test -s /data/characters.sqlite3 && "
        "test -s /data/positions.sqlite3 && "
        "echo CONFIG_OK DB_OK",
        capture=True, timeout=30)
    if "CONFIG_OK DB_OK" not in result:
        raise RuntimeError("Arquivos essenciais do world ausentes")
    print("World compatibility: CONFIG_OK DB_OK", flush=True)

def apply_sim_threads_tuning(vol_name, threads):
    """P1: ajusta simThreads no volume de dados com o container parado (o jogo regrava o JSON no boot)."""
    docker("run", "--rm", "-i", "--network", "none", "--pull", "never",
           "--mount", f"type=volume,src={vol_name},dst=/data",
           rcon_img, "python", "-", input=f"""
import json, os, shutil, tempfile
from datetime import datetime
from pathlib import Path
for name in ('meitou.user.json', 'meitou.server.json'):
    p = Path('/data') / name
    if not p.is_file(): continue
    d = json.loads(p.read_text())
    st = p.stat()
    if d.get('simThreads') == {threads}: continue
    bak = p.with_name(p.name + '.bak-' + datetime.now().strftime('%Y%m%d-%H%M%S-%f'))
    shutil.copy2(p, bak); os.chown(bak, st.st_uid, st.st_gid)
    d['simThreads'] = {threads}
    with tempfile.NamedTemporaryFile('w', dir=p.parent, delete=False) as f:
        tmp = Path(f.name); json.dump(d, f, indent=2); f.write('\\n')
    os.chmod(tmp, st.st_mode & 0o777); os.chown(tmp, st.st_uid, st.st_gid)
    json.loads(tmp.read_text()); os.replace(tmp, p)
    print('P1:', name, 'simThreads ->', {threads})
""", timeout=60)

# ============================================================
# Melhoria 8: Modo dry-run
# ============================================================
if DRY_RUN:
    print("=== MODO DRY-RUN: nenhuma alteracao sera feita ===")
    print(f"Container alvo: {CONTAINER}")
    print(f"Versao alvo: {image}")
    print(f"Base: {BASE}")
    print(f"Max retries: {MAX_RETRIES}")
    print(f"Retry delay base: {RETRY_BASE_DELAY}s")
    print(f"Retention rollbacks: {RETENTION_ROLLBACKS}")
    print(f"Timeout global: {TIMEOUT_GLOBAL}s")
    print(f"Public name: {args.public_name}")
    print(f"Public port: {args.public_port}")
    if not BASE.is_dir():
        sys.exit(f"Expected build directory does not exist: {BASE}")
    if shutil.which("git") is None:
        sys.exit("Install git on the host.")
    print("DRY-RUN: validacoes previas OK. Nenhuma alteracao feita.")
    sys.exit(0)

# ============================================================
# Inicio da atualizacao real
# ============================================================

# Lock compartilhado: se ocupado, ADIAR (75) e nunca bloquear a versao
lock_fd = acquire_lock()
if lock_fd is None:
    print("Another operation holds the shared lock. Update deferred.", flush=True)
    sys.exit(75)
env_file_path = None

try:
    notify_update_start(args.version)
    # Melhoria 4: verificar timeout global antes de começar
    check_global_timeout("inicio")

    if not BASE.is_dir():
        sys.exit(f"Expected build directory does not exist: {BASE}")
    if shutil.which("git") is None:
        sys.exit("Install git on the host.")

    def check_space():
        docker_root = Path(subprocess.check_output(
            ["docker", "info", "--format", "{{.DockerRootDir}}"],
            text=True
        ).strip())
        for path in (BASE, docker_root):
            free = shutil.disk_usage(path).free / 1024**3
            print(f"Disk preflight: {path}: {free:.2f} GiB free", flush=True)
            check_global_timeout("check_space")
            if free < 5:
                print(f"Insufficient disk space: {path}", flush=True)
                sys.exit(75)
    check_space()

    # VZN_RELEASE_CACHE_V1
    tag = "v" + args.version
    upstream = "https://github.com/VlcekM/MeitouClient.git"

    refs = subprocess.check_output(
        ["git", "ls-remote", "--tags", upstream,
         f"refs/tags/{tag}", f"refs/tags/{tag}^{{}}"],
        text=True, timeout=60
    )

    remote_tags = {
        line.split()[1]: line.split()[0]
        for line in refs.splitlines() if line.strip()
    }

    official_commit = remote_tags.get(
        f"refs/tags/{tag}^{{}}",
        remote_tags.get(f"refs/tags/{tag}")
    )

    if not official_commit:
        sys.exit("Official release tag not found.")

    if args.vzn and args.version == manifest["validated_release"]:
        if official_commit != manifest["official_commit"]:
            sys.exit("Pinned official commit mismatch.")

    build_kind = "vzn-patches-v1" if args.vzn else "official-release-v1"
    source_url = (
        "https://github.com/Pissolato32/MeitouClient"
        if args.vzn else "https://github.com/VlcekM/MeitouClient"
    )

    cached = None
    result = subprocess.run(
        ["docker", "image", "inspect", image],
        capture_output=True, text=True
    )

    if result.returncode == 0:
        cached = json.loads(result.stdout)[0]

    labels = (
        (cached.get("Config", {}).get("Labels") or {})
        if cached else {}
    )

    reusable = bool(
        cached
        and cached.get("Os") == "linux"
        and cached.get("Architecture") == "arm64"
        and labels.get("org.opencontainers.image.source") == source_url
        and (
            labels.get("br.vzn.base-revision") == official_commit
            if args.vzn else
            labels.get("org.opencontainers.image.revision") == official_commit
        )
        and labels.get("org.opencontainers.image.version")
            == args.version
        and labels.get("br.vzn.build") == build_kind
        and (
            not args.vzn or (
                labels.get("br.vzn.patch-sha256") == manifest["patch_sha256"]
                and labels.get("br.vzn.tests") == "passed"
            )
        )
    )

    if reusable:
        print(f"Reusing verified ARM64 image: {cached['Id']}",
              flush=True)
    else:
        print("No verified cached image. Build required.",
              flush=True)
        meminfo = Path("/proc/meminfo").read_text()
        available_kib = next(
            int(line.split()[1])
            for line in meminfo.splitlines()
            if line.startswith("MemAvailable:")
        )
        available_gib = available_kib / 1048576
        print(f"RAM preflight: {available_gib:.2f} GiB available", flush=True)
        check_global_timeout("ram_preflight")
        required_build_gib = build_min_gib(args.build_memory, SIZE)
        print(f"Build RAM required: {required_build_gib:.2f} GiB", flush=True)
        if available_gib < required_build_gib:
            print("Insufficient RAM for build. Update deferred.", flush=True)
            notify_update_defer(args.version, f"RAM insuficiente: {available_gib:.2f} GiB")
            sys.exit(75)

        work = BASE / f"update-{args.version}-{stamp}"
        work.mkdir(mode=0o755)
        source, package, context = (work / "source", work / "package", work / "docker-context")
        package.mkdir()
        context.mkdir()
        tag = "v" + args.version
        print(f"Building ARM64 release {tag} in {work}. No production container is changed during build.", flush=True)
        subprocess.run(["git", "clone", "--depth", "1", "--branch", tag, "--recurse-submodules",
                        "https://github.com/VlcekM/MeitouClient.git", str(source)], check=True)
        commit = subprocess.check_output(["git", "-C", str(source), "rev-parse", "--short=9", "HEAD"], text=True).strip()
        print(f"Source commit: {commit}", flush=True)
        project = source / "src/Meitou.Game/Meitou.Game.csproj"
        if not project.is_file():
            sys.exit("Upstream layout changed: Meitou.Game project not found.")
        base_commit = subprocess.check_output(
            ["git", "-C", str(source), "rev-parse", "HEAD"],
            text=True
        ).strip()

        if base_commit != official_commit:
            sys.exit("Official release commit mismatch.")

        if args.vzn:
            subprocess.run(
                ["git", "-C", str(source), "apply", "--check", str(patch_path)],
                check=True
            )
            subprocess.run(
                ["git", "-C", str(source), "apply", "--index", str(patch_path)],
                check=True
            )
            subprocess.run(
                ["git", "-C", str(source), "diff", "--cached", "--check"],
                check=True
            )
            subprocess.run(
                ["git", "-C", str(source),
                 "-c", "user.name=VZN Build",
                 "-c", "user.email=build@vzn.invalid",
                 "commit", "-m", "Apply verified VZN patches"],
                check=True
            )
            commit = subprocess.check_output(
                ["git", "-C", str(source), "rev-parse", "--short=9", "HEAD"],
                text=True
            ).strip()

        docker("pull", "--platform", "linux/arm64", args.sdk)
        publish_cmd = ("nice -n 10 dotnet publish "
            "src/Meitou.Game/Meitou.Game.csproj -c Release -r linux-arm64 "
            "--self-contained true "
            f"-p:Version={args.version} -p:BuildGitTag={tag} -p:BuildGitCommit={commit} "
            "-m:4 -o /out")
        publish_run = (["run", "--rm", "--platform", "linux/arm64",
           "--user", f"{os.getuid()}:{os.getgid()}",
           "-e", "HOME=/tmp",
           "-e", "DOTNET_CLI_HOME=/tmp",
           "-e", "NUGET_PACKAGES=/tmp/nuget-packages",
           "--cpus", args.build_cpus, "--cpu-shares", "256",
           "--memory", args.build_memory, "--memory-swap", args.build_memory,
           "-v", f"{source}:/src", "-v", f"{package}:/out", "-w", "/src",
           "--entrypoint", "/bin/sh", args.sdk,
           "-c", publish_cmd])
        if args.vzn:
            import shlex
            test_cmd = (
                "nice -n 10 dotnet test "
                "tests/Meitou.Tests/Meitou.Tests.csproj "
                "--verbosity minimal -m:2 --filter "
                + shlex.quote(manifest["test_filter"])
            )
            test_run = publish_run[:-1] + [test_cmd]
            result = subprocess.run(
                ["docker", *test_run],
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True
            )
            (work / "vzn-tests.log").write_text(result.stdout)
            print(result.stdout, flush=True)

            summaries = re.findall(
                r"Failed:\s*(\d+),\s*Passed:\s*(\d+),\s*Skipped:\s*(\d+)",
                result.stdout
            )

            if (
                result.returncode != 0
                or len(summaries) != 1
                or int(summaries[0][0]) != 0
                or int(summaries[0][1]) < manifest["minimum_passed_tests"]
                or int(summaries[0][2]) != 0
            ):
                sys.exit("VZN regression tests failed.")

            print("VZN_REGRESSION_TESTS=PASS", flush=True)

        docker(*publish_run)
        if not any(package.iterdir()):
            sys.exit("Build produced an empty package.")
        shutil.copytree(package, context / "package", symlinks=True)
        for f in ("Dockerfile", "entrypoint.sh"):
            shutil.copy2(source / "server" / f, context / f)
        for f in ("LICENSE", "LICENSE-EXCEPTION.md", "THIRD_PARTY_NOTICES.md"):
            shutil.copy2(source / f, context / "package" / f)
        full_commit = subprocess.check_output(
            ["git", "-C", str(source), "rev-parse", "HEAD"],
            text=True
        ).strip()

        if not args.vzn and full_commit != official_commit:
            sys.exit("Official release commit mismatch.")

        docker("build", "--platform", "linux/arm64",
               "--progress=plain",
               "--label", f"org.opencontainers.image.source={source_url}",
               "--label", f"org.opencontainers.image.revision={full_commit}",
               "--label", f"org.opencontainers.image.version={args.version}",
               "--label", f"br.vzn.build={build_kind}",
               "--label", f"br.vzn.base-revision={official_commit}",
               *(
                   ["--label", f"br.vzn.patch-sha256={manifest['patch_sha256']}",
                    "--label", "br.vzn.tests=passed"]
                   if args.vzn else []
               ),
               "-t", image, str(context))
    built = image_inspect(image)
    if built["Os"] != "linux" or built["Architecture"] != "arm64":
        sys.exit("Build is not linux/arm64. Existing server untouched.")
    docker("run", "--rm", "--platform", "linux/arm64", "--network", "none", "--entrypoint", "/bin/sh",
           image, "-ec", "test \"$(uname -m)\" = aarch64")
    print(f"Native ARM64 image validated: {built['Id']}", flush=True)
    if args.build_only:
        print("BUILD_ONLY_OK: production unchanged.", flush=True)
        sys.exit(0)

    docker("pull", copy_img)
    docker("pull", rcon_img)
    check_space()

    # Melhoria 4: timeout global antes do predeploy
    check_global_timeout("antes do predeploy")

    # Mandatory backup and homologation before deployment.
    if name != "meitou-arm64-test" or BASE != Path("/mnt/dados/meitou-arm64"):
        sys.exit("Predeploy controller requires the configured production instance.")

    print("Starting mandatory predeployment validation.", flush=True)

    predeploy_env = os.environ.copy()
    predeploy_env["MEITOU_PARENT_LOCK_FD"] = str(lock_fd)

    predeploy_result = subprocess.run(
        [
            sys.executable,
            str(BASE / "meitou-predeploy.py"),
            "--image", image,
            "--expected-image-id", built["Id"],
            "--duration", "900",
            "--bots", "8",
            "--lab-memory", SIZE["lab_memory"],
            "--bots-memory", SIZE["bots_memory"],
            "--host-reserve", str(SIZE["host_reserve_gib"]),
            "--min-runtime", str(SIZE["min_runtime_gib"])
        ],
        env=predeploy_env,
        pass_fds=(lock_fd,)
    )

    if predeploy_result.returncode != 0:
        print("Predeployment validation rejected or deferred.", flush=True)
        notify_update_defer(args.version, f"Predeploy falhou (exit {predeploy_result.returncode})")
        sys.exit(75 if predeploy_result.returncode == 75 else 1)

    if image_inspect(image)["Id"] != built["Id"]:
        sys.exit("Image changed after homologation.")

    check_space()
    print("Predeployment validation passed.", flush=True)

    # Melhoria 7: teste de integridade do backup mais recente
    backups = sorted(
        p for p in BACKUPS.glob("meitou-*.tar.zst")
        if Path(str(p) + ".sha256").is_file()
    )
    if not backups:
        sys.exit("Nenhum backup valido encontrado antes do deploy.")
    latest_backup = backups[-1]
    print(f"Validando integridade do backup: {latest_backup.name}")
    test_backup_integrity(str(latest_backup))

    # Inspecionar container original (antes do deploy)
    old = inspect(name)
    oid = old["Id"]
    cfg, host = old["Config"], old["HostConfig"]
    if not re.fullmatch(r"meitou-server:\d+\.\d+\.\d+-arm64(?:-vzn|-r[0-9]+)?", cfg["Image"]):
        sys.exit("Not the expected locally built Meitou ARM64 image. No changes made.")
    if image_inspect(old["Image"])["Architecture"] != "arm64":
        sys.exit("Existing image is not ARM64.")
    if docker("info", "--format", "{{.Architecture}}", capture=True) not in ("aarch64", "arm64"):
        sys.exit("The Docker daemon is not ARM64.")
    was_running = old["State"]["Running"]
    if not was_running and (old["State"]["ExitCode"] != 0 or old["State"]["OOMKilled"]):
        sys.exit("Existing container did not exit cleanly. Investigate before updating.")
    mounts = old["Mounts"]
    data = [m for m in mounts if m["Destination"] == "/data" and m["Type"] == "volume"]
    game = [m for m in mounts if m["Destination"] == "/kenshi" and m["Type"] == "bind" and not m["RW"]]
    if len(data) != 1 or len(game) != 1 or len(mounts) != 2:
        sys.exit("Expected only /data (named volume) and /kenshi (read-only bind). No changes made.")
    source_vol, game_path = data[0]["Name"], game[0]["Source"]
    # I1: validar o volume REAL montado no container, nao o nome generico
    print("Validando compatibilidade do world:", source_vol)
    validate_world_compatibility(source_vol)

    world_bytes = int(docker(
        "run", "--rm", "--network", "none", "--pull", "never",
        "--mount", f"type=volume,src={source_vol},dst=/source,readonly",
        rcon_img, "python", "-c",
        "import os,stat; "
        "print(sum(s.st_size for d,ds,fs in os.walk('/source') "
        "for f in fs for s in [os.lstat(os.path.join(d,f))] "
        "if stat.S_ISREG(s.st_mode)))",
        capture=True, timeout=120
    ).strip())

    storage = Path("/mnt/dados")

    if (
        not os.path.ismount(storage)
        or os.stat(storage).st_dev == os.stat("/").st_dev
    ):
        sys.exit("Secondary storage unavailable. Production unchanged.")

    world_root = storage / "meitou-worlds"

    if world_root.is_symlink():
        sys.exit("Invalid world storage path.")

    world_root.mkdir(mode=0o700, exist_ok=True)

    if world_root.resolve() != world_root:
        sys.exit("Invalid resolved world storage path.")

    required = world_bytes + 5 * 1024**3
    available = shutil.disk_usage(world_root).free

    print(f"World destination: {world_root}", flush=True)

    print(
        f"World copy preflight: available={available/1024**3:.2f} GiB "
        f"required={required/1024**3:.2f} GiB",
        flush=True
    )

    if available < required:
        sys.exit(75)
    if "," in game_path:
        sys.exit("Bind path contains comma; review mount manually.")
    if host.get("Privileged") or host.get("NetworkMode") not in ("bridge", "default", "nat"):
        sys.exit("Custom network or privileged mode detected; review manually.")
    if (cfg.get("Labels") or {}).get("com.docker.compose.project"):
        sys.exit("This is a Compose-managed container; update the compose project instead.")
    if host.get("AutoRemove"):
        sys.exit("AutoRemove enabled. Cannot safely retain rollback.")
    cmd = list(cfg.get("Cmd") or [])
    if args.public_name is not None:
        clean = []
        i = 0
        while i < len(cmd):
            f = cmd[i]
            if f == "--public":
                i += 1
            elif f in ("--server-name", "--public-port"):
                i += 2
            elif f.startswith(("--server-name=", "--public-port=", "--public=")):
                i += 1
            else:
                clean.append(f)
                i += 1
        cmd = clean + ["--public", "--server-name", args.public_name, "--public-port", str(args.public_port)]
    old_env = env_dict(cfg.get("Env"))
    image_env = env_dict(image_inspect(old["Image"])["Config"].get("Env"))
    overrides = {k: v for k, v in old_env.items() if image_env.get(k) != v}
    if not old_env.get("MEITOU_ADMIN_PASSWORD"):
        sys.exit("Admin password missing; configure admin access first.")
    old_rcon = old_env.get("MEITOU_RCON_PASSWORD")
    rcon_port = option(cmd, "--rcon-port")
    rcon_bind = option(cmd, "--rcon-bind")
    if rcon_bind not in (None, "127.0.0.1", "0.0.0.0"):
        sys.exit("Custom RCON bind; review manually.")
    if rcon_port:
        rcon_port = int(rcon_port)
        if not 1 <= rcon_port <= 65535:
            sys.exit("Invalid RCON port.")
    else:
        rcon_port = 27016
        cmd += ["--rcon-port", str(rcon_port)]
    if rcon_bind is None:
        cmd += ["--rcon-bind", "127.0.0.1"]
    # P3/P4: tuning de navmesh e limite de jogadores
    cmd = set_cmd_flag(cmd, "--nav-prebake", TUNING_NAV_PREBAKE)
    cmd = set_cmd_flag(cmd, "--max-players", TUNING_MAX_PLAYERS)
    # Preserve RCON password if already configured; otherwise generate it once.
    password = old_rcon or secrets.token_urlsafe(32)
    overrides["MEITOU_RCON_PASSWORD"] = password
    overrides["MEITOU_ADMIN_PASSWORD"] = old_env["MEITOU_ADMIN_PASSWORD"]
    # P2: GC tuning para host ARM de 4 cores
    overrides["DOTNET_GCHeapCount"] = TUNING_GC_HEAPS
    overrides["DOTNET_GCNoAffinitize"] = TUNING_GC_NOAFFINITIZE

    # Melhoria 9: escrever senhas em arquivo para uso via --env-file
    env_file_path = write_env_file({
        "MEITOU_RCON_PASSWORD": password,
        "MEITOU_ADMIN_PASSWORD": old_env["MEITOU_ADMIN_PASSWORD"],
    })

    runtime_env = dict(os.environ, **overrides)
    policy = restart_policy(host["RestartPolicy"])

    if old["Image"] == built["Id"] and old_rcon and was_running and args.public_name is None:
        sys.exit("Requested image already in use.")

    # Melhoria 4: timeout global antes do deploy
    check_global_timeout("antes do deploy")

    # Melhoria 11: envolver o deploy em retry para falhas transitórias
    def do_deploy():
        run = ["create", "--name", candidate, "--restart", "no"]
        for proto_port, bindings in (host.get("PortBindings") or {}).items():
            for b in bindings or []:
                ip = b["HostIp"]
                if ":" in ip: ip = f"[{ip}]"
                prefix = f"{ip}:" if ip else ""
                run += ["-p", f"{prefix}{b['HostPort']}:{proto_port}"]
        run += ["--mount", f"type=bind,source={game_path},target=/kenshi,readonly",
                "--mount", f"type=volume,source={volume},target=/data,volume-nocopy"]
        if host.get("NanoCpus"): run += ["--cpus", str(host["NanoCpus"] / 1e9)]
        if host.get("CpusetCpus"): run += ["--cpuset-cpus", host["CpusetCpus"]]
        # P5: memoria alinhada a RAM fisica do host (23 GiB)
        run += ["--memory", TUNING_MEMORY, "--memory-swap", TUNING_MEMORY_SWAP]
        # Melhoria 9: usar --env-file para senhas
        run += ["--env-file", str(env_file_path)]
        for k in overrides:
            if k not in ("MEITOU_RCON_PASSWORD", "MEITOU_ADMIN_PASSWORD"):
                run += ["-e", k]
        run += [image, *cmd]

        new_id = None
        changed_policy = False
        old_renamed = False
        new_renamed = False
        try:
            if (
                not os.path.ismount("/mnt/dados")
                or os.stat("/mnt/dados").st_dev == os.stat("/").st_dev
            ):
                raise RuntimeError("Secondary storage unavailable.")

            if shutil.disk_usage(world_root).free < required:
                raise RuntimeError("Insufficient secondary storage.")

            world_dir = world_root / volume

            world_dir.mkdir(mode=0o700, exist_ok=False)

            docker(
                "volume", "create",
                "--driver", "local",
                "--opt", "type=none",
                "--opt", "o=bind",
                "--opt", f"device={world_dir}",
                volume
            )

            volume_info = json.loads(subprocess.check_output(
                ["docker", "volume", "inspect", volume],
                text=True
            ))[0]

            if volume_info.get("Options", {}).get("device") != str(world_dir):
                raise RuntimeError("World volume device mismatch.")

            print(f"WORLD_VOLUME_DEVICE={world_dir}", flush=True)
            new_id = docker(*run, capture=True, env=runtime_env)
            if inspect(new_id)["Image"] != built["Id"]:
                raise RuntimeError("Candidate image differs from validated image.")

            print(f"Original volume: {source_vol}; new volume: {volume}", flush=True)
            if was_running and old_rcon:
                # Melhoria 6: envia aviso e consulta status em uma unica sessao RCON
                messages = []
                apology = BASE / ".apology-broadcast"
                if apology.is_file():
                    messages.append("say Disculpen las molestias por el reinicio: fue necesario completar pruebas de regresion del servidor. ¡Gracias por su paciencia!")
                    apology.unlink()
                messages.append("say ¡Mantenimiento del servidor en 5 minutos! Actualizando a " + args.version)
                messages.append("status")
                print(rcon_multi(oid, messages, old_rcon, rcon_port), flush=True)
                time.sleep(300)
            elif was_running:
                print("First run: RCON is not enabled on the old container.", flush=True)
                print("After confirming, open the admin panel console and enter: stop", flush=True)
                try:
                    with open("/dev/tty") as tty:
                        print("Type CONFIRM to disable auto-restart and wait for the stop command: ", end="", flush=True)
                        confirm = tty.readline().strip()
                except OSError:
                    raise RuntimeError("First setup needs an interactive terminal.")
                if confirm != "CONFIRM":
                    raise RuntimeError("Cancelled before stopping the old server.")
            docker("update", "--restart=no", oid)
            changed_policy = True
            if was_running and old_rcon:
                print(rcon(oid, "stop", old_rcon, rcon_port), flush=True)
            elif was_running:
                print("Now enter stop in the Meitou admin console; waiting for clean shutdown.", flush=True)
            else:
                print("Existing container was already stopped cleanly.", flush=True)
            wait_stopped(oid)
            docker("run", "--rm", "--network", "none",
                   "--mount", f"type=volume,src={source_vol},dst=/source,readonly",
                   "--mount", f"type=volume,src={volume},dst=/target,volume-nocopy",
                   copy_img, "sh", "-ec",
                   "cp -a /source/. /target/ && "
                   "diff -qr /source /target && "
                   "echo 'WORLD COPY VALIDATION OK'")
            # P1: ajustar simThreads no volume novo com o container parado
            apply_sim_threads_tuning(volume, TUNING_SIM_THREADS)

            if args.version == "0.51.0":
                docker(
                    "run", "--rm", "-i",
                    "--network", "none", "--pull", "never",
                    "--mount", f"type=volume,src={volume},dst=/data",
                    rcon_img, "python", "-", "/data",
                    input=(BASE / "meitou_config_migration.py").read_text(),
                    timeout=60
                )
            if args.version == "0.38.1":
                docker("run", "--rm", "-i", "--network", "none", "--mount", f"type=volume,src={volume},dst=/data", rcon_img, "python", "-", input=(BASE / "balance-0.38.1.py").read_text())
            docker("rename", oid, backup)
            old_renamed = True
            docker("rename", new_id, name)
            new_renamed = True
            docker("start", new_id)
            print("Waiting for the new server's RCON status...", flush=True)
            deadline = time.monotonic() + args.timeout
            while time.monotonic() < deadline:
                check_global_timeout("aguardando RCON do novo container")
                s = inspect(new_id)["State"]
                if not s["Running"] or s["OOMKilled"]:
                    raise RuntimeError(f"New server exited: {s['ExitCode']}")
                try:
                    status = rcon(new_id, "status", password, rcon_port)
                    if status and any(
                        line.strip() == f"version: v{args.version}"
                        for line in status.splitlines()
                    ):
                        print(status, flush=True)
                        break
                except (subprocess.SubprocessError, OSError):
                    pass
                time.sleep(10)
            else:
                raise RuntimeError("New server did not report the expected version via RCON within the timeout.")
            docker("update", f"--restart={policy}", new_id)
            print("UPDATE OK. Test the game and confirm the expected world and characters.", flush=True)
            print(f"Rollback container: {backup}; original volume: {source_vol}", flush=True)
            print("Manual rollback (loses progress made after update):", flush=True)
            print(f"docker update --restart=no {name}", flush=True)
            print(f"# Enter stop in the new Meitou admin console and wait for exit.", flush=True)
            print(f"docker rename {name} {failed}", flush=True)
            print(f"docker rename {backup} {name}", flush=True)
            print(f"docker update --restart={policy} {name}", flush=True)
            print(f"docker start {name}", flush=True)
            # Melhoria 12: limpar rollbacks antigos apos sucesso
            cleanup_rollbacks(RETENTION_ROLLBACKS)
            notify_update_success(args.version)
        except (Exception, KeyboardInterrupt) as error:
            # I4: falha transitoria antes de tocar na producao -> propagar para retry
            if (isinstance(error, (subprocess.TimeoutExpired, TimeoutError))
                    and not changed_policy and not old_renamed and not new_renamed):
                print(f"Transient failure before deploy, retrying: {type(error).__name__}", flush=True)
                raise
            print(f"Update aborted: {type(error).__name__}: {error}", file=sys.stderr)
            notify_update_failure(args.version, str(error))
            try:
                if new_id:
                    state = inspect(new_id)["State"]
                    if state["Running"]:
                        docker("stop", "-t", "30", new_id)
                    if new_renamed:
                        docker("rename", new_id, failed)
                    else:
                        # M2: remover candidato orfao criado antes do rename
                        docker("rm", "-f", new_id)
                if old_renamed: docker("rename", oid, name)
                if changed_policy:
                    docker("update", f"--restart={policy}", oid)
                    if was_running and not inspect(oid)["State"]["Running"]: docker("start", oid)
                print("Original container and volume preserved; if originally stopped, it remains stopped.", file=sys.stderr)
            except Exception as rollback_error:
                print(f"Automatic recovery failed: {rollback_error}; original container ID {oid}, volume {source_vol}.", file=sys.stderr)
            sys.exit(1)

    retry_with_backoff(do_deploy)

finally:
    # I2: remover arquivo temporario de credenciais
    if env_file_path:
        try:
            Path(env_file_path).unlink(missing_ok=True)
        except OSError:
            pass
    # Nunca unlink do lock: apenas fechar o fd libera o flock no mesmo inode
    try:
        os.close(lock_fd)
    except OSError:
        pass

PY