# sbx

[English](README.md) · **Español**

Un contenedor Docker por proyecto para los cron y scripts que se repiten, así la computadora queda limpia. Incluye dos hooks para que Claude Code programe tareas ahí adentro y se entere de cómo terminaron.

## Requisitos

bash, `jq`, `python3` (para el hook) y Docker con `docker compose`.

## Instalación

> **Antes de instalar:** `install.sh` modifica tu configuración de Claude Code. Agrega tres hooks (PreToolUse, SessionStart y UserPromptSubmit) a `~/.claude/settings.json`, enlaza dos scripts en `~/.claude/hooks/` y crea `~/.local/bin/sbx`. Antes de tocar `settings.json` guarda una copia en `settings.json.bak-sbx`, y un archivo que ya exista en el destino se renombra a `.antes-de-sbx`. Para deshacerlo, restaurá esa copia y borrá los enlaces.
>
> El hook `bloquear-cron-host.py` frena `crontab`, `at`, `launchctl` y `brew services` en esa máquina, para todos los proyectos. Está pensado para macOS con Docker Desktop.

```bash
git clone https://github.com/paso1studio/sbx.git ~/sbx
~/sbx/install.sh
```

Enlaza `bin/sbx` → `~/.local/bin/sbx` y los hooks → `~/.claude/hooks/`, registra los hooks en `~/.claude/settings.json` (respaldo en `settings.json.bak-sbx`) y construye la imagen base. Se puede correr las veces que haga falta.

## Sandbox por proyecto

Cada proyecto lleva un `.sandbox/` con su contenedor Docker. Los cron corren ahí adentro con [supercronic](https://github.com/aptible/supercronic), nunca en el host.

```
proyecto/
└── .sandbox/
    ├── Dockerfile        FROM sbx-base:alpine | sbx-base:ubuntu
    ├── compose.yaml      proyecto → /workspace (solo lectura), .sandbox/out → /out
    ├── crontab           los cron, versionados con el proyecto
    ├── packages.txt      paquetes apk/apt
    ├── requirements.txt  dependencias pip
    └── out/              logs, resultados y events.jsonl (fuera de git)
```

| Comando | Qué hace |
|---|---|
| `sbx init [alpine\|ubuntu]` | crea `.sandbox/` |
| `sbx up` / `down` / `sh` / `logs` | maneja el contenedor |
| `sbx cron add "*/15 * * * *" nombre python3 scripts/x.py` | agrega un cron y lo recarga |
| `sbx cron ls` / `rm nombre` | lista o borra (y recarga) |
| `sbx cron reload` | relee el crontab después de editarlo a mano: el contenedor no se entera solo |
| `sbx run nombre comando...` | corre un job una vez ahora |
| `sbx red` | ¿el contenedor llega a internet? (`sbx-run` lo prueba antes de cada job) |
| `sbx inbox [--all\|--follow]` | jobs que terminaron |
| `sbx claude` | Claude Code dentro del contenedor (para hacer `/login`) |
| `sbx ps` | todos los sandbox de la máquina |
| `sbx levantar` | arranca todos los sandbox caídos de la máquina |
| `sbx vigia up` / `down` / `logs` | contenedor que los relevanta solo cuando arranca Docker |

Los secretos de cada proyecto van en `~/.config/sbx/<carpeta-del-proyecto>.env` (permisos 600). Los `.env` del repo no se ven adentro del contenedor: `sbx` los tapa con `/dev/null`.

## Imagen base

`sbx base build` construye la imagen base en tu máquina, en dos etapas (`sandbox/base/Dockerfile`):

- **`base`**: Alpine o Ubuntu, [supercronic](https://github.com/aptible/supercronic), `uv` (con versión fija), `sbx-run` y el entrypoint. Sin Claude Code.
- **`claude`**: `base` más Claude Code, descargado del instalador de Anthropic en tu máquina. Es lo que `sbx base build` etiqueta como `sbx-base:alpine` / `sbx-base:ubuntu`, y lo que necesita `sbx claude`.

### Imagen ya construida (GitHub Container Registry)

La etapa `base` también se publica, pública, en [`ghcr.io/paso1studio/sbx-base`](https://github.com/orgs/paso1studio/packages/container/package/sbx-base). No trae Claude Code: el software de Anthropic no se redistribuye.

| Etiqueta | Qué es |
|---|---|
| `alpine` | la última versión, Alpine 3.22 |
| `ubuntu` | la última versión, Ubuntu 24.04 (si necesitás glibc) |
| `alpine-v0.1.0`, `ubuntu-v0.1.0` | una versión puntual, que no cambia |

No hay etiqueta `latest`. Las dos imágenes son multi-arquitectura (`linux/amd64`, `linux/arm64`), corren con el usuario sin privilegios `sbx` e incluyen supercronic, `uv` 0.13.9, `sbx-run` y el entrypoint. La zona horaria es UTC salvo que el contenedor defina `TZ`.

```bash
docker pull ghcr.io/paso1studio/sbx-base:alpine
```

Para saltear el build local, apuntá el proyecto a esa imagen:

```dockerfile
# .sandbox/Dockerfile
FROM ghcr.io/paso1studio/sbx-base:alpine
```

Para builds reproducibles, usá una etiqueta de versión (`alpine-v0.1.0`) o fijá el digest (`ghcr.io/paso1studio/sbx-base:alpine@sha256:...`). Las versiones las arma [un workflow](.github/workflows/publish-base.yml) cuando se sube un tag `v*`.

Si además querés Claude Code en esa imagen, instalalo en el Dockerfile de tu proyecto, como un paso con `USER sbx`:

```dockerfile
ENV CLAUDE_CONFIG_DIR=/home/sbx/.claude DISABLE_AUTOUPDATER=1 USE_BUILTIN_RIPGREP=0
RUN curl -fsSL https://claude.ai/install.sh | bash
```

La imagen publicada está en UTC. El `compose.yaml` del proyecto fija `TZ` con la zona horaria de tu máquina (`SBX_TZ`, que pasa `sbx`), así que los cron siguen tu reloj.

## Sandbox caídos tras un reinicio

Los sandbox llevan `restart: unless-stopped`, pero Docker Desktop no siempre los relevanta a todos cuando arranca: alguno puede quedar en `Exited`, y cuál varía de un arranque a otro. Mientras está caído, sus cron no corren.

- `sbx levantar` arranca todos los contenedores `sbx-*` caídos, tal como estaban (no reconstruye la imagen ni recalcula las máscaras de los `.env`). Saltea los que ya no tienen la carpeta del proyecto, para que Docker no cree carpetas vacías al montarla.
- `sbx vigia up` deja corriendo un contenedor (`sandbox/vigia/`) que arranca con Docker y, a los 30 segundos, levanta los sandbox que ese arranque dejó caídos; reintenta una vez por minuto, hasta 10 veces. No toca un sandbox frenado a mano más tarde ni uno caído de antes: para esos está `sbx levantar`. Se instala una sola vez para toda la máquina.

Además, el vigía controla cada 2 minutos que cada sandbox tenga salida a internet. Para eso prueba con `docker exec` desde adentro dos destinos de proveedores distintos. Si un sandbox pierde la red y los demás no, lo reinicia después de 2 chequeos fallidos, con un tope de 3 reinicios por hora. Pasó el 2026-12-01: un sandbox se quedó toda la noche sin red mientras los otros andaban. Si fallan todos a la vez, el problema es la Mac o Docker entero: ahí no reinicia nada y solo lo anota. La caída y la recuperación quedan como eventos `red` en el inbox del proyecto. Con la red de vuelta, `sbx-autoreparar` relanza los jobs que fallaron mientras tanto. Se ajusta con `VIGIA_RED_CADA`, `VIGIA_RED_FALLAS` y `VIGIA_RED_MAX_REINICIOS`. Para aplicar cambios del vigía: `sbx vigia up`.

El vigía monta el socket de Docker, así que puede manejar todo Docker. Por eso corre sin red, con el sistema de archivos en solo lectura, sin capacidades y con el script dentro de la imagen. Solo sirve si Docker arranca: conviene activar en Docker Desktop el inicio al abrir sesión.

## Arreglo automático (`sbx-autoreparar`)

Un job que mira lo que se rompió y lo arregla con agentes de Claude Code antes de avisar. Cada 15 minutos revisa el último evento de cada job del sandbox y, si el proyecto tiene `AUTOREPARAR_REPO`, la última corrida de cada workflow de GitHub Actions en la rama principal. Cada falla pasa por tres agentes (`claude -p`, con la sesión del sandbox, nunca la API):

1. **investigar** lee el log y el código y la clasifica: *transitorio* (se relanza), *código* (se arregla) o *externo* (credenciales, cuotas, un servicio caído: se reintenta cada 30 minutos y, si sigue roto a las 2 horas, avisa con el diagnóstico y lo que hace falta).
2. **arreglar** trabaja en un clon propio en `out/autoreparar/<id>/repo`, en la rama `autoreparar/<id>`, respetando el `CLAUDE.md` del repo.
3. **probar** corre las verificaciones del repo; si fallan, vuelve a arreglar (dos vueltas como máximo).

Después abre el PR, espera el CI y relanza lo que había fallado. Mergea solo con `AUTOREPARAR_MERGE=1`; si no, avisa que el PR está listo. Por Telegram llegan las cosas ya resueltas, en una línea, y solo pide ayuda cuando necesita a una persona. Tope de 6 incidentes con agentes por día (`AUTOREPARAR_MAX_DIA`). Las variables están en la cabecera de `sandbox/base/sbx-autoreparar`.

```bash
# en .sandbox/compose.yaml, environment: AUTOREPARAR_REPO, AUTOREPARAR_ENV (de dónde leer TELEGRAM_BOT_TOKEN y TELEGRAM_CHAT_ID)
# en ~/.config/sbx/<proyecto>.env: GH_TOKEN con permisos de repo y workflow
sbx up
sbx cron add "*/15 7-23 * * *" autoreparar sbx-autoreparar
AUTOREPARAR_SECO=1 sbx run autoreparar-prueba sbx-autoreparar   # investiga y muestra qué haría, sin tocar nada
```

Lo que no arregla: si el contenedor se queda sin red (pasó el 2026-12-01 y el 2026-12-11 con Docker Desktop después de dormir la Mac), tampoco llega a Telegram. Para eso están el evento `red-caida` (ver la sección siguiente) y el vigía que el proyecto tenga afuera (por ejemplo en GitHub Actions).

## Sin red en el contenedor (`sbx-red`)

Antes de cada job, `sbx-run` prueba si el contenedor llega a internet (`curl` a `https://api.github.com` y, si no responde, a `https://www.google.com`: DNS, TCP y TLS). Si no llega, el job no corre (sale con 69) y en el inbox queda **un** evento `red-caida` cuyo log dice qué respondió cada destino y que hay que reiniciar Docker Desktop. Mientras la red siga caída se repite un recordatorio por hora, no un evento por cada job salteado. Cuando vuelve, un evento `red-volvio` lista los jobs que no corrieron: corren solos en su próximo horario, o a mano con `sbx run`. `sbx-autoreparar` ignora los dos eventos, y como él también corre con `sbx-run`, sin red no gasta agentes investigando errores de conexión.

`sbx red` hace el mismo chequeo desde la Mac. Variables: `SBX_CHEQUEO_RED=0` lo apaga (jobs que no usan la red), `SBX_RED_DESTINOS` cambia las URLs y `SBX_RED_AVISO_CADA` el intervalo del recordatorio (3600 s). Un contenedor con `network_mode: none` no se chequea. Para tenerlo en un sandbox existente: `sbx base build` y después `sbx up` en el proyecto.

Por qué adentro y no en el vigía: el 2026-12-11 la Mac se durmió, la red de Docker Desktop se cortó casi 6 horas y los jobs fallaban con errores que parecían de Neon ("server closed the connection unexpectedly"). El vigía no se enteró porque la API de Docker le contestaba 500 a cada `docker ps`. Adentro del contenedor, supercronic y `sbx-run` siguieron andando.

**Reinicio automático de Docker Desktop: no.** Se evaluó y alcanza con el aviso:

- El vigía vive dentro de la VM de Docker: no puede reiniciar Docker Desktop. Desde la Mac haría falta algo que corra solo, programado en el host, y eso está prohibido; un hook de Claude Code solo actúa con una sesión abierta, y en ese caso ya hay alguien para avisarle.
- Reiniciar Docker corta todos los contenedores de la Mac: los jobs a mitad de camino, otros sandbox y las bases de desarrollo de otros proyectos.
- El mismo 2026-12-11, después del reinicio de las 20:17 la red se volvió a romper a las 20:47 y Docker quedó en un diálogo de error que pedía una persona. Un reinicio automático en bucle lo habría empeorado.

El hook `sandbox-inbox.sh` le pide a Claude que avise del `red-caida` sin resolver y que no reinicie Docker sin el OK del usuario.

## Cómo se entera Claude Code

`sbx-run` envuelve cada job: guarda el log en `out/runs/` y agrega una línea a `out/events.jsonl`. El hook `sandbox-inbox.sh` (SessionStart y UserPromptSubmit) le pasa a Claude los eventos que todavía no vio. Para esperar un job en vivo: Monitor con `sbx inbox --follow`.

## Bloqueo de cron en el host

`bloquear-cron-host.py` (PreToolUse) frena `crontab`, `at`, `launchctl load/bootstrap`, `brew services start` y escrituras en `~/Library/LaunchAgents`, y le indica a Claude que use `sbx`. Ignora el cuerpo de los heredocs, que es texto y no comandos.

## Regla sugerida para tu CLAUDE.md

El hook hace cumplir la regla; esto le explica a Claude cómo trabajar con ella desde el principio.

```markdown
## Los cron corren en el sandbox del proyecto

- Todo cron o proceso que se repite corre dentro del contenedor del proyecto, nunca en el host. Nada de `crontab`, `launchctl`, `brew services` ni `at`.
- El sandbox es la carpeta `.sandbox/` del proyecto. Se maneja con `sbx`: `sbx init` (o `sbx init ubuntu`) → `sbx up`, después `sbx cron add "<expr>" <nombre> <comando...>`. `sbx run <nombre> <comando...>` lo prueba una vez.
- Dentro del contenedor el código está en `/workspace` en solo lectura. Todo lo que un job genere va a `/out` (`.sandbox/out/` en el host).
- Cada job que termina deja un evento en `.sandbox/out/events.jsonl`; un hook te pasa los nuevos. Para esperar uno, usá Monitor con `sbx inbox --follow`.
```
