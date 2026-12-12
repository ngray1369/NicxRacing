--!nonstrict
-- Visual identity for the street race overlay: a Leonida-night palette (deep
-- violet-black, hot pink, purple, sunset orange, neon accents), fonts, and the
-- drawing pieces VISE's overlay lacks (gradients, glows, circles, rings,
-- filled triangles, key chips). Render-thread safe: no native calls.
--
-- vise.ui gives filled rects (with corner rounding), lines and text. A
-- gradient is drawn as thin unrounded strips on whole pixels, so neighbours
-- meet without seams; a circle is a rect rounded by half its size.

local Theme = {}

Theme.W, Theme.H = 1920, 1080 -- design space (scaled to the real screen: Theme.set_canvas)

type RGB = { number }

-- ---------------------------------------------------------------------------
-- Palette
-- ---------------------------------------------------------------------------

Theme.ink = { 0.030, 0.022, 0.055 } -- panel base
Theme.ink2 = { 0.060, 0.042, 0.095 } -- raised base
Theme.fg = { 0.975, 0.955, 1.000 }
Theme.dim = { 0.700, 0.660, 0.800 }
Theme.faint = { 0.470, 0.430, 0.570 }
Theme.pink = { 1.000, 0.235, 0.620 }
Theme.hot = { 1.000, 0.330, 0.720 } -- lighter pink for text on dark
Theme.purple = { 0.560, 0.280, 1.000 }
Theme.violet = { 0.380, 0.160, 0.700 }
Theme.orange = { 1.000, 0.520, 0.250 }
Theme.gold = { 1.000, 0.790, 0.320 }
Theme.cyan = { 0.300, 0.900, 1.000 }
Theme.good = { 0.360, 1.000, 0.640 }
Theme.bad = { 1.000, 0.330, 0.420 }
Theme.warn = { 1.000, 0.700, 0.260 }
Theme.white = { 1.0, 1.0, 1.0 }
Theme.black = { 0.0, 0.0, 0.0 }

-- Accent pairs (gradient start, end) per context.
Theme.accents = {
    main = { Theme.pink, Theme.purple }, -- street racing: neon pink into violet
    create = { Theme.orange, Theme.pink }, -- creator: Vice City sunset
    race = { Theme.pink, Theme.orange }, -- live race: hot pink into sunset
    finish = { Theme.gold, Theme.pink }, -- results
}

function Theme.accent(name: string?): (RGB, RGB)
    local pair = Theme.accents[name or "main"] or Theme.accents.main
    return pair[1], pair[2]
end

function Theme.mix(a: RGB, b: RGB, t: number): RGB
    return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t }
end

-- ---------------------------------------------------------------------------
-- Easing
-- ---------------------------------------------------------------------------

function Theme.ease_out(t: number): number
    t = math.clamp(t, 0, 1)
    local u = 1 - t
    return 1 - u * u * u
end

function Theme.ease_in_out(t: number): number
    t = math.clamp(t, 0, 1)
    return t * t * (3 - 2 * t)
end

-- Moves `v` toward `target` with a rate per second (frame-rate independent).
function Theme.approach(v: number, target: number, rate: number, dt: number): number
    return v + (target - v) * (1 - math.exp(-rate * dt))
end

-- ---------------------------------------------------------------------------
-- Fonts: Inter (SIL Open Font License, lib/racing/fonts/Inter-LICENSE.txt).
-- vise.ui.load_font takes a path relative to bin/scripts and a pixel size and
-- returns the font id (tested on VISE 0.3.2); absolute paths load nothing.
-- ---------------------------------------------------------------------------

local BOLD, REGULAR = "lib/racing/fonts/Inter-Bold.otf", "lib/racing/fonts/Inter-Regular.otf"
-- Optional: a condensed face for text in the game's own HUD style (tall,
-- narrow capitals, like its race banners). Oswald (SIL Open Font License)
-- fits: put the static Oswald-Bold.ttf from fonts.google.com/specimen/Oswald
-- in lib/racing/fonts/. Without it, "hud" text uses Inter Bold.
local CONDENSED = "lib/racing/fonts/Oswald-Bold.ttf"
local FONT_SPECS = {
    { key = "hud", path = CONDENSED, size = 96, optional = BOLD, optional_size = 80 }, -- big condensed text (countdown)
    { key = "hud_small", path = CONDENSED, size = 30, optional = BOLD, optional_size = 24 }, -- its labels
    { key = "hero", path = BOLD, size = 92 },
    { key = "display", path = BOLD, size = 64 },
    { key = "title", path = BOLD, size = 28 },
    { key = "bold", path = BOLD, size = 19 },
    { key = "body", path = REGULAR, size = 19 },
    { key = "small", path = REGULAR, size = 15 },
    { key = "tiny", path = BOLD, size = 13 },
}

-- Nominal height of a text kind in design units (for vertical centring).
-- (an optional face that falls back takes its stand-in size: Theme.init)
local SIZES = { hud = 96, hud_small = 30, hero = 92, display = 64, title = 28, bold = 19, body = 19, small = 15, tiny = 13 }
local fonts: { [string]: number } = {}
local fonts_state = "off" -- "off" | "on" | "failed"
local fonts_enabled = true
local fonts_scale = 0.0 -- the scale the loaded fonts were made for
local log: (string) -> () = function(_m: string) end

-- ---------------------------------------------------------------------------
-- Canvas: the overlay draws in the screen's real pixels (2560 x 1440 on this
-- PC: LarpCity's output size), while every layout here is written for a
-- 1920 x 1080 design space. S converts design units to real pixels; fonts are
-- loaded at their design size times S so text stays sharp.
-- ---------------------------------------------------------------------------

local S = 1.0

-- Sets the real overlay size (a 16:9 screen; height decides the scale).
function Theme.set_canvas(w: number, h: number)
    Theme.canvas_w, Theme.canvas_h = w, h -- kept even when the scale is unchanged
    local scale = math.clamp(h / 1080, 0.5, 4.0)
    if math.abs(scale - S) < 0.001 then
        return
    end
    S = scale
    Theme.canvas_w, Theme.canvas_h = w, h
    if fonts_state == "on" and fonts_scale ~= S then
        fonts_state = "off" -- made for another size: load again
        table.clear(fonts)
        Theme.init(fonts_enabled)
    end
end

function Theme.scale(): number
    return S
end

-- Loads the fonts once (when `enabled`). Safe to call again to switch.
function Theme.init(enabled: boolean, logger: ((string) -> ())?)
    if logger ~= nil then
        log = logger
    end
    fonts_enabled = enabled
    if not enabled or fonts_state ~= "off" then
        return
    end
    local load = (vise.ui :: any).load_font
    if type(load) ~= "function" then
        fonts_state = "failed"
        log("fonts: this VISE has no vise.ui.load_font; using the default font")
        return
    end
    local function good(ok: boolean, id: any): boolean
        return ok and type(id) == "number" and id >= 0 and id == math.floor(id)
    end
    for _, spec in ipairs(FONT_SPECS) do
        local ok, id = pcall(load, spec.path, math.floor(spec.size * S + 0.5))
        if not good(ok, id) and spec.optional ~= nil then
            -- an optional face that is not installed: the stand-in at its own size
            local size = spec.optional_size or spec.size
            ok, id = pcall(load, spec.optional, math.floor(size * S + 0.5))
            SIZES[spec.key] = size
            if good(ok, id) then
                log("fonts: " .. spec.path .. " not found; " .. spec.key .. " text uses " .. spec.optional)
            end
        elseif spec.optional ~= nil then
            SIZES[spec.key] = spec.size
        end
        if good(ok, id) then
            fonts[spec.key] = id
        else
            fonts_state = "failed"
            table.clear(fonts)
            log("fonts: could not load " .. spec.path .. " (" .. tostring(id) .. "); using the default font")
            return
        end
    end
    fonts_state = "on"
    fonts_scale = S
    log(string.format("fonts: Inter loaded at %.2fx", S))
end

local function font(kind: string?): number?
    if kind == nil or not fonts_enabled or fonts_state ~= "on" then
        return nil
    end
    return fonts[kind]
end

local DEFAULT_PX = 13 -- VISE's default font (ProggyClean 13 px, not scaled)

function Theme.size(kind: string?): number
    if font(kind) == nil then
        return DEFAULT_PX / S
    end
    return SIZES[kind :: string] or DEFAULT_PX
end

function Theme.fonts_on(): boolean
    return fonts_enabled and fonts_state == "on"
end

-- A failed font draw turns fonts off for good (the overlay keeps drawing).
local function font_broke(err: any)
    if fonts_state == "on" then
        fonts_state = "failed"
        log("fonts: drawing failed (" .. tostring(err) .. "); using the default font")
    end
end

-- ---------------------------------------------------------------------------
-- Primitives (design units in, real pixels out)
-- ---------------------------------------------------------------------------

local ui = vise.ui

function Theme.rect(x: number, y: number, w: number, h: number, c: RGB, a: number, round: number?)
    if w <= 0 or h <= 0 or a <= 0.002 then
        return
    end
    ui.draw_rect(x * S, y * S, w * S, h * S, c[1], c[2], c[3], math.min(a, 1), (round or 0) * S)
end

function Theme.line(x1: number, y1: number, x2: number, y2: number, c: RGB, a: number, t: number?)
    if a <= 0.002 then
        return
    end
    ui.draw_line(x1 * S, y1 * S, x2 * S, y2 * S, c[1], c[2], c[3], math.min(a, 1), (t or 1.0) * S)
end

-- Horizontal gradient from c1/a1 (left) to c2/a2 (right); strips on whole
-- real pixels so they meet without seams.
function Theme.hgrad(x: number, y: number, w: number, h: number, c1: RGB, a1: number, c2: RGB, a2: number, steps: number?)
    if w <= 0 or h <= 0 then
        return
    end
    local X, Y, Wd, Ht = x * S, y * S, w * S, h * S
    local n = steps or math.clamp(math.floor(Wd / 12), 2, 48)
    local y0 = math.floor(Y + 0.5)
    local hh = math.max(1, math.floor(Y + Ht + 0.5) - y0)
    for i = 0, n - 1 do
        local sx = math.floor(X + Wd * i / n + 0.5)
        local ex = math.floor(X + Wd * (i + 1) / n + 0.5)
        local t = (i + 0.5) / n
        local a = a1 + (a2 - a1) * t
        if ex > sx and a > 0.002 then
            ui.draw_rect(sx, y0, ex - sx, hh, c1[1] + (c2[1] - c1[1]) * t, c1[2] + (c2[2] - c1[2]) * t,
                c1[3] + (c2[3] - c1[3]) * t, math.min(a, 1), 0)
        end
    end
end

-- Vertical gradient from c1/a1 (top) to c2/a2 (bottom).
function Theme.vgrad(x: number, y: number, w: number, h: number, c1: RGB, a1: number, c2: RGB, a2: number, steps: number?)
    if w <= 0 or h <= 0 then
        return
    end
    local X, Y, Wd, Ht = x * S, y * S, w * S, h * S
    local n = steps or math.clamp(math.floor(Ht / 6), 2, 40)
    local x0 = math.floor(X + 0.5)
    local ww = math.max(1, math.floor(X + Wd + 0.5) - x0)
    for i = 0, n - 1 do
        local sy = math.floor(Y + Ht * i / n + 0.5)
        local ey = math.floor(Y + Ht * (i + 1) / n + 0.5)
        local t = (i + 0.5) / n
        local a = a1 + (a2 - a1) * t
        if ey > sy and a > 0.002 then
            ui.draw_rect(x0, sy, ww, ey - sy, c1[1] + (c2[1] - c1[1]) * t, c1[2] + (c2[2] - c1[2]) * t,
                c1[3] + (c2[3] - c1[3]) * t, math.min(a, 1), 0)
        end
    end
end

-- A soft glow around a box: rounded layers that grow and fade.
function Theme.glow(x: number, y: number, w: number, h: number, c: RGB, a: number, spread: number, round: number?)
    local layers = 4
    for i = layers, 1, -1 do
        local s = spread * i / layers
        Theme.rect(x - s, y - s, w + 2 * s, h + 2 * s, c, a * 0.35 / i, (round or 0) + s)
    end
end

function Theme.circle(cx: number, cy: number, r: number, c: RGB, a: number)
    Theme.rect(cx - r, cy - r, 2 * r, 2 * r, c, a, r)
end

-- A ring (or an arc from `from` to `to`, in turns, 0 = top, clockwise).
function Theme.ring(cx: number, cy: number, r: number, c: RGB, a: number, t: number, from: number?, to: number?)
    local f, e = from or 0, to or 1
    if e <= f or a <= 0.002 then
        return
    end
    local seg = math.max(6, math.floor(48 * (e - f)))
    local px, py
    for i = 0, seg do
        local ang = (f + (e - f) * i / seg) * math.pi * 2
        local x, y = (cx + math.sin(ang) * r) * S, (cy - math.cos(ang) * r) * S
        if px ~= nil then
            ui.draw_line(px, py, x, y, c[1], c[2], c[3], math.min(a, 1), t * S)
        end
        px, py = x, y
    end
end

-- A filled triangle (scanlines between its edges, one real pixel apart).
function Theme.tri(x1: number, y1: number, x2: number, y2: number, x3: number, y3: number, c: RGB, a: number)
    if a <= 0.002 then
        return
    end
    x1, y1, x2, y2, x3, y3 = x1 * S, y1 * S, x2 * S, y2 * S, x3 * S, y3 * S
    -- sort by y
    if y2 < y1 then x1, y1, x2, y2 = x2, y2, x1, y1 end
    if y3 < y1 then x1, y1, x3, y3 = x3, y3, x1, y1 end
    if y3 < y2 then x2, y2, x3, y3 = x3, y3, x2, y2 end
    local h = y3 - y1
    if h < 0.5 then
        return
    end
    local y = y1
    while y <= y3 do
        local xa = x1 + (x3 - x1) * (y - y1) / h
        local xb
        if y < y2 then
            xb = if y2 > y1 then x1 + (x2 - x1) * (y - y1) / (y2 - y1) else x2
        else
            xb = if y3 > y2 then x2 + (x3 - x2) * (y - y2) / (y3 - y2) else x2
        end
        if xa > xb then
            xa, xb = xb, xa
        end
        ui.draw_line(xa, y, xb + 0.5, y, c[1], c[2], c[3], math.min(a, 1), 1.6)
        y += 1.0
    end
end

-- A filled diamond centred on (cx, cy).
function Theme.diamond(cx: number, cy: number, r: number, c: RGB, a: number)
    Theme.tri(cx, cy - r, cx + r, cy, cx - r, cy, c, a)
    Theme.tri(cx - r, cy, cx + r, cy, cx, cy + r, c, a)
end

-- A small chevron (direction "right" | "left" | "down" | "up").
function Theme.chevron(cx: number, cy: number, s: number, dir: string, c: RGB, a: number, t: number?)
    local w = t or 2.0
    if dir == "right" then
        Theme.line(cx - s * 0.5, cy - s, cx + s * 0.5, cy, c, a, w)
        Theme.line(cx + s * 0.5, cy, cx - s * 0.5, cy + s, c, a, w)
    elseif dir == "left" then
        Theme.line(cx + s * 0.5, cy - s, cx - s * 0.5, cy, c, a, w)
        Theme.line(cx - s * 0.5, cy, cx + s * 0.5, cy + s, c, a, w)
    elseif dir == "down" then
        Theme.line(cx - s, cy - s * 0.5, cx, cy + s * 0.5, c, a, w)
        Theme.line(cx, cy + s * 0.5, cx + s, cy - s * 0.5, c, a, w)
    else
        Theme.line(cx - s, cy + s * 0.5, cx, cy - s * 0.5, c, a, w)
        Theme.line(cx, cy - s * 0.5, cx + s, cy + s * 0.5, c, a, w)
    end
end

-- A chequered flag square (`cells` x `cells`), top-left at x, y.
function Theme.checker(x: number, y: number, size: number, cells: number, a: number)
    local s = size / cells
    for i = 0, cells - 1 do
        for j = 0, cells - 1 do
            local c = if (i + j) % 2 == 0 then Theme.white else Theme.ink
            Theme.rect(x + i * s, y + j * s, s, s, c, a, 0)
        end
    end
end

-- ---------------------------------------------------------------------------
-- Text
-- ---------------------------------------------------------------------------

-- Width in design units.
function Theme.measure(s: string, kind: string?): number
    local f = font(kind)
    local ok, w
    if f ~= nil then
        ok, w = pcall(ui.measure_text, s, f)
    else
        ok, w = pcall(ui.measure_text, s)
    end
    if ok and type(w) == "number" and w > 0 then
        return w / S
    end
    return #s * Theme.size(kind) * 0.52
end

function Theme.text(x: number, y: number, s: string, c: RGB, a: number, kind: string?)
    if a <= 0.002 or s == "" then
        return
    end
    local f = font(kind)
    if f ~= nil then
        local ok, err = pcall(ui.draw_text, x * S, y * S, s, c[1], c[2], c[3], math.min(a, 1), f)
        if ok then
            return
        end
        font_broke(err)
    end
    ui.draw_text(x * S, y * S, s, c[1], c[2], c[3], math.min(a, 1))
end

-- Text with a soft drop shadow (for text over the game world).
function Theme.text_shadow(x: number, y: number, s: string, c: RGB, a: number, kind: string?)
    Theme.text(x + 1, y + 2, s, Theme.black, a * 0.65, kind)
    Theme.text(x, y, s, c, a, kind)
end

function Theme.text_right(xr: number, y: number, s: string, c: RGB, a: number, kind: string?)
    Theme.text(xr - Theme.measure(s, kind), y, s, c, a, kind)
end

function Theme.text_center(cx: number, y: number, s: string, c: RGB, a: number, kind: string?, shadow: boolean?)
    local x = cx - Theme.measure(s, kind) / 2
    if shadow then
        Theme.text_shadow(x, y, s, c, a, kind)
    else
        Theme.text(x, y, s, c, a, kind)
    end
end

-- Cuts `s` with "..." so it fits in `maxw` pixels.
function Theme.fit(s: string, maxw: number, kind: string?): string
    if Theme.measure(s, kind) <= maxw then
        return s
    end
    local n = #s
    while n > 1 do
        n -= 1
        local t = string.sub(s, 1, n) .. "..."
        if Theme.measure(t, kind) <= maxw then
            return t
        end
    end
    return "..."
end

-- A key chip ("A", "F2"...) followed by what it does. Returns the next x.
function Theme.key_chip(x: number, y: number, key: string, what: string, a: number, accent: RGB?): number
    local kw = math.max(22, Theme.measure(key, "tiny") + 12)
    local h = 22
    Theme.rect(x, y, kw, h, Theme.white, 0.10 * a, 5)
    Theme.rect(x, y + h - 2, kw, 2, accent or Theme.white, 0.35 * a, 1)
    Theme.text(x + (kw - Theme.measure(key, "tiny")) / 2, y + (h - Theme.size("tiny")) / 2 - 1, key, Theme.fg, a, "tiny")
    local tx = x + kw + 7
    Theme.text(tx, y + (h - Theme.size("small")) / 2 - 1, what, Theme.dim, a, "small")
    return tx + Theme.measure(what, "small") + 16
end

-- A pill tag (e.g. "+0.42" split chips, "CIRCUIT"). Returns its width.
function Theme.pill(x: number, y: number, s: string, c: RGB, a: number, kind: string?): number
    local k = kind or "tiny"
    local w = Theme.measure(s, k) + 16
    local h = Theme.size(k) + 9
    Theme.rect(x, y, w, h, c, 0.18 * a, h / 2)
    Theme.text(x + 8, y + 4, s, c, a, k)
    return w
end

-- A card: base, optional glow, a gradient wash from the left and a gradient
-- edge on top.
function Theme.card(x: number, y: number, w: number, h: number, a1: RGB, a2: RGB, a: number, opts: { [string]: any }?)
    local o = opts or {}
    local round = o.round or 6
    if o.glow ~= false then
        Theme.glow(x, y, w, h, a1, 0.22 * a * (o.glow_k or 1), 14, round)
    end
    Theme.rect(x, y, w, h, Theme.ink, (o.alpha or 0.90) * a, round)
    if o.wash ~= false then
        Theme.hgrad(x + 1, y + 1, w - 2, h - 2, a1, (o.wash_a or 0.16) * a, a2, 0.0)
    end
    if o.edge ~= false then
        Theme.hgrad(x, y, w, o.edge_h or 3, a1, a, a2, a)
    end
end

-- ---------------------------------------------------------------------------
-- Components: small building blocks for whole screens (design units in)
-- ---------------------------------------------------------------------------

-- Width of the whole screen in design units (more than 1920 on a wider screen).
function Theme.screen_w(): number
    local w = Theme.canvas_w
    if type(w) ~= "number" or w <= 0 then
        return 1920
    end
    return w / S
end

-- A 1-unit outline around a box (square corners).
function Theme.outline(x: number, y: number, w: number, h: number, c: RGB, a: number, t: number?)
    local k = t or 1
    Theme.rect(x, y, w, k, c, a)
    Theme.rect(x, y + h - k, w, k, c, a)
    Theme.rect(x, y + k, k, h - 2 * k, c, a)
    Theme.rect(x + w - k, y + k, k, h - 2 * k, c, a)
end

-- A panel: flat base with an outline and an optional accent bar on top.
function Theme.panel(x: number, y: number, w: number, h: number, a: number, accent: RGB?)
    Theme.rect(x, y, w, h, Theme.ink2, 0.92 * a, 8)
    Theme.outline(x, y, w, h, Theme.white, 0.07 * a)
    if accent ~= nil then
        Theme.rect(x, y, w, 3, accent, a)
    end
end

-- A progress bar: track plus a two-colour fill, `frac` 0..1.
function Theme.progress(x: number, y: number, w: number, h: number, frac: number, c1: RGB, c2: RGB, a: number)
    Theme.rect(x, y, w, h, Theme.white, 0.10 * a, h / 2)
    local f = math.clamp(frac, 0, 1) * w
    if f >= 1 then
        Theme.hgrad(x, y, f, h, c1, a, c2, a, math.clamp(math.floor(f / 40), 1, 16))
    end
end

-- A spinner: a faint ring with a turning arc; `clock` in seconds.
function Theme.spinner(cx: number, cy: number, r: number, c: RGB, a: number, clock: number, t: number?)
    local k = t or 2.5
    Theme.ring(cx, cy, r, Theme.white, 0.12 * a, k)
    local f = (clock * 1.3) % 1
    Theme.ring(cx, cy, r, c, a, k, f, f + 0.28)
end

-- A stat: small caps label over a bold value. Returns its width.
function Theme.stat(x: number, y: number, label: string, value: string, vc: RGB, a: number): number
    Theme.text(x, y, label, Theme.faint, a, "tiny")
    Theme.text(x, y + Theme.size("tiny") + 6, value, vc, a, "title")
    return math.max(Theme.measure(label, "tiny"), Theme.measure(value, "title"))
end

-- A polyline through `pts` ({ {x, y}, ... }), drawn only up to `frac` (0..1) of
-- its length, so it can draw itself. Returns the point it stopped at.
function Theme.polyline(pts: { { number } }, frac: number, c: RGB, a: number, t: number): (number, number)
    local n = #pts
    if n == 0 then
        return 0, 0
    end
    local total = 0.0
    for i = 2, n do
        total += math.sqrt((pts[i][1] - pts[i - 1][1]) ^ 2 + (pts[i][2] - pts[i - 1][2]) ^ 2)
    end
    local left = total * math.clamp(frac, 0, 1)
    local ex, ey = pts[1][1], pts[1][2]
    for i = 2, n do
        local ax, ay, bx, by = pts[i - 1][1], pts[i - 1][2], pts[i][1], pts[i][2]
        local len = math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
        if left <= 0 then
            break
        end
        if left >= len then
            Theme.line(ax, ay, bx, by, c, a, t)
            ex, ey = bx, by
        else
            local k = left / len
            ex, ey = ax + (bx - ax) * k, ay + (by - ay) * k
            Theme.line(ax, ay, ex, ey, c, a, t)
        end
        left -= len
    end
    return ex, ey
end

return Theme
