--!nonstrict
-- "Racing" as one of the game's own prompts while the phone is out (beside
-- "Reminders", "Select" and "Exit"), for race_phone.luau. Pressing it opens
-- the Racing app straight away: no need to find the icon on the home grid.
--
-- The same way VICEHUSTLING adds its TRAP prompt (VISE 0.3.2+, GTA VI
-- 1.0.2.1): a HUD::_UI_PROMPT of type 18 (the kind shown while the phone is
-- up), with attributes 14, 17 and 18 (beside the other prompts, no group). A
-- prompt only takes one of the game's own texts, so the app's name is lent to
-- the INTERACT_GREET label while the prompt copies it, then given back.
--
-- Why not a custom icon on the grid: VISE 0.4.0 answers the icon's key with
-- our picture, but drawing it crashed the game (seen in game); its docs say
-- the custom-picture path is not run in game yet.
--
--   local Prompt = require("racing/race_phone_prompt")(log)
--   Prompt.update(show)   every tick: show (phone out, app closed) or hide it
--   Prompt.pressed()      true on the tick it is pressed
--   Prompt.remove()       script unload

local NAME = "Racing" -- the prompt's text
local CONTROL = "input_frontend_rb" -- RB / R1 (not Y: VICEHUSTLING's TRAP prompt has Y, and LB + D-pad)
local PAD_BUTTON = "RB" -- the same button as VISE names it (vise.input.pad_is_down)
-- RB as the game reads it, all three ways VISE's UI kit reads it on 1.0.2.1
-- (ui_kit_game.luau, tab_right): the menu, script-pad and frontend families.
-- With the phone up only the menu family answered in game (the frontend one,
-- input_frontend_rb = 0x17BEC168, alone saw no press).
local RB_CONTROLS = { 0x110AD1D2, 0x91E9231C, 0x17BEC168 }
-- Windows' gamepad key code for RB. VICEHUSTLING's helper plugin (drug-inv.asi)
-- answers vise.input.is_key_down with it for every pad, the DualSense too.
local VK_GAMEPAD_RB = 0xC7
local CHECK_TICKS = 60 -- how often a shown prompt is checked (the game drops it with its owner)
local MAX_FAILS = 3

return function(log: (string) -> ())
    local Prompt = {}
    local id: number? = nil
    local fails = 0
    local wait = 0 -- ticks until the next check or retry
    local was_down = true -- (true: a button held when the prompt appears does not count)
    local said = false -- the first press's source is logged
    local label = vise.joaat("INTERACT_GREET")
    local control = vise.joaat(CONTROL)

    local function U(name: string, sig: string, ...: any): (boolean, any)
        return pcall(vise.native.call, "HUD::_UI_PROMPT_" .. name, sig, ...)
    end

    local function valid(): boolean
        if id == nil then
            return false
        end
        local ok, v = U("IS_VALID", "i32->b", id)
        return ok and v == true
    end

    local function drop()
        if id ~= nil and valid() then
            U("DELETE", "i32->", id)
        end
        id = nil
    end

    local function make()
        local words = buffer.create(#NAME + 1)
        buffer.writestring(words, 0, NAME)
        local ok, lent = pcall(vise.native.call, "VISE::_SET_TEXT_LABEL", "u32,buf->b", label, words)
        if not ok or lent ~= true then
            fails = MAX_FAILS
            log("phone app: the Racing prompt needs VISE's text labels (" .. tostring(lent) .. "); no prompt")
            return
        end
        local okb, new = U("REGISTER_BEGIN", "->i32")
        if okb and type(new) == "number" and new ~= 0 then
            U("SET_CONTROL_ACTION", "i32,u32->i32", new, control)
            pcall(vise.native.call, "HUD::UI_PROMPT_SET_TEXT", "i32,u32->", new, label)
            U("SET_STANDARD_MODE", "i32,i32->", new, 1)
            for _, a in { 14, 17, 18 } do -- beside the other prompts, no group needed
                U("SET_ATTRIBUTE", "i32,i32,b->", new, a, true)
            end
            U("SET_TYPE", "i32,i32->", new, 18) -- the kind shown while the phone is up
            U("SET_VISIBLE", "i32,b->", new, true)
            U("SET_ENABLED", "i32,b->", new, true)
            U("END_REGISTRATION", "i32->", new)
            id, fails = new, 0
            log("phone app: Racing prompt added beside the phone's own (" .. tostring(new) .. ")")
        else
            fails += 1
            log("phone app: the game made no Racing prompt (" .. tostring(new) .. ")"
                .. (if fails >= MAX_FAILS then "; giving up, the icon and F3 still open the app" else ""))
        end
        pcall(vise.native.call, "VISE::_CLEAR_TEXT_LABEL", "u32->b", label)
    end

    function Prompt.update(show: boolean)
        if not show then
            drop()
            wait = 0
            was_down = true
            return
        end
        if wait > 0 then
            wait -= 1
            return
        end
        wait = CHECK_TICKS
        if id ~= nil and valid() then
            return
        end
        id = nil -- dropped by the game (or never made)
        if fails < MAX_FAILS then
            make()
        end
    end

    -- A press, from any of: the prompt itself (its IS_JUST_PRESSED did not fire
    -- in game: no press was ever seen), the game's control (reads every pad the
    -- game reads, the DualSense too), or VISE's pad state. Counted when the
    -- button goes down.
    function Prompt.pressed(): boolean
        if id == nil then
            return false
        end
        local okp, p = U("IS_JUST_PRESSED", "i32->b", id)
        local by_prompt = okp and p == true
        local by_game = false
        for _, h in ipairs(RB_CONTROLS) do
            local okc, c = pcall(vise.native.call, "PAD::IS_CONTROL_PRESSED", "i32,u32->b", 0, h)
            if okc and c == true then
                by_game = true
                break
            end
        end
        local inp = vise.input :: any
        local by_pad = false
        if type(inp.pad_is_down) == "function" then
            local okd, d = pcall(inp.pad_is_down, PAD_BUTTON)
            by_pad = okd and d == true
        end
        if not by_pad and type(inp.is_key_down) == "function" then
            local okk, k = pcall(inp.is_key_down, VK_GAMEPAD_RB)
            by_pad = okk and k == true
        end
        local down = by_game or by_pad
        local edge = down and not was_down
        was_down = down
        if (by_prompt or edge) and not said then
            said = true
            log("phone app: Racing prompt pressed (by " .. (if by_prompt then "the prompt" elseif by_game
                then "the game's RB" else "the pad's RB") .. ")")
        end
        return by_prompt or edge
    end

    function Prompt.remove()
        drop()
    end

    return Prompt
end
