--!nonstrict
-- Empty roads while racing (street_race_creator.luau, GTA VI 1.0.2.1).
--
--   Traffic.start()  when a race is picked
--   Traffic.sweep()  at the countdown (after the warp to the start line)
--   Traffic.tick()   every frame of the race
--   Traffic.stop()   when the race ends or is aborted: traffic comes back
--
-- How the game empties its own roads (its worldevents script, per the
-- vi-natives research): the ambient traffic range multiplier is held at 0
-- every frame, and _CLEAR_AMBIENT_VEHICLE_POPULATION is called while it is 0.
-- On top of that the density multipliers (moving and parked) are held at 0,
-- and the clear is repeated for a moment after the start and the warp so cars
-- that were still settling go too. Cleanup uses the game's own reset.

local Traffic = {}

local CLEAR_AREA_M = 250.0 -- radius of the CLEAR_AREA sweeps
local CLEAR_EVERY_S = 0.25 -- seconds between clears while a sweep runs
local SWEEP_S = 2.0 -- how long a sweep repeats the clear

local active = false
local sweep_left = 0.0
local sweep_acc = 0.0
local failed: { [string]: boolean } = {}

local function call(name: string, sig: string, ...: any): boolean
    local ok, err = pcall(vise.native.call, name, sig, ...)
    if not ok and not failed[name] then
        failed[name] = true
        vise.log("street_race: traffic native failed: " .. name .. " (" .. tostring(err) .. ")")
    end
    return ok
end

local function hold_empty()
    call("VEHICLE::SET_AMBIENT_VEHICLE_RANGE_MULTIPLIER_THIS_FRAME", "f32->", 0.0)
    call("VEHICLE::SET_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", 0.0)
    call("VEHICLE::SET_RANDOM_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", 0.0)
    call("VEHICLE::_SET_VEHICLE_DENSITY_MULTIPLIER_ON_ROADS_THIS_FRAME", "f32->", 0.0)
    call("VEHICLE::SET_PARKED_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", 0.0)
end

-- Removes what stands in the area, cars in view included (the ambient clear
-- leaves those). Same call shape as VISE's chaos_sandbox "clear area".
local function clear_area(x: number?, y: number?, z: number?)
    if x == nil or y == nil or z == nil then
        return
    end
    local ok = call("MISC::CLEAR_AREA", "v3,f32,u64->", x, y, z, CLEAR_AREA_M, "0x0000000000000000")
    vise.log(string.format("street_race: cleared %.0f m around %.0f, %.0f (%s)", CLEAR_AREA_M, x, y,
        if ok then "ok" else "failed"))
end

local function begin_sweep()
    sweep_left, sweep_acc = SWEEP_S, CLEAR_EVERY_S -- clears on the next tick
end

function Traffic.start(x: number?, y: number?, z: number?)
    active = true
    clear_area(x, y, z)
    call("VEHICLE::_SET_VEHICLE_DENSITY_MULTIPLIER_CAP", "f32->", 0.0)
    hold_empty()
    call("VEHICLE::_CLEAR_AMBIENT_VEHICLE_POPULATION", "->")
    begin_sweep()
end

function Traffic.sweep(x: number?, y: number?, z: number?)
    if active then
        clear_area(x, y, z)
        begin_sweep()
    end
end

function Traffic.tick(dt: number?)
    if not active then
        return
    end
    hold_empty()
    if sweep_left > 0 then
        local step = dt or (1 / 30)
        sweep_left -= step
        sweep_acc += step
        if sweep_acc >= CLEAR_EVERY_S then
            sweep_acc = 0.0
            call("VEHICLE::_CLEAR_AMBIENT_VEHICLE_POPULATION", "->")
        end
    end
end

function Traffic.stop()
    if not active then
        return
    end
    active = false
    sweep_left = 0.0
    call("VEHICLE::_CLEAR_AMBIENT_VEHICLE_RANGE_MULTIPLIER", "->")
    call("VEHICLE::_SET_VEHICLE_DENSITY_MULTIPLIER_CAP", "f32->", 1.0)
end

return Traffic
