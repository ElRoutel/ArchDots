#!/usr/bin/env bash
# tools/pack-migration.sh — pasa a otra máquina lo que NO vive en git.
#
#   En el desktop:   tools/pack-migration.sh pack /run/media/$USER/USB/migracion
#   En la laptop:    tools/pack-migration.sh restore /run/media/$USER/USB/migracion
#   Ver tamaños:     tools/pack-migration.sh sizes
#
# Genera dos archivos:
#   secrets.tar.gpg     ~/.ssh, ~/.gnupg, llaveros, gh, ~/.config/.secrets...  CIFRADO (gpg AES256,
#                       te pide una frase). Nunca lo subas a git ni a la nube sin cifrar.
#   assets.tar.zst      fuentes, iconos, temas GTK, wallpapers, IRs de EasyEffects, tema de SDDM.
#
# Tus datos (Documents, Projects, Music...) son aparte: mejor por red con
# rsync cuando las dos máquinas estén en Tailscale (ver el final de 'sizes').
set -euo pipefail

REPO="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$REPO/lib/common.sh"

# Rutas relativas a $HOME
SECRETS=(.ssh .gnupg .local/share/keyrings .config/gh .config/.secrets .config/wa-watch .local/bin/wa-watch)
ASSETS=(.local/share/fonts .fonts .icons .themes .local/share/themes Pictures/wallpapers
        .local/share/easyeffects/irs .face.icon)
# Del sistema (se guardan bajo system/ dentro de assets)
SYS_ASSETS=(/usr/share/sddm/themes/MacLogin /etc/sddm.conf.d)
DATA=(Documents Projects Repos LABS ctf-labs HackLab Music Pictures LIbros learn notasdelabs scripts)

existing() { local p; for p in "$@"; do [ -e "$HOME/$p" ] && echo "$p"; done; true; }

cmd_sizes() {
    title "Secretos (van cifrados)"
    local p; for p in $(existing "${SECRETS[@]}"); do info "$(du -sh "$HOME/$p" | cut -f1)  ~/$p"; done
    title "Assets"
    for p in $(existing "${ASSETS[@]}"); do info "$(du -sh "$HOME/$p" | cut -f1)  ~/$p"; done
    for p in "${SYS_ASSETS[@]}"; do [ -e "$p" ] && info "$(du -sh "$p" | cut -f1)  $p"; done
    title "Datos (pásalos por red, no van en el paquete)"
    for p in $(existing "${DATA[@]}"); do info "$(du -sh "$HOME/$p" 2>/dev/null | cut -f1)  ~/$p"; done
    echo
    info "con las dos en Tailscale, desde la laptop:"
    info "  rsync -aHAX --info=progress2 <desktop>:Documents <desktop>:Projects ~/"
}

cmd_pack() {
    local out=${1:-}; [ -n "$out" ] || die "uso: $0 pack <carpeta destino, p. ej. la USB>"
    mkdir -p "$out"
    command -v gpg >/dev/null || die "falta gpg"

    title "Secretos → $out/secrets.tar.gpg"
    local list; mapfile -t list < <(existing "${SECRETS[@]}")
    # Sin sockets del agente gpg (no se pueden archivar y no sirven en otra máquina)
    tar -C "$HOME" --exclude='S.gpg-agent*' --exclude='S.scdaemon' --exclude='S.keyboxd' --exclude='S.dirmngr' \
        -cf - "${list[@]}" \
        | gpg --symmetric --cipher-algo AES256 --pinentry-mode loopback -o "$out/secrets.tar.gpg.tmp"
    mv "$out/secrets.tar.gpg.tmp" "$out/secrets.tar.gpg"
    ok "$(du -h "$out/secrets.tar.gpg" | cut -f1) — ${list[*]}"

    title "Assets → $out/assets.tar.zst"
    local stage; stage=$(mktemp -d)
    mkdir -p "$stage/system"
    local p; for p in "${SYS_ASSETS[@]}"; do [ -e "$p" ] && cp -a "$p" "$stage/system/"; done
    mapfile -t list < <(existing "${ASSETS[@]}")
    tar --zstd -cf "$out/assets.tar.zst" -C "$HOME" "${list[@]}" -C "$stage" system
    rm -rf "$stage"
    ok "$(du -h "$out/assets.tar.zst" | cut -f1)"
    ( cd "$out" && sha256sum secrets.tar.gpg assets.tar.zst > SHA256SUMS )
    ok "sumas en $out/SHA256SUMS"
    echo; info "en la laptop:  ~/ArchDots/tools/pack-migration.sh restore $out"
}

cmd_restore() {
    local in=${1:-}; [ -n "$in" ] && [ -d "$in" ] || die "uso: $0 restore <carpeta con secrets.tar.gpg y assets.tar.zst>"
    [ -f "$in/SHA256SUMS" ] && { (cd "$in" && sha256sum -c --quiet SHA256SUMS) && ok "sumas SHA256 correctas" || die "los archivos no coinciden con SHA256SUMS"; }

    if [ -f "$in/secrets.tar.gpg" ]; then
        title "Secretos"
        local p; for p in "${SECRETS[@]}"; do
            if [ -e "$HOME/$p" ] && [ -n "$(ls -A "$HOME/$p" 2>/dev/null)" ]; then
                local bk="$HOME/pre-migracion-$(date +%Y%m%d)/$p"; mkdir -p "$(dirname "$bk")"; mv "$HOME/$p" "$bk"; info "lo que ya había en ~/$p → $bk"
            fi
        done
        gpg --decrypt --pinentry-mode loopback "$in/secrets.tar.gpg" | tar -C "$HOME" -xf -
        chmod 700 "$HOME/.ssh" "$HOME/.gnupg" 2>/dev/null || true
        find "$HOME/.ssh" -type f ! -name '*.pub' ! -name 'known_hosts*' ! -name config -exec chmod 600 {} +
        find "$HOME/.gnupg" -type d -exec chmod 700 {} + ; find "$HOME/.gnupg" -type f -exec chmod 600 {} +
        gpgconf --kill gpg-agent 2>/dev/null || true
        ok "restaurados; prueba: ssh -T git@github.com"
    fi

    if [ -f "$in/assets.tar.zst" ]; then
        title "Assets"
        tar --zstd -xf "$in/assets.tar.zst" -C "$HOME" --exclude=system
        ok "fuentes, iconos, temas, wallpapers, IRs"
        fc-cache -f >/dev/null 2>&1 && ok "caché de fuentes"
        local tmp; tmp=$(mktemp -d)
        tar --zstd -xf "$in/assets.tar.zst" -C "$tmp" system 2>/dev/null || true
        if [ -d "$tmp/system/MacLogin" ] && confirm "¿instalar el tema de SDDM MacLogin (usa sudo)?"; then
            sudo cp -a "$tmp/system/MacLogin" /usr/share/sddm/themes/
            [ -d "$tmp/system/sddm.conf.d" ] && sudo cp -a "$tmp/system/sddm.conf.d/." /etc/sddm.conf.d/
            ok "SDDM: MacLogin"
        fi
        rm -rf "$tmp"
    fi
}

case ${1:-} in
    pack) shift; cmd_pack "$@" ;;
    restore) shift; cmd_restore "$@" ;;
    sizes) cmd_sizes ;;
    *) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 1 ;;
esac
