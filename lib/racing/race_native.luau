-- Native GTA VI UI pieces for street_race_creator.luau (tested on 1.0.2.1):
--   notice(kind, ...)  the game's own HUD messages through VISE's game UI
--                      bridge: "big" (centre) and "banner" both answer with an
--                      id ("toast" fails on this build)
--   objective(text)    the game's objective line at the bottom of the screen.
--                      The game only prints text from its own text labels, so
--                      the words are lent to one label for a moment; the game
--                      copies them when the objective is set, then the label is
--                      given back.
local GameUI = require("game_ui")

local Native = {}

local OBJECTIVE_LABEL = vise.joaat("INTERACT_GREET")

local function words(s: string): buffer
    local b = buffer.create(#s + 1)
    buffer.writestring(b, 0, s)
    return b
end

-- A native HUD message. Returns true when the game took it.
function Native.notice(kind: string, title: string, body: string?, seconds: number?): boolean
    local ok, id = pcall(GameUI.notice, kind, title, body or "", { seconds = seconds or 3 })
    return ok and type(id) == "number"
end

-- Shows `text` as the objective line; `ms` = -1 keeps it until cleared.
function Native.objective(text: string, ms: number?): boolean
    if not vise.native.available() then
        return false
    end
    local ok, shown = pcall(vise.native.call, "VISE::_SET_TEXT_LABEL", "u32,buf->b", OBJECTIVE_LABEL, words(text))
    if not ok or shown ~= true then
        return false
    end
    local done = false
    local okt, t = pcall(vise.native.call, "HUD::_CREATE_LOCALIZED_TEXT", "i32,u32,u64->u64", 0, OBJECTIVE_LABEL, 0)
    if okt then
        local ok_set = pcall(vise.native.call, "UILOG::UILOG_SET_CACHED_OBJECTIVE", "u64->", t)
        local ok_print = pcall(vise.native.call, "UILOG::_UILOG_PRINT_CACHED_OBJECTIVE", "i32->", ms or -1)
        done = ok_set and ok_print
    end
    pcall(vise.native.call, "VISE::_CLEAR_TEXT_LABEL", "u32->b", OBJECTIVE_LABEL)
    return done
end

function Native.clear_objective()
    pcall(vise.native.call, "UILOG::_CLEAR_CACHED_OBJECTIVE", "->")
end

-- ---------------------------------------------------------------------------
-- The game's race HUD panel (bottom right), through the mission HUD model.
-- Tested on 1.0.2.1: _ACQUIRE_MISSION_HUD opens the model's gate; the timer
-- shows TIMER_DURATION (set every frame to count up), "x / y" shows
-- PAGE_INDEX / PHASE (PRIMARY_COUNTDOWN_VISIBLE), REMAINING_COUNT shows under
-- the timer when PROGRESS_VISIBLE is on.
-- Never call _SET_MISSION_HUD_ITEM_TEXT_STRING with "str": it faulted.
-- ---------------------------------------------------------------------------

local hud_on = false

function Native.hud_start(total: number)
    pcall(vise.native.call, "HUD::_ACQUIRE_MISSION_HUD", "->b")
    pcall(vise.native.call, "HUD::_SET_MISSION_HUD_SHOW_TIMER", "b->", true)
    -- PRIMARY_COUNTDOWN draws the "x / y" counter; PROGRESS draws the lone
    -- number under the timer (tested), so that one stays off
    pcall(vise.native.call, "HUD::_SET_MISSION_HUD_PRIMARY_COUNTDOWN_VISIBLE", "b->", true)
    pcall(vise.native.call, "HUD::_SET_MISSION_HUD_PROGRESS_VISIBLE", "b->", false)
    pcall(vise.native.call, "HUD::_SET_MISSION_HUD_ITEM_STATE", "i32->", 1)
    hud_on = true
    Native.hud_update(0, 0, total)
end

function Native.hud_update(ms: number, done: number, total: number)
    if not hud_on then
        return
    end
    pcall(vise.native.call, "HUD::_SET_MISSION_HUD_TIMER_DURATION", "i32->", math.max(0, math.floor(ms)))
    pcall(vise.native.call, "HUD::_SET_MISSION_HUD_PAGE_INDEX", "i32->", done)
    pcall(vise.native.call, "HUD::_SET_MISSION_HUD_PHASE", "i32->", total)
    pcall(vise.native.call, "HUD::_SET_MISSION_HUD_ITEM_METER_PROGRESS", "f32->", if total > 0 then done / total else 0)
end

function Native.hud_stop()
    if hud_on then
        hud_on = false
        pcall(vise.native.call, "HUD::_UI_DESTROY_MISSION_HUD", "->")
    end
end

function Native.hud_active(): boolean
    return hud_on
end

-- ---------------------------------------------------------------------------
-- The game's own screen fade (CAMERA), used in place of a loading screen while
-- the car is moved to the start line. On 1.0.2.1 the fade natives only have
-- hash names: 0xF9D89F596FC8A650 (_INITIATE_SCREEN_FADE_OUT) starts a fade to
-- black and 0x4CEEDCC24AA10604 (_REVOKE_SCREEN_FADE_OUT) fades back in; both
-- take the duration in ms like DO_SCREEN_FADE_OUT / DO_SCREEN_FADE_IN.
-- IS_SCREEN_FADED_OUT / IS_SCREEN_FADED_IN report where the fade is; callers
-- never wait on them without a timeout.
-- ---------------------------------------------------------------------------

function Native.fade_out(ms: number): boolean
    return (pcall(vise.native.call, "CAMERA::_INITIATE_SCREEN_FADE_OUT", "i32->", math.floor(ms)))
end

function Native.fade_in(ms: number): boolean
    return (pcall(vise.native.call, "CAMERA::_REVOKE_SCREEN_FADE_OUT", "i32->", math.floor(ms)))
end

function Native.faded_out(): boolean
    local ok, v = pcall(vise.native.call, "CAMERA::IS_SCREEN_FADED_OUT", "->b")
    return ok and v == true
end

function Native.faded_in(): boolean
    local ok, v = pcall(vise.native.call, "CAMERA::IS_SCREEN_FADED_IN", "->b")
    return ok and v == true
end

-- Race blip styles (tested): the pink race checkpoint and checkered finish.
Native.BLIP_CHECKPOINT = vise.joaat("blip_style_race_checkpoint")
Native.BLIP_FINISH = vise.joaat("blip_style_race_finish")

return Native
