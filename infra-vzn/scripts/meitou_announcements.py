import os
import re
import time
import fcntl
import subprocess
from pathlib import Path

BASE = Path("/mnt/dados/meitou-arm64")
CONTAINER = "meitou-arm64-test"
INTERVAL = 2700

MESSAGES = [
    "¡Bienvenido a VZN Brasil! Únete a nuestro Discord para reglas, soporte, trading y comunidad: https://discord.gg/azFsmtK5uR",

    "Mantén el control de tu propio escuadrón! Forma alianzas o únete a coaliciones para cooperar sin fusionar clanes.",

    "Las alianzas son acuerdos diplomáticos entre facciones independientes. Las coaliciones son grupos organizados de múltiples facciones que trabajan juntas.",

    "Ten cuidado al unirte a otro clan. El líder del clan puede controlar tu escuadrón. Las alianzas y coaliciones preservan tu independencia.",

    "El PvP requiere declaraciones de guerra mutuas. Las facciones de jugadores neutrales no pueden atacarse ni robarse entre sí.",

    "Las declaraciones de guerra pueden involucrar facciones aliadas y miembros de coaliciones. Revisa tus relaciones diplomáticas antes de declarar la guerra.",

    "La protección de clanes totalmente offline está habilitada; los personajes de esos clanes quedan congelados y las incursiones offline están deshabilitadas.",

    "Los reclutas de barra no únicos vuelven a aparecer después de 24 horas de juego. Explora diferentes pueblos para ampliar tu escuadrón.",

    "Los posadores de tiendas ausentes pueden volver a aparecer después de 24 horas de juego. Da a los pueblos tiempo para recuperarse.",

    "Las alianzas y coaliciones no otorgan automáticamente derechos de construcción dentro de los pueblos de otra facción.",

    "VZN Brasil es un mundo persistente con guardados automáticos, copias de seguridad diarias y monitoreo del servidor.",

    "Las actualizaciones del servidor son automáticas. Se anunciará una advertencia de 5 minutos antes del mantenimiento.",

    "¿Encontraste un error? Repórtalo en Discord con tu nombre de personaje, ubicación, hora aproximada y capturas si están disponibles.",

    "¿Necesitas ayuda, buscas aliados o te interesa el trading? únete a nuestra comunidad: https://discord.gg/azFsmtK5uR",

    "Respeta a otros jugadores, juega con equidad y reporta los abusos en lugar de explotarlos. Ayúndanos a construir una comunidad duradera de Kenshi."
]

def announce(old, new, game, maintenance):

    if maintenance or not game or game["players"] < 1:
        return

    now = time.time()
    last = float(old.get("_last_announcement", 0))

    if now - last < INTERVAL:
        return

    index = int(old.get("_announcement_next_index", 0)) % len(MESSAGES)
    message = MESSAGES[index]

    lockfile = Path(
        f"/tmp/meitou-update-{os.getuid()}-{CONTAINER}.lock"
    )

    with lockfile.open("a") as lock:
        try:
            fcntl.flock(
                lock,
                fcntl.LOCK_EX | fcntl.LOCK_NB
            )
        except BlockingIOError:
            return

        try:
            raw = subprocess.check_output(
                [
                    "docker", "inspect", "-f",
                    "{{range .Config.Env}}{{println .}}{{end}}",
                    CONTAINER
                ],
                text=True,
                timeout=15
            )

            env = os.environ.copy()
            env.pop("DISCORD_WEBHOOK", None)

            for line in raw.splitlines():
                if line.startswith("MEITOU_RCON_PASSWORD="):
                    env["MEITOU_RCON_PASSWORD"] = line.split("=", 1)[1]

            helper = (
                BASE / "update-meitou-arm64.sh"
            ).read_text()

            match = re.search(
                r'^RCON = r"""\n(.*?)^"""',
                helper, re.M | re.S
            )

            if not match:
                raise RuntimeError("RCON helper ausente")

            result = subprocess.run(
                [
                    "docker", "run", "--rm", "-i",
                    "--pull", "never",
                    "--network", "container:" + CONTAINER,
                    "-e", "MEITOU_RCON_PASSWORD",
                    "python:3.12-alpine", "python",
                    "-", "say " + message, "27016"
                ],
                input=match.group(1),
                env=env,
                text=True,
                capture_output=True,
                timeout=20,
                check=True
            )

            if result.stdout.strip() != "announced":
                print("Resposta inesperada ao anuncio.")
                return

            new["_last_announcement"] = time.time()
            new["_announcement_next_index"] = (index + 1) % len(MESSAGES)

            print(f"Anuncio automatico {index + 1}/{len(MESSAGES)} enviado: {message}")

        except Exception as exc:
            print("Falha no anuncio:", type(exc).__name__)
