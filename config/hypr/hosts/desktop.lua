-- =================================================================
--  PERFIL: DESKTOP  (RTX 2080 + GS25F2A 1920x1080@240)
--  Lo carga hyprland.lua cuando ~/.config/archdots/profile dice "desktop"
--  (o cuando no hay batería). Todo lo que sea de ESTE hardware va aquí.
-- =================================================================

hl.monitor({
    output   = "DP-3",
    mode     = "1920x1080@240",
    position = "0x0",
    scale    = 1,
})

-- ── NVIDIA ───────────────────────────────────────────────────────

hl.env("LIBVA_DRIVER_NAME", "nvidia")
hl.env("__GLX_VENDOR_LIBRARY_NAME", "nvidia")
hl.env("NVD_BACKEND", "direct")

hl.config({
    cursor = {
        -- Los cursores por hardware se probaron en el driver open 610 y dan
        -- corrupcion (el cursor se ve como puntos sueltos y desaparece), asi
        -- que se queda en software. Cuesta un repaint completo por movimiento
        -- del raton, pero es la unica ruta que se ve bien aqui.
        no_hardware_cursors = true,
    },
})

hl.config({
    render = {
        -- Planificacion de frames que evita frames perdidos; pensada justo
        -- para refrescos altos, donde el margen por frame es de 3.85 ms.
        new_render_scheduling = true,
        -- No cambiar el monitor a HDR al poner video en fullscreen: el GS25F2A
        -- sobresatura y el driver NVIDIA da "Flip event timeout" y saca de fullscreen.
        cm_auto_hdr = 0,
    },
})

hl.config({
    opengl = {
        -- Workaround para drivers NVIDIA antiguos. En el open 610 solo anade
        -- sincronizacion extra y stutter.
        nvidia_anti_flicker = false,
    },
})
