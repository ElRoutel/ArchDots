# Migración a la ThinkPad

El repo sirve para las dos máquinas. Lo que cambia entre ellas se elige por **perfil**
(`desktop` o `laptop`), guardado en `~/.config/archdots/profile`. Si ese archivo no existe,
se detecta solo: con batería → `laptop`.

| Qué | Común | Solo desktop | Solo laptop |
| :-- | :-- | :-- | :-- |
| Hyprland | `config/hypr/hyprland.lua` | `hosts/desktop.lua` (DP-3@240, NVIDIA, HDR off) | `hosts/laptop.lua` (eDP-1, touchpad, gestos, brillo, modo batería) |
| hypridle | — | `hypridle.conf` (sin bloqueo automático) | `hypridle-laptop.conf` (bloquea a 4 min, suspende a 15) |
| Paquetes | `packages/common.txt` | `packages/desktop.txt` | `packages/laptop.txt` |
| Servicios | `services/common.txt` | `services/desktop.txt` (servidor de casa, AirPlay, NVIDIA) | `services/laptop.txt` (TLP, docker por socket) |
| Repos externos | `repos.txt` → `common` | `repos.txt` → `desktop` | — |
| Sistema (`/etc`) | `etc/` (BBR, endurecimiento, MAC aleatoria, zram) | — | `laptop-setup.sh` |
| Microcódigo / GPU | se elige solo según el CPU y la GPU detectados | | |

## Scripts

| Script | Qué hace |
| :-- | :-- |
| `./install.sh check` | **Verificador**: repos de pacman, paquetes, repos git, enlaces, servicios, shell y llaves. No cambia nada |
| `./install.sh` | Verifica, instala **solo lo que falta**, vuelve a verificar |
| `sudo ./laptop-setup.sh` | Fase 3: TLP con umbrales 75–80 %, tapa, hibernación, thermald/throttled, huella, snapper, ufw, hostname, firmware |
| `./laptop-setup.sh check` | Revisa la Fase 3 sin cambiar nada (`install.sh check` también lo llama en la laptop) |
| `tools/pack-migration.sh` | `pack` / `restore`: secretos cifrados + assets pesados que no van en git |

Todos aceptan `--dry` (solo muestra) y `--help`.

## Antes de que llegue (en el desktop)

1. Sube el repo: `git push` (ArchDots, y también `qobuz-dj`, que tiene cambios sin subir).
2. **`~/Projects/presencia` no tiene git**: o le haces repo, o va en la copia de datos.
3. Prepara una USB con Ventoy y la ISO de Arch, y empaca lo que no va en git:
   ```bash
   ~/ArchDots/tools/pack-migration.sh pack /run/media/$USER/<USB>/migracion
   ```
   Te pide una frase para cifrar `secrets.tar.gpg` (SSH, GPG, llaveros, gh). No la pierdas.

## El día que llegue

1. **BIOS** (F1 al encender):
   - *Config → Power → Sleep State*: **Linux** (S3), si la opción existe. Si no, la laptop gasta batería suspendida.
   - Secure Boot apagado por ahora (con `sbctl` se puede volver a encender después).
2. **Instalar Arch** con `archinstall`:
   - Disco: **btrfs** con los subvolúmenes por defecto + **cifrado LUKS**.
   - Bootloader: systemd-boot. Kernels: `linux-zen` + `linux-lts`.
   - Hostname: `thinkpad`. Audio: pipewire. Red: NetworkManager.
3. Primer arranque, en la TTY:
   ```bash
   nmtui                                    # Wi-Fi
   sudo pacman -S --needed git gnupg zstd
   git clone https://github.com/ElRoutel/ArchDots.git ~/ArchDots
   ~/ArchDots/tools/pack-migration.sh restore /run/media/$USER/<USB>/migracion   # o monta la USB a mano
   git -C ~/ArchDots remote set-url origin git@github.com:ElRoutel/ArchDots.git
   cd ~/ArchDots && ./install.sh            # detecta "laptop"; acepta; BlackArch pide confirmar strap.sh
   sudo ./laptop-setup.sh
   reboot
   ```
4. Ya en Hyprland:
   ```bash
   ./install.sh check                       # todo en verde
   sudo tailscale up
   rsync -aHAX --info=progress2 <desktop>:Documents <desktop>:Projects ~/   # datos, por Tailscale
   ```

## Si algo sale mal

- **Hyprland arranca con monitor genérico y una notificación**: falló `hosts/laptop.lua`; el mensaje dice la línea.
- **No hay sonido ni micrófono**: `sof-firmware` + reiniciar (ya va en `packages/laptop.txt`).
- **No hiberna**: `./laptop-setup.sh check` → parte *Hibernación*. Con LUKS, `resume=` apunta al volumen ya abierto, así que está bien.
- **Batería que no pasa del 80 %**: es a propósito. Para un viaje: `sudo tlp fullcharge`.
- **Un kernel nuevo rompe algo**: en systemd-boot elige `linux-lts`.
- **Algo de `.zshrc` es del desktop** (`brillo`, `net-on`, `nvfan`): en la laptop no hacen nada; no estorban.
