#!/usr/bin/env bash
# install.sh — instala y verifica ArchDots en esta máquina (desktop o laptop).
#
#   ./install.sh                  verifica → instala lo que falte → verifica de nuevo
#   ./install.sh check            SOLO verifica (no cambia nada; sale con 1 si falta algo)
#   ./install.sh links services   solo esos pasos (en ese orden)
#
# Pasos (en este orden cuando no se nombra ninguno):
#   pacman    multilib + chaotic-aur + blackarch en /etc/pacman.conf
#   aur       instala paru si no hay ayudante de AUR
#   packages  paquetes que faltan: packages/common.txt + packages/<perfil>.txt + hardware
#   git       clona o actualiza los repos de repos.txt (y corre su instalador)
#   links     enlaces simbólicos de los dotfiles (lo que estorbe va a ~/dotfiles-backup-<fecha>/)
#   services  habilita services/common.txt + services/<perfil>.txt
#   shell     zsh como shell por defecto
#
# Opciones:
#   --profile desktop|laptop   fuerza el perfil (se guarda en ~/.config/archdots/profile)
#   --dry                      muestra lo que haría, sin cambiar nada
#   --yes                      no pregunta (acepta todo)
#
# El perfil, si no se da, sale de ~/.config/archdots/profile o del hardware
# (batería / tipo de chasis = laptop). Lo de laptop que es de sistema y depende
# del modelo (TLP, umbrales de batería, huella, hibernación...) está en laptop-setup.sh.
set -euo pipefail

REPO="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
# shellcheck source=lib/common.sh
source "$REPO/lib/common.sh"

CFG="${XDG_CONFIG_HOME:-$HOME/.config}"
BACKUP="$HOME/dotfiles-backup-$(date +%Y%m%d-%H%M%S)"
ALL_STEPS=(pacman aur packages git links services shell)
STEPS=()
PROFILE=""

while [ $# -gt 0 ]; do
    case $1 in
        --profile) PROFILE=${2:-}; shift ;;
        --profile=*) PROFILE=${1#*=} ;;
        --dry) DRY=1 ;;
        --yes|-y) YES=1 ;;
        -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
        check|pacman|aur|packages|git|links|services|shell) STEPS+=("$1") ;;
        *) die "opción desconocida: $1 (usa --help)" ;;
    esac
    shift
done
PROFILE=$(detect_profile)
case $PROFILE in desktop|laptop) ;; *) die "perfil inválido: $PROFILE (desktop|laptop)" ;; esac
[ "$(id -u)" -ne 0 ] || die "no lo corras como root: usa tu usuario (pide sudo cuando hace falta)"

# ═════════════════════════════════════════════════════════════════
#  Qué debería haber
# ═════════════════════════════════════════════════════════════════

# Paquetes que dependen del hardware detectado (no van en las listas)
hw_packages() {
    case $(cpu_vendor) in
        GenuineIntel) echo intel-ucode ;;
        AuthenticAMD) echo amd-ucode ;;
    esac
    local g
    for g in $(gpu_vendors); do
        case $g in
            intel) echo mesa lib32-mesa vulkan-intel lib32-vulkan-intel intel-media-driver libva-utils ;;
            amd)   echo mesa lib32-mesa vulkan-radeon lib32-vulkan-radeon libva-utils ;;
            nvidia) [ "$PROFILE" = laptop ] && echo nvidia-open-dkms nvidia-utils lib32-nvidia-utils nvidia-prime ;;
        esac
    done
    if [ "$PROFILE" = laptop ] && [ "$(cpu_vendor)" = GenuineIntel ]; then echo thermald; fi
    if [ "$PROFILE" = laptop ] && is_thinkpad; then echo fprintd; fi
    true
}

wanted_packages() {
    { list_items "$REPO/packages/common.txt"
      list_items "$REPO/packages/$PROFILE.txt"
      hw_packages | tr ' ' '\n'
    } | sed '/^$/d' | sort -u
}

# missing_packages — los que no están instalados (pacman -T también entiende "provides")
missing_packages() {
    local all; all=$(wanted_packages)
    [ -n "$all" ] || return 0
    # shellcheck disable=SC2086
    pacman -T $all 2>/dev/null || true
}

# Enlaces: "origen-en-repo|destino"
link_specs() {
    local d f s
    for d in hypr kitty waybar swaync wlogout nvim gtk-3.0 qt5ct qt6ct Kvantum fontconfig \
             mpv cava lsd uwsm environment.d easyeffects pipewire ulauncher; do
        echo "config/$d|$CFG/$d"
    done
    for f in config.rasi theme.rasi mi_cristal.rasi; do echo "config/rofi/$f|$CFG/rofi/$f"; done
    echo "config/btop/btop.conf|$CFG/btop/btop.conf"
    echo "config/starship.toml|$CFG/starship.toml"
    echo "config/fastfetch/config.jsonc|$CFG/fastfetch/config.jsonc"
    for s in "$REPO"/config/systemd/user/*.service "$REPO"/config/systemd/user/*.timer; do
        [ -e "$s" ] && echo "config/systemd/user/$(basename "$s")|$CFG/systemd/user/$(basename "$s")"
    done
    for d in output input autoload rnnoise; do
        echo "local/share/easyeffects/$d|$HOME/.local/share/easyeffects/$d"
    done
    for s in "$REPO"/local/bin/*; do echo "local/bin/$(basename "$s")|$HOME/.local/bin/$(basename "$s")"; done
    for f in .zshrc .bashrc .p10k.zsh .gitconfig; do echo "$f|$HOME/$f"; done
}

# Archivos que las apps reescriben (rompen enlaces): se copian, no se enlazan
copy_specs() { echo "config/mimeapps.list|$CFG/mimeapps.list"; }

expand_home() { local p=$1; echo "${p/#\~/$HOME}"; }

# repos.txt → "destino|url|post" del perfil
repo_specs() {
    local prof dest url post
    while IFS='|' read -r prof dest url post; do
        prof=$(xargs <<<"$prof"); dest=$(xargs <<<"$dest"); url=$(xargs <<<"$url"); post=$(xargs <<<"$post")
        [ "$prof" = common ] || [ "$prof" = "$PROFILE" ] || continue
        echo "$(expand_home "$dest")|$url|$post"
    done < <(list_lines "$REPO/repos.txt")
}

# services → "scope unidad"
service_specs() {
    { list_lines "$REPO/services/common.txt"; list_lines "$REPO/services/$PROFILE.txt"; } \
        | awk 'NF>=2 {print $1, $2}'
}

unit_exists() { # unit_exists <system|user> <unidad>
    if [ "$1" = user ]; then systemctl --user cat "$2" >/dev/null 2>&1
    else systemctl cat "$2" >/dev/null 2>&1; fi
}
unit_enabled() {
    local st
    if [ "$1" = user ]; then st=$(systemctl --user is-enabled "$2" 2>/dev/null || true)
    else st=$(systemctl is-enabled "$2" 2>/dev/null || true); fi
    [[ $st == enabled || $st == static || $st == alias || $st == indirect || $st == enabled-runtime ]]
}

has_pacman_repo() { grep -q "^\[$1\]" /etc/pacman.conf; }

# ═════════════════════════════════════════════════════════════════
#  VERIFICADOR
# ═════════════════════════════════════════════════════════════════
PROBLEMS=0
problem() { bad "$*"; PROBLEMS=$((PROBLEMS + 1)); }

check_all() {
    PROBLEMS=0
    title "Verificación — perfil: $PROFILE  ($(cat /sys/class/dmi/id/product_version 2>/dev/null || echo '?'), CPU $(cpu_vendor), GPU: $(gpu_vendors | tr '\n' ' '))"

    title "Repositorios de pacman"
    local r
    for r in multilib chaotic-aur blackarch; do
        if has_pacman_repo "$r"; then ok "[$r]"; else problem "[$r] no está en /etc/pacman.conf  → ./install.sh pacman"; fi
    done
    if [ -n "$(aur_helper)" ]; then ok "ayudante AUR: $(aur_helper)"; else problem "sin paru/yay  → ./install.sh aur"; fi

    title "Paquetes (common + $PROFILE + hardware)"
    local missing n
    missing=$(missing_packages)
    n=$(wanted_packages | wc -l)
    if [ -z "$missing" ]; then ok "los $n paquetes están instalados"
    else
        problem "faltan $(wc -l <<<"$missing") de $n  → ./install.sh packages"
        fold -s -w 100 <<<"$(tr '\n' ' ' <<<"$missing")" | sed 's/^/      /'
    fi
    # Conflictos que rompen la gestión de energía en la laptop
    if [ "$PROFILE" = laptop ]; then
        for r in power-profiles-daemon auto-cpufreq; do
            pacman -Q "$r" >/dev/null 2>&1 && problem "$r instalado: choca con TLP  → sudo pacman -Rns $r"
        done
    fi

    title "Repos git externos"
    local dest url post
    while IFS='|' read -r dest url post; do
        if [ -d "$dest/.git" ]; then ok "${dest/#$HOME/\~}"
        else problem "${dest/#$HOME/\~} no está clonado  → ./install.sh git"; fi
    done < <(repo_specs)

    title "Enlaces de dotfiles"
    local src bad_links=0 total=0
    while IFS='|' read -r src dest; do
        total=$((total + 1))
        if ! [ -L "$dest" ] || [ "$(readlink -f "$dest")" != "$(readlink -f "$REPO/$src")" ]; then
            bad_links=$((bad_links + 1)); info "falta: ${dest/#$HOME/\~}"
        fi
    done < <(link_specs)
    if [ $bad_links = 0 ]; then ok "$total enlaces correctos"; else problem "$bad_links de $total enlaces faltan  → ./install.sh links"; fi
    while IFS='|' read -r src dest; do
        if [ -f "$dest" ] && cmp -s "$REPO/$src" "$dest"; then ok "copia al día: ${dest/#$HOME/\~}"
        else problem "copia faltante o distinta: ${dest/#$HOME/\~}  → ./install.sh links"; fi
    done < <(copy_specs)

    title "Servicios (common + $PROFILE)"
    local scope unit off=0 absent=0
    while read -r scope unit; do
        if ! unit_exists "$scope" "$unit"; then absent=$((absent + 1)); info "no existe ($scope): $unit"
        elif ! unit_enabled "$scope" "$unit"; then off=$((off + 1)); problem "sin habilitar ($scope): $unit"
        fi
    done < <(service_specs)
    [ $off = 0 ] && ok "todos los servicios existentes están habilitados"
    [ $absent = 0 ] || warn "$absent unidades no existen aún (falta su paquete o su repo): se habilitan al volver a correr"

    title "Shell y datos privados"
    if [ "$(getent passwd "$USER" | cut -d: -f7)" = /usr/bin/zsh ]; then ok "shell: zsh"; else problem "tu shell no es zsh  → ./install.sh shell"; fi
    [ -f "$PROFILE_FILE" ] && ok "perfil guardado: $(cat "$PROFILE_FILE")" || problem "falta $PROFILE_FILE  → ./install.sh links"
    [ -f "$HOME/.ssh/id_ed25519" ] || ls "$HOME"/.ssh/id_* >/dev/null 2>&1 && ok "llaves SSH" || problem "sin llaves en ~/.ssh  → restaura secretos (pack-migration.sh restore)"
    gpg --list-secret-keys 9DC98E385CD935E38DD28B8E5F378998FD3FC460 >/dev/null 2>&1 \
        && ok "llave GPG de firma de commits" || problem "falta la llave GPG de firma (commit.gpgsign=true fallará)  → restaura secretos"
    [ -f "$CFG/.secrets/phone-mac.txt" ] && ok "~/.config/.secrets/phone-mac.txt" || warn "falta ~/.config/.secrets/phone-mac.txt (alias notison)"

    if [ "$PROFILE" = laptop ]; then
        title "Laptop (lo configura laptop-setup.sh)"
        "$REPO/laptop-setup.sh" check || PROBLEMS=$((PROBLEMS + 1))
    fi

    echo
    if [ $PROBLEMS = 0 ]; then printf '%s✓ Todo en orden.%s\n' "$C_G$C_BOLD" "$C_0"; return 0
    else printf '%s✗ %d punto(s) pendiente(s).%s\n' "$C_R$C_BOLD" "$PROBLEMS" "$C_0"; return 1; fi
}

# ═════════════════════════════════════════════════════════════════
#  PASOS
# ═════════════════════════════════════════════════════════════════

step_pacman() {
    title "Repositorios de pacman"
    if ! has_pacman_repo multilib; then
        info "habilitando [multilib] (steam, wine y lib32-*)"
        run sudo sed -i '/^#\[multilib\]/{s/^#//;n;s/^#//}' /etc/pacman.conf
    else ok "[multilib]"; fi

    if ! has_pacman_repo chaotic-aur; then
        info "chaotic-aur: paquetes AUR ya compilados (brave, paru, hyprland-git...)"
        run sudo pacman-key --recv-key 3056513887B78AEB --keyserver keyserver.ubuntu.com
        run sudo pacman-key --lsign-key 3056513887B78AEB
        run sudo pacman -U --noconfirm --needed \
            'https://cdn-mirror.chaotic.cx/chaotic-aur/chaotic-keyring.pkg.tar.zst' \
            'https://cdn-mirror.chaotic.cx/chaotic-aur/chaotic-mirrorlist.pkg.tar.zst'
        [ "$DRY" = 1 ] || printf '\n[chaotic-aur]\nInclude = /etc/pacman.d/chaotic-mirrorlist\n' | sudo tee -a /etc/pacman.conf >/dev/null
    else ok "[chaotic-aur]"; fi

    if ! has_pacman_repo blackarch; then
        info "blackarch: herramientas de pentesting (burpsuite, metasploit, responder...)"
        local tmp; tmp=$(mktemp -d)
        run curl -fsSL -o "$tmp/strap.sh" https://blackarch.org/strap.sh
        if [ "$DRY" = 0 ]; then
            info "sha1 de strap.sh: $(sha1sum "$tmp/strap.sh" | cut -d' ' -f1)"
            info "compáralo con el que publica https://blackarch.org/downloads.html#install-repo"
            if confirm "¿ejecutar strap.sh de BlackArch con sudo?"; then sudo bash "$tmp/strap.sh"
            else warn "BlackArch omitido: sus paquetes fallarán en el paso packages"; fi
        fi
        rm -rf "$tmp"
    else ok "[blackarch]"; fi

    # Opciones que usas en el desktop
    grep -q '^Color' /etc/pacman.conf || run sudo sed -i 's/^#Color/Color/' /etc/pacman.conf
    grep -q '^ParallelDownloads' /etc/pacman.conf || run sudo sed -i 's/^#ParallelDownloads.*/ParallelDownloads = 10/' /etc/pacman.conf
    grep -q '^ILoveCandy' /etc/pacman.conf || run sudo sed -i '/^Color/a ILoveCandy' /etc/pacman.conf
    run sudo pacman -Sy
}

step_aur() {
    title "Ayudante de AUR"
    if [ -n "$(aur_helper)" ]; then ok "$(aur_helper)"; return; fi
    if has_pacman_repo chaotic-aur; then
        run sudo pacman -S --needed --noconfirm paru
    else
        info "compilando paru-bin desde AUR"
        run sudo pacman -S --needed --noconfirm base-devel git
        local tmp; tmp=$(mktemp -d)
        run git clone https://aur.archlinux.org/paru-bin.git "$tmp/paru-bin"
        [ "$DRY" = 1 ] || (cd "$tmp/paru-bin" && makepkg -si --noconfirm)
        rm -rf "$tmp"
    fi
}

step_packages() {
    title "Paquetes"
    local missing; missing=$(missing_packages)
    if [ -z "$missing" ]; then ok "nada que instalar"; return; fi

    # Los que están en algún repo de pacman → pacman; el resto → AUR
    local sync repo_pkgs aur_pkgs
    sync=$(pacman -Slq | sort -u)
    repo_pkgs=$(comm -12 <(sort -u <<<"$missing") <(echo "$sync"))
    aur_pkgs=$(comm -23 <(sort -u <<<"$missing") <(echo "$sync"))
    info "$(wc -w <<<"$repo_pkgs") de repos, $(wc -w <<<"$aur_pkgs") de AUR"

    if [ -n "$repo_pkgs" ]; then
        # shellcheck disable=SC2086
        if ! run sudo pacman -S --needed --noconfirm $repo_pkgs; then
            warn "la instalación en bloque falló; reintentando uno por uno"
            local p failed=()
            for p in $repo_pkgs; do run sudo pacman -S --needed --noconfirm "$p" >/dev/null 2>&1 || failed+=("$p"); done
            [ ${#failed[@]} = 0 ] || bad "no se pudieron instalar: ${failed[*]}"
        fi
    fi
    if [ -n "$aur_pkgs" ]; then
        local h; h=$(aur_helper)
        [ -n "$h" ] || { bad "no hay paru/yay para: $aur_pkgs"; return; }
        local p failed=()
        for p in $aur_pkgs; do
            run "$h" -S --needed --noconfirm --skipreview "$p" || failed+=("$p")
        done
        [ ${#failed[@]} = 0 ] || bad "AUR falló en: ${failed[*]}  (revisa a mano con: $h -S <paquete>)"
    fi
}

step_git() {
    title "Repos git externos"
    local dest url post
    while IFS='|' read -r dest url post; do
        local short=${dest/#$HOME/\~}
        if [ -d "$dest/.git" ]; then
            if [ -n "$(git -C "$dest" status --porcelain 2>/dev/null)" ]; then
                warn "$short tiene cambios locales: no se actualiza"
            else
                run git -C "$dest" pull --ff-only -q && ok "$short actualizado" || warn "$short: pull falló"
            fi
        else
            if [ -e "$dest" ] && [ -n "$(ls -A "$dest" 2>/dev/null)" ]; then
                local bk="$BACKUP/${dest#"$HOME"/}"
                info "$short existe sin git: se mueve a ${bk/#$HOME/\~}"
                run mkdir -p "$(dirname "$bk")"; run mv "$dest" "$bk"
            fi
            run mkdir -p "$(dirname "$dest")"
            if run git clone -q "$url" "$dest"; then ok "$short clonado"
            else bad "no se pudo clonar $url (¿llave SSH restaurada? ¿red?)"; continue; fi
        fi
        if [ -n "$post" ] && [ -d "$dest" ]; then
            info "$short: $post"
            [ "$DRY" = 1 ] || (cd "$dest" && bash -c "$post") || warn "$short: '$post' falló"
        fi
    done < <(repo_specs)
}

link() { # link <origen en el repo> <destino>
    local src="$REPO/$1" dest="$2"
    [ -e "$src" ] || { bad "no existe en el repo: $1"; return; }
    if [ -L "$dest" ] && [ "$(readlink -f "$dest")" = "$(readlink -f "$src")" ]; then return; fi
    if [ -e "$dest" ] || [ -L "$dest" ]; then
        local rel="${dest#"$HOME"/}"
        info "respaldo: ~/$rel"
        run mkdir -p "$BACKUP/$(dirname "$rel")"; run mv "$dest" "$BACKUP/$rel"
    fi
    ok "~/${dest#"$HOME"/}  ⇒  $1"
    run mkdir -p "$(dirname "$dest")"; run ln -s "$src" "$dest"
    # Datos locales que no van a git (.gitignore) pero la app necesita: se traen del respaldo
    local keep rel="${dest#"$HOME"/}"
    for keep in "${PRESERVE[@]}"; do
        [[ $keep == "$1"/* ]] || continue
        local sub=${keep#"$1"/}
        if [ -e "$BACKUP/$rel/$sub" ] && [ ! -e "$REPO/$keep" ]; then
            run cp -a "$BACKUP/$rel/$sub" "$REPO/$keep" && info "conservado (fuera de git): $keep"
        fi
    done
}
# Rutas dentro de carpetas enlazadas que guardan datos locales/privados (están en .gitignore)
PRESERVE=(config/ulauncher/ext_preferences)

place_copy() { # place_copy <origen en el repo> <destino>
    local src="$REPO/$1" dest="$2"
    [ -f "$dest" ] && cmp -s "$src" "$dest" && return
    if [ -e "$dest" ] || [ -L "$dest" ]; then
        local rel="${dest#"$HOME"/}"
        info "respaldo: ~/$rel"; run mkdir -p "$BACKUP/$(dirname "$rel")"; run mv "$dest" "$BACKUP/$rel"
    fi
    ok "~/${dest#"$HOME"/}  ← copia de $1"
    run mkdir -p "$(dirname "$dest")"; run cp "$src" "$dest"
}

step_links() {
    title "Enlaces de dotfiles"
    if [ "$DRY" = 0 ]; then mkdir -p "$(dirname "$PROFILE_FILE")"; echo "$PROFILE" > "$PROFILE_FILE"; fi
    ok "perfil: $PROFILE  (${PROFILE_FILE/#$HOME/\~})"
    local src dest
    while IFS='|' read -r src dest; do link "$src" "$dest"; done < <(link_specs)
    while IFS='|' read -r src dest; do place_copy "$src" "$dest"; done < <(copy_specs)
    [ "$DRY" = 1 ] || systemctl --user daemon-reload 2>/dev/null || true
    [ -d "$BACKUP" ] && info "lo reemplazado quedó en ${BACKUP/#$HOME/\~}"
    true
}

step_services() {
    title "Servicios"
    local scope unit todo=0
    while read -r scope unit; do
        if ! unit_exists "$scope" "$unit"; then warn "no existe, se salta ($scope): $unit"; continue; fi
        unit_enabled "$scope" "$unit" && continue
        todo=1
        if [ "$scope" = user ]; then run systemctl --user enable --now "$unit" && ok "user: $unit"
        else run sudo systemctl enable --now "$unit" && ok "system: $unit"; fi
    done < <(service_specs)
    [ $todo = 1 ] || ok "nada que habilitar"
    # Grupos que usan los servicios/herramientas
    local g
    for g in docker libvirt video input uucp; do
        getent group "$g" >/dev/null || continue
        id -nG "$USER" | tr ' ' '\n' | grep -qx "$g" || { run sudo usermod -aG "$g" "$USER" && ok "agregado al grupo $g (efecto al volver a entrar)"; }
    done
}

step_shell() {
    title "Shell"
    if [ "$(getent passwd "$USER" | cut -d: -f7)" = /usr/bin/zsh ]; then ok "ya es zsh"; return; fi
    command -v zsh >/dev/null || { bad "zsh no está instalado"; return; }
    run chsh -s /usr/bin/zsh && ok "zsh será tu shell al volver a entrar"
}

# ═════════════════════════════════════════════════════════════════
if [ ${#STEPS[@]} = 1 ] && [ "${STEPS[0]}" = check ]; then
    check_all; exit $?
fi

if [ ${#STEPS[@]} = 0 ]; then
    check_all && { echo "Nada que hacer."; exit 0; } || true
    echo
    confirm "¿instalar/arreglar lo pendiente para el perfil '$PROFILE'?" || [ "$DRY" = 1 ] || exit 1
    STEPS=("${ALL_STEPS[@]}")
    FINAL_CHECK=1
fi

# Siempre en el orden canónico (p. ej. git antes que links: gradfetch pisa
# ~/.config/fastfetch/config.jsonc y luego links pone el de ArchDots)
for s in "${ALL_STEPS[@]}"; do
    [[ " ${STEPS[*]} " == *" $s "* ]] && "step_$s"
done

if [ "${FINAL_CHECK:-0}" = 1 ] && [ "$DRY" = 0 ]; then
    check_all || true
    [ "$PROFILE" = laptop ] && echo && info "siguiente: sudo ./laptop-setup.sh  (energía, batería, huella, hibernación)"
fi
