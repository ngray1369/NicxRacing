--!nonstrict
-- Input for the phone app (lib/racing/race_phone.luau): keyboard, XInput pads
-- and the game's own controls. Split out of race_phone.luau to keep that file
-- under VISE's 64 KB source limit.
--
--   local Input = require("racing/race_phone_input")(log, note)
--   Input.reset()        the app just opened: what is held acts once let go
--   Input.poll(dt)       the actions pressed this tick, { up = true, ... }
--   Input.last_device    "keyboard" | "pad": which hints the footer shows

return function(log: (string) -> (), note: (string) -> ())
    local Input = { last_device = "keyboard" }

    local held_for: { [string]: number } = {}
    local next_rep: { [string]: number } = {}
    local settle = false -- swallow what is held when the app opens

    -- -----------------------------------------------------------------------
    -- Input: keyboard, XInput pads, and the game's own controls (any pad the
    -- game reads, PlayStation pads included). The game's controls are read
    -- before this tick switches them off (block_controls); the script-pad
    -- family is never switched off.
    -- -----------------------------------------------------------------------

    local IN_KEYS = {
        up = { "UP" }, down = { "DOWN" }, left = { "LEFT" }, right = { "RIGHT" },
        accept = { "ENTER", "RETURN" }, back = { "BACKSPACE", "BACK" },
    }
    local IN_PAD = {
        up = { "DPAD_UP" }, down = { "DPAD_DOWN" }, left = { "DPAD_LEFT" }, right = { "DPAD_RIGHT" },
        accept = { "A" }, back = { "B" },
    }
    -- The game's own controls by name (key = joaat of the lowercase name, as the
    -- UI kit's table for 1.0.2.1): menu, script pad, frontend, the face buttons
    -- and the phone's own inputs. Which ones fire while the phone is up is not
    -- known yet: all are read, and the first press of each is logged.
    local IN_NAMES = {
        up = { "input_game_menu_up", "input_script_pad_up", "input_frontend_up", "input_frontend_nav_up",
            "input_cellphone_up" },
        down = { "input_game_menu_down", "input_script_pad_down", "input_frontend_down", "input_frontend_nav_down",
            "input_cellphone_down" },
        left = { "input_game_menu_left", "input_script_pad_left", "input_frontend_left", "input_frontend_nav_left",
            "input_cellphone_left" },
        right = { "input_game_menu_right", "input_script_pad_right", "input_frontend_right", "input_frontend_nav_right",
            "input_cellphone_right" },
        accept = { "input_game_menu_accept", "input_script_pad_accept", "input_frontend_accept", "input_frontend_rdown",
            "input_game_menu_select", "input_frontend_select", "input_cellphone_select" },
        back = { "input_game_menu_cancel", "input_script_pad_cancel", "input_frontend_cancel", "input_frontend_rright",
            "input_cellphone_cancel" },
    }
    local IN_GAME: { [string]: { { number | string } } } = {}
    for action, names in pairs(IN_NAMES) do
        local list = {}
        for _, n in ipairs(names) do
            table.insert(list, { vise.joaat(n), n })
        end
        IN_GAME[action] = list
    end
    -- the UI kit's script-pad keys (not plain name hashes)
    table.insert(IN_GAME.up, { 0x0DC15ADD, "script pad up" })
    table.insert(IN_GAME.down, { 0xB1DA5574, "script pad down" })
    table.insert(IN_GAME.left, { 0x1AF81D9E, "script pad left" })
    table.insert(IN_GAME.right, { 0x82A9B758, "script pad right" })
    table.insert(IN_GAME.accept, { 0x37933367, "script pad accept" })
    table.insert(IN_GAME.back, { 0x22A3B800, "script pad cancel" })
    -- left stick (menu and frontend axes), -1..1
    local AXES = {
        { vise.joaat("input_frontend_axis_x"), vise.joaat("input_frontend_axis_y") },
        { vise.joaat("input_game_menu_left_axis_x"), vise.joaat("input_game_menu_left_axis_y") },
    }

    local IN_ACTIONS = { "up", "down", "left", "right", "accept", "back" }
    local IN_REPEAT = { up = true, down = true, left = true, right = true }
    local game_reads_broken = false

    local function down_now(action: string): boolean
        local inp = vise.input :: any
        for _, k in ipairs(IN_KEYS[action]) do
            local ok, d = pcall(inp.is_down, k)
            if ok and d == true then
                Input.last_device = "keyboard"
                return true
            end
        end
        if type(inp.pad_is_down) == "function" then
            for _, b in ipairs(IN_PAD[action]) do
                local ok, d = pcall(inp.pad_is_down, b)
                if ok and d == true then
                    note("XInput " .. b)
                    Input.last_device = "pad"
                    return true
                end
            end
        end
        if not game_reads_broken then
            for _, e in ipairs(IN_GAME[action]) do
                local ok, d = pcall(vise.native.call, "PAD::IS_CONTROL_PRESSED", "i32,u32->b", 0, e[1])
                if not ok then
                    game_reads_broken = true
                    log("phone app: the game's controls cannot be read: " .. tostring(d))
                    break
                end
                if d == true then
                    note(tostring(e[2]))
                    Input.last_device = "pad" -- (keys are read first: a key also fires these)
                    return true
                end
            end
            -- the left stick
            if action == "up" or action == "down" or action == "left" or action == "right" then
                for _, ax in ipairs(AXES) do
                    local okx, vx = pcall(vise.native.call, "PAD::GET_CONTROL_NORMAL", "i32,u32->f32", 0, ax[1])
                    local oky, vy = pcall(vise.native.call, "PAD::GET_CONTROL_NORMAL", "i32,u32->f32", 0, ax[2])
                    vx = if okx and type(vx) == "number" then vx else 0
                    vy = if oky and type(vy) == "number" then vy else 0
                    if (action == "up" and vy < -0.6) or (action == "down" and vy > 0.6)
                        or (action == "left" and vx < -0.6) or (action == "right" and vx > 0.6) then
                        note("stick " .. action)
                        Input.last_device = "pad"
                        return true
                    end
                end
            end
        end
        return false
    end

    -- the actions pressed this tick (with repeat on held directions)
    local function poll_input(dt: number): { [string]: boolean }
        local pressed = {}
        for _, action in ipairs(IN_ACTIONS) do
            if down_now(action) then
                local t = held_for[action]
                if t == nil then
                    held_for[action] = 0
                    next_rep[action] = 0.38
                    if not settle then
                        pressed[action] = true
                    else
                        next_rep[action] = math.huge -- held from before: acts once let go
                    end
                else
                    t += dt
                    held_for[action] = t
                    if IN_REPEAT[action] and t >= next_rep[action] then
                        pressed[action] = true
                        next_rep[action] = t + (if t > 1.6 then 0.045 else 0.085)
                    end
                end
            else
                held_for[action] = nil
            end
        end
        settle = false
        return pressed
    end

    function Input.reset()
        settle = true
        table.clear(held_for)
    end

    Input.poll = poll_input
    Input.down_now = down_now

    return Input
end
