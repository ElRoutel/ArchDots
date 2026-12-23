# lib/common.sh — funciones compartidas por install.sh, laptop-setup.sh y pack-migration.sh
# shellcheck shell=bash

if [ -t 1 ]; then
    C_R=$'\e[31m'; C_G=$'\e[32m'; C_Y=$'\e[33m'; C_B=$'\e[34m'; C_D=$'\e[2m'; C_0=$'\e[0m'; C_BOLD=$'\e[1m'
else
    C_R=; C_G=; C_Y=; C_B=; C_D=; C_0=; C_BOLD=
fi

DRY=${DRY:-0}
YES=${YES:-0}

title() { printf '\n%s━━ %s %s\n' "$C_BOLD$C_B" "$*" "$C_0"; }
ok()    { printf '  %s✓%s %s\n' "$C_G" "$C_0" "$*"; }
warn()  { printf '  %s!%s %s\n' "$C_Y" "$C_0" "$*"; }
bad()   { printf '  %s✗%s %s\n' "$C_R" "$C_0" "$*"; }
info()  { printf '  %s·%s %s\n' "$C_D" "$C_0" "$*"; }
die()   { printf '%s✗ %s%s\n' "$C_R" "$*" "$C_0" >&2; exit 1; }

# run <cmd...> — ejecuta, o solo lo muestra con --dry
run() {
    if [ "$DRY" = 1 ]; then printf '  %s[dry]%s %s\n' "$C_Y" "$C_0" "$*"; return 0; fi
    "$@"
}

# confirm "pregunta" — sí con --yes; no en --dry
confirm() {
    [ "$YES" = 1 ] && return 0
    [ "$DRY" = 1 ] && return 1
    local a; read -r -p "  ? $1 [s/N] " a </dev/tty
    [[ $a =~ ^[sSyY] ]]
}

# list_items <archivo> — una entrada por palabra, sin comentarios ni vacías
list_items() { [ -f "$1" ] && sed 's/#.*//' "$1" | tr ' \t' '\n\n' | sed '/^$/d'; }

# list_lines <archivo> — líneas sin comentarios (para formatos de varias columnas)
list_lines() { [ -f "$1" ] && sed 's/#.*//; s/[[:space:]]*$//' "$1" | sed '/^[[:space:]]*$/d'; }

is_laptop_hw() {
    local b
    for b in /sys/class/power_supply/BAT*; do [ -e "$b" ] && return 0; done
    # chassis_type: 8 portable, 9 laptop, 10 notebook, 14 sub-notebook, 31 convertible, 32 detachable
    case "$(cat /sys/class/dmi/id/chassis_type 2>/dev/null)" in 8|9|10|14|31|32) return 0 ;; esac
    return 1
}

PROFILE_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/archdots/profile"

# detect_profile — --profile > ~/.config/archdots/profile > hardware
detect_profile() {
    if [ -n "${PROFILE:-}" ]; then echo "$PROFILE"; return; fi
    if [ -f "$PROFILE_FILE" ]; then
        local p; p=$(head -n1 "$PROFILE_FILE")
        case $p in desktop|laptop) echo "$p"; return ;; esac
    fi
    if is_laptop_hw; then echo laptop; else echo desktop; fi
}

cpu_vendor() { awk -F': ' '/^vendor_id/{print $2; exit}' /proc/cpuinfo; }
is_thinkpad() { grep -qi thinkpad /sys/class/dmi/id/product_version 2>/dev/null; }

# gpu_vendors — imprime intel / amd / nvidia (una por línea). Lee sysfs, así
# funciona en una instalación recién hecha sin pciutils.
gpu_vendors() {
    local d cls ven
    for d in /sys/bus/pci/devices/*; do
        cls=$(cat "$d/class" 2>/dev/null); ven=$(cat "$d/vendor" 2>/dev/null)
        [[ $cls == 0x03* ]] || continue
        case $ven in 0x8086) echo intel ;; 0x1002) echo amd ;; 0x10de) echo nvidia ;; esac
    done | sort -u
}

aur_helper() { command -v paru >/dev/null && { echo paru; return; }; command -v yay >/dev/null && echo yay; }
