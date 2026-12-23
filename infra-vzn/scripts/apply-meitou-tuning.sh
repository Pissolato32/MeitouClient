#!/usr/bin/env bash
# Aplica o tuning de servidor P1-P5 no container Meitou ARM64.
# P1 (simThreads=1) e P5 (memory 18g/swap 2g) ja estao aplicados sem downtime.
# P2 (DOTNET_GCHeapCount=4, GCNoAffinitize=0), P3 (--nav-prebake towns) e
# P4 (--max-players 0) exigem recreate do container.
# Uso: ./apply-meitou-tuning.sh [--dry-run] [--warn-seconds N] [--max-players N]
set -euo pipefail

exec python3 - "$@" <<'PY'
import argparse, atexit, datetime, fcntl, json, os, re, secrets, subprocess, sys, time
from pathlib import Path

parser = argparse.ArgumentParser(description="Apply Meitou server tuning (P1-P5) via safe atomic recreate.")
parser.add_argument("--dry-run", action="store_true", help="Show planned changes without modifying anything")
parser.add_argument("--warn-seconds", type=int, default=180, help="RCON warning before stop (0 = immediate)")
parser.add_argument("--max-players", type=int, default=0, help="P4: --max-players value")
parser.add_argument("--memory", default="18g", help="P5: container memory limit")
parser.add_argument("--memory-swap", default="20g", help="P5: container memory+swap total")
parser.add_argument("--nav-prebake", default="towns", choices=["none", "towns", "all"], help="P3: nav prebake mode")
parser.add_argument("--gc-heaps", type=int, default=4, help="P2: DOTNET_GCHeapCount")
parser.add_argument("--container", default="meitou-arm64-test")
parser.add_argument("--base", default="/mnt/dados/meitou-arm64")
args = parser.parse_args()
if args.warn_seconds < 0 or args.max_players < 0 or args.gc_heaps < 1:
    parser.error("invalid numeric argument")

NAME = args.container
BASE = Path(args.base).resolve()
stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S") + "-" + secrets.token_hex(3)
candidate = f"{NAME}-tuned-{stamp}"
backup = f"{NAME}-pretune-{stamp}"
failed = f"{NAME}-tuned-failed-{stamp}"
RCON_IMG = "python:3.12-alpine"
LOCK_PATH = f"/tmp/meitou-update-{os.getuid()}-{NAME}.lock"

def docker(*a, capture=False, env=None, input=None, timeout=None):
    # Nunca imprimir argumentos: podem conter credenciais
    try:
        result = subprocess.run(["docker", *map(str, a)], text=True, check=True,
                                env=env, input=input, timeout=timeout,
                                stdout=subprocess.PIPE if capture else None)
    except subprocess.CalledProcessError as exc:
        raise RuntimeError(f"docker {a[0]} falhou (exit {exc.returncode})") from None
    return result.stdout.strip() if capture else None

def inspect(container):
    return json.loads(docker("inspect", "--type", "container", container, capture=True))[0]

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
    send(s,12,2,command)
    if command=="stop":
        print("Authenticated stop sent.")
        try:
            s.settimeout(3); recv(s)
        except (EOFError, socket.timeout, ConnectionResetError): pass
    else:
        for _ in range(8):
            i,t,msg=recv(s)
            if i==12: print(msg); break
        else: raise RuntimeError("Missing RCON command response")
"""

def option(cmd, flag, default=None):
    for i, x in enumerate(cmd):
        if x == flag:
            if i+1 >= len(cmd): raise RuntimeError(f"Missing argument for {flag}")
            return cmd[i+1]
        if x.startswith(flag+"="): return x.split("=",1)[1]
    return default

def strip_flag(cmd, flag):
    out, i = [], 0
    while i < len(cmd):
        f = cmd[i]
        if f == flag: i += 2
        elif f.startswith(flag+"="): i += 1
        else: out.append(f); i += 1
    return out

# Lock compartilhado via flock no mesmo inode (nunca unlink)
lock_fd = os.open(LOCK_PATH, os.O_RDWR | os.O_CREAT, 0o644)
try:
    fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    os.close(lock_fd)
    print("Outra operacao Meitou em andamento (lock). Adiado.", flush=True)
    sys.exit(75)

state = {"env_file": None}
def cleanup():
    path = state["env_file"]
    if path:
        try: Path(path).unlink(missing_ok=True)
        except OSError: pass
    try: os.close(lock_fd)
    except OSError: pass
atexit.register(cleanup)

old = inspect(NAME)
cfg, host = old["Config"], old["HostConfig"]
cmd = list(cfg.get("Cmd") or [])
env = dict(x.split("=", 1) for x in cfg.get("Env") or [] if "=" in x)
policy_name = host["RestartPolicy"].get("Name") or "no"
retries = host["RestartPolicy"].get("MaximumRetryCount")
if policy_name == "on-failure" and retries:
    policy = f"on-failure:{retries}"
else:
    policy = policy_name
rcon_port = int(option(cmd, "--rcon-port", "27016"))
rcon_pw = env.get("MEITOU_RCON_PASSWORD", "")

# P1: simThreads=1 ja aplicado nos JSONs; verificar
print("=== P1: simThreads ===")
print("  alvo: 1 (o jogo regrava meitou.user.json no boot; sera ajustado com o container parado)")

# P5: memoria (pode ser aplicada em runtime via docker update, sem restart)
print("=== P5: limites de memoria ===")
print(f"  --memory {args.memory} --memory-swap {args.memory_swap} (aplicavel via docker update sem restart)")
if args.dry_run:
    print("  [dry-run] docker update --memory ... --memory-swap ...")
else:
    docker("update", "--memory", args.memory, "--memory-swap", args.memory_swap, NAME)
    print("  aplicado em runtime")

# P2, P3, P4: exigem recreate
new_env = dict(env)
new_env["DOTNET_GCHeapCount"] = str(args.gc_heaps)
new_env["DOTNET_GCNoAffinitize"] = "0"
new_cmd = strip_flag(cmd, "--nav-prebake")
new_cmd = strip_flag(new_cmd, "--max-players")
new_cmd += ["--nav-prebake", args.nav_prebake, "--max-players", str(args.max_players)]

print("=== P2: GC .NET ===")
print(f"  DOTNET_GCHeapCount: {env.get('DOTNET_GCHeapCount')} -> {new_env['DOTNET_GCHeapCount']}")
print(f"  DOTNET_GCNoAffinitize: {env.get('DOTNET_GCNoAffinitize')} -> 0")
print("=== P3: nav-prebake ===")
print(f"  --nav-prebake: {option(cmd, '--nav-prebake', '(default)')} -> {args.nav_prebake}")
print("=== P4: max-players ===")
print(f"  --max-players: {option(cmd, '--max-players', '0')} -> {args.max_players}")
print("=== Creamos o container candidato (sem downtime) ===")

run = ["create", "--name", candidate, "--restart", "no"]
for proto_port, bindings in (host.get("PortBindings") or {}).items():
    for b in bindings or []:
        ip = b["HostIp"]
        if ":" in ip: ip = f"[{ip}]"
        prefix = f"{ip}:" if ip else ""
        run += ["-p", f"{prefix}{b['HostPort']}:{proto_port}"]
for m in old["Mounts"]:
    if m["Type"] == "bind":
        run += ["--mount", f"type=bind,source={m['Source']},target={m['Destination']},readonly={'true' if not m['RW'] else 'false'}"]
    else:
        run += ["--mount", f"type=volume,source={m['Name']},target={m['Destination']},volume-nocopy"]
if host.get("NanoCpus"): run += ["--cpus", str(host["NanoCpus"]/1e9)]
if host.get("CpusetCpus"): run += ["--cpuset-cpus", host["CpusetCpus"]]
if host.get("CpuShares"): run += ["--cpu-shares", str(host["CpuShares"])]
run += ["--memory", args.memory, "--memory-swap", args.memory_swap]
# I3: todas as env vars (inclusive senhas) via --env-file 0600, nunca na CLI
env_path = Path(f"/tmp/meitou-tuning-{stamp}.env")
env_path.write_text("\n".join(f"{k}={v}" for k, v in new_env.items()) + "\n")
os.chmod(env_path, 0o600)
state["env_file"] = str(env_path)
run += ["--env-file", str(env_path)]
run += [cfg["Image"], *new_cmd]

if args.dry_run:
    print("  [dry-run] comando de criacao preparado; nenhuma alteracao feita")
    print("  [dry-run] para aplicar, execute sem --dry-run (requer autorizacao para reiniciar o servidor)")
    sys.exit(0)

def rcon(container, command):
    if not rcon_pw: return "(RCON nao configurado)"
    env_run = dict(os.environ, MEITOU_RCON_PASSWORD=rcon_pw)
    return docker("run", "--rm", "-i", "--network", f"container:{container}",
                  "-e", "MEITOU_RCON_PASSWORD", RCON_IMG, "python", "-", command, str(rcon_port),
                  capture=True, env=env_run, input=RCON, timeout=35)

# Criar candidato ANTES de qualquer downtime
new_id = docker(*run, capture=True)
print("Candidato criado:", new_id[:12])

old_renamed = new_renamed = changed_policy = False
oid = old["Id"]
was_running = old["State"]["Running"]
try:
    if was_running and rcon_pw:
        if args.warn_seconds:
            print(rcon(oid, f"say Reinicio para otimizacao em {args.warn_seconds//60} min. Voltamos ja!"), flush=True)
            time.sleep(args.warn_seconds)
        else:
            print(rcon(oid, "say Aplicando otimizacao de performance. Voltamos ja!"), flush=True)
    docker("update", "--restart=no", oid)
    changed_policy = True
    if was_running and rcon_pw:
        print(rcon(oid, "stop"), flush=True)
    elif was_running:
        raise RuntimeError("RCON nao configurado: pare o servidor manualmente via console admin")
    end = time.monotonic() + 300
    while time.monotonic() < end:
        s = inspect(oid)["State"]
        if not s["Running"] and not s["Restarting"]:
            if s["ExitCode"] != 0 or s["OOMKilled"]:
                raise RuntimeError(f"Exit inesperado: {s['ExitCode']}")
            break
        time.sleep(2)
    else:
        raise RuntimeError("Servidor nao parou em 5 min")

    # P1: ajustar simThreads=1 com o container parado (o jogo regrava o JSON no boot)
    data_vol = next(m["Name"] for m in old["Mounts"] if m["Destination"] == "/data")
    docker("run", "--rm", "-i", "--network", "none", "--pull", "never",
           "--mount", f"type=volume,src={data_vol},dst=/data",
           RCON_IMG, "python", "-", input=r"""
import json, os, shutil, tempfile
from datetime import datetime
from pathlib import Path
for name in ('meitou.user.json', 'meitou.server.json'):
    p = Path('/data') / name
    if not p.is_file(): continue
    d = json.loads(p.read_text())
    st = p.stat()
    if d.get('simThreads') == 1: continue
    bak = p.with_name(p.name + '.bak-' + datetime.now().strftime('%Y%m%d-%H%M%S-%f'))
    shutil.copy2(p, bak); os.chown(bak, st.st_uid, st.st_gid)
    d['simThreads'] = 1
    with tempfile.NamedTemporaryFile('w', dir=p.parent, delete=False) as f:
        tmp = Path(f.name); json.dump(d, f, indent=2); f.write('\n')
    os.chmod(tmp, st.st_mode & 0o777); os.chown(tmp, st.st_uid, st.st_gid)
    json.loads(tmp.read_text()); os.replace(tmp, p)
    print(f'P1: {name} simThreads -> 1')
""", timeout=60)

    docker("rename", oid, backup); old_renamed = True
    docker("rename", new_id, NAME); new_renamed = True
    docker("start", new_id)
    # Aguardar RCON responder
    deadline = time.monotonic() + 300
    while time.monotonic() < deadline:
        try:
            st = rcon(new_id, "status")
            if st:
                print(st)
                break
        except Exception:
            pass
        time.sleep(5)
    else:
        raise RuntimeError("Novo container nao respondeu via RCON")
    docker("update", f"--restart={policy}", new_id)
    print("TUNING APLICADO COM SUCESSO.")
    print(f"Container anterior preservado como: {backup}")
except (Exception, KeyboardInterrupt) as error:
    print(f"Falha: {type(error).__name__}: {error}", file=sys.stderr)
    try:
        if new_renamed:
            state = inspect(new_id)["State"]
            if state["Running"]: docker("stop", "-t", "30", new_id)
            docker("rename", new_id, failed)
        if old_renamed: docker("rename", oid, NAME)
        if changed_policy:
            docker("update", f"--restart={policy}", oid)
            if was_running and not inspect(oid)["State"]["Running"]: docker("start", oid)
        print("Rollback concluido; servidor original preservado.", file=sys.stderr)
    except Exception as rb:
        print(f"Rollback automatico falhou: {rb}; ID original: {oid}", file=sys.stderr)
    sys.exit(1)
PY
