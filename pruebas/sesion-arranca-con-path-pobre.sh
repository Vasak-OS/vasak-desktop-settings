#!/usr/bin/env bash
#
# Que la sesión llegue a lanzar el compositor aunque el PATH no tenga /usr/bin.
#
# greetd arranca la sesión con un PATH mínimo que no siempre incluye
# `/usr/bin`. Con el `exec` final por nombre pelado (`systemd-cat … uwsm …`)
# falla con «not found» antes de que uwsm registre nada: la sesión muere en el
# acto y greetd vuelve al login, con el único error impreso en el vt7 y sin
# rastro en el journal. Con rutas absolutas el `exec` resuelve igual.
#
# # Cómo se ejercita
#
# Igual que `nombres-del-escritorio.sh`: se copia `vasak-session` a un temporal
# con `/usr/bin/` redirigido a un directorio de dobles, y no se ejecuta uwsm de
# verdad. La diferencia es el PATH con el que se corre la copia: un directorio
# vacío, sin los dobles ni `/usr/bin`. Un nombre pelado no resuelve; una ruta
# absoluta (que la copia apunta a los dobles) sí.
#
# Uso: pruebas/sesion-arranca-con-path-pobre.sh
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

SESION=usr/bin/vasak-session
fallos=0
ok()   { printf '  \033[32m✓\033[0m %s\n' "$1"; }
mal()  { printf '  \033[31m✗\033[0m %s\n' "$1"; fallos=$((fallos + 1)); }
tema() { printf '\n\033[1m%s\033[0m\n' "$1"; }

BASH_REAL=$(command -v bash)

taller=$(mktemp -d)
trap 'rm -rf "$taller"' EXIT
mkdir -p "$taller/dobles" "$taller/vacio"

# Los dobles usan `#!/bin/bash` y sólo builtins: con un PATH vacío no hay otra
# forma de que se ejecuten.
cat > "$taller/dobles/uwsm" <<'DOBLE'
#!/bin/bash
echo "ARGUMENTOS=$*" > "$SALIDA_DEL_DOBLE"
DOBLE
cat > "$taller/dobles/systemd-cat" <<'DOBLE'
#!/bin/bash
# Imita `systemd-cat -t etiqueta -- comando args…`: ejecuta lo que sigue al `--`.
while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do shift; done
shift
exec "$@"
DOBLE
cat > "$taller/dobles/systemctl" <<'DOBLE'
#!/bin/bash
exit 0
DOBLE
chmod +x "$taller/dobles/"*

sed "s#/usr/bin/#$taller/dobles/#g" "$SESION" > "$taller/sesion"

tema '== con un PATH sin /usr/bin, la sesión igual llega a uwsm =='
rm -f "$taller/salida"
env -i \
    PATH="$taller/vacio" \
    HOME="$taller" \
    XDG_RUNTIME_DIR="$taller" \
    SALIDA_DEL_DOBLE="$taller/salida" \
    "$BASH_REAL" "$taller/sesion" >"$taller/err" 2>&1
estado=$?
if [ -s "$taller/salida" ]; then
    ok "uwsm fue invocado"
else
    mal "uwsm no se invocó (estado $estado): $(head -c 200 "$taller/err")"
fi
if grep -q -- 'start -D Vasak:wlroots wayfire' "$taller/salida" 2>/dev/null; then
    ok "recibió: $(cat "$taller/salida")"
else
    mal "esperaba 'start -D Vasak:wlroots wayfire' y llegó '$(cat "$taller/salida" 2>/dev/null)'"
fi

tema '== el exec final no usa nombres pelados =='
ultima=$(grep -v '^[[:space:]]*#' "$SESION" | grep -v '^[[:space:]]*$' | tail -n 1)
if [[ "$ultima" == "exec /usr/bin/systemd-cat "* && "$ultima" == *" -- /usr/bin/uwsm "* ]]; then
    ok "systemd-cat y uwsm por ruta absoluta"
else
    mal "el exec final no usa rutas absolutas: $ultima"
fi

printf '\n'
if [ "$fallos" -eq 0 ]; then
    printf '\033[32mTodo en orden.\033[0m\n'
else
    printf '\033[31m%d comprobación(es) fallaron.\033[0m\n' "$fallos"
fi
exit $(( fallos > 0 ? 1 : 0 ))
