local scale = 1.5

hl.env("XCURSOR_SIZE",                    "36")
hl.env("HYPRCURSOR_THEME",                "Adwaita")
hl.env("HYPRCURSOR_SIZE",                 "24")

hl.env("QT_AUTO_SCREEN_SCALE_FACTOR",      "1")
hl.env("QT_QPA_PLATFORM",                 "wayland;xcb")
hl.env("QT_QPA_PLATFORMTHEME",            "qt6ct")
hl.env("QT_WAYLAND_DISABLE_WINDOWDECORATION", "1")

hl.env("GDK_SCALE",                       tostring(scale))
hl.env("GTK_THEME",                       "Dracula-dark")

-- the bar, hyprpaper, hypridle, mako and hyprpolkitagent are systemd user services, not started here
hl.on("hyprland.start", function()
    hl.exec_cmd("wvkbd-melinoe -L 256 -H 512 --hidden --wayland-layer top")
    hl.exec_cmd("activate-linux")
end)

hl.layer_rule({ match = { namespace = "bar" },          order      = 2     })
hl.layer_rule({ match = { namespace = "bar" },          no_anim    = true  })
hl.layer_rule({ match = { namespace = "wvkbd" },        order      = 3     })
hl.layer_rule({ match = { namespace = "wvkbd" },        above_lock = 2     })

hl.on("window.title", function(w)
    if w.title == "Extension: (Bitwarden Password Manager) - Bitwarden — LibreWolf" then
        hl.dispatch(hl.dsp.window.float({ action = "set", window = w }))
        hl.dispatch(hl.dsp.window.center({ window = w }))
    end
end)
