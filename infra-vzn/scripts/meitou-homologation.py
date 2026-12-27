#!/usr/bin/env python3
"""Standalone isolated Meitou homologation. Exit 0=pass, 1=fail, 75=defer."""
import argparse
import datetime as dt
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import signal
import sqlite3
import subprocess
import sys
import time

BASE = Path('/mnt/dados/meitou-arm64')
BACKUPS = Path('/mnt/dados/backups/meitou')
RCON_IMAGE = 'python:3.12-alpine'
sys.path.insert(0, str(BASE))
from meitou_sizing import sizing
SIZE = sizing()
FATAL = re.compile(r'Unhandled exception|Fatal error|NullReferenceException|RootProxies\.SetUp|OutOfMemoryException|(?:hub|rcon|admin)\s+cannot listen', re.I)
TICKS = re.compile(r'tickprof\s+(\d+) ticks,\s+([\d.]+) ms a tick')
HUB = re.compile(r'\bhub\s+(\d+) clients')

class Deferred(Exception): pass
class Failed(Exception): pass

def run(*args, timeout=45, env=None, input=None, check=True):
    p = subprocess.run(args, text=True, capture_output=True, timeout=timeout,
                       env=env, input=input, check=False)
    if check and p.returncode:
        # Do not echo command arguments or environment containing credentials.
        raise Failed(f'{args[0]} {args[1]}: exit {p.returncode}')
    return p

def docker(*args, **kwargs):
    return run('docker', *args, **kwargs)

def out(*args, **kwargs):
    return docker(*args, **kwargs).stdout.strip()

def memory_gib():
    return int(re.search(r'^MemAvailable:\s+(\d+)', Path('/proc/meminfo').read_text(), re.M)[1]) / 1048576

def resources(initial=False):
    if not os.path.ismount('/mnt/dados'):
        raise Deferred('Disco /mnt/dados nao montado')
    avail = memory_gib()
    if avail < (SIZE['min_start_gib'] if initial else SIZE['min_runtime_gib']):
        raise Deferred(f'RAM disponivel insuficiente: {avail:.2f} GiB')
    for path, limit in [(BASE, 5), (Path('/'), 4)]:
        if shutil.disk_usage(path).free < limit * 1024**3:
            raise Deferred(f'Espaco insuficiente: {path}')

def validate_logs(s):
    m = FATAL.search(s)
    if m:
        raise Failed('Erro fatal detectado: ' + m.group(0))
    return [(int(n), float(ms)) for n, ms in TICKS.findall(s)], [int(n) for n in HUB.findall(s)]

def selftest():
    good = 'hub  8 clients\ntickprof 300 ticks, 2.12 ms a tick\n'
    assert validate_logs(good) == ([(300, 2.12)], [8])
    for msg in ['Unhandled exception. System.NullReferenceException', 'Fatal error', 'rcon      cannot listen:', 'RootProxies.SetUp']:
        try: validate_logs(good + msg)
        except Failed: continue
        raise AssertionError(msg)
    print('SELFTEST OK (parser e deteccao de erros fatais)')

def check_db(path):
    if not path.is_file() or path.is_symlink():
        raise Failed(f'Banco invalido: {path.name}')
    with sqlite3.connect(path.as_uri() + '?mode=ro', uri=True) as db:
        if db.execute('PRAGMA integrity_check').fetchall() != [('ok',)]:
            raise Failed(f'Banco corrompido: {path.name}')

def verify_archive(archive):
    if archive.parent != BACKUPS or not re.fullmatch(r'meitou-\d{8}-\d{6}\.tar\.zst', archive.name):
        raise Failed('Arquivo de backup fora do diretorio autorizado')
    checksum = Path(str(archive) + '.sha256')
    fields = checksum.read_text().strip().split(maxsplit=1)
    if len(fields) != 2 or fields[1].lstrip('*') != archive.name or not re.fullmatch('[0-9a-fA-F]{64}', fields[0]):
        raise Failed('Checksum invalido')
    with archive.open('rb') as f:
        h = hashlib.sha256()
        for block in iter(lambda: f.read(1024**2), b''): h.update(block)
    if h.hexdigest() != fields[0].lower(): raise Failed('SHA256 divergente')
    run('zstd', '-t', str(archive), timeout=120)
    run('tar', '-I', 'zstd', '-tf', str(archive), timeout=120)
    return h.hexdigest()

def state(name):
    d = json.loads(out('inspect', '--type', 'container', name))[0]
    s = d['State']
    if s['OOMKilled'] or s['Restarting'] or not s['Running']:
        raise Failed(f'{name}: status={s["Status"]}, OOM={s["OOMKilled"]}, exit={s["ExitCode"]}')
    return d

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--image', help='meitou-server:X.Y.Z-arm64')
    p.add_argument('--archive', type=Path)
    p.add_argument('--expected-image-id')

    p.add_argument('--threads', type=int, choices=[1,2,3,4], help='Default: preservar o backup')
    p.add_argument('--duration', type=int, default=900)
    p.add_argument('--bots', type=int, default=8)
    p.add_argument('--lab-memory', help='Memoria do laboratorio (default: 6g)')
    p.add_argument('--bots-memory', help='Memoria do container de bots (default: 512m)')
    p.add_argument('--host-reserve', type=float, help='Reserva para host/producao em GiB (default: 1.5)')
    p.add_argument('--min-runtime', type=float, help='Folga minima durante o teste em GiB (default: 2)')
    p.add_argument('--self-test', action='store_true')
    a = p.parse_args()
    if a.self_test: selftest(); return 0
    global SIZE
    SIZE = sizing(a.lab_memory, a.bots_memory, a.host_reserve, a.min_runtime)
    if not a.image or not a.archive or not re.fullmatch(r'meitou-server:\d+\.\d+\.\d+-arm64', a.image): p.error('informe --image e --archive validos')
    if not (60 <= a.duration <= 1800 and 1 <= a.bots <= 12): p.error('duration 60-1800, bots 1-12')
    os.umask(0o077)
    # Standalone invocation only. Updater integration must explicitly arrange lock ownership.
    lockpath = Path(
        f'/tmp/meitou-update-{os.getuid()}-meitou-arm64-test.lock'
    )
    inherited = os.environ.get('MEITOU_PARENT_LOCK_FD')

    if inherited is not None:
        try:
            fd = int(inherited)
            if not os.path.samestat(
                os.fstat(fd), lockpath.stat()
            ):
                raise Failed('Lock herdado divergente')
            lock = os.fdopen(os.dup(fd), 'a')
        except (ValueError, OSError):
            raise Failed('Lock herdado invalido')
    else:
        lock = lockpath.open('a')
    try: fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError: raise Deferred('Manutencao em andamento')
    resources(True)
    info = json.loads(out('image', 'inspect', a.image))[0]
    if info['Architecture'] != 'arm64' or info['Os'] != 'linux': raise Failed('Imagem nao e linux/arm64')
    imageid = info['Id']
    if a.expected_image_id and imageid != a.expected_image_id:
        raise Failed('Imagem diferente da imagem candidata')
    version = 'v' + a.image.split(':')[1].removesuffix('-arm64')
    out('image','inspect',RCON_IMAGE)
    out('image','inspect','alpine:3.22')
    archive = a.archive.resolve(strict=True)
    digest = verify_archive(archive)
    stamp = dt.datetime.now().strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4)
    lab = BASE / 'homolog-runs' / stamp
    lab.mkdir(parents=True, mode=0o700)
    data = lab / 'data'; data.mkdir()
    botdata = lab / 'bots'; botdata.mkdir(); (botdata/'logs').mkdir()
    server = 'meitou-homolog-' + stamp
    bots = server + '-bots'; net = server + '-net'; helper = server + '-rcon'
    report = {'status':'FAILED', 'image':a.image, 'image_id':imageid, 'archive':archive.name, 'sha256':digest,
              'duration_seconds':a.duration, 'bots':a.bots, 'run':stamp, 'sizing':SIZE}
    created = []
    network = False
    secret = secrets.token_urlsafe(32)
    rcon_source = re.search(r'^RCON = r"""\n(.*?)^"""', (BASE/'update-meitou-arm64.sh').read_text(), re.M|re.S)
    if not rcon_source: raise Failed('RCON helper ausente')
    def rcon(cmd):
        timeout = 135 if cmd.strip().lower().split()[:1] == ['save'] else 35
        return out('run','--rm','-i','--pull','never','--name',helper,'--network','container:'+server,
                   '-e','MEITOU_RCON_PASSWORD', RCON_IMAGE,'python','-',cmd,'27016',
                   input=rcon_source[1], env={**os.environ,'MEITOU_RCON_PASSWORD':secret}, timeout=timeout)
    def readlogs(name, filename):
        p = docker('logs',name,timeout=30)
        s = p.stdout + '\n' + p.stderr
        (lab/filename).write_text(s)
        return s
    def status():
        d = json.loads(rcon('status --json'))
        if d['version'] != version: raise Failed('Versao RCON divergente')
        return d
    def wait_ready(filename):
        end = time.monotonic()+300
        while time.monotonic()<end:
            resources(); state(server)
            s = readlogs(server,filename); validate_logs(s)
            if 'world ready' in s:
                try: return status()
                except (Failed, ValueError, subprocess.TimeoutExpired): pass
            time.sleep(5)
        raise Failed('Timeout: world ready/RCON')
    def server_run(world_args):
        created.append(server)
        docker('run','-d','--pull','never','--name',server,'--network',net,'--restart=no',
               '--cpus','1.5','--memory',SIZE['lab_memory'],'--memory-swap',SIZE['lab_memory'],'--cpu-shares','256',
               '--mount',f'type=bind,src={data},dst=/data',
               '--mount',f'type=bind,src={BASE}/kenshi,dst=/kenshi,readonly',
               imageid,'--player-mode','clans','--no-steam-online','--transport','udp',
               '--listen-bind','0.0.0.0','--pause-when-empty','--freeze-offline','--no-offline-raids',
               '--nav-prebake','none','--ragdoll-proxy','on','--animation-proxy','on','--send-rate','15',
               '--sim-threads',str(threads),*world_args,timeout=90)
    def stop_server():
        rcon('stop')
        if out('wait',server,timeout=120) != '0': raise Failed('Shutdown sem exit 0')
        d=json.loads(out('inspect',server))[0]['State']
        if d['OOMKilled']: raise Failed('OOM durante shutdown')
    rc=1
    try:
        print('Laboratorio:', lab, flush=True)
        # Only a trusted, locally generated archive with verified checksum is accepted.
        run('tar','-I','zstd','--no-same-owner','--no-same-permissions','-xf',str(archive),'-C',str(data),timeout=120)
        if not any(x.stat().st_size>0 for x in data.glob('save/*/quick.save')): raise Failed('Save ausente')
        for db in ('characters.sqlite3','positions.sqlite3'): check_db(data/db)
        sp=data/'meitou.server.json'; up=data/'meitou.user.json'
        cfg=json.loads(sp.read_text()); user=json.loads(up.read_text())
        threads=a.threads or cfg.get('simThreads') or user.get('simThreads') or 3
        if not isinstance(threads,int) or not 1<=threads<=4: raise Failed('simThreads invalido para o laboratorio')
        report['threads']=threads
        for k in ('adminPassword','adminPort','adminBind','hostToken','publicPort'): cfg.pop(k,None)
        cfg.update(public=False,serverName='VZN HOMOLOG',listenBind='0.0.0.0',rconBind='127.0.0.1',rconPort=27016,rconPassword=secret,simThreads=threads)
        user['simThreads']=threads
        sp.write_text(json.dumps(cfg,indent=2)+'\n'); up.write_text(json.dumps(user,indent=2)+'\n')
        docker('run','--rm','--pull','never','--network','none','--mount',f'type=bind,src={lab},dst=/lab',
               'alpine:3.22','chown','-R','1000:1000','/lab/data','/lab/bots',timeout=60)
        resources(True)
        docker('network','create','--internal',net); network=True
        server_run(['--continue']); wait_ready('server.log')
        resources(); created.append(bots)
        docker('run','-d','--pull','never','--name',bots,'--network',net,'--restart=no','--cpus','0.5',
               '--memory',SIZE['bots_memory'],'--memory-swap',SIZE['bots_memory'],'--cpu-shares','128',
               '--mount',f'type=bind,src={botdata},dst=/data','--mount',f'type=bind,src={BASE}/kenshi,dst=/kenshi,readonly',
               '--entrypoint','/opt/meitou/MeitouClient',imageid,'--no-gpu','--no-steam-online','--connect',server+':27015',
               '--bots',str(a.bots),'--bot-order','6','--quit-after',str(a.duration+420),timeout=90)
        def sample():
            resources(); state(server); state(bots)
            s=readlogs(server,'server.log'); ticks,hubs=validate_logs(s)
            validate_logs(readlogs(bots,'bots.log'))
            d=status()
            return ticks,hubs,d
        print('Aguardando bots e ticks...',flush=True)
        deadline=time.monotonic()+240
        while time.monotonic()<deadline:
            ticks,hubs,d=sample()
            if len(d['players'])==a.bots and not d['paused'] and ticks and hubs and hubs[-1]==a.bots: break
            time.sleep(10)
        else: raise Failed('Bots nao conectaram ou mundo nao simulou')
        start=time.monotonic(); last_progress=start; last_count=len(ticks); samples=0; initial_ticks=len(ticks)
        while True:
            ticks,hubs,d=sample(); now=time.monotonic()
            if len(d['players'])!=a.bots or d['paused'] or not hubs or hubs[-1]!=a.bots: raise Failed('Clientes insuficientes ou mundo pausado')
            if len(ticks)>last_count: last_count=len(ticks); last_progress=now
            if now-last_progress>45: raise Failed('Ausencia de novos ticks por 45s')
            samples+=1
            print(f'Teste: {int(now-start)}s, {len(d["players"])} bots, RAM disponivel {memory_gib():.2f} GiB',flush=True)
            if now-start>=a.duration: break
            time.sleep(10)
        if len(ticks)-initial_ticks < max(3,a.duration//20): raise Failed('Amostras insuficientes')
        report.update(samples=samples, ticks=sum(n for n,_ in ticks[initial_ticks:]), tick_samples=len(ticks)-initial_ticks)
        # Stop bots before the named save; their forced termination is intentional.
        docker('stop','--timeout','10',bots,timeout=30)
        if json.loads(out('inspect',bots))[0]['State']['OOMKilled']: raise Failed('OOM dos bots')
        validate_logs(readlogs(bots,'bots.log'))
        if rcon('save homologacao-final').strip()!='saved (homologacao-final)': raise Failed('RCON save falhou')
        docker('exec',server,'test','-s','/data/save/homologacao-final/quick.save')
        stop_server(); validate_logs(readlogs(server,'server.log'))
        report['save_and_shutdown']='OK'
        docker('rm',server); created.remove(server)
        resources(); server_run(['--load','/data/save/homologacao-final']); wait_ready('reload.log')
        if not any(x.get('name')=='homologacao-final' for x in json.loads(rcon('saves --json'))): raise Failed('Save nao listado apos reload')
        stop_server(); validate_logs(readlogs(server,'reload.log'))
        report['reload']='OK'; report['status']='PASS'; rc=0
    except Deferred as e:
        report.update(status='DEFERRED',reason=str(e)); rc=75
    except (Failed, OSError, ValueError, KeyError, subprocess.SubprocessError, KeyboardInterrupt) as e:
        report.update(status='FAILED',reason=str(e) if isinstance(e, (Failed, OSError)) else type(e).__name__); rc=1
    finally:
        clean=True
        for name in reversed([*created,helper]):
            try:
                if docker('container','inspect',name,check=False).returncode==0:
                    if name in (server,bots):
                        try: readlogs(name, 'final-server.log' if name==server else 'final-bots.log')
                        except Exception: clean=False
                    if docker('rm','-f',name,timeout=45,check=False).returncode!=0: clean=False
            except Exception: clean=False
        if network:
            try:
                if docker('network','rm',net,check=False).returncode!=0: clean=False
            except Exception: clean=False
        if not clean: report.update(status='FAILED',reason='Falha na limpeza dos recursos de laboratorio'); rc=1
        (lab/'report.json').write_text(json.dumps(report,indent=2)+'\n')
        print(json.dumps(report,indent=2),flush=True)
        print('Evidencias preservadas em:',lab,flush=True)
    return rc

if __name__=='__main__':
    def interrupted(signum, frame): raise KeyboardInterrupt
    signal.signal(signal.SIGTERM,interrupted)
    try: sys.exit(main())
    except Deferred as e: print('ADIADO:',e,file=sys.stderr); sys.exit(75)
    except (Failed,OSError,ValueError,subprocess.SubprocessError,KeyboardInterrupt) as e:
        print('REPROVADO:',str(e) if isinstance(e, (Failed, OSError)) else type(e).__name__,file=sys.stderr); sys.exit(1)
