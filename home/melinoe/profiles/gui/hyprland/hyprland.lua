hl.monitor({
    output                = "eDP-1",
    mode                  = "highrr",
    position              = "auto",
    scale                 = 1.5,
    bitdepth              = 10,
    vrr                   = 0,
    cm                    = "hdredid",
    sdrbrightness         = 1,
    sdrsaturation         = 1,
    supports_wide_color   = true,
    supports_hdr          = true,
    sdr_min_luminance     = 0,
    sdr_max_luminance     = 300,
    min_luminance         = 0,
    max_luminance         = 570,
    max_avg_luminance     = 375,
})
hl.monitor({ output = "", mode = "1920x1080@60", position = "auto", scale = 1 })

require("hyprland-de-setup")
require("hyprland-binds")

hl.window_rule({
    match   = { class = "^(Librewolf)$" },
    opacity = "1 override 0.9 override 1.0 override",
})
hl.window_rule({
    match = { class = "^(Librewolf)$", title = "^$" },
    float = true,
})
hl.window_rule({
    match = { title = "^(Open File)$" },
    float = true,
})
hl.window_rule({
    match = { class = "^(xdg-desktop-portal-gtk)$" },
    float = true,
})
hl.window_rule({
    match = { class = "^(net-sourceforge-jnlp-runtime-Boot)$" },
    float = true,
})
hl.window_rule({
    match            = { class = ".*" },
    suppress_event  = "maximize fullscreen fullscreenoutput",
})

hl.window_rule({
    match      = { class = "^$", title = "^$", xwayland = true,
                   float = true, fullscreen = false, pin = false },
    no_focus   = true,
})
hl.window_rule({
    match       = { fullscreen = 1 },
    border_size = 0,
    rounding    = 0,
})

hl.workspace_rule({ workspace = "f[1]", gaps_in = 0, gaps_out = 0 })

hl.config({
    general = {
        gaps_in         = 5,
        gaps_out        = { top = "10", right = "10", bottom = "5", left = "10"},
        border_size     = 2,
        col = {
            active_border   = { colors = {"rgba(33ccffee)", "rgba(00ff99ee)"}, angle = 45 },
            inactive_border = "rgba(595959aa)",
        },
        resize_on_border = false,
        allow_tearing    = true,
        layout           = "dwindle",
    },

    decoration = {
        rounding         = 10,
        active_opacity   = 1.0,
        inactive_opacity = 1.0,
        shadow = {
            enabled      = false,
            range        = 4,
            render_power = 3,
            color        = "rgba(1a1a1aee)",
        },
        blur = {
            enabled = false,
        },
    },

    dwindle = {
        preserve_split = true,
    },

    master = {
        new_status = "master",
    },

    xwayland = {
        force_zero_scaling = true,
    },

    render = {
        direct_scanout = 0,
        cm_auto_hdr    = 0,
        blend_space    = "lms",
    },

    misc = {
        force_default_wallpaper    = 2,
        disable_hyprland_logo      = true,
        session_lock_xray          = true,
        allow_session_lock_restore = true,
    },
})

hl.animation = {
    leaf = "global",
    enabled = true,
    bezier  = "myBezier, 0.05, 0.9, 0.1, 1.05",
    speed = "5"
}

do local path = (os.getenv("XDG_CONFIG_HOME") or os.getenv("HOME") .. "/.config") .. "/hypr/hyprmoncfg-monitors.lua"; local file = io.open(path, "r"); if file then file:close(); dofile(path) end end
