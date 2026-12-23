-- =================================================================
--  PERFIL: LAPTOP  (ThinkPad, gráfica integrada Intel/AMD)
--  Lo carga hyprland.lua cuando ~/.config/archdots/profile dice "laptop"
--  (o cuando hay batería y no hay archivo de perfil).
-- =================================================================

-- Pantalla interna: resolución nativa, escala automática (en paneles 1080p
-- de 14" suele salir 1; si se ve chico, cambia scale a 1.25).
hl.monitor({
    output   = "eDP-1",
    mode     = "preferred",
    position = "0x0",
    scale    = "auto",
})

-- Cualquier monitor externo (casa, escuela, proyector): a la derecha, nativo.
hl.monitor({
    output   = "",
    mode     = "preferred",
    position = "auto",
    scale    = "auto",
})

-- Sin variables de NVIDIA: Mesa (iris / radeonsi) se detecta solo.

hl.config({
    input = {
        touchpad = {
            natural_scroll       = true,
            tap_to_click         = true,
            disable_while_typing = true,
            clickfinger_behavior = true,   -- 2 dedos = clic derecho, 3 = medio
            scroll_factor        = 0.6,
        },
    },
})

-- Gestos: 3 dedos horizontal = cambiar de workspace
hl.gesture({ fingers = 3, direction = "horizontal", action = "workspace" })

-- Teclas de brillo de la pantalla interna (las de volumen ya están en el común)
hl.bind("XF86MonBrightnessUp",   hl.dsp.exec_cmd("brightnessctl -e4 -n2 set 5%+"), { repeating = true, locked = true })
hl.bind("XF86MonBrightnessDown", hl.dsp.exec_cmd("brightnessctl -e4 -n2 set 5%-"), { repeating = true, locked = true })

-- ── Modo batería ─────────────────────────────────────────────────
-- Cada 20 s revisa si está conectado a la corriente. En batería apaga blur,
-- sombras y VRR (lo que más gasta en una iGPU); al conectar los regresa.
local function on_ac()
    for _, name in ipairs({ "AC", "ADP0", "ADP1", "AC0" }) do
        local f = io.open("/sys/class/power_supply/" .. name .. "/online", "r")
        if f then
            local v = f:read("l"); f:close()
            return v == "1"
        end
    end
    return true -- sin adaptador detectable: actuar como si estuviera conectado
end

local last_ac = nil
local function apply_power_mode()
    local ac = on_ac()
    if ac == last_ac then return end
    last_ac = ac
    hl.config({
        decoration = {
            blur   = { enabled = ac },
            shadow = { enabled = ac },
        },
        misc = { vrr = ac and 2 or 0 },
    })
end

-- El timer se crea al arrancar la sesión (en --verify-config no hay ciclo de
-- eventos y hl.timer ahí truena; probado en Hyprland 0.57.2 anidado).
hl.on("hyprland.start", function()
    apply_power_mode()
    hl.timer(apply_power_mode, { timeout = 20000, type = "repeat" })
end)
