#!/usr/bin/env bash
#
# La reparación guiada: qué actualización rompió el arranque y cómo volver.
#
# Lo que se prueba, sin snapper ni root ni btrfs: lo que decide. Qué
# instantánea se acusa (`boot-culprit`), a cuál se vuelve (`boot-rollback`, que
# es la parte que, apuntada mal, rompe el sistema en vez de arreglarlo), qué
# botones ofrece el aviso y que la política de polkit exista con los permisos
# que dice. `snapper` jamás se ejecuta: el rollback se mira con --dry-run.
#
# Uso: pruebas/reparacion-del-arranque.sh
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

CULPABLE=usr/lib/vasak/boot-culprit
VOLVER=usr/lib/vasak/boot-rollback
AVISO=usr/lib/vasak/boot-notice
POLITICA=usr/share/polkit-1/actions/org.vasakos.recovery.policy
fallos=0
ok()  { printf '  \033[32m✓\033[0m %s\n' "$1"; }
mal() { printf '  \033[31m✗\033[0m %s\n' "$1"; fallos=$((fallos + 1)); }
tema(){ printf '\n\033[1m%s\033[0m\n' "$1"; }

taller=$(mktemp -d)
trap 'rm -rf "$taller"' EXIT

campo() { sed -n "s/^$2=//p" <<<"$1"; }

# Una instantánea de mentira, con el formato que escribe snap-pac.
instantanea() { # dir num fecha descripcion
    mkdir -p "$1/$2"
    printf '<?xml version="1.0"?>\n<snapshot>\n  <type>post</type>\n  <num>%s</num>\n  <date>%s</date>\n  <description>%s</description>\n</snapshot>\n' \
        "$2" "$3" "$4" > "$1/$2/info.xml"
}

dir="$taller/snaps"
instantanea "$dir" 5  "2026-09-01 10:00:00" "pacman -Syu viejo"
instantanea "$dir" 42 "2026-09-18 20:01:02" "pacman -Syu"
instantanea "$dir" 44 "2026-09-20 08:30:00" "pacman -S nvidia-dkms"
instantanea "$dir" 43 "2026-09-19 09:00:00" "pacman -Syu linux"
instantanea "$dir" 100 "2026-10-01 09:00:00" "pacman -R algo"

tema '== boot-culprit: qué transacción vino después de la arrancada =='

salida=$("$CULPABLE" 42 "$dir" 2>&1)
if [ "$(campo "$salida" instantanea_sospechosa)" = "43" ]; then
    ok "acusa la de menor número que sea mayor que la arrancada (y no la 44 ni la 100)"
else
    mal "acusó otra: $salida"
fi
[ "$(campo "$salida" fecha)" = "2026-09-19 09:00:00" ] \
    && ok "saca la fecha de esa instantánea" || mal "fecha equivocada: $salida"
[ "$(campo "$salida" descripcion)" = "pacman -Syu linux" ] \
    && ok "y su descripción" || mal "descripción equivocada: $salida"

# 100 es mayor que 43 numéricamente pero menor como texto: no se compara como texto.
salida=$("$CULPABLE" 44 "$dir" 2>&1)
[ "$(campo "$salida" instantanea_sospechosa)" = "100" ] \
    && ok "compara como número: tras la 44 viene la 100" \
    || mal "comparó mal los números: $salida"

salida=$("$CULPABLE" 100 "$dir" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ -z "$(campo "$salida" instantanea_sospechosa)" ] \
    && [ -z "$(campo "$salida" fecha)" ] && [ -z "$(campo "$salida" descripcion)" ] \
    && grep -q '^descripcion=$' <<<"$salida"; then
    ok "sin nada más nuevo, los tres campos salen vacíos"
else
    mal "con nada más nuevo no devolvió campos vacíos (rc=$rc): $salida"
fi

marca="$taller/no-tocar"; touch "$marca"
for malo in '42; rm -rf /' 'abc' '' '-1' '../x'; do
    salida=$("$CULPABLE" "$malo" "$dir" 2>&1); rc=$?
    if [ "$rc" -eq 2 ] && [ -n "$salida" ]; then
        ok "rechaza «$malo» con exit 2 y un mensaje"
    else
        mal "no rechazó «$malo» como corresponde (rc=$rc): $salida"
    fi
done
[ -e "$marca" ] && [ -d "$dir/42" ] && ok "y no tocó nada" || mal "algo desapareció"

tema '== boot-rollback: se vuelve a la arrancada, no a cualquiera =='

salida=$("$VOLVER" 42 "$dir" --dry-run 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ "$salida" = "snapper -c root rollback 42" ]; then
    ok "el comando es «snapper -c root rollback 42»: la instantánea arrancada"
else
    mal "comando inesperado (rc=$rc): $salida"
fi

salida=$("$VOLVER" 999 "$dir" --dry-run 2>&1); rc=$?
if [ "$rc" -eq 3 ] && ! grep -q '^snapper' <<<"$salida"; then
    ok "una instantánea que no existe da exit 3 y no arma comando"
else
    mal "aceptó un número inexistente (rc=$rc): $salida"
fi

# Con un dir trucado, `../..` apuntaría a otro lado: el número se valida antes.
for malo in '../../etc' '42; id' 'abc' '' '-1'; do
    salida=$("$VOLVER" "$malo" "$dir" --dry-run 2>&1); rc=$?
    if [ "$rc" -eq 2 ] && ! grep -q '^snapper' <<<"$salida"; then
        ok "rechaza «$malo» con exit 2 y sin armar comando"
    else
        mal "no rechazó «$malo» (rc=$rc): $salida"
    fi
done

tema '== boot-notice: los botones =='

mkdir -p "$taller/bin"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "%s/aviso.txt"\n' "$taller" > "$taller/bin/gdbus"
chmod +x "$taller/bin/gdbus"
# Si el aviso llegara a pkexec por error, que no cuelgue ni haga nada.
printf '#!/usr/bin/env bash\necho pkexec "$@" >> "%s/pkexec.txt"\nexit 1\n' "$taller" > "$taller/bin/pkexec"
chmod +x "$taller/bin/pkexec"

culpable=$(printf 'instantanea_sospechosa=43\nfecha=2026-09-19 09:00:00\ndescripcion=pacman -Syu linux\n')

rm -f "$taller/aviso.txt"
PATH="$taller/bin:$PATH" timeout 10 "$AVISO" \
    "$(printf 'instantanea=42\nsolo_lectura=si\nfecha=2026-09-18\n')" "$culpable" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ -f "$taller/aviso.txt" ]; then
    cuerpo=$(cat "$taller/aviso.txt")
    grep -qF "pacman -Syu linux" <<<"$cuerpo" \
        && ok "sobre sólo lectura, el cuerpo nombra la actualización culpable" \
        || mal "el cuerpo no nombra la actualización: $cuerpo"
    grep -qF "'volver'" <<<"$cuerpo" && grep -qF "'quedarme'" <<<"$cuerpo" \
        && ok "y la notificación lleva «volver» y «quedarme»" \
        || mal "faltan los botones: $cuerpo"
else
    mal "el aviso sobre sólo lectura no terminó o no notificó (rc=$rc)"
fi
[ ! -f "$taller/pkexec.txt" ] && ok "con el culpable inyectado no llama a pkexec" \
    || mal "llamó a pkexec: $(cat "$taller/pkexec.txt")"

rm -f "$taller/aviso.txt"
PATH="$taller/bin:$PATH" timeout 10 "$AVISO" \
    "$(printf 'instantanea=42\nsolo_lectura=no\nfecha=2026-09-18\n')" "$culpable" >/dev/null 2>&1
if [ -f "$taller/aviso.txt" ]; then
    cuerpo=$(cat "$taller/aviso.txt")
    if grep -qF "'volver'" <<<"$cuerpo" || grep -qF "'quedarme'" <<<"$cuerpo"; then
        mal "sobre una raíz escribible ofreció botones: $cuerpo"
    else
        ok "sobre una raíz escribible no hay botones"
    fi
    grep -qxF "[]" <<<"$cuerpo" && ok "  (las acciones son «[]»)" || mal "  las acciones no son «[]»"
else
    mal "no avisó sobre una raíz escribible"
fi

tema '== la política de polkit =='

if [ -f "$POLITICA" ]; then
    ok "existe $POLITICA"
    xmllint --noout "$POLITICA" 2>/dev/null \
        && ok "es XML bien formado" || mal "no es XML bien formado"
    for par in "inspect:boot-culprit:yes" "rollback:boot-rollback:auth_admin"; do
        IFS=: read -r id helper activa <<<"$par"
        xmllint --xpath "string(//action[@id='org.vasakos.recovery.$id']/annotate[@key='org.freedesktop.policykit.exec.path'])" "$POLITICA" 2>/dev/null \
            | grep -qx "/usr/lib/vasak/$helper" \
            && ok "«org.vasakos.recovery.$id» apunta a $helper" \
            || mal "«org.vasakos.recovery.$id» no apunta a /usr/lib/vasak/$helper"
        xmllint --xpath "string(//action[@id='org.vasakos.recovery.$id']/defaults/allow_active)" "$POLITICA" 2>/dev/null \
            | grep -qx "$activa" \
            && ok "  y en sesión activa pide «$activa»" \
            || mal "  allow_active de $id no es «$activa»"
    done
else
    mal "falta $POLITICA"
fi

printf '\n'
if [ "$fallos" -eq 0 ]; then
    printf '\033[32mTodo en orden.\033[0m\n'
else
    printf '\033[31m%d comprobación(es) fallaron.\033[0m\n' "$fallos"
fi
exit $(( fallos > 0 ? 1 : 0 ))
