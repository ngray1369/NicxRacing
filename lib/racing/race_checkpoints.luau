--!nonstrict
-- Checkpoint beacons for street_race_creator.luau (GTA VI 1.0.2.1, VISE ABI 1.1)
--
-- Keeps the list of points the overlay marks on screen (the next checkpoint
-- while racing, the start line in the creator) and reads the final rendered
-- camera each tick, so lib/race_ui.luau can project the beacons onto the
-- screen without calling natives while it draws. Every native call is behind
-- pcall and happens on the tick.

type Point = { x: number, y: number, z: number }

local CP = {}

local ROT_ORDER_ZYX = 2

local settings: any = {}
local log: (string) -> () = function(_m: string) end

-- What the overlay draws (read on the render thread; written here only).
-- kind: "next" | "finish" | "start"
CP.beacons = {} :: { { x: number, y: number, z: number, kind: string } }

-- Camera basis for projection (render thread reads it).
CP.cam = {
    ok = false,
    x = 0.0, y = 0.0, z = 0.0,
    fx = 0.0, fy = 1.0, fz = 0.0, -- forward
    rx = 1.0, ry = 0.0, -- right (no roll: z = 0)
    ux = 0.0, uy = 0.0, uz = 1.0, -- up
    tan_half = 0.5, -- tan(vertical fov / 2)
}

local cam_source = "final" -- "final" | "gameplay" | "none"

-- The camera a script can read is the one of the frame just finished; the
-- frame on screen when the overlay draws is one step further (measured in
-- game: the yaw moves up to ~0.1 rad per 30 fps frame, ~200 px). So the
-- camera is carried forward by its own last step, LEAD_FRAMES times.
local LEAD_FRAMES = 1.0
local MAX_TURN_STEP = 0.5 -- rad per frame; more is a cut or a teleport: no prediction
local MAX_MOVE_STEP = 15.0 -- metres per frame; same
local prev = { ok = false, x = 0.0, y = 0.0, z = 0.0, pitch = 0.0, yaw = 0.0 }
local raw_cam = { x = 0.0, y = 0.0, z = 0.0, fx = 0.0, fy = 1.0, fz = 0.0, rx = 1.0, ry = 0.0,
    ux = 0.0, uy = 0.0, uz = 1.0, tan_half = 0.5 }

-- Heights of the beacon and of the bottom of its stem above a checkpoint.
CP.LIFT, CP.STEM = 4.0, 0.8

-- Where the game itself draws each beacon point this frame, in the 1920 x
-- 1080 design space (GRAPHICS::GET_SCREEN_COORD_FROM_WORLD_COORD: it uses the
-- camera exactly as rendered, roll and shake included), carried forward one
-- frame by its last on-screen step. CP.screen[i] matches CP.beacons[i]:
-- { ok, x, y, gok, gx, gy } (g = the stem's foot); nil when the game had none.
CP.screen = {} :: { any }
local w2s_failed = false
local screen_prev: { [number]: any } = {}

local function game_w2s(x: number, y: number, z: number): (boolean, number, number)
    if w2s_failed then
        return false, 0, 0
    end
    local bx, by = buffer.create(4), buffer.create(4)
    local ok, on = pcall(vise.native.call, "GRAPHICS::GET_SCREEN_COORD_FROM_WORLD_COORD", "v3,buf,buf->b", x, y, z, bx, by)
    if not ok then
        w2s_failed = true
        log("game world-to-screen unavailable (" .. tostring(on) .. "); beacons use the camera maths")
        return false, 0, 0
    end
    if on ~= true then
        return false, 0, 0
    end
    return true, buffer.readf32(bx, 0) * 1920, buffer.readf32(by, 0) * 1080
end

local function lead(i: number, key: string, ok: boolean, x: number, y: number): (number, number)
    local p = screen_prev[i]
    local px, py = if p then p[key .. "x"] else nil, if p then p[key .. "y"] else nil
    local nx, ny = x, y
    if ok and px ~= nil then
        local dx, dy = x - px, y - py
        if math.abs(dx) < 500 and math.abs(dy) < 300 then
            nx, ny = x + dx * LEAD_FRAMES, y + dy * LEAD_FRAMES
        end
    end
    return nx, ny
end

-- temporary: how far the camera maths lands from the game's own projection
local diag = { max = 0.0, n = 0, t = 0.0, lines = 0 }

local function update_screen(dt: number)
    local targets = #CP.beacons
    for i = 1, targets do
        local b = CP.beacons[i]
        local key = string.format("%.1f|%.1f", b.x, b.y)
        if screen_prev[i] ~= nil and screen_prev[i].key ~= key then
            screen_prev[i] = nil -- a new checkpoint: no step to carry
        end
        local ok, x, y = game_w2s(b.x, b.y, b.z + CP.LIFT)
        local gok, gx, gy = game_w2s(b.x, b.y, b.z + CP.STEM)
        if ok and diag.lines < 25 then
            local c = raw_cam
            local dx, dy, dz = b.x - c.x, b.y - c.y, b.z + CP.LIFT - c.z
            local zf = dx * c.fx + dy * c.fy + dz * c.fz
            if zf > 0.5 then
                local xr = dx * c.rx + dy * c.ry
                local yu = dx * c.ux + dy * c.uy + dz * c.uz
                local mx = 960 + xr / (zf * c.tan_half * (16 / 9)) * 960
                local my = 540 - yu / (zf * c.tan_half) * 540
                diag.max = math.max(diag.max, math.abs(mx - x), math.abs(my - y))
                diag.n += 1
            end
        end
        local lx, ly = lead(i, "", ok, x, y)
        local lgx, lgy = lead(i, "g", gok, gx, gy)
        CP.screen[i] = { ok = ok, x = lx, y = ly, gok = gok, gx = lgx, gy = lgy }
        screen_prev[i] = if ok or gok then { key = key, x = if ok then x else nil, y = if ok then y else nil,
            gx = if gok then gx else nil, gy = if gok then gy else nil } else nil
    end
    for i = targets + 1, #CP.screen do
        CP.screen[i] = nil
        screen_prev[i] = nil
    end
    diag.t += dt
    if diag.t >= 2.0 then
        if diag.n > 0 and diag.lines < 25 then
            diag.lines += 1
            log(string.format("beacon_probe camera maths vs game projection over %d frames: worst %.1f design px", diag.n, diag.max))
        end
        diag.t, diag.max, diag.n = 0.0, 0.0, 0
    end
end

-- Smallest signed difference between two angles (radians).
local function angle_diff(a: number, b: number): number
    local d = (a - b) % (2 * math.pi)
    if d > math.pi then
        d -= 2 * math.pi
    end
    return d
end

function CP.init(s: any, logger: (string) -> ())
    settings = s
    log = logger
end

-- ---------------------------------------------------------------------------
-- Beacon targets
-- ---------------------------------------------------------------------------

-- The next gate `c` of a race (the finish when `finish`).
function CP.show_gate(c: Point, finish: boolean)
    table.clear(CP.beacons)
    table.insert(CP.beacons, { x = c.x, y = c.y, z = c.z, kind = if finish then "finish" else "next" })
end

function CP.clear_race()
    table.clear(CP.beacons)
end

-- The creator's start line.
function CP.show_draft(cps: { Point })
    table.clear(CP.beacons)
    if #cps > 0 then
        table.insert(CP.beacons, { x = cps[1].x, y = cps[1].y, z = cps[1].z, kind = "start" })
    end
end

function CP.clear_draft()
    table.clear(CP.beacons)
end

function CP.clear_all()
    table.clear(CP.beacons)
end

-- ---------------------------------------------------------------------------
-- Camera (for the overlay's projection)
-- ---------------------------------------------------------------------------

local function read_camera(): (boolean, number, number, number, number, number, number)
    local prefix = if cam_source == "final" then "CAMERA::GET_FINAL_RENDERED_CAM_" else "CAMERA::GET_GAMEPLAY_CAM_"
    local ok_c, x, y, z = pcall(vise.native.call, prefix .. "COORD", "->v3")
    local ok_r, pitch, _roll, yaw = pcall(vise.native.call, prefix .. "ROT", "i32->v3", ROT_ORDER_ZYX)
    local ok_f, fov = pcall(vise.native.call, prefix .. "FOV", "->f32")
    if not (ok_c and ok_r and ok_f) or type(x) ~= "number" or type(pitch) ~= "number" or type(fov) ~= "number" then
        return false, 0, 0, 0, 0, 0, 0
    end
    return true, x, y, z, pitch, yaw, fov
end

local function update_camera()
    if cam_source == "none" then
        CP.cam.ok = false
        return
    end
    local ok, x, y, z, pitch, yaw, fov = read_camera()
    if not ok then
        if cam_source == "final" then
            cam_source = "gameplay"
            log("final rendered camera unreadable; beacons use the gameplay camera")
        else
            cam_source = "none"
            log("camera unreadable; checkpoint beacons are off")
        end
        CP.cam.ok = false
        return
    end
    -- 1.0.2.1 camera rotations are radians and the fov is vertical degrees
    -- (checked against GRAPHICS::GET_SCREEN_COORD_FROM_WORLD_COORD in game)
    if math.abs(yaw) > 6.4 or math.abs(pitch) > 1.6 then
        pitch, yaw = math.rad(pitch), math.rad(yaw)
    end
    if fov > 0.2 and fov < 3.2 then
        fov = math.deg(fov)
    end
    if fov < 10 or fov > 130 then
        fov = 55
    end
    -- carry the camera forward by its last step (one frame late otherwise)
    local raw_x, raw_y, raw_z, raw_pitch, raw_yaw = x, y, z, pitch, yaw
    if prev.ok then
        local dyaw, dpitch = angle_diff(yaw, prev.yaw), pitch - prev.pitch
        local dx, dy, dz = x - prev.x, y - prev.y, z - prev.z
        if math.abs(dyaw) < MAX_TURN_STEP and math.abs(dpitch) < MAX_TURN_STEP
            and dx * dx + dy * dy + dz * dz < MAX_MOVE_STEP * MAX_MOVE_STEP then
            yaw += dyaw * LEAD_FRAMES
            pitch = math.clamp(pitch + dpitch * LEAD_FRAMES, -1.55, 1.55)
            x, y, z = x + dx * LEAD_FRAMES, y + dy * LEAD_FRAMES, z + dz * LEAD_FRAMES
        end
    end
    prev.ok = true
    prev.x, prev.y, prev.z, prev.pitch, prev.yaw = raw_x, raw_y, raw_z, raw_pitch, raw_yaw
    -- the unpredicted camera, for the comparison log
    do
        local rcp, rsp = math.cos(raw_pitch), math.sin(raw_pitch)
        local rcy, rsy = math.cos(raw_yaw), math.sin(raw_yaw)
        local r = raw_cam
        r.x, r.y, r.z = raw_x, raw_y, raw_z
        r.fx, r.fy, r.fz = -rsy * rcp, rcy * rcp, rsp
        r.rx, r.ry = rcy, rsy
        r.ux, r.uy, r.uz = rsy * rsp, -rcy * rsp, rcp
        r.tan_half = math.tan(math.rad(fov) * 0.5)
    end
    local cp, sp = math.cos(pitch), math.sin(pitch)
    local cy, sy = math.cos(yaw), math.sin(yaw)
    local cam = CP.cam
    cam.x, cam.y, cam.z = x, y, z
    cam.fx, cam.fy, cam.fz = -sy * cp, cy * cp, sp
    cam.rx, cam.ry = cy, sy
    cam.ux, cam.uy, cam.uz = sy * sp, -cy * sp, cp
    cam.tan_half = math.tan(math.rad(fov) * 0.5)
    cam.ok = true
end

-- Camera-space position of a world point: (right, up, forward) in metres.
-- Pure maths on the cached camera: safe on the render thread.
function CP.to_camera(px: number, py: number, pz: number): (number, number, number)
    local c = CP.cam
    local dx, dy, dz = px - c.x, py - c.y, pz - c.z
    return dx * c.rx + dy * c.ry, dx * c.ux + dy * c.uy + dz * c.uz, dx * c.fx + dy * c.fy + dz * c.fz
end

function CP.tick(dt: number)
    if settings.beacons ~= false and #CP.beacons > 0 then
        update_camera()
        update_screen(dt)
    else
        CP.cam.ok = false
        prev.ok = false -- no stale step when the beacon comes back
        table.clear(CP.screen)
        table.clear(screen_prev)
    end
end

return CP
