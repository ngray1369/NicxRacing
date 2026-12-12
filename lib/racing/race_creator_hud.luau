--!nonstrict
-- The race creator's on-screen help and its controller controls.
--
-- While the creator runs, a card on the left of the screen shows what to do
-- next (a tip for each step), the route so far (checkpoints, length, sprint or
-- circuit) and every action with its button: the game's own controller icons
-- when the controller was used last (any button, stick or trigger, or a
-- connected pad on entering), the keys after a key press. It is drawn by the game
-- itself (VISE UI kit, game sprites and fonts), like the phone app.
--
-- Controller (read through the game's own controls, so any pad the game reads):
--   D-pad right        set the start line, then add a checkpoint
--   D-pad left         undo the last one      (hold 1 s: leave the creator;
--                      with nothing placed yet a tap leaves)
--   D-pad down         sprint / circuit
--   D-pad up (hold)    save the race
-- The game's own D-pad actions (radio, headlights, phone, radar...) are off
-- while the creator runs. The keyboard keys are handled by the main module.
--
-- Created by street_race_creator.luau: require(...)(ctx) with
--   ctx.state() -> { count, circuit, length, in_vehicle, need }
--   ctx.add(), ctx.undo(), ctx.toggle(), ctx.save(), ctx.cancel()
--   ctx.busy() -> true while the menu or the phone app has the controls
--   ctx.log(text)

local okd, Draw = pcall(require, "ui_kit_draw")
if not okd then
    Draw = nil
end

local HOLD_SAVE = 0.7 -- seconds
local HOLD_EXIT = 1.0

return function(ctx: any)
    local Hud = {}
    local log = ctx.log

    -- colours: r, g, b 0..255, alpha 0..1
    local G = {
        bg = { 14, 11, 22, 0.9 },
        card = { 40, 36, 54, 0.95 },
        pink = { 255, 61, 158, 1 },
        purple = { 143, 72, 255, 1 },
        text = { 247, 245, 255, 1 },
        muted = { 173, 163, 199, 1 },
        gold = { 255, 204, 92, 1 },
        bad = { 255, 96, 110, 1 },
        line = { 255, 255, 255, 0.12 },
    }
    local function a(c: { number }, alpha: number): { number }
        return { c[1], c[2], c[3], alpha }
    end

    -- -------------------------------------------------------------------
    -- Input
    -- -------------------------------------------------------------------

    -- Menu D-pad actions, then the D-pad's driving actions (what the game maps
    -- the D-pad to in a car: phone, radio, headlights...). Which ones fire on
    -- this setup is logged ("controller input seen").
    local NAMES = {
        right = { "input_game_menu_right", "input_script_pad_right", "input_frontend_right", "input_frontend_nav_right",
            "input_veh_next_radio", "input_veh_next_radio_track" },
        left = { "input_game_menu_left", "input_script_pad_left", "input_frontend_left", "input_frontend_nav_left",
            "input_veh_prev_radio", "input_veh_prev_radio_track" },
        down = { "input_game_menu_down", "input_script_pad_down", "input_frontend_down", "input_frontend_nav_down",
            "input_veh_headlight", "input_select_radar_mode", "input_veh_radio_wheel" },
        up = { "input_game_menu_up", "input_script_pad_up", "input_frontend_up", "input_frontend_nav_up",
            "input_phone" },
    }
    -- other D-pad candidates, only logged (to learn this setup's layout)
    local WATCH = { "input_character_wheel", "input_hud_special", "input_multiplayer_info", "input_expand_radar",
        "input_open_wheel_menu", "input_select_next_wheel", "input_reveal_hud", "input_veh_headlight_next",
        "input_interaction_menu", "input_quick_use_item", "input_select_item_wheel" }
    local WATCH_H = {}
    for _, n in ipairs(WATCH) do
        table.insert(WATCH_H, { vise.joaat(n), n })
    end
    local XPAD = { right = "DPAD_RIGHT", left = "DPAD_LEFT", down = "DPAD_DOWN", up = "DPAD_UP" }
    local READ: { [string]: { { any } } } = {}
    for dir, list in pairs(NAMES) do
        READ[dir] = {}
        for _, n in ipairs(list) do
            table.insert(READ[dir], { vise.joaat(n), n })
        end
    end
    -- the UI kit's script-pad keys
    table.insert(READ.up, { 0x0DC15ADD, "script pad up" })
    table.insert(READ.down, { 0xB1DA5574, "script pad down" })
    table.insert(READ.left, { 0x1AF81D9E, "script pad left" })
    table.insert(READ.right, { 0x82A9B758, "script pad right" })

    -- the game's D-pad actions while driving or walking: off in the creator
    -- (phone, radar, character wheel, multiplayer info, HUD special, headlights,
    -- radio, radio track, radio wheel), switched off after they are read
    local BLOCK = { 0x4CF871D0, 0x0F39B3D4, 0x972F8D1E, 0xE8342FF2, 0x580C4473, 0xF1301666, 0x22E0F7E7, 0x9785CE13,
        vise.joaat("input_veh_next_radio_track"), vise.joaat("input_veh_prev_radio_track"),
        vise.joaat("input_veh_radio_wheel"), vise.joaat("input_select_radar_mode") }

    local device = "keyboard"
    local held: { [string]: number } = {}
    local fired_hold: { [string]: boolean } = {}
    local seen: { [string]: boolean } = {}
    local reads_broken = false

    local function note(what: string)
        if not seen[what] then
            seen[what] = true
            log("creator: controller input seen: " .. what)
        end
    end

    -- Reads happen once per game frame, on its first tick, before the controls
    -- are switched off (VISE ticks about twice a game frame; a switched-off
    -- control reads as not pressed). The frame's second tick reuses them.
    local frame_no = -1
    local cache: { [string]: boolean } = {}
    local function game_frame(): number?
        local ok, n = pcall(vise.native.call, "MISC::GET_FRAME_COUNT", "->i32")
        return if ok and type(n) == "number" then n else nil
    end

    local read_now -- forward
    local function is_down(dir: string): boolean
        local v = cache[dir]
        if v == nil then
            v = read_now(dir)
            cache[dir] = v
        end
        return v
    end

    function read_now(dir: string): boolean
        local inp = vise.input :: any
        if type(inp.pad_is_down) == "function" then
            local ok, d = pcall(inp.pad_is_down, XPAD[dir])
            if ok and d == true then
                note("XInput " .. XPAD[dir])
                return true
            end
        end
        if reads_broken then
            return false
        end
        -- the arrow keys fire the same game controls: driving with them must
        -- not place checkpoints
        local okk, arrow = pcall(inp.is_down, string.upper(dir))
        if okk and arrow == true then
            return false
        end
        for _, e in ipairs(READ[dir]) do
            local ok, d = pcall(vise.native.call, "PAD::IS_CONTROL_PRESSED", "i32,u32->b", 0, e[1])
            if not ok then
                reads_broken = true
                log("creator: the game's controls cannot be read: " .. tostring(d))
                return false
            end
            if d == true then
                note(tostring(e[2]))
                return true
            end
        end
        return false
    end

    local function block()
        for _, h in ipairs(BLOCK) do
            if not pcall(vise.native.call, "PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, h, true) then
                return
            end
        end
    end

    -- the main module calls this when a creator key was used
    function Hud.keyboard_used()
        device = "keyboard"
    end

    -- Which prompts to show: the device last touched. Any controller button,
    -- stick or trigger switches to the pad (not only the creator's D-pad
    -- buttons: driving with the pad must show the pad); a creator key, or the
    -- game itself switching to keyboard and mouse, switches back.
    local PAD_BUTTONS = { "A", "B", "X", "Y", "LB", "RB", "LT", "RT", "START", "BACK", "LS", "RS",
        "DPAD_UP", "DPAD_DOWN", "DPAD_LEFT", "DPAD_RIGHT" }
    local PAD_AXES = { "LX", "LY", "RX", "RY", "LT", "RT" }
    local kbm_last: boolean? = nil
    local device_logged = ""

    local function pad_active(): boolean
        local inp = vise.input :: any
        if type(inp.pad_is_down) == "function" then
            for _, b in ipairs(PAD_BUTTONS) do
                local ok, d = pcall(inp.pad_is_down, b)
                if ok and d == true then
                    return true
                end
            end
        end
        if type(inp.pad_axis) == "function" then
            for _, ax in ipairs(PAD_AXES) do
                local ok, v = pcall(inp.pad_axis, ax)
                if ok and type(v) == "number" and math.abs(v) > 0.35 then
                    return true
                end
            end
        end
        return false
    end

    local function update_device()
        if pad_active() then
            device = "pad"
        end
        -- the game's own idea of the last input (follows any pad the game reads)
        local ok, kbm = pcall(vise.native.call, "PAD::IS_USING_KEYBOARD_AND_MOUSE", "i32->b", 0)
        if ok and type(kbm) == "boolean" then
            if kbm ~= kbm_last then
                if kbm_last ~= nil or not kbm then
                    device = if kbm then "keyboard" else "pad"
                end
                kbm_last = kbm
            end
        end
        if device ~= device_logged then
            device_logged = device
            log("creator: showing " .. (if device == "pad" then "controller" else "keyboard") .. " controls")
        end
    end

    -- on entering the creator: a connected pad shows the pad first
    local function initial_device()
        kbm_last = nil
        local inp = vise.input :: any
        if type(inp.pad_connected) == "function" then
            local ok, con = pcall(inp.pad_connected)
            if ok and con == true then
                device = "pad"
            end
        end
        local ok, kbm = pcall(vise.native.call, "PAD::IS_USING_KEYBOARD_AND_MOUSE", "i32->b", 0)
        if ok and kbm == false then
            device = "pad"
        end
    end

    local function poll(dt: number)
        local f = game_frame()
        if f == nil or f ~= frame_no then
            frame_no = f or -1
            table.clear(cache)
            -- learn the rest of the layout (logged once per action)
            for _, e in ipairs(WATCH_H) do
                local ok, d = pcall(vise.native.call, "PAD::IS_CONTROL_PRESSED", "i32,u32->b", 0, e[1])
                if ok and d == true then
                    note("(not used) " .. e[2])
                end
            end
        end
        for _, dir in ipairs({ "right", "left", "down", "up" }) do
            local down = is_down(dir)
            local t = held[dir]
            if down then
                device = "pad"
                if t == nil then
                    held[dir] = 0
                    fired_hold[dir] = false
                    if dir == "right" then
                        ctx.add()
                    elseif dir == "down" then
                        ctx.toggle()
                    end
                else
                    t += dt
                    held[dir] = t
                    if dir == "up" and t >= HOLD_SAVE and not fired_hold.up then
                        fired_hold.up = true
                        ctx.save()
                    elseif dir == "left" and t >= HOLD_EXIT and not fired_hold.left then
                        fired_hold.left = true
                        ctx.cancel()
                    end
                end
            elseif t ~= nil then
                -- let go: a short left press is undo; with nothing placed
                -- yet there is nothing to undo, so it leaves the creator
                if dir == "left" and not fired_hold.left then
                    if ctx.state().count == 0 then
                        ctx.cancel()
                    else
                        ctx.undo()
                    end
                end
                held[dir] = nil
            end
        end
    end

    -- -------------------------------------------------------------------
    -- Drawing (the game's sprites, on the main screen)
    -- -------------------------------------------------------------------

    local anim_in = 0.0 -- 0..1 slide-in
    local pieces_logged = 0
    local draw_broken = false

    local function key_chip(D: any, x: number, y: number, key: string, h: number): number
        local w = math.max(h, D.measure(key, h * 0.62, "bold") + h * 0.6)
        D.rect(x, y, w, h, a(G.text, 0.92))
        D.text(key, x + w / 2, y + h * 0.16, { size = h * 0.62, face = "bold", color = { 14, 11, 22, 1 }, align = "center" })
        return w
    end

    -- a d-pad with the arm to press lit up (clear without the game's own icons)
    local function dpad(D: any, x: number, y: number, size: number, dir: string)
        D.shape("circle", x, y, size, size, { 28, 28, 33, 1 })
        local c, arm, t = size / 2, size * 0.34, size * 0.22
        local dim = { 120, 118, 135, 1 }
        D.rect(x + c - t / 2, y + c - arm, t, arm * 2, dim)
        D.rect(x + c - arm, y + c - t / 2, arm * 2, t, dim)
        local lit = G.pink
        if dir == "up" then
            D.rect(x + c - t / 2, y + c - arm, t, arm, lit)
        elseif dir == "down" then
            D.rect(x + c - t / 2, y + c, t, arm, lit)
        elseif dir == "left" then
            D.rect(x + c - arm, y + c - t / 2, arm, t, lit)
        else
            D.rect(x + c, y + c - t / 2, arm, t, lit)
        end
    end

    -- one action row: button (pad icon or key) + label, with a hold bar
    local function action(D: any, x: number, y: number, w: number, pad_icon: string, key: string, label: string,
        sub: string?, enabled: boolean, hold: number?)
        local h = 50
        if hold ~= nil and hold > 0 then
            D.round_rect(x, y, w, h, 12, a(G.card, 0.9))
            D.round_rect(x, y, math.max(24, w * math.clamp(hold, 0, 1)), h, 12, a(G.pink, 0.85))
        end
        local bw
        if device == "pad" then
            if string.sub(pad_icon, 1, 9) == "btn_dpad_" then
                dpad(D, x + 8, y + 7, 36, string.sub(pad_icon, 10))
            else
                D.icon(pad_icon, x + 8, y + 7, 36, 36)
            end
            bw = 36
        else
            bw = key_chip(D, x + 8, y + 9, key, 32)
        end
        local col = if enabled then G.text else a(G.muted, 0.7)
        D.text(label, x + 8 + bw + 16, y + (if sub ~= nil then 3 else 10), { size = 28, face = "bold", color = col })
        if sub ~= nil then
            D.text(sub, x + 8 + bw + 16, y + 30, { size = 19, face = "plain", color = G.muted })
        end
    end

    local function draw(dt: number)
        local D = Draw :: any
        local st = ctx.state()
        D.begin_frame(dt)
        if D.backend() ~= "game" then
            if not draw_broken then
                draw_broken = true
                log("creator: the game's sprite drawing is not available; no creator help on screen")
            end
            return
        end
        local vw, vh = vise.ui.viewport_size()
        D.set_screen(if vw > 0 then vw else 1920, if vh > 0 then vh else 1080)

        anim_in = math.min(1, anim_in + dt / 0.3)
        local e = 1 - (1 - anim_in) ^ 3
        local W = 440
        local X = 46 - (1 - e) * (W + 60)
        local Y = 250
        D.set_alpha(e)

        -- Every letter is one game sprite, and the game's list of script
        -- sprites (400 a frame) is shared with every other script: a card near
        -- the limit loses pieces on some frames (it flickered). So the card
        -- keeps its words short and its shapes plain (well under 200 pieces).
        local rows = 5
        local tip_h = 46
        local H = 112 + tip_h + 18 + rows * 58 + 8
        D.round_rect(X, Y, W, H, 20, G.bg)
        D.rect(X, Y + 18, 6, 56, G.pink)

        -- title and type
        D.text("RACE CREATOR", X + 26, Y + 18, { size = 44, face = "condensed", color = G.text })
        local kind = if st.circuit then "CIRCUIT" else "SPRINT"
        local kw = D.measure(kind, 22, "bold") + 26
        D.rect(X + W - 22 - kw, Y + 26, kw, 34, if st.circuit then G.purple else G.pink)
        D.text(kind, X + W - 22 - kw / 2, Y + 31, { size = 22, face = "bold", color = G.text, align = "center" })

        -- the route so far
        local cps = math.max(0, st.count - 1)
        local stats = if st.count == 0 then "No start line yet"
            else string.format("%d checkpoint%s  %s", cps, if cps == 1 then "" else "s", st.length)
        D.text(stats, X + 26, Y + 74, { size = 24, face = "plain", color = G.muted, max_width = W - 52 })

        -- what to do now
        local tip, tip_col
        if not st.in_vehicle then
            tip, tip_col = "Get in a vehicle first.", G.bad
        elseif st.count == 0 then
            tip, tip_col = "Drive to the start line.", G.text
        elseif st.count < st.need then
            tip, tip_col = "Drive the route, add checkpoints.", G.text
        else
            tip, tip_col = "Add more, or save the race.", G.text
        end
        local ty = Y + 112
        D.rect(X + 18, ty, W - 36, tip_h, G.card)
        D.text(tip, X + 34, ty + 9, { size = 25, face = "plain", color = tip_col, max_width = W - 68 })

        -- actions
        local ay = ty + tip_h + 18
        local aw = W - 36
        local can_save = st.count >= st.need
        action(D, X + 18, ay, aw, "btn_dpad_right", "]", if st.count == 0 then "Set start line" else "Add checkpoint",
            nil, st.in_vehicle, nil)
        ay += 58
        action(D, X + 18, ay, aw, "btn_dpad_left", "[", "Undo last", nil, st.count > 0, nil)
        ay += 58
        action(D, X + 18, ay, aw, "btn_dpad_down", ";", if st.circuit then "Make it a sprint" else "Make it a circuit",
            nil, true, nil)
        ay += 58
        action(D, X + 18, ay, aw, "btn_dpad_up", "'", "Save race",
            if not can_save then string.format("needs %d points", st.need)
                elseif device == "pad" then "hold" else nil,
            can_save, if held.up ~= nil and not fired_hold.up then held.up / HOLD_SAVE else nil)
        -- leaving: its own row (pad: hold D-pad left; with nothing placed a tap does it)
        ay += 58
        action(D, X + 18, ay, aw, "btn_dpad_left", "END", "Leave creator",
            if device == "pad" then (if st.count == 0 then "tap" else "hold") else nil, true,
            if held.left ~= nil and not fired_hold.left and held.left > 0.25 then held.left / HOLD_EXIT else nil)
        D.set_alpha(1)
        local n = (D.state and D.state.count) or 0
        if n > pieces_logged + 10 then
            pieces_logged = n
            log(string.format("creator: the help card uses %d game sprites a frame (the game allows 400, shared)", n))
        end
        D.end_frame()
    end

    -- -------------------------------------------------------------------
    -- Each tick, while the creator runs
    -- -------------------------------------------------------------------

    local was_active = false
    function Hud.tick(dt: number, active: boolean)
        if not active then
            anim_in = 0
            table.clear(held)
            was_active = false
            return
        end
        if not was_active then
            was_active = true
            initial_device()
        end
        update_device()
        if ctx.busy() then
            table.clear(held) -- the menu or the phone has the buttons
            return
        end
        poll(dt)
        block()
        if Draw ~= nil and not draw_broken then
            local ok, err = pcall(draw, dt)
            if not ok then
                draw_broken = true
                log("creator: drawing the help failed: " .. tostring(err))
            end
        end
    end

    return Hud
end
