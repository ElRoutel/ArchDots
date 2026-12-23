#!/usr/bin/env bash
# laptop-setup.sh — Fase 3: adaptaciones de sistema para la ThinkPad.
#
#   ./laptop-setup.sh check           solo revisa (sin root, no cambia nada)
#   sudo ./laptop-setup.sh            aplica todo; pregunta antes de lo delicado
#   sudo ./laptop-setup.sh --dry      muestra lo que haría
#   sudo ./laptop-setup.sh --yes      no pregunta
#   sudo ./laptop-setup.sh tlp hibernate   solo esas partes
#
# Partes: etc tlp lid hibernate cpu fingerprint snapper firewall hostname firmware
#
#   etc          sysctl (BBR, endurecimiento), MAC aleatoria en Wi-Fi, zram  (de ./etc)
#   tlp          TLP: umbrales de carga 75–80 %, ahorro en batería; quita power-profiles-daemon
#   lid          tapa: suspender; en batería suspend-then-hibernate; con dock no hace nada
#   hibernate    swapfile >= RAM, resume= en el bootloader y hook en mkinitcpio
#   cpu          thermald (Intel); throttled en modelos con throttling conocido
#   fingerprint  lector de huella para sudo (si el modelo lo trae)
#   snapper      snapshots automáticos antes de cada pacman (si / es btrfs)
#   firewall     ufw: bloquea entradas; deja KDE Connect y LocalSend
#   hostname     cambia "archlinux" por "thinkpad" (para distinguirla en Tailscale)
#   firmware     revisa BIOS/firmware de Lenovo en LVFS (solo avisa)
#
# Los umbrales se cambian con --charge INICIO-FIN (p. ej. --charge 40-60 si casi
# siempre está conectada). Para cargar al 100 % antes de un viaje: sudo tlp fullcharge
set -euo pipefail

REPO="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
# shellcheck source=lib/common.sh
source "$REPO/lib/common.sh"

ALL_PARTS=(etc tlp lid hibernate cpu fingerprint snapper firewall hostname firmware)
PARTS=()
MODE=apply
CHARGE_START=75
CHARGE_STOP=80

while [ $# -gt 0 ]; do
    case $1 in
        check) MODE=check ;;
        --dry) DRY=1 ;;
        --yes|-y) YES=1 ;;
        --charge) IFS=- read -r CHARGE_START CHARGE_STOP <<<"${2:-}"; shift ;;
        -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
        etc|tlp|lid|hibernate|cpu|fingerprint|snapper|firewall|hostname|firmware) PARTS+=("$1") ;;
        *) die "opción desconocida: $1 (usa --help)" ;;
    esac
    shift
done
[ ${#PARTS[@]} -gt 0 ] || PARTS=("${ALL_PARTS[@]}")
[[ $CHARGE_START =~ ^[0-9]+$ && $CHARGE_STOP =~ ^[0-9]+$ && $CHARGE_START -lt $CHARGE_STOP && $CHARGE_STOP -le 100 ]] \
    || die "--charge inválido: usa INICIO-FIN, p. ej. 75-80"

if [ "$MODE" = apply ]; then
    [ "$(id -u)" = 0 ] || die "para aplicar usa: sudo $0   (o '$0 check' para solo revisar)"
    USER_NAME=${SUDO_USER:-}
    [ -n "$USER_NAME" ] && [ "$USER_NAME" != root ] || die "córrelo con sudo desde tu usuario, no como root directo"
else
    USER_NAME=$USER
fi

PENDING=0
pending() { bad "$*"; PENDING=$((PENDING + 1)); }

has_pkg() { pacman -Q "$1" >/dev/null 2>&1; }
ensure_pkgs() { # instala los que falten
    local p need=()
    for p in "$@"; do has_pkg "$p" || need+=("$p"); done
    [ ${#need[@]} = 0 ] || run pacman -S --needed --noconfirm "${need[@]}"
}
# put_file <destino> <<contenido  — escribe solo si cambia, respalda el anterior
put_file() {
    local dest=$1 tmp; tmp=$(mktemp); cat > "$tmp"
    if [ -f "$dest" ] && cmp -s "$tmp" "$dest"; then rm -f "$tmp"; return 1; fi
    [ -f "$dest" ] && run cp -a "$dest" "$dest.bak-$(date +%Y%m%d-%H%M%S)"
    run mkdir -p "$(dirname "$dest")"
    if [ "$DRY" = 1 ]; then info "[dry] escribiría $dest"; rm -f "$tmp"; else install -m 644 "$tmp" "$dest"; rm -f "$tmp"; fi
    ok "escrito: $dest"
}
enable_unit() { systemctl is-enabled "$1" >/dev/null 2>&1 || run systemctl enable --now "$1"; }

BAT=$(ls -d /sys/class/power_supply/BAT* 2>/dev/null | head -n1 || true)
ROOT_FS=$(findmnt -no FSTYPE /)
RAM_KB=$(awk '/^MemTotal/{print $2}' /proc/meminfo)

# ── etc ──────────────────────────────────────────────────────────
part_etc() {
    title "Ajustes de sistema portables (./etc)"
    local f dest changed=0
    while IFS= read -r f; do
        dest="/${f#"$REPO"/}"
        if [ -f "$dest" ] && cmp -s "$f" "$dest"; then ok "$dest"; continue; fi
        if [ "$MODE" = check ]; then pending "$dest distinto o ausente"; continue; fi
        put_file "$dest" < "$f" && changed=1
    done < <(find "$REPO/etc" -type f | sort)
    if [ "$MODE" = apply ] && [ $changed = 1 ]; then
        run sysctl --system >/dev/null
        systemctl is-active NetworkManager >/dev/null 2>&1 && run systemctl reload NetworkManager
        info "zram se aplica al reiniciar"
    fi
}

# ── TLP ──────────────────────────────────────────────────────────
TLP_CONF=/etc/tlp.d/01-archdots.conf
tlp_conf() { cat <<EOF
# Generado por ArchDots/laptop-setup.sh — edita y corre: sudo tlp start
TLP_DEFAULT_MODE=AC
TLP_PERSISTENT_DEFAULT=0

# Umbrales de carga (ThinkPad): cuida la batería si pasa conectada.
# Cargar al 100 % una vez: sudo tlp fullcharge
START_CHARGE_THRESH_BAT0=$CHARGE_START
STOP_CHARGE_THRESH_BAT0=$CHARGE_STOP
START_CHARGE_THRESH_BAT1=$CHARGE_START
STOP_CHARGE_THRESH_BAT1=$CHARGE_STOP

# CPU / plataforma
CPU_ENERGY_PERF_POLICY_ON_AC=balance_performance
CPU_ENERGY_PERF_POLICY_ON_BAT=power
CPU_BOOST_ON_AC=1
CPU_BOOST_ON_BAT=0
PLATFORM_PROFILE_ON_AC=balanced
PLATFORM_PROFILE_ON_BAT=low-power

# Radios y dispositivos
WIFI_PWR_ON_AC=off
WIFI_PWR_ON_BAT=on
USB_AUTOSUSPEND=1
USB_EXCLUDE_BTUSB=1
USB_EXCLUDE_PHONE=1
RUNTIME_PM_ON_AC=on
RUNTIME_PM_ON_BAT=auto
PCIE_ASPM_ON_BAT=powersupersave
SOUND_POWER_SAVE_ON_BAT=1

# tlp-rdw: al conectar cable de red se apaga el Wi-Fi
DEVICES_TO_DISABLE_ON_LAN_CONNECT="wifi"
DEVICES_TO_ENABLE_ON_LAN_DISCONNECT="wifi"
EOF
}
part_tlp() {
    title "Energía: TLP (umbrales $CHARGE_START–$CHARGE_STOP %)"
    if [ "$MODE" = check ]; then
        has_pkg tlp && ok "tlp instalado" || pending "tlp no instalado"
        systemctl is-enabled tlp >/dev/null 2>&1 && ok "tlp habilitado" || pending "tlp sin habilitar"
        [ -f "$TLP_CONF" ] && ok "$TLP_CONF" || pending "falta $TLP_CONF"
        for p in power-profiles-daemon auto-cpufreq; do has_pkg $p && pending "$p choca con TLP"; done
        [ "$(systemctl is-enabled systemd-rfkill.service 2>/dev/null)" = masked ] && ok "systemd-rfkill enmascarado (lo maneja TLP)" || pending "systemd-rfkill sin enmascarar"
        if [ -n "$BAT" ] && [ -r "$BAT/charge_control_end_threshold" ]; then
            local cur; cur=$(cat "$BAT/charge_control_end_threshold")
            [ "$cur" = "$CHARGE_STOP" ] && ok "batería: deja de cargar en $cur %" || pending "umbral actual $cur % (esperado $CHARGE_STOP)"
        fi
        return 0
    fi
    for p in power-profiles-daemon auto-cpufreq; do
        has_pkg $p && { info "quitando $p (choca con TLP)"; systemctl disable --now "${p}.service" 2>/dev/null || true; run pacman -Rns --noconfirm "$p"; }
    done
    ensure_pkgs tlp tlp-rdw
    tlp_conf | put_file "$TLP_CONF" || true
    run systemctl mask systemd-rfkill.service systemd-rfkill.socket
    enable_unit tlp.service
    enable_unit NetworkManager-dispatcher.service
    if run tlp start >/dev/null; then ok "TLP activo"; else warn "tlp start falló: revisa  sudo tlp-stat -s"; fi
}

# ── Tapa / suspensión ────────────────────────────────────────────
part_lid() {
    title "Tapa y suspensión"
    local logind=/etc/systemd/logind.conf.d/10-archdots-laptop.conf
    local sleep=/etc/systemd/sleep.conf.d/10-archdots-laptop.conf
    if [ "$MODE" = check ]; then
        [ -f "$logind" ] && ok "$logind" || pending "falta $logind"
        [ -f "$sleep" ] && ok "$sleep" || pending "falta $sleep"
        return 0
    fi
    put_file "$logind" <<'EOF' || true
# Generado por ArchDots/laptop-setup.sh
[Login]
# En batería: suspende y, si sigue cerrada HibernateDelaySec, hiberna (no pierdes la sesión)
HandleLidSwitch=suspend-then-hibernate
# Conectada a la corriente: solo suspender
HandleLidSwitchExternalPower=suspend
# Con monitor externo / dock: no hacer nada (modo escritorio con la tapa cerrada)
HandleLidSwitchDocked=ignore
# Botón de encendido: suspender en vez de apagar de golpe
HandlePowerKey=suspend
HandlePowerKeyLongPress=poweroff
EOF
    put_file "$sleep" <<'EOF' || true
# Generado por ArchDots/laptop-setup.sh
[Sleep]
# suspend-then-hibernate: tras 90 min suspendida, pasa a hibernar
HibernateDelaySec=90min
EOF
    info "logind toma los cambios al reiniciar (reiniciarlo ahora cerraría tu sesión)"
}

# ── Hibernación ──────────────────────────────────────────────────
swap_disk_kb() { awk 'NR>1 && $1 !~ /zram/ {s+=$3} END{print s+0}' /proc/swaps; }
part_hibernate() {
    title "Hibernación (swap en disco >= RAM)"
    local need_kb=$(( RAM_KB + 1024*1024 )) have_kb; have_kb=$(swap_disk_kb)
    local cmdline; cmdline=$(cat /proc/cmdline)
    if [ "$MODE" = check ]; then
        [ "$have_kb" -ge "$RAM_KB" ] && ok "swap en disco: $((have_kb/1024/1024)) GiB (RAM $((RAM_KB/1024/1024)) GiB)" \
            || pending "swap en disco $((have_kb/1024/1024)) GiB < RAM $((RAM_KB/1024/1024)) GiB: no puede hibernar"
        [[ $cmdline == *resume=* ]] && ok "resume= en la línea del kernel" || pending "falta resume= en la línea del kernel"
        grep -qE '^HOOKS=.*\b(resume|systemd)\b' /etc/mkinitcpio.conf && ok "mkinitcpio sabe reanudar" || pending "mkinitcpio sin hook resume"
        return 0
    fi

    # 1) swapfile
    local swapfile
    if [ "$have_kb" -lt "$RAM_KB" ]; then
        local gib=$(( (need_kb + 1024*1024 - 1) / (1024*1024) ))
        if [ "$ROOT_FS" = btrfs ]; then
            swapfile=/swap/swapfile
            info "creando subvolumen /swap y swapfile de ${gib} GiB (btrfs, sin CoW)"
            [ -d /swap ] || run btrfs subvolume create /swap
            run btrfs filesystem mkswapfile --size "${gib}g" --uuid clear "$swapfile"
        else
            swapfile=/swapfile
            info "creando $swapfile de ${gib} GiB"
            run dd if=/dev/zero of="$swapfile" bs=1M count=$((gib*1024)) status=progress
            run chmod 600 "$swapfile"; run mkswap "$swapfile"
        fi
        run swapon -p 10 "$swapfile"
        grep -q "^$swapfile " /etc/fstab || { [ "$DRY" = 1 ] || echo "$swapfile none swap defaults,pri=10 0 0" >> /etc/fstab; ok "fstab: $swapfile"; }
    else
        swapfile=$(awk 'NR>1 && $1 !~ /zram/ {print $1; exit}' /proc/swaps)
        ok "swap suficiente: $swapfile"
    fi

    # 2) resume=  (+ resume_offset si es archivo)
    local params="" uuid offset
    if [ -f "$swapfile" ]; then
        uuid=$(findmnt -no UUID -T "$swapfile")
        if [ "$ROOT_FS" = btrfs ]; then offset=$(btrfs inspect-internal map-swapfile -r "$swapfile")
        else offset=$(filefrag -v "$swapfile" | awk '$1=="0:" {print substr($4, 1, length($4)-2)}'); fi
        params="resume=UUID=$uuid resume_offset=$offset"
    else
        params="resume=UUID=$(blkid -s UUID -o value "$swapfile")"
    fi
    if [[ $cmdline == *resume=* ]]; then ok "resume= ya está en la línea del kernel"
    else
        info "parámetros a agregar: $params"
        local entries; entries=$(ls /boot/loader/entries/*.conf /efi/loader/entries/*.conf 2>/dev/null || true)
        if [ -n "$entries" ]; then
            if confirm "¿agregar '$params' a las entradas de systemd-boot?"; then
                # shellcheck disable=SC2086
                local e; for e in $entries; do
                    grep -q 'resume=' "$e" || { run cp -a "$e" "$e.bak"; run sed -i "/^options /s|\$| $params|" "$e"; ok "$(basename "$e")"; }
                done
            fi
        elif [ -f /etc/default/grub ]; then
            if confirm "¿agregar '$params' a GRUB_CMDLINE_LINUX_DEFAULT y regenerar grub.cfg?"; then
                run cp -a /etc/default/grub /etc/default/grub.bak
                run sed -i "s|^GRUB_CMDLINE_LINUX_DEFAULT=\"\(.*\)\"|GRUB_CMDLINE_LINUX_DEFAULT=\"\1 $params\"|" /etc/default/grub
                run grub-mkconfig -o /boot/grub/grub.cfg
            fi
        else
            warn "no reconozco el bootloader: agrega a mano '$params' a la línea del kernel"
        fi
    fi

    # 3) mkinitcpio: hook resume después de (sd-)encrypt/lvm2 y antes de filesystems
    if grep -qE '^HOOKS=.*\bsystemd\b' /etc/mkinitcpio.conf; then ok "initramfs con systemd: reanuda solo"
    elif grep -qE '^HOOKS=.*\bresume\b' /etc/mkinitcpio.conf; then ok "hook resume presente"
    else
        run cp -a /etc/mkinitcpio.conf /etc/mkinitcpio.conf.bak
        run sed -i '/^HOOKS=/s/\bfilesystems\b/resume filesystems/' /etc/mkinitcpio.conf
        run mkinitcpio -P && ok "initramfs regenerado con hook resume"
    fi
    info "prueba: guarda tu trabajo y corre  systemctl hibernate"
}

# ── CPU / térmico ────────────────────────────────────────────────
# Modelos con el bug de throttling de Lenovo (BD PROCHOT / límites de potencia bajos)
THROTTLED_MODELS='T480|T480s|T580|X1 Carbon 6th|X1 Yoga 3rd|X280|L480|L580|T470|T470s|X1 Carbon 5th|P52s|E480|E580'
part_cpu() {
    title "CPU y temperatura"
    local model; model=$(cat /sys/class/dmi/id/product_version 2>/dev/null || true)
    if [ "$(cpu_vendor)" != GenuineIntel ]; then ok "CPU AMD: amd-pstate + TLP es suficiente"; return 0; fi
    local want_throttled=0
    grep -qE "$THROTTLED_MODELS" <<<"$model" && want_throttled=1
    if [ "$MODE" = check ]; then
        if [ $want_throttled = 1 ]; then
            systemctl is-enabled throttled >/dev/null 2>&1 && ok "throttled ($model)" || pending "$model tiene throttling conocido: falta throttled"
        else
            systemctl is-enabled thermald >/dev/null 2>&1 && ok "thermald" || pending "thermald sin habilitar"
        fi
        return 0
    fi
    if [ $want_throttled = 1 ]; then
        info "$model tiene el bug de throttling de Lenovo: throttled lo corrige"
        if confirm "¿instalar throttled (en lugar de thermald)?"; then
            systemctl disable --now thermald 2>/dev/null || true
            ensure_pkgs throttled; enable_unit throttled.service; return 0
        fi
    fi
    ensure_pkgs thermald; enable_unit thermald.service; ok "thermald"
}

# ── Huella ───────────────────────────────────────────────────────
fp_reader() { # Synaptics, Goodix, Validity, FPC, Elan (los que trae ThinkPad)
    local d; for d in /sys/bus/usb/devices/*; do
        case "$(cat "$d/idVendor" 2>/dev/null)" in 06cb|27c6|138a|10a5|04f3) grep -qi -E 'finger|fp|prometheus|goodix|elan' "$d/product" 2>/dev/null && return 0 ;; esac
        case "$(cat "$d/idVendor" 2>/dev/null):$(cat "$d/idProduct" 2>/dev/null)" in 06cb:00*|27c6:*|138a:*|10a5:*) return 0 ;; esac
    done; return 1
}
part_fingerprint() {
    title "Lector de huella"
    if ! fp_reader; then ok "no se detectó lector de huella: nada que hacer"; return 0; fi
    local pam=/etc/pam.d/sudo
    if [ "$MODE" = check ]; then
        has_pkg fprintd && ok "fprintd" || pending "fprintd no instalado"
        grep -q pam_fprintd "$pam" && ok "sudo acepta huella" || pending "sudo sin huella"
        fprintd-list "$USER_NAME" 2>/dev/null | grep -q -E 'finger|dedo' && ok "huella registrada" || pending "sin huella registrada (fprintd-enroll)"
        return 0
    fi
    ensure_pkgs fprintd
    if ! grep -q pam_fprintd "$pam" && confirm "¿permitir huella en sudo? (la contraseña sigue funcionando)"; then
        run cp -a "$pam" "$pam.bak"
        run sed -i '0,/^auth/s//auth      sufficient  pam_fprintd.so\nauth/' "$pam"
        ok "sudo: huella o contraseña"
    fi
    if ! fprintd-list "$USER_NAME" 2>/dev/null | grep -q -E 'finger|dedo'; then
        if confirm "¿registrar tu huella ahora? (pon el dedo varias veces)"; then run fprintd-enroll "$USER_NAME"
        else info "más tarde: fprintd-enroll"; fi
    fi
    return 0
}

# ── Snapper ──────────────────────────────────────────────────────
part_snapper() {
    title "Snapshots (snapper)"
    if [ "$ROOT_FS" != btrfs ]; then warn "/ es $ROOT_FS, no btrfs: sin snapshots (reinstala con btrfs si los quieres)"; return 0; fi
    if [ "$MODE" = check ]; then
        has_pkg snap-pac && ok "snap-pac (snapshot antes/después de pacman)" || pending "falta snapper/snap-pac"
        [ -f /etc/snapper/configs/root ] && ok "config root" || pending "snapper sin config para /"
        return 0
    fi
    ensure_pkgs snapper snap-pac
    if [ ! -f /etc/snapper/configs/root ]; then
        # snapper quiere crear /.snapshots él mismo
        if mountpoint -q /.snapshots; then
            run umount /.snapshots; run rmdir /.snapshots
            run snapper -c root create-config /
            run btrfs subvolume delete /.snapshots; run mkdir /.snapshots; run mount -a
        else
            run snapper -c root create-config /
        fi
        run sed -i 's/^TIMELINE_LIMIT_HOURLY=.*/TIMELINE_LIMIT_HOURLY="5"/; s/^TIMELINE_LIMIT_DAILY=.*/TIMELINE_LIMIT_DAILY="7"/; s/^TIMELINE_LIMIT_MONTHLY=.*/TIMELINE_LIMIT_MONTHLY="0"/; s/^TIMELINE_LIMIT_YEARLY=.*/TIMELINE_LIMIT_YEARLY="0"/' /etc/snapper/configs/root
    fi
    enable_unit snapper-timeline.timer; enable_unit snapper-cleanup.timer
    if [ -f /etc/default/grub ] && command -v grub-mkconfig >/dev/null; then
        ensure_pkgs grub-btrfs inotify-tools; enable_unit grub-btrfsd.service
    fi
    ok "snapper listo"
}

# ── Firewall ─────────────────────────────────────────────────────
part_firewall() {
    title "Firewall (ufw)"
    if [ "$MODE" = check ]; then
        systemctl is-enabled ufw >/dev/null 2>&1 && ok "ufw habilitado (detalle: sudo ufw status)" || pending "ufw sin habilitar"
        return 0
    fi
    ensure_pkgs ufw
    run ufw default deny incoming
    run ufw default allow outgoing
    run ufw allow 1714:1764/udp comment 'KDE Connect'
    run ufw allow 1714:1764/tcp comment 'KDE Connect'
    run ufw allow 53317 comment 'LocalSend'
    run ufw --force enable
    enable_unit ufw.service
    ok "entradas bloqueadas salvo KDE Connect y LocalSend (sshd no se habilita en la laptop)"
}

# ── Hostname ─────────────────────────────────────────────────────
part_hostname() {
    title "Nombre del equipo"
    local h; h=$(cat /etc/hostname 2>/dev/null || hostname)
    if [ "$h" != archlinux ]; then ok "hostname: $h"; return 0; fi
    if [ "$MODE" = check ]; then pending "hostname 'archlinux' igual que el desktop (confunde Tailscale/SSH)"; return 0; fi
    if confirm "¿cambiar el hostname a 'thinkpad'?"; then run hostnamectl hostname thinkpad && ok "hostname: thinkpad"; fi
    return 0
}

# ── Firmware ─────────────────────────────────────────────────────
part_firmware() {
    title "Firmware / BIOS (LVFS)"
    command -v fwupdmgr >/dev/null || { warn "fwupd no instalado"; return 0; }
    [ "$MODE" = apply ] && run fwupdmgr refresh --force >/dev/null 2>&1 || true
    local out; out=$(fwupdmgr get-updates --no-unreported-check 2>&1 || true)
    if grep -qiE 'no updates|No hay actualizaciones|No updatable' <<<"$out"; then ok "firmware al día"
    else warn "hay actualizaciones o no se pudo revisar; mira: fwupdmgr get-updates  (instala con: fwupdmgr update)"; fi
}

# ═════════════════════════════════════════════════════════════════
if ! is_laptop_hw; then warn "esto no parece una laptop (sin batería): las partes de energía no aplican"; fi
for p in "${PARTS[@]}"; do "part_$p"; done

if [ "$MODE" = check ]; then
    echo
    if [ $PENDING = 0 ]; then ok "laptop configurada"; exit 0
    else warn "$PENDING pendiente(s) de laptop  → sudo ./laptop-setup.sh"; exit 1; fi
fi
echo; ok "Listo. Reinicia para aplicar logind, zram e hibernación."
