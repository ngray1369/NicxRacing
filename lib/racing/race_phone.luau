--!nonstrict
-- Street racing app on the game's phone (VISE 0.4.0+).
--
-- A "Racing" icon sits on the phone's home grid (vise.gameui.phone.app_add).
-- Picking it opens the app: the phone's UI posts its events on the cellphone UI
-- channel, and we read them without taking them (UIEVENTS::EVENTS_UI_PEEK_MESSAGE).
-- Measured in game (1.0.2.1): 0x984750E7 = an icon got the focus (word 1 its slot,
-- word 2 its app id, ours is the id app_add returned), 0xB841988C = select (it
-- carries no id: it is for the icon last focused). F3 while the phone is up
-- opens the app too. BACKSPACE / B goes back a page, and from the first page
-- back to the normal phone; putting the phone away closes it.
--
-- Drawn into the phone itself: the phone is a prop in the player's hand with
-- a screen render target. Like the game's own phone apps, we allocate a render
-- texture (GRAPHICS::_ALLOCATE_RENDER_TARGET 1024x1024), hand it to the phone
-- (_UPDATE_RENDER_TARGET_ON_ENTITY, slot 0) and draw into it every tick with the
-- game's own sprite call and fonts (VISE UI kit, game backend) after
-- HUD::SET_TEXT_RENDER_ID. Closing the app gives the texture back and the phone
-- shows its own screen again. Measured in game (1.0.2.1).
--
-- Fallback when that is not possible: an overlay over the phone's screen.
-- The phone is a real prop in the player's hand
-- (TASK::_GET_ITEM_INTERACTION_PROP_ENTITY slot 0, checked against
-- MOBILE::_GET_MOBILE_PHONE_MODEL_FOR_PED). Every tick the four corners of its
-- screen (SCREEN, in the prop's own metres) are projected with the game's
-- world-to-screen, and the app is drawn over that box, so it follows the phone.
-- If the prop cannot be found the app falls back to VISE's phone screen rect.
--
-- Rows, selection and keys come from VISE's lib/phone_app.luau; the drawing is
-- our own, sized from the phone screen and set in Inter like the rest of the mod.
--
-- Created by street_race_creator.luau with its state and actions in `ctx`.

local PhoneApp = require("phone_app")
local okdraw, Draw = pcall(require, "ui_kit_draw")
if not okdraw then
    vise.log("street_race: phone app: ui_kit_draw unavailable: " .. tostring(Draw))
    Draw = nil
end

-- The phone's screen on the prop, in metres: x across, z up (y is the screen's
-- normal). Measured in game from the probe dots against a screenshot.
local SCREEN = { x0 = -0.040, x1 = 0.040, z0 = -0.061, z1 = 0.078, y = 0.0 }
-- top part of the screen left clear so the phone's own clock and weather show
local STATUS_FRAC = 0.085

-- The app on the phone's home grid: off, the app opens from its prompt
-- ("Racing", RB, race_phone_prompt.luau) and F3 instead. True puts the icon
-- back (stock icon; picking it opens the app).
local GRID_ICON = false
-- On a VISE build with the Ober additions (phone.app_focus present) the tile
-- goes on the grid with our own picture, as Ober Driver does it, whatever
-- GRID_ICON says. That build's grid shows no names: the focused app's name is
-- in the pill under it, which phone.app_focus(id) gives to us.
local function patched_vise(): boolean
    local g = vise.gameui :: any
    return type(g) == "table" and type(g.phone) == "table" and type(g.phone.app_focus) == "function"
end
local function grid_on(): boolean
    return GRID_ICON or patched_vise()
end
local FONT_BOLD = "lib/racing/fonts/Inter-Bold.otf"
local FONT_REG = "lib/racing/fonts/Inter-Regular.otf"

return function(ctx: any)
    local RacePhone = {}

    local races = ctx.races
    local settings = ctx.settings
    local format_time = ctx.format_time
    local format_km = ctx.format_km
    local route_length = ctx.route_length
    local best_record = ctx.best_record
    local lap_key = ctx.lap_key
    local log = ctx.log
    local save_setting = ctx.save_setting
    local MIN_RADIUS, MAX_RADIUS = ctx.MIN_RADIUS, ctx.MAX_RADIUS

    -- colours (0..1)
    local C = {
        bg = { 0.055, 0.045, 0.085 },
        card = { 0.17, 0.155, 0.22 },
        sel1 = { 1.00, 0.24, 0.62 },
        sel2 = { 0.56, 0.28, 1.00 },
        text = { 0.97, 0.96, 1.00 },
        muted = { 0.68, 0.64, 0.78 },
        accent = { 1.00, 0.36, 0.70 },
        gold = { 1.00, 0.80, 0.36 },
    }

    local app = PhoneApp.create_app({ id = "nicx_racing", title = "Street Racing", rows = {} })

    local rt_stop -- forward (in-phone drawing)
    local ensure_grid -- forward (the app on the phone's grid)
    -- logs the first press of each input source (which controls the game reports)
    local fired: { [string]: boolean } = {}
    local fired_count = 0
    local function note(what: string)
        if not fired[what] and fired_count < 40 then
            fired[what] = true
            fired_count += 1
            log("phone app: input seen: " .. what)
        end
    end
    -- input: keyboard, XInput pads and the game's own controls (lib/racing/race_phone_input.luau)
    local Input = require("racing/race_phone_input")(log, note)
    -- seconds left in which a pick of our icon is ignored: after close_now the
    -- press that chose Start Race is still in the phone's queue as a select on
    -- our icon, and reading it reopened the app (which then blocked the phone
    -- button, so the phone stayed out for the race)
    local no_pick_t = 0.0
    -- set by close_now: the app was closed because a race is starting, so the
    -- press that closed it must not hold the phone's controls off (the phone
    -- button has to get through to put the phone away)
    local closed_for_race = false
    -- animation state (seconds and UI units)
    local anim = { page_t = 1.0, page_dir = 1, hl_y = -1.0, hl_h = 0.0, scroll = 0.0, flash = 0.0 }
    local release_wait = false -- after closing: keep the phone's controls off until let go
    local swallow_t = 0.0 -- seconds left of taking the phone's UI messages (see swallow_phone_events)
    local page = "home" -- "home" | "race" | "settings"
    local race_index = 0
    local race_laps = settings.laps
    local scroll = 0
    local grid_id: number? = nil
    local grid_tried = 0.0
    -- our icon picture on the grid (lib/racing/race_phone_icon.luau)
    local Icon = require("racing/race_phone_icon")(log)
    -- "Racing" among the phone's own prompts (lib/racing/race_phone_prompt.luau)
    local Prompt = require("racing/race_phone_prompt")(log)

    -- -----------------------------------------------------------------------
    -- Natives
    -- -----------------------------------------------------------------------

    local broken: { [string]: boolean } = {}
    local function call(name: string, sig: string, ...: any): (boolean, any, any, any)
        if broken[name] then
            return false, nil, nil, nil
        end
        local ok, a, b, c = pcall(vise.native.call, name, sig, ...)
        if not ok then
            broken[name] = true
            log("phone app: " .. name .. " failed: " .. tostring(a))
            return false, nil, nil, nil
        end
        return true, a, b, c
    end

    local function phone_api(): any
        if type(vise.gameui) == "table" and type(vise.gameui.phone) == "table" then
            return vise.gameui.phone
        end
        return nil
    end

    function RacePhone.phone_open(): boolean
        local p = phone_api()
        if p == nil or type(p.is_open) ~= "function" then
            return false
        end
        local ok, open = pcall(p.is_open)
        return ok and open == true
    end

    -- Gameplay actions switched off while the app is open: the UI kit's list for
    -- 1.0.2.1 (phone, vehicle, weapon, camera, move...). Never a control the app
    -- reads: a switched-off control reads as not pressed, and that was why the
    -- controller did nothing in the app.
    local BLOCK: { number } = {
        0x4CF871D0, 0x0F39B3D4, 0x972F8D1E, 0xE8342FF2, 0x580C4473, 0xF1301666, 0xAC4BD4F1, 0xD9D0E1C0,
        0x8FFC75D6, 0xCEFD9220, 0x07CE1E61, 0xF84FA74F, 0xB2F377E8, 0xE30CD707, 0xDE794E3E, 0xDB096B85,
        0x06052D11, 0x7DCA9C75, 0xB73BCA77, 0xF19BE385, 0x9469BE68, 0xCEE12B50, 0xD0842EDF, 0xF78D7337,
        0x7F8D09B8, 0x9959A6F0, 0xF8982F00, 0xF63A17F9, 0x26A18F47, 0x09A92B8B, 0xF6BB7378, 0x424BD2D2,
        0xFEFAB9B4, 0x63A0D258, 0x65D24C98, 0x22E0F7E7, 0x9785CE13, 0x889A626F, 0x4D8FB4C1, 0xFDA83190,
    }

    local function block_controls()
        for _, control in ipairs(BLOCK) do
            if not call("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, control, true) then
                return
            end
        end
    end

    -- -----------------------------------------------------------------------
    -- Following the phone prop
    -- -----------------------------------------------------------------------

    local NULL = string.rep("\0", 16)
    local phone_ent: string? = nil
    local find_wait = 0.0
    local track: any = nil -- { x, y, w, h, quad = { tlx, tly, trx, try, brx, bry, blx, bly } }
    local track_logged = false

    local function w2s(x: number, y: number, z: number): (boolean, number, number)
        local bx, by = buffer.create(4), buffer.create(4)
        local ok, vis = call("GRAPHICS::GET_SCREEN_COORD_FROM_WORLD_COORD", "v3,buf,buf->b", x, y, z, bx, by)
        if not ok or vis ~= true then
            return false, 0, 0
        end
        local vw, vh = vise.ui.viewport_size()
        return true, buffer.readf32(bx, 0) * vw, buffer.readf32(by, 0) * vh
    end

    local function find_phone(): string?
        local ok, ped = call("PLAYER::PLAYER_PED_ID", "->h")
        if not ok then
            return nil
        end
        local okp, ent = call("TASK::_GET_ITEM_INTERACTION_PROP_ENTITY", "h,i32->h", ped, 0)
        if not okp or type(ent) ~= "string" or ent == NULL then
            return nil
        end
        local oke, exists = call("ENTITY::DOES_ENTITY_EXIST", "h->b", ent)
        if not oke or exists ~= true then
            return nil
        end
        local _, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", ent)
        local _, phone_model = call("MOBILE::_GET_MOBILE_PHONE_MODEL_FOR_PED", "h->u64", ped)
        if model == nil or model ~= phone_model then
            return nil -- holding something else
        end
        return ent
    end

    local function world_at(ent: string, x: number, z: number): (boolean, number, number, number)
        local ok, wx, wy, wz = call("ENTITY::GET_OFFSET_FROM_ENTITY_IN_WORLD_COORDS", "h,v3->v3", ent, x, SCREEN.y, z)
        if not ok or type(wx) ~= "number" then
            return false, 0, 0, 0
        end
        return true, wx, wy, wz
    end

    local function on_screen(ent: string, x: number, z: number): (boolean, number, number)
        local ok, wx, wy, wz = world_at(ent, x, z)
        if not ok then
            return false, 0, 0
        end
        return w2s(wx, wy, wz)
    end

    local exists_wait = 0.0
    local AXIS = 0.03 -- metres: the helper points beside the screen's centre

    local function update_track(dt: number)
        if phone_ent == nil then
            find_wait -= dt
            if find_wait > 0 then
                return
            end
            find_wait = 0.5
            phone_ent = find_phone()
            if phone_ent == nil then
                return
            end
        end
        local ent = phone_ent :: string
        -- is it still the phone in the hand? (twice a second)
        exists_wait -= dt
        if exists_wait <= 0 then
            exists_wait = 0.5
            if find_phone() ~= ent then
                phone_ent = nil
                track = nil
                return
            end
        end
        -- the screen's centre and a point along each of its axes: these stay
        -- on screen, and give every corner even when one is off the screen
        local mx, mz = (SCREEN.x0 + SCREEN.x1) / 2, (SCREEN.z0 + SCREEN.z1) / 2
        local okc, cx, cy = on_screen(ent, mx, mz)
        local okx, xx, xy = on_screen(ent, mx + AXIS, mz)
        local okz, zx, zy = on_screen(ent, mx, mz + AXIS)
        local function at(px: number, pz: number): (boolean, number, number)
            local ok, sx, sy = on_screen(ent, px, pz)
            if ok then
                return true, sx, sy
            end
            if not (okc and okx and okz) then
                return false, 0, 0
            end
            local fx, fz = (px - mx) / AXIS, (pz - mz) / AXIS
            return true, cx + (xx - cx) * fx + (zx - cx) * fz, cy + (xy - cy) * fx + (zy - cy) * fz
        end
        local a, tlx, tly = at(SCREEN.x0, SCREEN.z1)
        local b, trx, try_ = at(SCREEN.x1, SCREEN.z1)
        local c, brx, bry = at(SCREEN.x1, SCREEN.z0)
        local d, blx, bly = at(SCREEN.x0, SCREEN.z0)
        if not (a and b and c and d) then
            return -- keep the last place rather than jump
        end
        -- the upright box inside the (tilted) screen
        local left = math.max(tlx, blx)
        local right = math.min(trx, brx)
        local top = math.max(tly, try_)
        local bottom = math.min(bly, bry)
        if right - left < 40 or bottom - top < 60 then
            return
        end
        track = { x = left, y = top, w = right - left, h = bottom - top,
            quad = { tlx, tly, trx, try_, brx, bry, blx, bly } }
        if not track_logged then
            track_logged = true
            log(string.format("phone app: following the phone screen at %d,%d %dx%d", math.floor(left), math.floor(top),
                math.floor(right - left), math.floor(bottom - top)))
        end
    end

    -- the fixed box only once the phone prop has had time to be found
    local fallback_wait = 0.0
    local in_phone = false -- drawn into the phone's screen this tick

    local function screen_box(): (number?, number?, number?, number?)
        if track ~= nil then
            return track.x, track.y, track.w, track.h
        end
        if fallback_wait > 0 then
            return nil, nil, nil, nil
        end
        local r = PhoneApp.screen_pixels()
        return r.x, r.y, r.w, r.h
    end

    -- -----------------------------------------------------------------------
    -- Fonts, sized to the phone screen (cached per pixel size)
    -- -----------------------------------------------------------------------

    local fonts: { [string]: any } = {}
    local fonts_broken = false

    local function font(bold: boolean, px: number): number?
        if fonts_broken then
            return nil
        end
        -- a short fixed ladder of sizes: VISE has a limited number of font slots
        local LADDER = { 10, 12, 14, 16, 18, 21, 24, 28, 32, 38, 44, 52, 60 }
        local size = LADDER[1]
        for _, v in ipairs(LADDER) do
            if math.abs(v - px) < math.abs(size - px) then
                size = v
            end
        end
        local key = (if bold then "b" else "r") .. size
        local f = fonts[key]
        if f == nil then
            local load = (vise.ui :: any).load_font
            local ok, id = false, nil
            if type(load) == "function" then
                ok, id = pcall(load, if bold then FONT_BOLD else FONT_REG, size)
            end
            if not ok or type(id) ~= "number" then
                fonts_broken = true
                log("phone app: fonts unavailable, using the default font")
                return nil
            end
            fonts[key] = id
            f = id
        end
        return f
    end

    local function measure(s: string, f: number?): (number, number)
        local ok, w, h = pcall(vise.ui.measure_text, s, f)
        if ok and type(w) == "number" then
            return w, if type(h) == "number" then h else 14
        end
        return #s * 7, 14
    end

    local function text(x: number, y: number, s: string, c: { number }, a: number, f: number?)
        if f ~= nil then
            vise.ui.draw_text(x, y, s, c[1], c[2], c[3], a, f)
        else
            vise.ui.draw_text(x, y, s, c[1], c[2], c[3], a)
        end
    end

    local function fit(s: string, maxw: number, f: number?): string
        if measure(s, f) <= maxw then
            return s
        end
        local cut = s
        while #cut > 1 and measure(cut .. "...", f) > maxw do
            cut = string.sub(cut, 1, #cut - 1)
        end
        return cut .. "..."
    end

    local function rect(x: number, y: number, w: number, h: number, c: { number }, a: number, r: number?)
        vise.ui.draw_rect(x, y, w, h, c[1], c[2], c[3], a, r or 0)
    end

    local function mix(c1: { number }, c2: { number }, t: number): { number }
        return { c1[1] + (c2[1] - c1[1]) * t, c1[2] + (c2[2] - c1[2]) * t, c1[3] + (c2[3] - c1[3]) * t }
    end

    -- Fill a convex quad (corners in order) with thin horizontal strips, so the
    -- backdrop covers the phone's tilted screen exactly.
    local function fill_quad(q: { number }, c: { number }, a: number)
        local ys = { q[2], q[4], q[6], q[8] }
        local y0 = math.floor(math.min(ys[1], ys[2], ys[3], ys[4]))
        local y1 = math.ceil(math.max(ys[1], ys[2], ys[3], ys[4]))
        local STRIP = 2
        local yy = y0
        while yy < y1 do
            local mid = yy + STRIP / 2
            local lo, hi = math.huge, -math.huge
            for e = 0, 3 do
                local ax, ay = q[e * 2 + 1], q[e * 2 + 2]
                local n = (e + 1) % 4
                local bx, by = q[n * 2 + 1], q[n * 2 + 2]
                if (ay <= mid and by > mid) or (by <= mid and ay > mid) then
                    local xi = ax + (mid - ay) / (by - ay) * (bx - ax)
                    lo = math.min(lo, xi)
                    hi = math.max(hi, xi)
                end
            end
            if hi > lo then
                vise.ui.draw_rect(lo, yy, hi - lo, STRIP + 0.6, c[1], c[2], c[3], a, 0)
            end
            yy += STRIP
        end
    end

    -- -----------------------------------------------------------------------
    -- Pages
    -- -----------------------------------------------------------------------

    local show -- forward

    local function build_home(): { any }
        app.title = "Street Racing"
        app.subtitle = string.format("%d race%s saved", #races, if #races == 1 then "" else "s")
        local rows = { { kind = "header", label = "Races" } }
        for i, race in ipairs(races) do
            local best = best_record(race)
            table.insert(rows, {
                kind = "action",
                label = race.name,
                detail = if best ~= nil then format_time(best) else "New",
                sub = (if race.circuit then "Circuit" else "Sprint") .. "  -  " .. format_km(route_length(race.cps, race.circuit)),
                on_select = function()
                    race_index = i
                    race_laps = settings.laps
                    show("race")
                end,
            })
        end
        if #races == 0 then
            table.insert(rows, { kind = "info", label = "No races yet. Build one below." })
        end
        table.insert(rows, { kind = "header", label = "Build" })
        if ctx.creating() then
            table.insert(rows, {
                kind = "action",
                label = "Leave Race Creator",
                detail = "X",
                sub = "Nothing is saved",
                on_select = function()
                    app.visible = false
                    ctx.creator_cancel()
                end,
            })
        else
            table.insert(rows, {
                kind = "action",
                label = "Create New Race",
                detail = "+",
                sub = "Drop checkpoints as you drive",
                on_select = function()
                    app.visible = false
                    ctx.creator_start()
                end,
            })
        end
        table.insert(rows, { kind = "header", label = "More" })
        table.insert(rows, {
            kind = "action",
            label = "Settings",
            detail = ">",
            sub = "Sounds, markers, HUD, laps",
            on_select = function()
                show("settings")
            end,
        })
        return rows
    end

    -- Settings: the same ones as the overlay menu's (saved between sessions).
    -- Every row is a choice: left / right (or select) steps through it.
    local function build_settings(): { any }
        app.title = "Settings"
        app.subtitle = "Saved between sessions"
        local OFF_ON = { "Off", "On" }
        local function on_off(key: string, label: string, sub: string): any
            return {
                kind = "choice",
                label = label,
                sub = sub,
                choices = OFF_ON,
                value = if settings[key] then 2 else 1,
                on_change = function(v: any)
                    settings[key] = v == 2
                    save_setting(key, settings[key])
                end,
            }
        end
        local laps = {}
        for n = 1, 10 do
            laps[n] = tostring(n)
        end
        local sizes, size_idx = {}, 1
        local r = MIN_RADIUS
        while r <= MAX_RADIUS + 0.01 do
            table.insert(sizes, string.format("%.0f m", r))
            if math.abs(r - settings.radius) < 1.0 then
                size_idx = #sizes
            end
            r += 2
        end
        return {
            { kind = "header", label = "Race" },
            on_off("beacons", "Checkpoint Markers", "Marker and distance over the next checkpoint"),
            on_off("native_ui", "Race HUD", "Timer, checkpoint count and banners"),
            on_off("sounds", "Sound Effects", "Countdown, checkpoints and finish"),
            on_off("loading_screen", "Fade at Start", "Fade to black while moving to the start"),
            {
                kind = "choice",
                label = "Default Laps",
                sub = "Laps a circuit starts with",
                choices = laps,
                value = settings.laps,
                on_change = function(v: any)
                    settings.laps = math.clamp(math.floor(v), 1, 10)
                    save_setting("laps", settings.laps)
                end,
            },
            { kind = "header", label = "Creator" },
            {
                kind = "choice",
                label = "Checkpoint Size",
                sub = "Used for new races",
                choices = sizes,
                value = size_idx,
                on_change = function(v: any)
                    settings.radius = math.clamp(MIN_RADIUS + (math.floor(v) - 1) * 2, MIN_RADIUS, MAX_RADIUS)
                    save_setting("radius", settings.radius)
                end,
            },
        }
    end

    local function build_race(): { any }
        local race = races[race_index]
        if race == nil then
            page = "home"
            return build_home()
        end
        app.title = race.name
        app.subtitle = string.format("%s  -  %d checkpoints  -  %s", if race.circuit then "Circuit" else "Sprint",
            #race.cps - 1, format_km(route_length(race.cps, race.circuit)))
        local laps = if race.circuit then race_laps else 1
        local rows = {
            {
                kind = "action",
                label = "Start Race",
                detail = "GO",
                big = true,
                on_select = function()
                    app.visible = false
                    ctx.race_prepare(race_index, laps)
                end,
            },
        }
        if race.circuit then
            local choices = {}
            for n = 1, 10 do
                choices[n] = tostring(n)
            end
            table.insert(rows, {
                kind = "choice",
                label = "Laps",
                choices = choices,
                value = race_laps,
                on_change = function(v: any)
                    race_laps = math.clamp(math.floor(v), 1, 10)
                    show("race", true) -- the record row follows the laps
                end,
            })
        end
        local record = race.records[lap_key(race, laps)]
        table.insert(rows, { kind = "header", label = "Records" })
        table.insert(rows, { kind = "info", label = "Record", detail = format_time(if record ~= nil then record.time else nil), gold = true })
        if race.circuit then
            table.insert(rows, { kind = "info", label = "Best lap", detail = format_time(race.best_lap) })
        end
        table.insert(rows, { kind = "info", label = "Times raced", detail = tostring(race.runs) })
        return rows
    end

    -- keep_cursor: stay on the same row (the laps choice rebuilding its page)
    show = function(p: string, keep_cursor: boolean?)
        if not keep_cursor then
            anim.page_t = 0
            anim.page_dir = if p ~= "home" then 1 else -1
            anim.scroll = 0
            anim.hl_y = -1
        end
        page = p
        local sel = app.selected
        app.selected = 0 -- set_rows then picks the first row that can be selected
        app:set_rows(if p == "race" then build_race() elseif p == "settings" then build_settings() else build_home())
        if keep_cursor and sel >= 1 and sel <= #app.rows then
            app.selected = sel
        else
            scroll = 0
        end
    end

    -- -----------------------------------------------------------------------
    -- Open / close
    -- -----------------------------------------------------------------------

    function RacePhone.visible(): boolean
        return app.visible
    end

    function RacePhone.open()
        show("home")
        app.visible = true
        do
            local inp = vise.input :: any
            if type(inp.pad_connected) == "function" then
                local okc, con = pcall(inp.pad_connected)
                note("XInput pad connected: " .. tostring(if okc then con else "?"))
            end
        end
        Input.reset()
        fallback_wait = 1.0
        find_wait = 0
    end

    function RacePhone.close()
        app.visible = false
    end

    -- Closes the app and gives the phone its screen back at once (before the
    -- phone is put away: a race is starting).
    function RacePhone.close_now()
        app.visible = false
        in_phone = false
        rt_stop()
        release_wait = false -- the phone button must get through (the phone is being put away)
        swallow_t = 0
        no_pick_t = 1.5 -- the press that closed us must not reopen us
        closed_for_race = true
    end

    app._on_back = function()
        if page ~= "home" then
            show("home")
        else
            app.visible = false -- back to the normal phone
        end
    end

    -- -----------------------------------------------------------------------
    -- In the phone: our render texture on the phone's screen
    -- -----------------------------------------------------------------------

    local N = {
        rt_hash = "0x0966BC4A9F574FC6", -- ENTITY::_GET_RENDERTARGET_HASH_OF_ENTITY
        rt_id = "0x05DB53CE80F94EE6", -- HUD::_GET_ENTITY_RENDER_TARGET_ID
        set_id = "0xD72A98A81AAF321E", -- HUD::SET_TEXT_RENDER_ID
        default_id = "0x92C93F43E72CA7D7", -- HUD::GET_DEFAULT_SCRIPT_RENDERTARGET_RENDER_ID
        alloc = "0x1C97BB4B57671734", -- GRAPHICS::_ALLOCATE_RENDER_TARGET
        attach = "0x8322B5196D98C143", -- GRAPHICS::_UPDATE_RENDER_TARGET_ON_ENTITY
        dealloc = "0xB349B42239365CDF", -- GRAPHICS::_DEALLOCATE_RENDER_TARGET
        remove = "0x6CEAB8DEDA79634D", -- GRAPHICS::_REMOVE_PER_ENTITY_RENDER_TARGET
        skip = "0x86F7B27E53A30C34", -- GRAPHICS::_SKIP_DEFAULT_RENDER_TARGET_ON_ENTITY
    }
    -- the phone screen's shape (width / height) on the prop
    local ASPECT = (SCREEN.x1 - SCREEN.x0) / (SCREEN.z1 - SCREEN.z0)

    local rt = { id = nil :: number?, own = false, ent = nil :: string?, def = 0, tries = 0, wait = 0.0,
        failed = false, soft = false, find_t = 0.0, logged = false, before = nil :: number?, last_ent = nil :: string? }

    -- Give the phone its own screen back. The phone has no per-entity render
    -- slot of its own (its screen is the default one): ours is removed again,
    -- rather than left empty (an empty slot shows black).
    function rt_stop()
        if rt.id ~= nil and rt.own and rt.ent ~= nil then
            log("phone app: giving the phone its screen back...")
            local ent = rt.ent :: string
            call(N.attach, "h,i32,i32->i32", ent, 0, -1)
            call(N.dealloc, "i32->", rt.id)
            call(N.remove, "h->", ent)
            -- (no _SKIP_DEFAULT_RENDER_TARGET_ON_ENTITY here: the app never turns
            -- the phone's own picture off, and flipping it shows the lock screen)
            rt.last_ent = ent
            log("phone app: gave the phone its screen back (slot before ours: " .. tostring(rt.before) .. ")")
        end
        rt.id, rt.own, rt.ent = nil, false, nil
    end

    local function rt_start(): boolean
        if Draw == nil then
            return false
        end
        local ent = find_phone()
        if ent == nil then
            return false
        end
        local okd, def = call(N.default_id, "->i32")
        rt.def = if okd and type(def) == "number" then def else 0
        -- what the phone's slot answers before ours (for giving it back)
        do
            local okh0, hash0 = call(N.rt_hash, "h,i32->u32", ent, 0)
            if okh0 then
                local _, before = call(N.rt_id, "h,u32->i32", ent, hash0)
                rt.before = if type(before) == "number" then before else nil
            end
        end
        -- our own texture, the way the game's scripts do it
        local oka, id = call(N.alloc, "i32,i32,i32,b->i32", 1024, 1024, 29, false)
        if oka and type(id) == "number" and id >= 0 then
            local okt = call(N.attach, "h,i32,i32->i32", ent, 0, id)
            if okt then
                rt.id, rt.own, rt.ent = id, true, ent
                if not rt.logged then
                    rt.logged = true
                    log("phone app: drawing into the phone's screen (render texture " .. id .. ")")
                end
                return true
            end
            call(N.dealloc, "i32->", id)
        end
        -- else the phone's own screen target, when it offers one
        local okh, hash = call(N.rt_hash, "h,i32->u32", ent, 0)
        if okh then
            local oki, own = call(N.rt_id, "h,u32->i32", ent, hash)
            if oki and type(own) == "number" and own > 0 and own ~= rt.def then
                rt.id, rt.own, rt.ent = own, false, ent
                log("phone app: drawing into the phone's own screen target " .. own)
                return true
            end
        end
        return false
    end

    local function clock_text(): string?
        local okh, hh = call("CLOCK::GET_CLOCK_HOURS", "->i32")
        local okm, mm = call("CLOCK::GET_CLOCK_MINUTES", "->i32")
        if not okh or not okm or type(hh) ~= "number" or type(mm) ~= "number" then
            return nil
        end
        local h12 = hh % 12
        if h12 == 0 then
            h12 = 12
        end
        return string.format("%d:%02d %s", h12, mm, if hh < 12 then "am" else "pm")
    end

    -- colours for the game's sprites: r, g, b 0..255, alpha 0..1
    local G = {
        bg = { 14, 11, 22, 1 },
        card = { 40, 36, 54, 1 },
        pink = { 255, 61, 158, 1 },
        purple = { 143, 72, 255, 1 },
        text = { 247, 245, 255, 1 },
        muted = { 173, 163, 199, 1 },
        gold = { 255, 204, 92, 1 },
        line = { 255, 255, 255, 0.12 },
    }
    local function a(c: { number }, alpha: number): { number }
        return { c[1], c[2], c[3], alpha }
    end
    local function blend(c1: { number }, c2: { number }, t: number): { number }
        return { c1[1] + (c2[1] - c1[1]) * t, c1[2] + (c2[2] - c1[2]) * t, c1[3] + (c2[3] - c1[3]) * t, 1 }
    end

    -- -------------------------------------------------------------------
    -- The app as drawn into the phone (game sprites, game fonts)
    -- -------------------------------------------------------------------

    local function ease(t: number): number
        t = math.clamp(t, 0, 1)
        return 1 - (1 - t) * (1 - t) * (1 - t)
    end


    -- a race's route drawn into a box: checkpoints scaled to fit, north up
    local function draw_route(D: any, race: any, bx: number, by: number, bw: number, bh: number, big: boolean)
        local cps = race.cps
        if cps == nil or #cps < 2 then
            return
        end
        local x0, x1, y0, y1 = math.huge, -math.huge, math.huge, -math.huge
        for _, c in ipairs(cps) do
            x0, x1 = math.min(x0, c.x), math.max(x1, c.x)
            y0, y1 = math.min(y0, c.y), math.max(y1, c.y)
        end
        local pad = if big then 30 else 14
        local sw, sh = math.max(x1 - x0, 1), math.max(y1 - y0, 1)
        local k = math.min((bw - pad * 2) / sw, (bh - pad * 2) / sh)
        local ox = bx + (bw - sw * k) / 2
        local oy = by + (bh - sh * k) / 2
        local function at(c: any): (number, number)
            return ox + (c.x - x0) * k, oy + (y1 - c.y) * k -- world y is north: screen up
        end
        -- a dotted trail: plain circles only. (Turned sprites come out skewed in
        -- the phone's texture: the game turns them for the main screen's shape.)
        local n = #cps
        local last = if race.circuit then n + 1 else n
        local dot = if big then 11 else 6
        local step = if big then 13 else 8
        local total = 0
        for i = 2, last do
            local ax, ay = at(cps[i - 1])
            local cx, cy = at(cps[if i > n then 1 else i])
            total += math.sqrt((cx - ax) ^ 2 + (cy - ay) ^ 2)
        end
        local run = 0
        for i = 2, last do
            local ax, ay = at(cps[i - 1])
            local cx, cy = at(cps[if i > n then 1 else i])
            local len = math.sqrt((cx - ax) ^ 2 + (cy - ay) ^ 2)
            local cnt = math.max(1, math.floor(len / step + 0.5))
            for j = 0, cnt - 1 do
                local t = j / cnt
                local col = blend(G.pink, G.purple, (run + len * t) / math.max(1, total))
                D.shape("circle", ax + (cx - ax) * t - dot / 2, ay + (cy - ay) * t - dot / 2, dot, dot, col)
            end
            run += len
        end
        if big then
            for i = 2, n - (if race.circuit then 0 else 1) do
                local px, py = at(cps[i])
                D.shape("circle", px - 7, py - 7, 14, 14, G.text)
            end
        end
        -- start (and finish for sprints): one sprite each
        local sx, sy = at(cps[1])
        local r = if big then 15 else 8
        D.shape("circle", sx - r - 3, sy - r - 3, r * 2 + 6, r * 2 + 6, G.bg)
        D.shape("circle", sx - r, sy - r, r * 2, r * 2, G.text)
        if not race.circuit then
            local fx, fy = at(cps[n])
            local q = if big then 9 else 5
            D.rect(fx - q, fy - q, q * 2, q * 2, G.bg)
            D.rect(fx - q, fy - q, q, q, G.text)
            D.rect(fx, fy, q, q, G.text)
        end
    end

    -- a controller button or a keyboard key with its label; returns the width used
    local function hint(D: any, x: number, y: number, pad_btn: string, key: string, label: string): number
        local w = 0
        if Input.last_device == "pad" then
            D.icon(pad_btn, x, y, 34, 34)
            w = 34
        else
            local kw = D.measure(key, 22, "bold") + 20
            D.round_rect(x, y + 1, kw, 32, 8, a(G.text, 0.92))
            D.text(key, x + kw / 2, y + 6, { size = 22, face = "bold", color = G.bg, align = "center" })
            w = kw
        end
        D.text(label, x + w + 10, y + 3, { size = 27, face = "plain", color = G.muted })
        return w + 10 + D.measure(label, 27, "plain")
    end

    local function rt_draw_app(dt: number)
        local D = Draw :: any
        local W, H = 1080 * ASPECT, 1080
        local M = 34 -- side margin

        anim.page_t = math.min(1, anim.page_t + dt / 0.22)
        anim.flash = math.max(0, anim.flash - dt)

        -- backdrop and a purple glow at the top (not animated)
        D.rect(0, 0, W, H, G.bg)
        for i = 0, 11 do
            D.rect(0, i * 17, W, 18, blend(G.bg, G.purple, 0.30 * (1 - i / 12)))
        end

        -- status bar: the game's clock, as the phone shows it
        local clock = clock_text()
        if clock ~= nil then
            D.text(clock, M, 22, { size = 38, face = "plain", color = G.text })
        end
        D.text("NICX", W - M, 26, { size = 30, face = "condensed", color = G.pink, align = "right" })

        -- the page slides in from the side it came from, and fades in
        local e = ease(anim.page_t)
        local dx = (1 - e) * 90 * anim.page_dir
        D.set_alpha(0.25 + 0.75 * e)

        -- title
        local y = 112
        D.round_rect(M + dx, y, 64 * (0.4 + 0.6 * e), 9, 4, G.pink)
        y += 24
        D.text(app.title, M + dx, y, { size = 66, face = "condensed", color = G.text, max_width = W - M * 2 })
        y += 74
        if app.subtitle ~= "" then
            D.text(app.subtitle, M + dx, y, { size = 30, face = "plain", color = G.muted, max_width = W - M * 2 })
            y += 40
        end
        y += 22

        local footer = H - 78
        local race = if page == "race" then races[race_index] else nil

        -- race page: the route, big, above the buttons
        if race ~= nil then
            local rh = 190
            D.round_rect(18 + dx, y, W - 36, rh, 22, G.card)
            draw_route(D, race, 18 + dx, y, W - 36, rh, true)
            y += rh + 16
        end

        -- rows: lay out first, then draw (the highlight glides between them)
        local rows = app.rows
        local gap = 16
        local function rh(row: any): number
            if row.kind == "header" then
                return 46
            elseif row.big then
                return 112
            elseif row.race ~= nil then
                return 132
            elseif row.sub ~= nil then
                return 116
            end
            return 96
        end
        local layout = {}
        local cy = 0
        for i, row in ipairs(rows) do
            -- the race page draws its records as tiles, not rows
            if not (race ~= nil and (row.kind == "info" or row.kind == "header")) then
                local h = rh(row)
                table.insert(layout, { i = i, y = cy, h = h })
                cy += h + gap
            end
        end
        local list_h = cy

        -- the tiles take the rest of the race page
        local tiles_h = if race ~= nil then 238 else 0
        local view_top, view_bottom = y, footer - 8 - tiles_h

        -- scroll smoothly so the selected row is in view
        local sel_item = nil
        for _, it in ipairs(layout) do
            if it.i == app.selected then
                sel_item = it
            end
        end
        local view_h = view_bottom - view_top
        local target = anim.scroll
        if sel_item ~= nil then
            if sel_item.y - target < 0 then
                target = sel_item.y - (if sel_item.y > 0 then 40 else 0)
            elseif sel_item.y + sel_item.h - target > view_h then
                target = sel_item.y + sel_item.h - view_h + 10
            end
        end
        target = math.clamp(target, 0, math.max(0, list_h - gap - view_h))
        anim.scroll += (target - anim.scroll) * math.min(1, dt * 14)
        if math.abs(target - anim.scroll) < 0.5 then
            anim.scroll = target
        end

        -- the highlight glides to the selected row
        if sel_item ~= nil then
            local ty, th = view_top + sel_item.y - anim.scroll, sel_item.h
            if anim.hl_y < 0 or anim.page_t < 1 then
                anim.hl_y, anim.hl_h = ty, th
            else
                local k = math.min(1, dt * 18)
                anim.hl_y += (ty - anim.hl_y) * k
                anim.hl_h += (th - anim.hl_h) * k
            end
        end

        D.clip({ 0, view_top, W, math.max(1, view_bottom - view_top) })
        local x0, cw = 18 + dx, W - 36
        -- cards (not the selected one: the highlight is its card)
        for _, it in ipairs(layout) do
            local row = rows[it.i]
            local ry = view_top + it.y - anim.scroll
            if ry < view_bottom and ry + it.h > view_top and row.kind ~= "header" and it.i ~= app.selected then
                D.round_rect(x0, ry, cw, it.h, 22, G.card)
            end
        end
        -- the highlight: pink-to-purple card with a glow and a flash on select
        if sel_item ~= nil then
            local hy, hh, r = anim.hl_y, anim.hl_h, 22
            D.round_rect(x0 - 4, hy - 4, cw + 8, hh + 8, r + 4, a(G.pink, 0.22))
            D.round_rect(x0, hy, cw / 2 + 1, hh, r, G.pink)
            D.round_rect(x0 + cw / 2, hy, cw / 2, hh, r, G.purple)
            local steps = 10
            local gx, gw = x0 + r, cw - r * 2
            for st = 0, steps - 1 do
                D.rect(gx + st * gw / steps, hy, gw / steps + 1, hh, blend(G.pink, G.purple, st / (steps - 1)))
            end
            if anim.flash > 0 then
                D.round_rect(x0, hy, cw, hh, r, a(G.text, 0.55 * anim.flash / 0.25))
            end
        end
        -- contents
        for _, it in ipairs(layout) do
            local row = rows[it.i]
            local ry = view_top + it.y - anim.scroll
            local h = it.h
            local sel = it.i == app.selected
            if ry < view_bottom and ry + h > view_top then
                if row.kind == "header" then
                    D.text(string.upper(row.label), M + dx, ry + 12, { size = 28, face = "bold", color = G.pink, tracking = 2 })
                else
                    local inner = x0 + 26
                    -- the race's route, small, on its card
                    if row.race ~= nil then
                        local bs = h - 28
                        D.rect(inner - 8, ry + 14, bs, bs, if sel then a(G.bg, 0.35) else a(G.bg, 0.7))
                        draw_route(D, row.race, inner - 8, ry + 14, bs, bs, false)
                        inner += bs + 10
                    end
                    local detail: string? = row.detail
                    if row.kind == "choice" and row.choices ~= nil then
                        local idx = math.clamp(math.floor(tonumber(row.value) or 1), 1, #row.choices)
                        detail = "<  " .. row.choices[idx] .. "  >"
                    end
                    local lsize = if row.big then 50 else 38
                    local dw = 0
                    if detail ~= nil and detail ~= "" then
                        local dsize = if row.big then 50 else 32
                        local dface = if row.big then "condensed" else "plain"
                        dw = D.measure(detail, dsize, dface)
                        D.text(detail, x0 + cw - 26, ry + (h - dsize * 1.15) / 2, { size = dsize, face = dface,
                            align = "right", color = if sel then G.text elseif row.big then G.pink else G.muted })
                    end
                    local lw = x0 + cw - 26 - dw - 18 - inner
                    local face = if row.big then "condensed" else "bold"
                    if row.sub ~= nil then
                        local block = lsize * 1.15 + 4 + 28
                        local ty = ry + (h - block) / 2
                        D.text(row.label, inner, ty, { size = lsize, face = face, color = G.text, max_width = lw })
                        D.text(row.sub, inner, ty + lsize * 1.15 + 4, { size = 26, face = "plain", max_width = lw,
                            color = if sel then a(G.text, 0.85) else G.muted })
                    else
                        D.text(row.label, inner, ry + (h - lsize * 1.15) / 2, { size = lsize, face = face, color = G.text,
                            max_width = lw })
                    end
                end
            end
        end
        D.clip(nil)

        -- race page: the record tiles and the record run's splits
        if race ~= nil then
            local laps = if race.circuit then race_laps else 1
            local rec = race.records[lap_key(race, laps)]
            local ty = view_bottom + 8
            local tw, th = (W - 36 - 14) / 2, 88
            local tiles = {
                { "RECORD", format_time(if rec ~= nil then rec.time else nil), G.gold },
                if race.circuit then { "BEST LAP", format_time(race.best_lap), G.text }
                    else { "CHECKPOINTS", tostring(#race.cps - 1), G.text },
                { "DISTANCE", format_km(route_length(race.cps, race.circuit)), G.text },
                { "TIMES RACED", tostring(race.runs), G.text },
            }
            for i, t in ipairs(tiles) do
                local col, row = (i - 1) % 2, (i - 1) // 2
                local tx, tyy = 18 + dx + col * (tw + 14), ty + row * (th + 12)
                D.round_rect(tx, tyy, tw, th, 18, G.card)
                D.text(t[1], tx + 20, tyy + 12, { size = 21, face = "bold", color = G.muted, tracking = 1.5 })
                D.text(t[2], tx + 20, tyy + 38, { size = 38, face = "condensed", color = t[3], max_width = tw - 36 })
            end
            -- splits of the record run
            local sy = ty + th * 2 + 12 + 12
            if rec ~= nil and rec.splits ~= nil and #rec.splits > 0 then
                local parts = {}
                for i, sp in ipairs(rec.splits) do
                    if i > 4 then
                        table.insert(parts, "...")
                        break
                    end
                    table.insert(parts, format_time(sp))
                end
                D.text("SPLITS  " .. table.concat(parts, "   "), M + dx, sy, { size = 24, face = "plain", color = G.muted,
                    max_width = W - M * 2 })
            end
        end
        D.set_alpha(1)

        -- footer: the device's own buttons
        D.rect(M, footer, W - M * 2, 2, G.line)
        local back_label = if page ~= "home" then "Back" else "Close"
        local hx = M + 6
        hx += hint(D, hx, footer + 22, "btn_a", "ENTER", "Select") + 34
        hint(D, hx, footer + 22, "btn_b", "BKSP", back_label)
    end

    -- one tick of drawing into the phone; false when it cannot
    local function rt_frame(dt: number): boolean
        if rt.failed then
            return false
        end
        if rt.id ~= nil and rt.ent ~= nil then
            -- the phone in the hand can change (put away and taken out again)
            rt.wait -= dt
            if rt.wait <= 0 then
                rt.wait = 0.5
                if find_phone() ~= rt.ent then
                    rt_stop()
                end
            end
        end
        if rt.id == nil then
            if not rt_start() then
                -- by time, not ticks: at a low tick rate 20 tries was about a
                -- second, less than the phone takes to come up into the hand
                rt.find_t += dt
                if rt.find_t > 4.0 then
                    rt.failed, rt.soft = true, true -- tried again next time the phone comes out
                    log("phone app: could not draw into the phone; using the overlay until the phone is put away")
                end
                return false
            end
            rt.find_t = 0.0
        end
        local D = Draw :: any
        D.begin_frame(dt)
        if D.backend() ~= "game" then
            rt.failed = true
            rt_stop()
            log("phone app: the game's sprite drawing is not available (" .. tostring(D.backend()) .. "); using the overlay")
            return false
        end
        local vw, vh = vise.ui.viewport_size()
        D.set_screen(1000 * ASPECT, 1000) -- draw in the phone screen's own proportions
        call(N.set_id, "i32->", rt.id)
        local okd, err = pcall(rt_draw_app, dt)
        call(N.set_id, "i32->", rt.def)
        D.set_screen(if vw > 0 then vw else 1920, if vh > 0 then vh else 1080)
        D.end_frame()
        if not okd then
            rt.failed = true
            rt_stop()
            log("phone app: drawing into the phone failed: " .. tostring(err))
            return false
        end
        return true
    end


    local function handle_input(dt: number)
        local p = Input.poll(dt)
        if p.up then
            app:move_selection(-1)
        elseif p.down then
            app:move_selection(1)
        end
        if p.left then
            app:adjust_selected(-1)
        elseif p.right then
            app:adjust_selected(1)
        end
        if p.accept then
            anim.flash = 0.25
            app:activate_selected()
        elseif p.back then
            app._on_back()
        end
    end

    -- -----------------------------------------------------------------------
    -- Picking our icon on the phone's home screen
    -- -----------------------------------------------------------------------

    local EV = {
        pending = "0x9C0D08DD9812A586", -- UIEVENTS::EVENTS_UI_IS_PENDING
        peek = "0x0D8086C86FDC8EFC", -- UIEVENTS::EVENTS_UI_PEEK_MESSAGE
        pop = "0x0B7137C67175DC96", -- UIEVENTS::EVENTS_UI_POP_MESSAGE
        channel = -1001778985 % 4294967296, -- UI_SCRIPT_EVENT_CHANNEL_CELLPHONE
        focus = 0x984750E7,
        button = 0xB841988C, -- word 2 says which: select or back
        select = 0xE15DE0A1,
        back = 0xDE4D21CB,
    }
    -- The icon the phone last reported focused. Kept while the phone is away:
    -- reopened, the phone puts its highlight back on the icon used last
    -- WITHOUT sending a focus message, so forgetting it here made the first
    -- select on our icon do nothing (seen in game: worked on the second try).
    local focused_id: number? = nil
    local focused_slot: number? = nil -- word 1 of that focus message
    local focus_logged = 0 -- focus messages logged (the first few)
    local pill_ours = false -- our name is in the Ober build's pill

    -- Whether a focus (word 2 the tile's id, word 1 its slot) is our tile. On
    -- stock VISE our id is reported; Ober's build reports the template the tile
    -- was cloned from, so there it is told apart by its slot (phone.app_slot).
    local function is_our_focus(id: number?, slot: number?): boolean
        if id == nil or id == 0 or grid_id == nil then
            return false
        end
        if id == (grid_id :: number) % 4294967296 then
            return true
        end
        local p = phone_api()
        if slot ~= nil and p ~= nil and type(p.app_slot) == "function" then
            local ok, s = pcall(p.app_slot, grid_id)
            return ok and type(s) == "number" and s >= 0 and s == slot
        end
        return false
    end

    -- The Ober build's pill under the grid: our name while our tile has the
    -- focus, the game's otherwise.
    local function set_pill(on: boolean)
        if on == pill_ours or grid_id == nil then
            return
        end
        local p = phone_api()
        if p == nil or type(p.app_focus) ~= "function" then
            return
        end
        pill_ours = on
        local ok, done, err = pcall(p.app_focus, if on then grid_id else 0)
        if not ok or not done then
            log("phone app: pill " .. tostring(on) .. ": " .. tostring(if ok then done else "error")
                .. " " .. tostring(if ok then err else done))
        end
    end
    local ignored_logged = 0 -- selects not taken as ours, logged (the first few)
    local last_msg: string? = nil
    local ev_broken = false

    -- true when the player just picked our icon
    local function picked_our_icon(): boolean
        if ev_broken then
            return false
        end
        -- (read even before our id is known: a focus message missed here left
        -- the first select on our icon unanswered, seen in game)
        local ok, pending = pcall(vise.native.call, EV.pending, "u32->b", EV.channel)
        if not ok then
            ev_broken = true
            log("phone app: cannot read the phone's events (" .. tostring(pending) .. "); F3 opens the app")
            return false
        end
        if pending ~= true then
            last_msg = nil -- the phone took it: the next one is new
            return false
        end
        local buf = buffer.create(256)
        local okp, got = pcall(vise.native.call, EV.peek, "u32,buf->b", EV.channel, buf)
        if not okp then
            ev_broken = true
            log("phone app: cannot read the phone's events (" .. tostring(got) .. "); F3 opens the app")
            return false
        end
        local kind, id = buffer.readu32(buf, 0), buffer.readu32(buf, 8)
        local key = string.format("%08X %08X %08X", kind, buffer.readu32(buf, 4), id)
        if key == last_msg then
            return false -- the same message, still waiting for the phone
        end
        last_msg = key

        if kind == EV.focus then
            -- rows inside an app report 0: the last tile focus stays
            if id ~= 0 then
                focused_id = id
                focused_slot = buffer.readu32(buf, 4)
                local ours = is_our_focus(focused_id, focused_slot)
                if focus_logged < 6 and grid_id ~= nil then
                    focus_logged += 1
                    log(string.format("phone app: focus slot %d id 0x%08X (ours 0x%08X): %s", focused_slot :: number,
                        id, (grid_id :: number) % 4294967296, if ours then "ours" else "not ours"))
                end
                set_pill(ours)
            end
        elseif kind == EV.button and id == EV.select then
            if not grid_on() then
                return false -- no icon of ours on the grid
            end
            if grid_id == nil then
                ensure_grid() -- the select came before our id: ask for it now
            end
            if grid_id == nil then
                log("phone app: a select before the Racing app had its id; ignored")
                return false
            end
            local ours = is_our_focus(focused_id, focused_slot)
            if not ours and ignored_logged < 8 then
                ignored_logged += 1
                log(string.format("phone app: a select on another icon (focus %s, ours 0x%08X)",
                    if focused_id ~= nil then string.format("0x%08X", focused_id :: number) else "unknown",
                    (grid_id :: number) % 4294967296))
            end
            return ours
        end
        return false
    end

    -- While the app is open (and just after it closes) the phone must not act
    -- on the presses meant for the app: its UI reads them itself, so the
    -- game's control blocks do not reach it. Its messages are taken out of
    -- the queue before the phone's script sees them (a back on its home
    -- screen would lock it; a select would open the app behind ours).
    local function swallow_phone_events()
        for _ = 1, 8 do
            local ok, pending = pcall(vise.native.call, EV.pending, "u32->b", EV.channel)
            if not ok or pending ~= true then
                return
            end
            if not pcall(vise.native.call, EV.pop, "u32->", EV.channel) then
                ev_broken = true
                log("phone app: cannot take the phone's events")
                return
            end
        end
        last_msg = nil
    end

    -- -----------------------------------------------------------------------
    -- Tick
    -- -----------------------------------------------------------------------

    -- Adds the app to the phone's grid (with our icon when it is ready) and
    -- keeps its id. True once the phone has it.
    function ensure_grid(): boolean
        if grid_id ~= nil then
            return true
        end
        if not grid_on() then
            return false
        end
        local p = phone_api()
        if p == nil or type(p.app_add) ~= "function" then
            return false
        end
        local okg, avail = pcall(vise.gameui.available)
        if not (okg and avail) then
            return false
        end
        if not Icon.ensure() then
            return false -- the icon first, so the app never lands with the stock one
        end
        local ok, id, err, queued = pcall(p.app_add, "nicx_racing", "Racing", Icon.key)
        if Icon.key ~= nil and not (ok and type(id) == "number")
            and string.find(string.lower(tostring(id) .. " " .. tostring(err)), "icon", 1, true) ~= nil then
            log("phone app: the phone refused the icon (" .. tostring(id) .. ", " .. tostring(err) .. "); using the stock one")
            Icon.drop()
            ok, id, err, queued = pcall(p.app_add, "nicx_racing", "Racing", nil)
        end
        -- (the Ober build queues the app while the phone is closed and gives
        -- its id as the third value)
        if ok and not (type(id) == "number" and id ~= 0) and type(queued) == "number" and queued ~= 0 then
            id = queued
        end
        if ok and type(id) == "number" then
            grid_id = id
            log("phone app: Racing icon added to the phone (id " .. string.format("0x%08X", id % 4294967296)
                .. (if Icon.key ~= nil then ", our picture " .. tostring(Icon.key) else ", stock icon") .. ")")
            return true
        end
        return false
    end

    function RacePhone.tick(dt: number)
        if no_pick_t > 0 then
            no_pick_t -= dt
        end
        -- the icon on the phone's home grid: retried until the bridge takes it,
        -- quickly while the phone is open (the app lands at the open, and its
        -- id is needed to tell a pick of our icon from any other)
        if grid_id == nil and grid_on() then
            grid_tried -= dt
            if grid_tried <= 0 then
                grid_tried = if RacePhone.phone_open() then 0.5 else 5.0
                ensure_grid()
            end
        end

        if not RacePhone.phone_open() then
            Prompt.update(false)
            release_wait = false
            last_msg = nil -- (focused_id is kept: see its declaration)
            set_pill(false)
            app.visible = false -- the phone was put away
            phone_ent = nil
            track = nil
            rt_stop()
            if rt.soft then -- only the phone not being found: try again next time
                rt.failed, rt.soft, rt.find_t = false, false, 0.0
            end
            return
        end
        local okpick, picked = false, false
        if not app.visible and not ev_broken then
            okpick, picked = pcall(picked_our_icon)
            if not okpick then
                ev_broken = true
                log("phone app: reading the phone's events failed (" .. tostring(picked) .. "); F3 opens the app")
                picked = false
            end
        end
        if picked and no_pick_t > 0 then
            picked = false -- the select that closed us, still in the phone's queue
        end
        if picked then
            log("phone app: opened from its icon")
            RacePhone.open()
            return -- the select press is not also a press inside the app
        end
        -- the Racing prompt: shown while the phone is out and the app closed
        if not app.visible and no_pick_t <= 0 and Prompt.pressed() then
            log("phone app: opened from the Racing prompt")
            Prompt.update(false)
            RacePhone.open()
            return
        end
        Prompt.update(not app.visible)
        if app.visible then
            closed_for_race = false
            handle_input(dt) -- reads the game's controls before they are switched off
            block_controls()
            if not app.visible and not closed_for_race then
                release_wait = true -- closed by this press
                swallow_t = 0.5
            end
        end
        if (app.visible or swallow_t > 0) and not ev_broken then
            swallow_t = math.max(0, swallow_t - dt)
            swallow_phone_events()
        end
        if not app.visible and release_wait then
            -- the button that closed the app is still down: the phone must not
            -- take it as a press of its own (back on its home screen = lock screen)
            if Input.down_now("back") or Input.down_now("accept") then
                block_controls()
                swallow_t = math.max(swallow_t, 0.3)
            else
                release_wait = false
                block_controls() -- one more frame: the release itself
            end
        end
        if app.visible then
            in_phone = rt_frame(dt)
            if not in_phone then
                update_track(dt)
                if track == nil then
                    fallback_wait -= dt
                end
            end
        else
            in_phone = false
            rt_stop() -- the phone shows its own screen again
            if rt.soft then -- closing the app gives the phone screen another try
                rt.failed, rt.soft, rt.find_t = false, false, 0.0
            end
        end
    end

    -- -----------------------------------------------------------------------
    -- Drawing
    -- -----------------------------------------------------------------------

    function RacePhone.draw()
        if not app.visible or in_phone then
            return
        end
        local bx, by, bw, bh = screen_box()
        if bx == nil then
            return -- still finding the phone
        end
        local sx, sy, sw, sh = bx :: number, by :: number, bw :: number, bh :: number
        local u = sw / 100 -- one hundredth of the screen's width
        local status = sh * STATUS_FRAC
        local x, y, w, h = sx, sy + status, sw, sh - status
        local pad = 6 * u

        -- app backdrop: the phone's real (tilted) screen below its status bar
        local q = if track ~= nil then track.quad else nil
        if q ~= nil then
            local f = STATUS_FRAC
            local poly = {
                q[1] + (q[7] - q[1]) * f, q[2] + (q[8] - q[2]) * f, -- top left, below the status bar
                q[3] + (q[5] - q[3]) * f, q[4] + (q[6] - q[4]) * f, -- top right
                q[5], q[6], q[7], q[8],
            }
            fill_quad(poly, C.bg, 1)
            -- soft purple glow in bands that follow the tilted top edge
            local lx, ly = poly[7] - poly[1], poly[8] - poly[2] -- down the left edge
            local rx, ry = poly[5] - poly[3], poly[6] - poly[4] -- down the right edge
            local ll = math.max(1, math.sqrt(lx * lx + ly * ly))
            local rl = math.max(1, math.sqrt(rx * rx + ry * ry))
            local band = 2.2 * u
            for i = 0, 7 do
                local a0, a1 = i * band, (i + 1) * band
                fill_quad({
                    poly[1] + lx / ll * a0, poly[2] + ly / ll * a0,
                    poly[3] + rx / rl * a0, poly[4] + ry / rl * a0,
                    poly[3] + rx / rl * a1, poly[4] + ry / rl * a1,
                    poly[1] + lx / ll * a1, poly[2] + ly / ll * a1,
                }, mix(C.bg, C.sel2, 0.22 * (1 - i / 8)), 1) -- pre-blended: solid strips may overlap
            end
            -- antialiased edges hide the strips' stair steps
            for e = 0, 3 do
                local n = (e + 1) % 4
                local col = if e == 0 then { 0.16, 0.08, 0.26 } else C.bg
                vise.ui.draw_line(poly[e * 2 + 1], poly[e * 2 + 2], poly[n * 2 + 1], poly[n * 2 + 2],
                    col[1], col[2], col[3], 1, 2.5)
            end
        else
            rect(x, y, w, h, C.bg, 1, 0)
            for i = 0, 7 do
                rect(x, y + i * 2.2 * u, w, 2.2 * u, C.sel2, 0.22 * (1 - i / 8), 0)
            end
        end

        vise.ui.push_clip_rect(sx, sy, sw, sh)

        -- title
        local fb_title = font(true, 7.4 * u)
        local f_sub = font(false, 3.9 * u)
        local cy = y + 6 * u
        rect(x + pad, cy, 9 * u, 1.1 * u, C.accent, 1, 0.55 * u)
        cy += 3.2 * u
        local tw = w - pad * 2
        text(x + pad, cy, fit(app.title, tw, fb_title), C.text, 1, fb_title)
        local _, th = measure("Ag", fb_title)
        cy += th + 1.2 * u
        if app.subtitle ~= "" then
            text(x + pad, cy, fit(app.subtitle, tw, f_sub), C.muted, 1, f_sub)
            local _, sh2 = measure("Ag", f_sub)
            cy += sh2
        end
        cy += 5 * u

        -- rows
        local footer_h = 9 * u
        local body_bottom = y + h - footer_h
        local f_label = font(true, 4.6 * u)
        local f_detail = font(false, 4.0 * u)
        local f_small = font(false, 3.3 * u)
        local f_head = font(true, 3.3 * u)
        local f_big = font(true, 5.6 * u)

        local function row_h(row: any): number
            if row.kind == "header" then
                return 8 * u
            elseif row.kind == "info" then
                return 9.5 * u
            elseif row.big or row.sub ~= nil then
                return 16 * u
            end
            return 13 * u
        end
        local gap = 2.2 * u

        -- keep the selected row in view
        local rows = app.rows
        if app.selected <= scroll then
            scroll = math.max(0, app.selected - 2)
        end
        local function fits(from: number, to: number): boolean
            local total = 0
            for i = from, to do
                total += row_h(rows[i]) + gap
            end
            return cy + total <= body_bottom
        end
        while scroll < app.selected - 1 and not fits(scroll + 1, app.selected) do
            scroll += 1
        end

        vise.ui.push_clip_rect(x, cy, w, math.max(1, body_bottom - cy))
        local ry = cy
        for i = scroll + 1, #rows do
            local row = rows[i]
            local rh = row_h(row)
            if ry > body_bottom then
                break
            end
            local sel = i == app.selected
            if row.kind == "header" then
                text(x + pad, ry + 3.2 * u, string.upper(row.label), C.accent, 0.95, f_head)
            elseif row.kind == "info" then
                local _, lh = measure("Ag", f_detail)
                local ty = ry + (rh - lh) / 2
                text(x + pad, ty, row.label, C.muted, 1, f_detail)
                if row.detail ~= nil then
                    local dw = measure(row.detail, f_label)
                    text(x + w - pad - dw, ty - 0.2 * u, row.detail, if row.gold then C.gold else C.text, 1, f_label)
                end
                rect(x + pad, ry + rh - 0.15 * u, w - pad * 2, math.max(1, 0.2 * u), C.muted, 0.18)
            else
                local cx0, cw = x + 4 * u, w - 8 * u
                if sel then
                    -- selected: pink-to-purple card with a glow
                    rect(cx0 - 0.8 * u, ry - 0.8 * u, cw + 1.6 * u, rh + 1.6 * u, C.sel1, 0.25, 3.8 * u)
                    -- rounded pink and purple halves, then a square-cut blend between them
                    local r = 3 * u
                    rect(cx0, ry, cw / 2 + 1, rh, C.sel1, 0.92, r)
                    rect(cx0 + cw / 2, ry, cw / 2, rh, C.sel2, 0.92, r)
                    local steps = 12
                    local gx, gw = cx0 + r, cw - r * 2
                    for s = 0, steps - 1 do
                        local t = s / (steps - 1)
                        local col = {
                            C.sel1[1] + (C.sel2[1] - C.sel1[1]) * t,
                            C.sel1[2] + (C.sel2[2] - C.sel1[2]) * t,
                            C.sel1[3] + (C.sel2[3] - C.sel1[3]) * t,
                        }
                        local seg = gw / steps
                        rect(gx + s * seg, ry, seg + 1, rh, col, 1, 0)
                    end
                else
                    rect(cx0, ry, cw, rh, C.card, 0.88, 3 * u)
                end
                local inner = cx0 + 4 * u
                local right = cx0 + cw - 4 * u
                local lf = if row.big then f_big else f_label
                local _, lh = measure("Ag", lf)
                local detail: string? = row.detail
                if row.kind == "choice" and row.choices ~= nil then
                    local idx = math.clamp(math.floor(tonumber(row.value) or 1), 1, #row.choices)
                    detail = "<  " .. row.choices[idx] .. "  >"
                end
                local dw = 0
                if detail ~= nil and detail ~= "" then
                    local df = if row.big then f_big else f_detail
                    local _, dh = measure("Ag", df)
                    dw = measure(detail, df)
                    local dcol = if sel then C.text elseif row.big then C.accent else C.muted
                    text(right - dw, ry + (rh - dh) / 2, detail, dcol, 1, df)
                end
                local lw = right - inner - dw - 3 * u
                if row.sub ~= nil then
                    local _, sh3 = measure("Ag", f_small)
                    local block = lh + 0.8 * u + sh3
                    local ty = ry + (rh - block) / 2
                    text(inner, ty, fit(row.label, lw, lf), C.text, 1, lf)
                    text(inner, ty + lh + 0.8 * u, fit(row.sub, lw, f_small), if sel then C.text else C.muted,
                        if sel then 0.85 else 1, f_small)
                else
                    text(inner, ry + (rh - lh) / 2, fit(row.label, lw, lf), C.text, 1, lf)
                end
            end
            ry += rh + gap
        end
        vise.ui.pop_clip_rect()

        -- footer hints
        local fy = y + h - footer_h
        rect(x + pad, fy, w - pad * 2, math.max(1, 0.2 * u), C.muted, 0.2)
        local hint = if page ~= "home" then "Enter  Select     Backspace  Back" else "Enter  Select     Backspace  Close"
        local hw, hh = measure(hint, f_small)
        text(x + (w - hw) / 2, fy + (footer_h - hh) / 2, hint, C.muted, 1, f_small)

        vise.ui.pop_clip_rect()
    end

    function RacePhone.unload()
        rt_stop()
        pcall(set_pill, false)
        local p = phone_api()
        if grid_id ~= nil and p ~= nil and type(p.app_remove) == "function" then
            pcall(p.app_remove, grid_id)
        end
        grid_id = nil
        Icon.release()
        Prompt.remove()
    end

    return RacePhone
end
