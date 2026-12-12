-- Street Race Creator (GTA VI 1.0.2.1, VISE ABI 1.1)
-- The racing mod's main module, started by scripts/street_race_creator.luau.
-- All its files live in scripts/lib/racing/.
--
-- Build your own street races by driving the route and dropping checkpoints,
-- then race them against the clock with blips, an on-screen beacon over the
-- next checkpoint, the game's own race HUD, split times against your best run,
-- and saved records.
--
-- THE MENU  (F2)
--   A pop-up menu on the right of the screen with everything: races, records,
--   laps, the creator (set start line, add checkpoint, undo, race type,
--   checkpoint size, save, exit) and settings. F3 opens it on the race list.
--   Move: arrows / D-pad   change a value: left / right   pick: Enter / A
--   back: Backspace / B   close: F2
--   It stays open while you drive: game controls it would clash with (weapon
--   wheel, radio, phone, horn, exit...) are switched off while it is open;
--   steering, throttle, brake and handbrake keep working.
--
-- QUICK KEYS (keyboard, menu open or closed)
--   ] add checkpoint   [ undo   ; sprint/circuit   ' save   END cancel creator
--   HOME restart / race again   END abort race
--
-- The VISE overlay menu also has a "Street Race Creator" window (mouse).
--
-- Every native call is in vise.on_tick and behind pcall. Blips and hints come
-- from game_ui, the start-line warp from quick_bookmarks.

local GameUI = require("game_ui")
local Helpers = require("vise_helpers")
local Math = require("math_helpers")
local Native = require("racing/race_native")
local Checkpoints = require("racing/race_checkpoints") -- beacon targets and camera
local Theme = require("racing/race_theme") -- the overlay's look (racing/race_ui draws)
local Traffic = require("racing/race_traffic") -- empty roads while racing

-- ---------------------------------------------------------------------------
-- Constants
-- ---------------------------------------------------------------------------

local KEY_MENU_TOGGLE = "F2" -- open / close the pop-up menu
local KEY_RACES = "F3" -- open the menu on the race list
local KEY_ADD = "RBRACKET" -- ]
local KEY_UNDO = "LBRACKET" -- [
local KEY_SAVE = "APOSTROPHE" -- '
local KEY_TYPE = "SEMICOLON" -- ;
local KEY_RESTART = "HOME"
local KEY_ABORT = "END"

-- Blip colours (joaat hashes the game_ui library uses, binary-verified).
local COLOR_WHITE = 0x41DD2EAF
local COLOR_YELLOW = 0x96085F9C
local COLOR_RED = 0x333FC632

local MAX_CHECKPOINTS = 60
local MIN_CHECKPOINT_GAP = 10.0 -- metres between two checkpoints
local MIN_RADIUS, MAX_RADIUS = 6.0, 30.0
local COUNTDOWN_S = 3.0
local FINISH_PANEL_S = 10.0
local OUT_OF_CAR_DNF_S = 15.0
local STREAM_TIMEOUT_S = 7.0
local LAP_CHOICES = { 1, 3, 5 }
local PAGE_SIZE = 9 -- race rows per list-menu page (12 rows at most)

local Districts = require("racing/race_districts")
local DISTRICT_NAMES: { string } = Districts.names
local DISTRICT_POINTS: { { number } } = Districts.points

-- ---------------------------------------------------------------------------
-- Types and saved data
-- ---------------------------------------------------------------------------

type Checkpoint = { x: number, y: number, z: number, h: number }
type Record = { time: number, splits: { number } }
type Race = {
    name: string,
    circuit: boolean,
    radius: number,
    cps: { Checkpoint },
    records: { [string]: Record }, -- keyed by lap count ("1", "3", ...)
    best_lap: number?,
    runs: number,
}

local function log(message: string)
    vise.log("street_race: " .. message)
end

local function load_value(key: string, fallback: any): any
    local ok, v = pcall(vise.storage.get, key)
    if ok and type(v) == type(fallback) then
        return v
    end
    return fallback
end

local settings = {
    native_ui = load_value("native_ui", true) :: boolean, -- the game's own race HUD, banners and objective
    loading_screen = load_value("loading_screen", false) :: boolean, -- the game's fade to black while the car goes to the start
    sounds = load_value("sounds", true) :: boolean, -- the mod's sound effects (lib/racing/sounds)
    beacons = load_value("beacons", true) :: boolean, -- on-screen beacon over the next checkpoint
    fonts = load_value("fonts", true) :: boolean, -- Inter typeface in the overlay (scripts/fonts)
    screen = load_value("screen", "2560x1440") :: string, -- the overlay's real size (LarpCity's output size)
    radius = Math.clamp(load_value("radius", 12.0) :: number, MIN_RADIUS, MAX_RADIUS),
    laps = Math.round(Math.clamp(load_value("laps", 3) :: number, 1, 10)),
}

local function save_setting(key: string, value: any)
    pcall(vise.storage.set, key, value)
end

Checkpoints.init(settings, log)
local Sound = require("racing/race_sounds")(settings, log) -- countdown, checkpoints, finish, creator

-- The overlay draws in real pixels; its layout is designed for 1920 x 1080
-- and scaled to the screen size set here (LarpCity's output resolution).
local SCREEN_SIZES = { "1920x1080", "2560x1440", "3840x2160" }

local function apply_screen(size: string)
    local w, h = string.match(size, "^(%d+)x(%d+)$")
    Theme.set_canvas(tonumber(w) or 2560, tonumber(h) or 1440)
end

local function cycle_screen(dir: number)
    local at = table.find(SCREEN_SIZES, settings.screen) or 2
    settings.screen = SCREEN_SIZES[((at - 1 + dir) % #SCREEN_SIZES) + 1]
    save_setting("screen", settings.screen)
    apply_screen(settings.screen)
end

apply_screen(settings.screen)
Theme.init(settings.fonts, log)

local function round2(v: number): number
    return Math.round(v * 100.0) / 100.0
end

local races: { Race } = {}

local function load_races()
    local ok, saved = pcall(vise.storage.get, "races")
    if not ok or type(saved) ~= "table" then
        return
    end
    for _, raw in ipairs(saved) do
        if type(raw) == "table" and type(raw.name) == "string" and type(raw.cps) == "table" then
            local cps: { Checkpoint } = {}
            for _, c in ipairs(raw.cps) do
                if type(c) == "table" and type(c.x) == "number" and type(c.y) == "number" and type(c.z) == "number" then
                    table.insert(cps, { x = c.x, y = c.y, z = c.z, h = if type(c.h) == "number" then c.h else 0.0 })
                end
            end
            local records: { [string]: Record } = {}
            if type(raw.records) == "table" then
                for laps, r in pairs(raw.records) do
                    if type(r) == "table" and type(r.time) == "number" then
                        local splits: { number } = {}
                        if type(r.splits) == "table" then
                            for _, s in ipairs(r.splits) do
                                if type(s) == "number" then
                                    table.insert(splits, s)
                                end
                            end
                        end
                        records[tostring(laps)] = { time = r.time, splits = splits }
                    end
                end
            end
            if #cps >= 2 then
                table.insert(races, {
                    name = raw.name,
                    circuit = raw.circuit == true,
                    radius = if type(raw.radius) == "number" then Math.clamp(raw.radius, MIN_RADIUS, MAX_RADIUS) else 12.0,
                    cps = cps,
                    records = records,
                    best_lap = if type(raw.best_lap) == "number" then raw.best_lap else nil,
                    runs = if type(raw.runs) == "number" then raw.runs else 0,
                })
            end
        end
    end
end

local function save_races()
    local out = {}
    for _, race in ipairs(races) do
        local cps = {}
        for _, c in ipairs(race.cps) do
            table.insert(cps, { x = round2(c.x), y = round2(c.y), z = round2(c.z), h = Math.round(c.h * 10000) / 10000 })
        end
        local records = {}
        for laps, r in pairs(race.records) do
            local splits = {}
            for _, s in ipairs(r.splits) do
                table.insert(splits, Math.round(s * 1000) / 1000)
            end
            records[laps] = { time = Math.round(r.time * 1000) / 1000, splits = splits }
        end
        table.insert(out, {
            name = race.name,
            circuit = race.circuit,
            radius = race.radius,
            cps = cps,
            records = records,
            best_lap = race.best_lap,
            runs = race.runs,
        })
    end
    local ok, err = pcall(vise.storage.set, "races", out)
    if not ok then
        log("could not save races: " .. tostring(err))
    end
end

load_races()

-- ---------------------------------------------------------------------------
-- Small helpers
-- ---------------------------------------------------------------------------

local function district_of(x: number, y: number): string
    local best, best_d = 0, math.huge
    for _, p in ipairs(DISTRICT_POINTS) do
        local dx, dy = p[1] - x, p[2] - y
        local d = dx * dx + dy * dy
        if d < best_d then
            best, best_d = p[3], d
        end
    end
    return DISTRICT_NAMES[best] or "Leonida"
end

local function format_time(t: number?): string
    if t == nil then
        return "--:--.---"
    end
    local total = math.max(t, 0)
    local minutes = math.floor(total / 60)
    local seconds = total - minutes * 60
    return string.format("%d:%06.3f", minutes, seconds)
end

local function format_delta(d: number): string
    return string.format("%s%.2f", if d < 0 then "-" else "+", math.abs(d))
end

local function dist2d(ax: number, ay: number, bx: number, by: number): number
    local dx, dy = ax - bx, ay - by
    return math.sqrt(dx * dx + dy * dy)
end

local function route_length(cps: { Checkpoint }, circuit: boolean): number
    local total = 0.0
    for i = 2, #cps do
        total += Math.vec3_dist(cps[i - 1].x, cps[i - 1].y, cps[i - 1].z, cps[i].x, cps[i].y, cps[i].z)
    end
    if circuit and #cps >= 2 then
        local a, b = cps[#cps], cps[1]
        total += Math.vec3_dist(a.x, a.y, a.z, b.x, b.y, b.z)
    end
    return total
end

local function format_km(m: number): string
    if m >= 1000 then
        return string.format("%.2f km", m / 1000)
    end
    return string.format("%.0f m", m)
end

local function lap_key(race: Race, laps: number): string
    return if race.circuit then tostring(laps) else "1"
end

local function best_record(race: Race): (number?, string?)
    local best, which = nil, nil
    for laps, r in pairs(race.records) do
        if best == nil or (tonumber(laps) or 1) < (tonumber(which) or 99) then
            best, which = r.time, laps
        end
    end
    return best, which
end

local function hint(title: string, body: string, seconds: number?)
    local ok, err = pcall(GameUI.hint, title, body, seconds or 5)
    if not ok then
        log("hint failed: " .. tostring(err))
    end
end

-- ---------------------------------------------------------------------------
-- Live player state (refreshed every tick, read by the HUD)
-- ---------------------------------------------------------------------------

local player = {
    ped = nil :: string?,
    veh = nil :: string?,
    ok = false,
    x = 0.0, y = 0.0, z = 0.0,
    heading = 0.0,
    fx = 0.0, fy = 1.0,
    speed = 0.0,
}

local function refresh_player()
    player.ok = false
    local ped = Helpers.player_ped()
    player.ped = ped
    if ped == nil then
        player.veh = nil
        return
    end
    local veh = Helpers.current_vehicle(ped)
    player.veh = veh
    local target = veh or ped
    local ok, x, y, z = Helpers.entity_coords(target, true)
    if not ok then
        return
    end
    player.x, player.y, player.z = x, y, z
    local ok_h, h = Helpers.entity_heading(target)
    if ok_h then
        player.heading = h
    end
    local ok_f, fx, fy = pcall(vise.native.call, "ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", target)
    if ok_f and type(fx) == "number" and type(fy) == "number" then
        player.fx, player.fy = fx, fy
    end
    local ok_s, s = pcall(vise.native.call, "ENTITY::GET_ENTITY_SPEED", "h->f32", target)
    if ok_s and type(s) == "number" then
        player.speed = s
    end
    player.ok = true
end

-- ---------------------------------------------------------------------------
-- Blips and GPS
-- ---------------------------------------------------------------------------

local function add_blip(c: Checkpoint, color: number, scale: number, style: number?): number?
    local id, err = GameUI.blip({ coords = { x = c.x, y = c.y, z = c.z }, scale = scale,
        style = style, color = if style == nil then color else nil })
    if id == nil then
        log("blip failed: " .. tostring(err))
    end
    return id
end

local function remove_blips(list: { number })
    for _, id in ipairs(list) do
        GameUI.remove_blip(id)
    end
    table.clear(list)
end

-- ---------------------------------------------------------------------------
-- State
-- ---------------------------------------------------------------------------

-- "idle" | "create" | "warping" | "countdown" | "racing" | "finished"
local mode = "idle"
local status = "Ready. F2 opens the menu."

-- Pop-up banner (top centre) confirming creator actions.
local TOAST_S = 2.6
local overlay_on = true -- vise.ui can draw (checked every tick)
local toast = { title = "", body = "", time = 0.0, r = 1.0, g = 1.0, b = 1.0, count = 0, kind = "info" }

local function show_toast(title: string, body: string, kind: string)
    if settings.native_ui and Native.notice("banner", title, body, 3) then
        return -- the game's own banner
    end
    if not overlay_on then
        hint(title, body, 3) -- no overlay: the game's own hint box
    end
    toast.title, toast.body, toast.time = title, body, TOAST_S
    toast.kind = kind
    toast.count += 1 -- restarts the pop animation
    if kind == "good" then
        toast.r, toast.g, toast.b = 0.35, 0.95, 0.45
    elseif kind == "bad" then
        toast.r, toast.g, toast.b = 1.0, 0.36, 0.32
    elseif kind == "warn" then
        toast.r, toast.g, toast.b = 1.0, 0.72, 0.22
    else
        toast.r, toast.g, toast.b = 0.40, 0.75, 1.0
    end
end

-- Creator draft
local draft = {
    cps = {} :: { Checkpoint },
    circuit = false,
    blips = {} :: { number },
}

-- Current race run
local run = {
    race = nil :: Race?,
    race_index = 0,
    laps = 1,
    gates = {} :: { number }, -- checkpoint index for each gate, in order
    gate = 1, -- index into gates of the next gate to hit
    t = 0.0, -- race clock (host seconds)
    countdown = 0.0,
    lap_start = 0.0,
    lap = 1,
    splits = {} :: { number },
    last_delta = nil :: number?,
    delta_timer = 0.0,
    blips = {} :: { number },
    frozen = nil :: string?,
    out_of_car = 0.0,
    -- where the car was last tick (the checkpoint test checks the whole path
    -- between two ticks, so a fast car cannot jump over a small checkpoint)
    prev_ok = false,
    px = 0.0, py = 0.0, pz = 0.0,
    -- results
    result_time = 0.0,
    result_record = false,
    result_prev = nil :: number?,
    result_timer = 0.0,
    best_lap_this_run = nil :: number?,
}

-- Loading the start line (mode "warping"): the phone goes away, the area
-- streams in, the car is placed and settles, then the countdown starts.
local warp = {
    target = nil :: string?,
    x = 0.0, y = 0.0, z = 0.0, h = 0.0,
    elapsed = 0.0,
    ready = 0,
    scene = false,
    phone_done = false,
    fading = false, -- the game's screen fade was asked for (settings.loading_screen)
    covered = false, -- the screen is black (or the wait for it ran out)
    revealing = false, -- ready: the screen fades back in before the countdown
    reveal_t = 0.0,
    area_done = false,
    placed = false,
    placed_t = 0.0,
}

local FADE_OUT_MS = 400 -- the game's fade to black before the car moves
local FADE_IN_MS = 600 -- and back in once the car has settled
local FADE_WAIT_S = 1.5 -- longest wait for the game to report the fade (it goes on anyway)
local UNFADE_CHECK_S = 0.5 -- how often the watchdog checks that the screen came back
local UNFADE_TRIES = 20 -- and how many times it asks the game again (about 10 s)

-- Fade-in watchdog: the fade-in native does not always bring the picture
-- back (seen in game: the race ran on behind a black screen). After any fade
-- we asked for, keep checking for a while and ask again, at 0 ms, while the
-- game still reports black.
local unfade = { tries = 0, t = 0.0 }

local function unfade_arm()
    unfade.tries, unfade.t = UNFADE_TRIES, FADE_IN_MS / 1000
end

local function unfade_tick(dt: number)
    if unfade.tries <= 0 then
        return
    end
    unfade.t -= dt
    if unfade.t > 0 then
        return
    end
    unfade.t = UNFADE_CHECK_S
    if Native.faded_out() or not Native.faded_in() then
        unfade.tries -= 1
        Native.fade_in(0)
        log(string.format("screen fade: still black after the fade-in, asking again (%d tries left)", unfade.tries))
        if unfade.tries == 0 then
            log("screen fade: the game would not fade back in; untick 'Fade to black before a race' in the settings")
        end
    else
        unfade.tries = 0
    end
end

-- a reload while the screen is black (e.g. stuck from an earlier race): bring it back
if Native.faded_out() then
    unfade_arm()
end
local LOAD_PHONE_S = 3.0 -- longest wait for the phone to go away (5 ways x 0.5 s, plus a margin)
local LOAD_SETTLE_S = 0.9 -- after the car is placed: wheels down, traffic swept


-- A race message on the game's own HUD; falls back to the hint box when the
-- overlay can't draw ours either.
local function race_message(kind: string, title: string, body: string, seconds: number): boolean
    if settings.native_ui and Native.notice(kind, title, body, seconds) then
        return true
    end
    if not overlay_on then
        hint(title, body, seconds)
    end
    return false
end

local function objective(_text: string?)
    if not settings.native_ui then
        return
    end
    -- no objective line: the beacon shows where to go. Only ever cleared, so
    -- one left from an older version goes away.
    Native.clear_objective()
end

local function unfreeze()
    if run.frozen ~= nil then
        pcall(vise.native.call, "VEHICLE::SET_VEHICLE_HANDBRAKE", "h,b->", run.frozen, false)
        pcall(vise.native.call, "ENTITY::FREEZE_ENTITY_POSITION", "h,b->", run.frozen, false)
        run.frozen = nil
    end
end

local function stop_streaming()
    if warp.scene then
        pcall(vise.native.call, "STREAMING::LOAD_SCENE_STOP", "->")
        warp.scene = false
    end
    pcall(vise.native.call, "STREAMING::CLEAR_FOCUS", "->")
end

-- Ends any race state: beacons, blips, freeze, streaming.
local function cleanup_run()
    if warp.fading then
        warp.fading = false
        Native.fade_in(FADE_IN_MS) -- never leave the screen black
        unfade_arm()
    end
    Traffic.stop()
    Checkpoints.clear_race()
    remove_blips(run.blips)
    unfreeze()
    if mode == "warping" then
        stop_streaming()
    end
end

-- ---------------------------------------------------------------------------
-- Creator
-- ---------------------------------------------------------------------------

local function refresh_draft_blips()
    remove_blips(draft.blips)
    Checkpoints.show_draft(draft.cps)
    for i, c in ipairs(draft.cps) do
        local color = if i == 1 then COLOR_YELLOW else COLOR_WHITE
        local id = add_blip(c, color, if i == 1 then 1.0 else 0.7)
        if id ~= nil then
            table.insert(draft.blips, id)
        end
    end
end

local function creator_start()
    if mode ~= "idle" and mode ~= "finished" then
        status = "Finish or abort the race first (END)"
        return
    end
    cleanup_run()
    mode = "create"
    table.clear(draft.cps)
    draft.circuit = false
    remove_blips(draft.blips)
    status = "Creator: drive to the start line and press ]"
    show_toast("RACE CREATOR", "Drive to where the race starts, then SET START LINE", "info")
    objective("Drive the route and add checkpoints")
end

local function creator_stop(message: string)
    objective(nil)
    Checkpoints.clear_draft()
    remove_blips(draft.blips)
    table.clear(draft.cps)
    mode = "idle"
    status = message
end

local function creator_add()
    if player.veh == nil or not player.ok then
        status = "Get in a vehicle to place checkpoints"
        Sound.play("error")
        show_toast("NO VEHICLE", "Get in a vehicle to place checkpoints", "bad")
        return
    end
    if #draft.cps >= MAX_CHECKPOINTS then
        status = string.format("At most %d checkpoints", MAX_CHECKPOINTS)
        Sound.play("error")
        show_toast("CHECKPOINT LIMIT", status .. " - save the race", "bad")
        return
    end
    local last = draft.cps[#draft.cps]
    if last ~= nil and dist2d(last.x, last.y, player.x, player.y) < MIN_CHECKPOINT_GAP then
        status = "Too close to the last checkpoint"
        Sound.play("error")
        show_toast("TOO CLOSE", string.format("Drive at least %.0f m from the last checkpoint", MIN_CHECKPOINT_GAP), "bad")
        return
    end
    table.insert(draft.cps, { x = player.x, y = player.y, z = player.z, h = player.heading })
    Sound.play("cp_add")
    refresh_draft_blips()
    local where = district_of(player.x, player.y)
    if #draft.cps == 1 then
        status = "Start line placed in " .. where
        show_toast("START LINE SET", where .. " - now drive the route", "good")
    else
        local prev = draft.cps[#draft.cps - 1]
        local gap = dist2d(prev.x, prev.y, player.x, player.y)
        status = string.format("Checkpoint %d placed", #draft.cps - 1)
        show_toast(string.format("CHECKPOINT %d ADDED", #draft.cps - 1), string.format("%s - %s from the last - %s total",
            where, format_km(gap), format_km(route_length(draft.cps, false))), "good")
    end
end

local function creator_undo()
    if #draft.cps == 0 then
        status = "Nothing to undo"
        Sound.play("error")
        show_toast("NOTHING TO UNDO", "No checkpoints placed yet", "bad")
        return
    end
    table.remove(draft.cps)
    Sound.play("cp_undo")
    refresh_draft_blips()
    status = string.format("Removed. %d left", #draft.cps)
    if #draft.cps == 0 then
        show_toast("START LINE REMOVED", "Place a new start line", "warn")
    else
        show_toast(string.format("CHECKPOINT %d REMOVED", #draft.cps), string.format("%d checkpoint%s left",
            #draft.cps - 1, if #draft.cps - 1 == 1 then "" else "s"), "warn")
    end
end

local function creator_toggle_type()
    draft.circuit = not draft.circuit
    status = if draft.circuit then "Type: CIRCUIT (finish = start line)" else "Type: SPRINT (A to B)"
    show_toast(if draft.circuit then "CIRCUIT" else "SPRINT",
        if draft.circuit then "Laps - the finish is the start line" else "Point to point - the last checkpoint is the finish", "info")
end

local function unique_name(base: string): string
    local taken: { [string]: boolean } = {}
    for _, r in ipairs(races) do
        taken[r.name] = true
    end
    if not taken[base] then
        return base
    end
    local n = 2
    while taken[base .. " #" .. n] do
        n += 1
    end
    return base .. " #" .. n
end

local function creator_save()
    local need = if draft.circuit then 3 else 2
    if #draft.cps < need then
        status = string.format("A %s needs at least %d checkpoints (start included)",
            if draft.circuit then "circuit" else "sprint", need)
        Sound.play("error")
        show_toast("CAN'T SAVE YET", status, "bad")
        return
    end
    local first, last = draft.cps[1], draft.cps[#draft.cps]
    local a = district_of(first.x, first.y)
    local base
    if draft.circuit then
        base = a .. " Circuit"
    else
        local b = district_of(last.x, last.y)
        base = if a == b then a .. " Sprint" else a .. " to " .. b
    end
    local cps: { Checkpoint } = {}
    for _, c in ipairs(draft.cps) do
        table.insert(cps, { x = c.x, y = c.y, z = c.z, h = c.h })
    end
    local race: Race = {
        name = unique_name(base),
        circuit = draft.circuit,
        radius = settings.radius,
        cps = cps,
        records = {},
        best_lap = nil,
        runs = 0,
    }
    table.insert(races, race)
    save_races()
    local length = route_length(cps, race.circuit)
    creator_stop("Saved \"" .. race.name .. "\"")
    Sound.play("save")
    show_toast("RACE SAVED", string.format("%s - %d checkpoints, %s", race.name, #cps - 1, format_km(length)), "good")
    log(string.format("saved race '%s' (%d checkpoints, %s)", race.name, #cps, format_km(length)))
end

-- ---------------------------------------------------------------------------
-- Racing
-- ---------------------------------------------------------------------------

local function build_gates(race: Race, laps: number): { number }
    local gates: { number } = {}
    local n = #race.cps
    if race.circuit then
        for _ = 1, laps do
            for i = 2, n do
                table.insert(gates, i)
            end
            table.insert(gates, 1)
        end
    else
        for i = 2, n do
            table.insert(gates, i)
        end
    end
    return gates
end

local function show_gate_blips()
    remove_blips(run.blips)
    local race = run.race
    if race == nil then
        return
    end
    local cur = run.gates[run.gate]
    if cur == nil then
        return
    end
    local is_finish = run.gate == #run.gates
    -- plain coloured map dots: the game's race blip styles also draw their
    -- icon in the world, under our beacon
    local function style(_finish: boolean): number?
        return nil
    end
    local id = add_blip(race.cps[cur], if is_finish then COLOR_RED else COLOR_YELLOW, 1.0, style(is_finish))
    if id ~= nil then
        table.insert(run.blips, id)
    end
    local nxt = run.gates[run.gate + 1]
    if nxt ~= nil then
        local next_finish = run.gate + 1 == #run.gates
        local id2 = add_blip(race.cps[nxt], if next_finish then COLOR_RED else COLOR_WHITE, 0.6, style(next_finish))
        if id2 ~= nil then
            table.insert(run.blips, id2)
        end
    end
    -- the on-screen beacon over the next checkpoint
    Checkpoints.show_gate(race.cps[cur], is_finish)
end

-- Set once the phone app exists: closes it and gives the phone its screen back.
local close_phone_app: (() -> ())? = nil

-- Puts the player's phone away (a race is starting). Tested on 1.0.2.1 and
-- NOT working: pressing input_phone or input_cellphone_cancel
-- (PAD::SET_CONTROL_VALUE_NEXT_FRAME; the phone's UI reads its own input),
-- MOBILE::_DESTROY_MOBILE_PHONE_FOR_PED and _SET_MOBILE_PHONE_STATE_FOR_PED -1.
-- So these are tried in turn, mildest first, each given PHONE_WAIT_S, until
-- vise.gameui.phone.is_open() says it is closed:
--   uiapps     UIAPPS::_CLOSE_ALL_UIAPPS: closes the open UI apps (the phone's screen)
--   item       TASK::_TASK_CLEAR_ITEM_INTERACTION_SECONDARY: ends the held-item
--              interaction the phone runs on (game scripts call it after phone clears)
--   item_now   TASK::_TASK_CLEAR_ITEM_INTERACTION, ending it at once
--   secondary  TASK::CLEAR_PED_SECONDARY_TASK
--   all        _CLOSE_ALL_UIAPPS + _DESTROY_MOBILE_PHONE_FOR_PED + the item clear together
-- The way that worked is saved (phone_close_method) and tried first next
-- time. The log also prints the phone's state before and after each try
-- (phone state, phone task, item interaction) to find out what holds it open.
-- The Racing app gives the screen back first.
local PHONE_METHODS = { "uiapps", "item", "item_now", "secondary", "all" }
local PHONE_WAIT_S = 0.5
local phone_close = {
    active = false,
    order = {} :: { string },
    next = 1,
    method = "", -- the way tried last
    wait = 0.0,
}

local function phone_is_open(): boolean
    local ok, open = pcall(function()
        return vise.gameui.phone.is_open()
    end)
    return ok and open == true
end

-- The phone's state for the log: what the game says holds it out.
local function phone_diag(): string
    local ped = player.ped
    if ped == nil then
        return "no player ped"
    end
    local ok_s, st = pcall(vise.native.call, "MOBILE::_GET_MOBILE_PHONE_STATE_FOR_PED", "h->i32", ped)
    local ok_t, task = pcall(vise.native.call, "PED::IS_PED_RUNNING_MOBILE_PHONE_TASK", "h,b->b", ped, false)
    local ok_a, active = pcall(vise.native.call, "MOBILE::_IS_PED_MOBILE_PHONE_ACTIVE", "h->b", ped)
    local ok_i, item = pcall(vise.native.call, "TASK::IS_PED_RUNNING_TASK_ITEM_INTERACTION", "h,b->b", ped, false)
    local ok_g, ist = pcall(vise.native.call, "TASK::GET_ITEM_INTERACTION_STATE", "h->u32", ped)
    local function v(ok: boolean, x: any): string
        if not ok then
            return "?"
        end
        if type(x) == "number" and x > 65535 then
            return string.format("0x%08X", x)
        end
        return tostring(x)
    end
    return string.format("ui open %s, phone state %s, phone task %s, phone active %s, item interaction %s (state %s)",
        tostring(phone_is_open()), v(ok_s, st), v(ok_t, task), v(ok_a, active), v(ok_i, item), v(ok_g, ist))
end

local function put_phone_away()
    if close_phone_app ~= nil then
        pcall(close_phone_app)
    end
    if phone_is_open() then
        local first = load_value("phone_close_method", "")
        local order: { string } = {}
        if table.find(PHONE_METHODS, first) then
            table.insert(order, first)
        end
        for _, m in ipairs(PHONE_METHODS) do
            if m ~= first then
                table.insert(order, m)
            end
        end
        phone_close.active, phone_close.order, phone_close.next = true, order, 1
        phone_close.method, phone_close.wait = "", 0.0
        log("phone is out at race start: " .. phone_diag())
    end
end

local function native_try(label: string, name: string, sig: string, ...: any)
    local ok, err = pcall(vise.native.call, name, sig, ...)
    if not ok then
        log("phone: " .. label .. " failed: " .. tostring(err))
    end
end

local function try_phone_method(m: string)
    local ped = player.ped
    if ped == nil then
        return
    end
    if m == "uiapps" or m == "all" then
        native_try("_CLOSE_ALL_UIAPPS", "UIAPPS::_CLOSE_ALL_UIAPPS", "->b")
    end
    if m == "item" or m == "all" then
        native_try("_TASK_CLEAR_ITEM_INTERACTION_SECONDARY", "TASK::_TASK_CLEAR_ITEM_INTERACTION_SECONDARY",
            "h,b,b->h", ped, false, false)
    end
    if m == "item_now" or m == "all" then
        native_try("_TASK_CLEAR_ITEM_INTERACTION", "TASK::_TASK_CLEAR_ITEM_INTERACTION", "h,b,b,b->h",
            ped, true, false, false)
    end
    if m == "secondary" then
        native_try("CLEAR_PED_SECONDARY_TASK", "TASK::CLEAR_PED_SECONDARY_TASK", "h->", ped)
    end
    if m == "all" then
        native_try("_DESTROY_MOBILE_PHONE_FOR_PED", "MOBILE::_DESTROY_MOBILE_PHONE_FOR_PED", "h,b,b->", ped, false, false)
    end
end

local function check_phone_away(dt: number)
    if not phone_close.active then
        return
    end
    phone_close.wait -= dt
    if phone_close.wait > 0 then
        return
    end
    if phone_close.method ~= "" then
        log("phone after '" .. phone_close.method .. "': " .. phone_diag())
    end
    if not phone_is_open() then
        if phone_close.method ~= "" then
            log("phone put away for the race (way that worked: " .. phone_close.method .. ")")
            save_setting("phone_close_method", phone_close.method)
        else
            log("phone put away for the race")
        end
        phone_close.active = false
        return
    end
    local m = phone_close.order[phone_close.next]
    if m == nil then
        log("the phone is still out after every way of closing it (" .. table.concat(phone_close.order, ", ") .. ")")
        phone_close.active = false
        return
    end
    phone_close.next += 1
    phone_close.method = m
    phone_close.wait = PHONE_WAIT_S
    log("putting the phone away: trying '" .. m .. "'")
    try_phone_method(m)
end

-- Until GO the car stays put: the freeze is not enough from a mod, so the
-- driving controls are off and the handbrake is on, every tick.
local HOLD_CONTROLS = {
    vise.joaat("input_veh_accelerate"), vise.joaat("input_veh_brake"), vise.joaat("input_veh_car_accelerate"),
    vise.joaat("input_veh_car_brake"), vise.joaat("input_veh_handbrake"), vise.joaat("input_veh_exit"),
    vise.joaat("input_veh_duck"), vise.joaat("input_veh_horn"),
}
local function hold_at_start()
    for _, h in ipairs(HOLD_CONTROLS) do
        pcall(vise.native.call, "PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, h, true)
    end
    local veh = run.frozen
    if veh ~= nil then
        pcall(vise.native.call, "VEHICLE::SET_VEHICLE_HANDBRAKE", "h,b->", veh, true)
        pcall(vise.native.call, "ENTITY::FREEZE_ENTITY_POSITION", "h,b->", veh, true)
    end
end

local function release_start()
    local veh = run.frozen
    if veh ~= nil then
        pcall(vise.native.call, "VEHICLE::SET_VEHICLE_HANDBRAKE", "h,b->", veh, false)
    end
end

-- The camera straight behind the car (GTA V's relative heading and pitch 0).
local function camera_forward()
    pcall(vise.native.call, "CAMERA::_RESET_GAMEPLAY_CAM_HEADING_AND_PITCH", "->")
end

-- The countdown as the overlay draws it: "3", "2", "1", "GO!" (seq changes
-- each time, so the overlay restarts its animation). The game's own big
-- messages queue and animate, so they showed up about a second late (the car
-- moved while "1" was still on screen); they are used only without the overlay.
local countdown_view = { text = "", seq = 0, go = false }

local function show_count(text: string, go: boolean)
    Sound.play(if go then "go" else "count")
    if overlay_on then
        countdown_view.text, countdown_view.go = text, go
        countdown_view.seq += 1
    else
        race_message("big", text, if go or run.race == nil then "" else (run.race :: Race).name, if go then 2 else 1)
    end
end

-- the last whole number the countdown showed (reset for every countdown, so
-- an abort or restart while "3" is up does not swallow the next "3")
local countdown_shown = 0

local function begin_countdown()
    countdown_shown = 0
    -- anything around the start line, and what spawned while it loaded
    local start_cp = if run.race ~= nil then (run.race :: Race).cps[1] else nil
    Traffic.sweep(if start_cp then start_cp.x else nil, if start_cp then start_cp.y else nil,
        if start_cp then start_cp.z else nil)
    mode = "countdown"
    if settings.native_ui and run.race ~= nil then
        Native.hud_start(#run.gates)
    end
    run.countdown = COUNTDOWN_S
    camera_forward()
    if run.race ~= nil then
        objective("Get ready: " .. (run.race :: Race).name)
    end
    status = "Get ready..."
end

-- Starts a race: warps the car to the start line (or lines it up when close),
-- freezes it, then counts down.
local function race_prepare(index: number, laps: number?)
    local race = races[index]
    if race == nil then
        return
    end
    log(string.format("race start requested: '%s' (mode %s, screen fade %s)", race.name, mode,
        if settings.loading_screen then "on" else "off"))
    if mode == "create" then
        status = "Leave the creator first (menu: EXIT WITHOUT SAVING)"
        return
    end
    if player.veh == nil or not player.ok then
        status = "Get in a vehicle to race"
        hint("STREET RACE", "You need a vehicle to race.", 3)
        return
    end
    put_phone_away()
    Native.hud_stop()
    cleanup_run()
    Traffic.start(player.x, player.y, player.z)
    run.race = race
    run.race_index = index
    run.laps = if race.circuit then Math.round(Math.clamp(laps or settings.laps, 1, 10)) else 1
    run.gates = build_gates(race, run.laps)
    run.gate = 1
    run.t = 0.0
    run.lap = 1
    run.lap_start = 0.0
    table.clear(run.splits)
    run.last_delta = nil
    run.delta_timer = 0.0
    run.out_of_car = 0.0
    run.best_lap_this_run = nil

    local start = race.cps[1]
    local veh = player.veh :: string
    run.frozen = veh
    pcall(vise.native.call, "ENTITY::FREEZE_ENTITY_POSITION", "h,b->", veh, true)

    -- always through the game's fade to black (near the start too): the car
    -- is only moved once the screen is black, the phone is away and the
    -- start line has loaded
    mode = "warping"
    warp.target = veh
    warp.x, warp.y, warp.z, warp.h = start.x, start.y, start.z, start.h
    warp.elapsed = 0.0
    warp.ready = 0
    warp.phone_done, warp.area_done, warp.placed, warp.placed_t = false, false, false, 0.0
    warp.revealing, warp.reveal_t = false, 0.0
    warp.fading, warp.covered = false, not settings.loading_screen
    if settings.loading_screen then
        warp.fading = Native.fade_out(FADE_OUT_MS)
        warp.covered = not warp.fading -- the call failed: nothing to wait for
        if not warp.fading then
            log("screen fade: fade-out call failed, going on without it")
        end
    end
    pcall(vise.native.call, "STREAMING::SET_FOCUS_POS_AND_VEL", "v3,v3->", start.x, start.y, start.z, 0.0, 0.0, 0.0)
    local ok_ls, started = pcall(vise.native.call, "STREAMING::LOAD_SCENE_START_SPHERE", "v3,f32,i32->b",
        start.x, start.y, start.z, 60.0, 0)
    warp.scene = ok_ls and started == true
    pcall(vise.native.call, "STREAMING::REQUEST_COLLISION_AT_COORD", "v3->", start.x, start.y, start.z)
    status = "Loading the start line..."

    if not overlay_on then
        hint("STREET RACE", "Loading " .. race.name .. "...", 3)
    end
    show_gate_blips()
    log(string.format("starting '%s' (%d gates, %d laps)", race.name, #run.gates, run.laps))
end

local function race_abort(message: string)
    Native.hud_stop()
    cleanup_run()
    objective(nil)
    mode = "idle"
    run.race = nil
    status = message
end

local function race_finish()
    local race = run.race
    if race == nil then
        return
    end
    local key = lap_key(race, run.laps)
    local prev = race.records[key]
    run.result_time = run.t
    run.result_prev = if prev ~= nil then prev.time else nil
    run.result_record = prev == nil or run.t < prev.time
    if run.result_record then
        local splits: { number } = {}
        for _, s in ipairs(run.splits) do
            table.insert(splits, s)
        end
        race.records[key] = { time = run.t, splits = splits }
    end
    if run.best_lap_this_run ~= nil and (race.best_lap == nil or run.best_lap_this_run < race.best_lap) then
        race.best_lap = run.best_lap_this_run
    end
    race.runs += 1
    save_races()

    cleanup_run()
    objective(nil)
    Native.hud_update(run.t * 1000, #run.gates, #run.gates)
    mode = "finished"
    run.result_timer = FINISH_PANEL_S
    Sound.play(if run.result_record then "record" else "finish")
    local laps_text = if race.circuit then string.format(" (%d laps)", run.laps) else ""
    if run.result_record then
        local body = if run.result_prev ~= nil
            then string.format("%s%s - %s, beats %s by %.2fs", race.name, laps_text, format_time(run.t),
                format_time(run.result_prev), (run.result_prev :: number) - run.t)
            else string.format("%s%s - %s. First record set.", race.name, laps_text, format_time(run.t))
        race_message("big", "NEW RECORD!", body, 6)
    else
        race_message("big", "RACE COMPLETE", string.format("%s%s - %s (record %s, %s)", race.name, laps_text, format_time(run.t),
            format_time(run.result_prev), format_delta(run.t - (run.result_prev :: number))), 6)
    end
    status = "Finished in " .. format_time(run.t)
    log(string.format("finished '%s' in %s%s", race.name, format_time(run.t), if run.result_record then " (record)" else ""))
end

local function pass_gate()
    local race = run.race :: Race
    table.insert(run.splits, run.t)
    local record = race.records[lap_key(race, run.laps)]
    local gate_delta: number? = nil -- this gate against the record's split
    if record ~= nil and record.splits[run.gate] ~= nil then
        run.last_delta = run.t - record.splits[run.gate]
        run.delta_timer = 3.0
        gate_delta = run.last_delta
    end
    local closes_lap = race.circuit and run.gates[run.gate] == 1
    -- lap bookkeeping for circuits: gate on checkpoint 1 closes a lap
    if race.circuit and run.gates[run.gate] == 1 then
        local lap_time = run.t - run.lap_start
        if run.best_lap_this_run == nil or lap_time < (run.best_lap_this_run :: number) then
            run.best_lap_this_run = lap_time
        end
        run.lap_start = run.t
        run.lap += 1
    end
    if run.gate >= #run.gates then
        race_finish() -- (it plays the finish)
        return
    end
    if closes_lap then
        Sound.play(if run.lap == run.laps and run.laps > 1 then "final_lap" else "lap")
    elseif gate_delta ~= nil then
        Sound.play(if (gate_delta :: number) <= 0 then "checkpoint_ahead" else "checkpoint_behind")
    else
        Sound.play("checkpoint")
    end
    run.gate += 1
    show_gate_blips()
    local split = if run.last_delta ~= nil and run.delta_timer > 0
        then "   split " .. format_delta(run.last_delta :: number) else ""
    local lap = if race.circuit then string.format("Lap %d/%d  ", math.min(run.lap, run.laps), run.laps) else ""
    race_message("banner", string.format("CHECKPOINT %d / %d", run.gate - 1, #run.gates), lap .. format_time(run.t) .. split, 2)
    objective(if run.gate == #run.gates then "Cross the finish line"
        else string.format("Drive through checkpoint %d of %d", run.gate, #run.gates))
end

-- Distance in 2D from checkpoint (cx, cy) to the path the car took this tick
-- (ax, ay) -> (bx, by), and how far along that path (0..1) it came closest.
local function path_distance(ax: number, ay: number, bx: number, by: number, cx: number, cy: number): (number, number)
    local vx, vy = bx - ax, by - ay
    local len2 = vx * vx + vy * vy
    local t = 0.0
    if len2 > 1e-6 then
        t = math.clamp(((cx - ax) * vx + (cy - ay) * vy) / len2, 0.0, 1.0)
    end
    return dist2d(ax + vx * t, ay + vy * t, cx, cy), t
end

-- More than this between two ticks is a teleport or a respawn, not driving:
-- only the car's position counts then.
local MAX_PATH_STEP_M = 120.0

-- `dt` is the real time since the last tick (not clamped): a stutter still
-- counts toward the race time, so a hitch cannot set a fake record.
local function tick_race(dt: number)
    local race = run.race
    if race == nil then
        mode = "idle"
        return
    end
    run.t += dt
    Native.hud_update(run.t * 1000, run.gate - 1, #run.gates)
    if run.delta_timer > 0 then
        run.delta_timer -= dt
    end
    if player.veh == nil then
        run.out_of_car += dt
        if run.out_of_car >= OUT_OF_CAR_DNF_S then
            Sound.play("fail")
            hint("DNF", "You left your vehicle for too long.", 4)
            race_abort("DNF: out of the vehicle")
            return
        end
    else
        run.out_of_car = 0.0
    end
    if not player.ok then
        return
    end
    local c = race.cps[run.gates[run.gate]]
    if c == nil then
        return
    end
    -- the path driven since the last tick
    local ax, ay, az = player.x, player.y, player.z
    if run.prev_ok and dist2d(run.px, run.py, player.x, player.y) <= MAX_PATH_STEP_M then
        ax, ay, az = run.px, run.py, run.pz
    end
    run.px, run.py, run.pz, run.prev_ok = player.x, player.y, player.z, true
    local d, t = path_distance(ax, ay, player.x, player.y, c.x, c.y)
    local z = az + (player.z - az) * t -- height at the closest point
    local within = d <= race.radius and math.abs(z - c.z) <= math.max(8.0, race.radius)
    if within then
        pass_gate()
    end
end

local function tick_warp(dt: number)
    hold_at_start()
    warp.elapsed += dt
    local target = warp.target
    if target == nil or not Helpers.entity_exists(target) then
        race_abort("Race cancelled: vehicle gone")
        return
    end

    -- 1. the phone goes away (or the wait for it runs out)
    if not warp.phone_done and (not phone_close.active or warp.elapsed >= LOAD_PHONE_S) then
        warp.phone_done = true
        if phone_close.active then
            log("loading: going on with the phone still out")
        end
    end

    -- 2. the start line streams in
    if not warp.area_done then
        pcall(vise.native.call, "STREAMING::REQUEST_COLLISION_AT_COORD", "v3->", warp.x, warp.y, warp.z)
        local scene_loaded = true
        if warp.scene then
            local ok_l, loaded = pcall(vise.native.call, "STREAMING::IS_LOAD_SCENE_LOADED", "->b")
            scene_loaded = ok_l and loaded == true
        end
        local ok_c, col = pcall(vise.native.call, "ENTITY::HAS_COLLISION_LOADED_AROUND_POSITION", "v3->b",
            warp.x, warp.y, warp.z)
        if scene_loaded and ok_c and col == true then
            warp.ready += 1
        else
            warp.ready = 0
        end
        if (warp.elapsed >= 0.2 and warp.ready >= 3) or warp.elapsed >= STREAM_TIMEOUT_S then
            warp.area_done = true
        end
    end

    -- the game's fade to black (with a timeout: a fade that never reports
    -- must not hold the race)
    if not warp.covered then
        if Native.faded_out() then
            warp.covered = true
        elseif warp.elapsed >= FADE_OUT_MS / 1000 + FADE_WAIT_S then
            warp.covered = true
            log("screen fade: the game never reported black, going on")
        end
    end

    -- 3. the car goes on the start line (behind the black screen)
    if not warp.placed and warp.phone_done and warp.area_done and warp.covered then
        Helpers.teleport_entity(target, warp.x, warp.y, warp.z + 0.6, warp.h)
        pcall(vise.native.call, "VEHICLE::SET_VEHICLE_ON_GROUND_PROPERLY", "h,b,i32,b->b", target, true, 0, true)
        pcall(vise.native.call, "VEHICLE::SET_VEHICLE_FORWARD_SPEED", "h,f32,b->", target, 0.0, false)
        stop_streaming()
        Traffic.sweep(warp.x, warp.y, warp.z)
        warp.placed = true
        warp.placed_t = warp.elapsed
    end

    -- 4. it settles, the camera swings behind it, then the countdown
    local settle = 0.0
    if warp.placed then
        camera_forward()
        settle = math.clamp((warp.elapsed - warp.placed_t) / LOAD_SETTLE_S, 0.0, 1.0)
    end

    if settle >= 1.0 and not warp.revealing then
        warp.revealing, warp.reveal_t = true, warp.elapsed
        if warp.fading then
            Native.fade_in(FADE_IN_MS)
            unfade_arm()
        end
    end
    -- ...and only then the countdown, so "3" is never under the black screen
    local reveal_s = if warp.fading then FADE_IN_MS / 1000 else 0.0
    if warp.revealing and (warp.elapsed - warp.reveal_t >= reveal_s + FADE_WAIT_S
        or (warp.elapsed - warp.reveal_t >= reveal_s and (not warp.fading or Native.faded_in()))) then
        warp.fading = false
        begin_countdown()
    end
end

local function tick_countdown(dt: number)
    hold_at_start()
    camera_forward()
    if run.race ~= nil then
        Native.hud_update(0, 0, #run.gates) -- the timer waits for GO
    end
    run.countdown -= dt
    local n = math.ceil(run.countdown)
    if n > 0 and n ~= countdown_shown then
        countdown_shown = n
        show_count(tostring(n), false)
    end
    if run.countdown <= 0 then
        countdown_shown = 0
        show_count("GO!", true)
        objective(string.format("Drive through checkpoint 1 of %d", #run.gates))
        release_start()
        unfreeze()
        mode = "racing"
        run.t = 0.0
        run.lap_start = 0.0
        run.prev_ok = false
        status = "GO!"
    end
end

-- ---------------------------------------------------------------------------
-- Work queued by the overlay window (render thread) for the tick thread
-- ---------------------------------------------------------------------------

local queue: { () -> () } = {}
local function later(fn: () -> ())
    table.insert(queue, fn)
end

-- ---------------------------------------------------------------------------
-- Tick
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- Pop-up menu (lib/race_menu.luau): F2 opens it, F3 on the race list
-- ---------------------------------------------------------------------------

local RaceMenu = require("racing/race_menu")({
    settings = settings,
    save_setting = save_setting,
    Math = Math,
    log = log,
    draft = draft,
    run = run,
    races = races,
    creator_add = creator_add,
    creator_save = creator_save,
    creator_start = creator_start,
    creator_stop = creator_stop,
    creator_toggle_type = creator_toggle_type,
    creator_undo = creator_undo,
    race_prepare = race_prepare,
    race_abort = race_abort,
    show_toast = show_toast,
    save_races = save_races,
    format_km = format_km,
    format_time = format_time,
    route_length = route_length,
    best_record = best_record,
    lap_key = lap_key,
    GameUI = GameUI,
    hint = hint,
    overlay = function(): boolean
        return overlay_on
    end,
    MIN_RADIUS = MIN_RADIUS,
    MAX_RADIUS = MAX_RADIUS,
    mode = function(): string
        return mode
    end,
    set_fonts = function(on: boolean)
        Theme.init(on, log)
    end,
    cycle_screen = cycle_screen,
})
local menu = RaceMenu.menu
local MENU_ROWS: number = RaceMenu.MENU_ROWS
local tick_menu: (number) -> () = RaceMenu.tick_menu
local toggle_menu: (string?) -> () = RaceMenu.toggle_menu

-- The overlay (lib/race_ui.luau): menu, toasts and beacons.
local RaceUI = require("racing/race_ui")({
    Theme = Theme,
    CP = Checkpoints,
    settings = settings,
    menu = menu,
    MENU_ROWS = MENU_ROWS,
    player = player,
    toast = toast,
    TOAST_S = TOAST_S,
    dist2d = dist2d,
    countdown = countdown_view, -- 3, 2, 1, GO! on the overlay
    log = log,
    -- the live mode the overlay reads
    state = function(): string
        return mode
    end,
})

-- The Racing app on the game's phone (lib/racing/race_phone.luau): F3 while
-- the phone is up shows it over the phone's screen.
local RacePhone = require("racing/race_phone")({
    races = races,
    settings = settings,
    format_time = format_time,
    format_km = format_km,
    route_length = route_length,
    best_record = best_record,
    lap_key = lap_key,
    log = log,
    save_setting = save_setting,
    MIN_RADIUS = MIN_RADIUS,
    MAX_RADIUS = MAX_RADIUS,
    creating = function()
        return mode == "create"
    end,
    creator_cancel = function()
        creator_stop("Creator cancelled")
    end,
    creator_start = creator_start,
    race_prepare = race_prepare,
})
close_phone_app = RacePhone.close_now

-- The race creator's on-screen help and controller controls
-- (lib/racing/race_creator_hud.luau).
local CreatorHud = require("racing/race_creator_hud")({
    state = function()
        return {
            count = #draft.cps,
            circuit = draft.circuit,
            length = format_km(route_length(draft.cps, draft.circuit)),
            in_vehicle = player.ok and player.veh ~= nil,
            need = if draft.circuit then 3 else 2,
        }
    end,
    add = function()
        creator_add()
    end,
    undo = function()
        creator_undo()
    end,
    toggle = function()
        creator_toggle_type()
    end,
    save = function()
        creator_save()
    end,
    cancel = function()
        creator_stop("Creator cancelled")
        show_toast("CREATOR CLOSED", "Nothing was saved", "warn")
    end,
    busy = function()
        return menu.open == true or RacePhone.visible()
    end,
    log = log,
})


local was_available = false

vise.on_tick(function(dt: number)
    if not vise.native.available() then
        was_available = false
        return
    end
    if not was_available then
        was_available = true
        log(string.format("ready: %d saved races (F2 opens the menu)", #races))
        -- clear the world objective marker an earlier test left standing
        -- (a zero key makes the game remove it)
        pcall(vise.native.call, "HUD::_SET_WORLD_OBJECTIVE_MARKER", "u32,u32,u32,v3->", 0, 0, 0, 0, 0, 0)
        local ui_ok, ui_on = pcall(function()
            return (vise.ui :: any).available()
        end)
        if ui_ok and ui_on == false then
            log("WARNING: the VISE overlay is off, so the menu, banners and race HUD cannot be drawn. "
                .. "Set enable_overlay = true in bin/vise.ini and restart the game.")
        end
    end
    local step = Math.clamp(dt, 0.0, 0.25)
    if toast.time > 0 then
        toast.time -= step
    end

    local ui_ok, ui_on = pcall(function()
        return (vise.ui :: any).available()
    end)
    overlay_on = not ui_ok or ui_on ~= false
    refresh_player()
    GameUI.update()
    Checkpoints.tick(step)

    -- pop-up menu: F2 opens / closes it, F3 opens the race list; with the
    -- phone up, F3 opens the Racing app on the phone instead
    local key = vise.input.just_pressed
    if key(KEY_RACES) and RacePhone.phone_open() then
        if menu.open then
            toggle_menu(nil)
        end
        if RacePhone.visible() then
            RacePhone.close()
        else
            RacePhone.open()
        end
    elseif key(KEY_MENU_TOGGLE) then
        toggle_menu(nil)
    elseif key(KEY_RACES) then
        toggle_menu("races")
    end
    RacePhone.tick(step)
    check_phone_away(step)
    CreatorHud.tick(step, mode == "create")
    tick_menu(step)
    RaceUI.tick(step)

    -- quick keys (menu open or closed)
    if mode == "create" then
        if key(KEY_ADD) then
            CreatorHud.keyboard_used()
            creator_add()
        elseif key(KEY_UNDO) then
            CreatorHud.keyboard_used()
            creator_undo()
        elseif key(KEY_TYPE) then
            CreatorHud.keyboard_used()
            creator_toggle_type()
        elseif key(KEY_SAVE) then
            CreatorHud.keyboard_used()
            creator_save()
        elseif key(KEY_ABORT) then
            creator_stop("Creator cancelled")
        end
    elseif mode == "warping" or mode == "countdown" or mode == "racing" then
        if key(KEY_ABORT) then
            race_abort("Race aborted")
        elseif key(KEY_RESTART) then
            race_prepare(run.race_index, run.laps)
        end
    elseif mode == "finished" then
        if key(KEY_RESTART) then
            race_prepare(run.race_index, run.laps)
        end
    end

    -- overlay button work
    if #queue > 0 then
        local jobs = queue
        queue = {}
        for _, job in ipairs(jobs) do
            local ok, err = pcall(job)
            if not ok then
                log("action failed: " .. tostring(err))
            end
        end
    end

    if mode == "warping" or mode == "countdown" or mode == "racing" then
        Traffic.tick(step)
    end
    unfade_tick(step)
    if mode == "warping" then
        tick_warp(step)
    elseif mode == "countdown" then
        tick_countdown(step)
    elseif mode == "racing" then
        tick_race(math.max(dt, 0.0)) -- real time: the race clock must not lose a stutter
    elseif mode == "finished" then
        run.result_timer -= step
        if run.result_timer <= 0 then
            Native.hud_stop()
            mode = "idle"
        end
    end
end)

if type(vise.on_unload) == "function" then
    vise.on_unload(function(_reason: string)
        cleanup_run()
        Native.hud_stop()
        Checkpoints.clear_all()
        Traffic.stop()
        RacePhone.unload()
        GameUI.close_all()
    end)
end

-- ---------------------------------------------------------------------------
-- HUD (lib/race_ui.luau; render thread: cached state only, no native calls)
-- ---------------------------------------------------------------------------

local hud_error_logged = false

vise.ui.on_hud(function()
    -- the overlay's real size, straight from VISE (0.4.0+), else the setting
    local vs = (vise.ui :: any).viewport_size
    if type(vs) == "function" then
        local okv, vw, vh = pcall(vs)
        if okv and type(vw) == "number" and type(vh) == "number" and vw > 0 and vh > 0 then
            Theme.set_canvas(vw, vh)
        end
    end
    local okp, perr = pcall(RacePhone.draw)
    if not okp and not hud_error_logged then
        hud_error_logged = true
        log("phone app draw failed: " .. tostring(perr))
    end
    local ok, err = pcall(RaceUI.draw)
    if not ok and not hud_error_logged then
        hud_error_logged = true -- once: the overlay keeps trying every frame
        log("overlay draw failed: " .. tostring(err))
    end
end)

-- ---------------------------------------------------------------------------
-- Overlay window (VISE menu)
-- ---------------------------------------------------------------------------

local confirm_delete = 0

vise.ui.on_menu(function()
    -- the race overlay's palette on the mouse window
    vise.ui.push_color("title_bg", 0.20, 0.06, 0.22, 0.97)
    vise.ui.push_color("border", 1.00, 0.24, 0.62, 0.85)
    vise.ui.push_color("text", 0.97, 0.95, 1.00, 1.00)
    vise.ui.push_color("button", 0.30, 0.10, 0.36, 0.92)
    vise.ui.push_color("button_hover", 1.00, 0.24, 0.62, 0.95)
    vise.ui.window("Street Race Creator", function()
        vise.ui.text("Status: " .. status)
        vise.ui.separator()

        local v, changed = vise.ui.checkbox("Checkpoint beacons (on-screen marker + distance)", settings.beacons)
        if changed then
            settings.beacons = v
            save_setting("beacons", v)
        end
        v, changed = vise.ui.checkbox("Sound effects", settings.sounds)
        if changed then
            settings.sounds = v
            save_setting("sounds", v)
        end
        v, changed = vise.ui.checkbox("Fade to black before a race (game's own fade)", settings.loading_screen)
        if changed then
            settings.loading_screen = v
            save_setting("loading_screen", v)
        end
        v, changed = vise.ui.checkbox("Game's own race HUD (timer, countdown, banners)", settings.native_ui)
        if changed then
            settings.native_ui = v
            save_setting("native_ui", v)
        end
        vise.ui.text("Screen size (LarpCity's output resolution): " .. settings.screen)
        for _, size in ipairs(SCREEN_SIZES) do
            if vise.ui.button(size) then
                later(function()
                    settings.screen = size
                    save_setting("screen", size)
                    apply_screen(size)
                end)
            end
            vise.ui.same_line()
        end
        vise.ui.text("")
        v, changed = vise.ui.checkbox("Inter typeface in the race overlay", settings.fonts)
        if changed then
            settings.fonts = v
            save_setting("fonts", v)
            later(function()
                Theme.init(v, log)
            end)
        end
        local laps = vise.ui.slider_int("Laps for circuits", settings.laps, 1, 10)
        if laps ~= settings.laps then
            settings.laps = laps
            save_setting("laps", laps)
        end

        vise.ui.separator()
        vise.ui.text("CREATOR")
        local radius = vise.ui.slider_float("Checkpoint size (m)", settings.radius, MIN_RADIUS, MAX_RADIUS)
        if math.abs(radius - settings.radius) > 0.01 then
            settings.radius = radius
            save_setting("radius", radius)
        end
        if mode == "create" then
            vise.ui.text(string.format("%s, %d checkpoints, %s", if draft.circuit then "Circuit" else "Sprint",
                math.max(#draft.cps - 1, 0), format_km(route_length(draft.cps, draft.circuit))))
            if vise.ui.button("Add checkpoint") then
                later(creator_add)
            end
            vise.ui.same_line()
            if vise.ui.button("Undo") then
                later(creator_undo)
            end
            vise.ui.same_line()
            if vise.ui.button(if draft.circuit then "Make sprint" else "Make circuit") then
                later(creator_toggle_type)
            end
            if vise.ui.button("Save race") then
                later(creator_save)
            end
            vise.ui.same_line()
            if vise.ui.button("Cancel") then
                later(function()
                    creator_stop("Creator cancelled")
                end)
            end
        elseif vise.ui.button("Create a new race") then
            later(creator_start)
        end

        if mode == "warping" or mode == "countdown" or mode == "racing" then
            vise.ui.separator()
            if vise.ui.button("Abort race") then
                later(function()
                    race_abort("Race aborted")
                end)
            end
        end

        vise.ui.separator()
        vise.ui.text(string.format("SAVED RACES (%d)", #races))
        for i, race in ipairs(races) do
            local best, which = best_record(race)
            local rec = format_time(best)
            if race.circuit and which ~= nil then
                rec = rec .. " (" .. which .. " lap" .. (if which == "1" then "" else "s") .. ")"
            end
            vise.ui.text(string.format("%d. %s  [%s, %d cps, %s]  Best: %s  Runs: %d", i, race.name,
                if race.circuit then "circuit" else "sprint", #race.cps - 1,
                format_km(route_length(race.cps, race.circuit)), rec, race.runs))
            local index = i
            if vise.ui.button("Race " .. i) then
                later(function()
                    race_prepare(index, settings.laps)
                end)
            end
            vise.ui.same_line()
            if vise.ui.button("Reset records " .. i) then
                later(function()
                    race.records = {}
                    race.best_lap = nil
                    save_races()
                    status = "Records cleared for " .. race.name
                end)
            end
            vise.ui.same_line()
            if confirm_delete == i then
                if vise.ui.button("Really delete " .. i .. "?") then
                    confirm_delete = 0
                    later(function()
                        local at = table.find(races, race)
                        if at ~= nil then
                            table.remove(races, at)
                            save_races()
                            status = "Deleted \"" .. race.name .. "\""
                        end
                    end)
                end
            elseif vise.ui.button("Delete " .. i) then
                confirm_delete = i
            end
        end
    end, { x = 840, y = 56, w = 560, h = 520 })
    vise.ui.pop_color(5)
end)

return true
