#!/bin/sh
# Vigía de sbx. Dos tareas:
# 1. Cuando Docker arranca, a veces no relevanta todos los sandbox aunque tengan
#    restart: unless-stopped. Este contenedor arranca con Docker (restart: always) y levanta
#    los sandbox que ese arranque dejó caídos.
# 2. Después vigila que cada sandbox tenga salida a internet y reinicia el que la pierde
#    (ver "Red de los sandbox", más abajo).
#
# Solo toca contenedores sbx-* que cayeron en este mismo arranque (FinishedAt cercano a la
# hora en que arrancó el vigía) y solo durante los primeros minutos. Así no revive uno que
# alguien frenó a mano más tarde, ni uno viejo cuyo proyecto quizá ya no existe: para esos
# está `sbx levantar`, que corre en la Mac y puede mirar si la carpeta sigue ahí.
set -u

ESPERA="${VIGIA_ESPERA:-30}"        # segundos hasta el primer intento (carpetas compartidas listas)
INTENTOS="${VIGIA_INTENTOS:-10}"    # un intento por minuto
VENTANA="${VIGIA_VENTANA:-300}"     # cuánto antes del arranque del vigía puede haber caído

inicio=$(date +%s)
log() { echo "$(date '+%Y-%m-%dT%H:%M:%S%z') vigia: $*"; }

# Nombres de los sbx-* caídos en este arranque de Docker y con política de reinicio.
caidos() {
  docker ps -a --filter "name=^sbx-" --filter status=exited --format '{{.Names}}' |
  while IFS= read -r nombre; do
    datos=$(docker inspect -f '{{.HostConfig.RestartPolicy.Name}} {{.State.FinishedAt}}' "$nombre" 2>/dev/null) || continue
    politica=${datos%% *}
    fin=${datos#* }
    case "$politica" in unless-stopped|always) ;; *) continue ;; esac
    fin_s=$(date -u -D '%Y-%m-%dT%H:%M:%S' -d "${fin%%.*}" +%s 2>/dev/null) || continue
    [ "$fin_s" -ge $((inicio - VENTANA)) ] && [ "$fin_s" -le $((inicio + 60)) ] && echo "$nombre"
  done
}

log "arrancó; primer intento en ${ESPERA}s"
sleep "$ESPERA"
n=1
while [ "$n" -le "$INTENTOS" ]; do
  pendientes=$(caidos)
  if [ -z "$pendientes" ]; then
    log "no quedan sandbox caídos de este arranque"
    break
  fi
  for nombre in $pendientes; do
    if docker start "$nombre" >/dev/null 2>&1; then
      log "levantado: $nombre"
    else
      log "intento $n: no se pudo levantar $nombre"
    fi
  done
  n=$((n + 1))
  sleep 60
done
[ "$n" -gt "$INTENTOS" ] && log "se agotaron los intentos; quedó caído: $(caidos | tr '\n' ' ')"

# --- Red de los sandbox ------------------------------------------------------------------------
# Un sandbox puede quedarse sin salida a internet mientras los demás andan (pasó el 2026-12-01 con
# radar-vacantes: toda la noche sin red hasta reiniciar Docker). Adentro nadie puede arreglarlo ni
# avisar, así que lo mira el vigía, que no necesita red: usa `docker exec` para probar desde adentro.
#
# Cada RED_CADA segundos prueba dos destinos de proveedores distintos desde cada sandbox. Si los dos
# fallan RED_FALLAS veces seguidas, reinicia ese contenedor (como mucho RED_MAX_REINICIOS por hora).
# Si fallan todos los sandbox a la vez, el problema es la Mac o Docker entero y reiniciar no sirve:
# solo lo anota. Cada caída y cada recuperación quedan como evento "red" en el inbox del proyecto;
# con la red de vuelta, sbx-autoreparar relanza los jobs que fallaron mientras tanto.
RED_CADA="${VIGIA_RED_CADA:-120}"
RED_FALLAS="${VIGIA_RED_FALLAS:-2}"
RED_MAX_REINICIOS="${VIGIA_RED_MAX_REINICIOS:-3}"
ESTADO=/tmp/vigia-red      # tmpfs: el contenedor tiene el resto en solo lectura

sandboxes() {
  docker ps --filter "name=^sbx-" --filter "label=com.docker.compose.service=sandbox" \
    --format '{{.Names}}' | grep -E "${VIGIA_SOLO:-^sbx-}" | while IFS= read -r c; do
    [ "$(docker inspect -f '{{.HostConfig.NetworkMode}}' "$c" 2>/dev/null)" = none ] || echo "$c"
  done
}

tiene_red() {
  docker exec "$1" sh -c 'curl -sS -m 10 -o /dev/null https://api.github.com 2>/dev/null ||
                          curl -sS -m 10 -o /dev/null https://www.google.com 2>/dev/null' >/dev/null 2>&1
}

# Evento en el inbox del proyecto, con el mismo formato que sbx-run (lo escribe el propio sandbox en /out).
evento() {  # contenedor código mensaje
  docker exec -e MSG="$3" -e CODIGO="$2" "$1" sh -c '
    stamp=$(date +%Y%m%d-%H%M%S); log="runs/${stamp}-red.log"
    mkdir -p /out/runs; echo "$MSG" > "/out/$log"
    jq -cn --arg ts "$(date -Iseconds)" --arg msg "$MSG" --arg log ".sandbox/out/$log" --argjson exit "$CODIGO" \
      "{ts:\$ts, job:\"red\", exit:\$exit, secs:0, cmd:(\"vigia: \"+\$msg), log:\$log}" >> /out/events.jsonl
  ' >/dev/null 2>&1 || log "no pude dejar el evento en $1"
}

leer() { cat "$ESTADO/$1.$2" 2>/dev/null || echo "${3:-0}"; }
poner() { echo "$3" > "$ESTADO/$1.$2"; }

vigilar_red() {
  mkdir -p "$ESTADO"
  log "vigilo la red de los sandbox cada ${RED_CADA}s"
  while sleep "$RED_CADA"; do
    lista=$(sandboxes); [ -n "$lista" ] || continue
    total=0; sin_red=""
    for c in $lista; do
      total=$((total + 1))
      if tiene_red "$c"; then
        if [ "$(leer "$c" caido)" = 1 ]; then
          log "$c recuperó la red"
          evento "$c" 0 "la red volvió (reinicios en la última hora: $(leer "$c" reinicios))"
          poner "$c" caido 0
        fi
        poner "$c" fallas 0
      else
        sin_red="$sin_red $c"
        poner "$c" fallas $(( $(leer "$c" fallas) + 1 ))
      fi
    done
    [ -n "$sin_red" ] || continue
    n_sin=$(echo $sin_red | wc -w)
    if [ "$total" -ge 2 ] && [ "$n_sin" -eq "$total" ]; then
      # Todos a la vez: la Mac sin internet o Docker entero roto. Se anota una vez y no se reinicia nada.
      for c in $sin_red; do
        if [ "$(leer "$c" fallas)" -ge "$RED_FALLAS" ] && [ "$(leer "$c" caido)" != 1 ]; then
          log "$c sin red, igual que todos los sandbox: no reinicio (¿la Mac está sin internet?)"
          evento "$c" 1 "sin red, igual que todos los sandbox: la Mac o Docker Desktop están sin internet"
          poner "$c" caido 1
        fi
      done
      continue
    fi
    ahora=$(date +%s)
    for c in $sin_red; do
      [ "$(leer "$c" fallas)" -ge "$RED_FALLAS" ] || continue
      # ventana de una hora para el tope de reinicios
      if [ $((ahora - $(leer "$c" ventana 0))) -gt 3600 ]; then poner "$c" ventana "$ahora"; poner "$c" reinicios 0; fi
      if [ "$(leer "$c" caido)" != 1 ]; then
        evento "$c" 1 "sin red en $(leer "$c" fallas) chequeos seguidos (uno cada ${RED_CADA}s); reinicio el contenedor"
        poner "$c" caido 1
      fi
      if [ "$(leer "$c" reinicios)" -ge "$RED_MAX_REINICIOS" ]; then
        if [ "$(leer "$c" agotado)" != "$(leer "$c" ventana)" ]; then
          log "$c sigue sin red después de $RED_MAX_REINICIOS reinicios en una hora; espero"
          poner "$c" agotado "$(leer "$c" ventana)"
        fi
        continue
      fi
      log "$c sin red ($(leer "$c" fallas) chequeos seguidos): docker restart"
      docker restart -t 20 "$c" >/dev/null 2>&1 || log "no se pudo reiniciar $c"
      poner "$c" reinicios $(( $(leer "$c" reinicios) + 1 ))
      poner "$c" fallas 0
    done
  done
}

# Queda vivo vigilando la red: si saliera, restart: always lo relanzaría en bucle.
vigilar_red
