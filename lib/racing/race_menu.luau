--!nonstrict
-- Pop-up menu for street_race_creator.luau (its own file because VISE loads at
-- most 64 KB of source per script). Created with the script's state and
-- functions in `ctx`; returns the menu state and its tick/toggle functions.

type MenuItem = {
    id: string,
    label: string,
    value: string?, -- shown on the right
    hint: string?, -- shown under the list while selected
    act: (() -> ())?, -- Enter / A
    left: (() -> ())?, -- Left / D-pad left
    right: (() -> ())?,
    confirm: boolean?, -- needs a second press
    danger: boolean?,
    disabled: boolean?,
    info: boolean?, -- a read-only line (record, runs...)
    sub: boolean?, -- opens another page
}

return function(ctx: any)
    local settings = ctx.settings
    local save_setting = ctx.save_setting
    local Math = ctx.Math
    local log = ctx.log
    local draft = ctx.draft
    local run = ctx.run
    local races = ctx.races
    local creator_add = ctx.creator_add
    local creator_save = ctx.creator_save
    local creator_start = ctx.creator_start
    local creator_stop = ctx.creator_stop
    local creator_toggle_type = ctx.creator_toggle_type
    local creator_undo = ctx.creator_undo
    local race_prepare = ctx.race_prepare
    local race_abort = ctx.race_abort
    local show_toast = ctx.show_toast
    local save_races = ctx.save_races
    local format_km = ctx.format_km
    local format_time = ctx.format_time
    local route_length = ctx.route_length
    local best_record = ctx.best_record
    local lap_key = ctx.lap_key
    local MIN_RADIUS = ctx.MIN_RADIUS
    local MAX_RADIUS = ctx.MAX_RADIUS
    local GameUI = ctx.GameUI
    local hint = ctx.hint

    -- ---------------------------------------------------------------------------
    -- Pop-up menu (drawn by this script; keyboard and the game's menu controls)
    --
    -- Open/close: F2. F3 opens it on the race list.
    -- Move: arrows / D-pad. Change a value: left / right. Pick: Enter / A.
    -- Back: Backspace / B.
    -- While it is open the game controls it would clash with (weapon wheel,
    -- radio, phone, horn, exit, attack, camera...) are switched off every frame;
    -- steering, throttle, brake and handbrake stay on so you can keep driving.
    -- ---------------------------------------------------------------------------


    local MENU_ROWS = 9
    local MENU_REPEAT_S = 0.12 -- one action per press, even if two inputs report it

    local menu = {
        open = false,
        page = "main", -- "main" | "races" | "race" | "settings"
        sel = 1,
        scroll = 0,
        race = 0,
        race_laps = settings.laps,
        confirm = "",
        stack = {} :: { { page: string, sel: number, scroll: number } },
        view = {} :: { MenuItem },
        title = "",
        subtitle = "",
        r = 0.30, g = 0.80, b = 1.0,
        theme = "main", -- accent set for lib/race_ui.luau: "main" | "create" | "race" | "finish"
        opened_tick = false,
    }

    local last_fire: { [string]: number } = {}
    local menu_clock = 0.0

    -- Game controls switched off while the menu is open (names from the game's
    -- own rage::InputType table; steering, throttle, brake, handbrake stay on).
    local BLOCKED_CONTROL_NAMES = {
        "INPUT_PHONE", "INPUT_SELECT_NEXT_WHEEL", "INPUT_SELECT_ITEM_WHEEL", "INPUT_OPEN_WHEEL_MENU",
        "INPUT_OPEN_EMOTE_WHEEL", "INPUT_CHARACTER_WHEEL", "INPUT_SWITCH_CHARACTER", "INPUT_SELECT_NEXT_WEAPON",
        "INPUT_SELECT_PREV_WEAPON", "INPUT_NEXT_WEAPON", "INPUT_PREV_WEAPON", "INPUT_VEH_NEXT_RADIO",
        "INPUT_VEH_PREV_RADIO", "INPUT_VEH_NEXT_RADIO_TRACK", "INPUT_VEH_PREV_RADIO_TRACK",
        "INPUT_VEH_SELECT_NEXT_WEAPON", "INPUT_VEH_SELECT_PREV_WEAPON", "INPUT_VEH_HEADLIGHT", "INPUT_VEH_HORN",
        "INPUT_VEH_EXIT", "INPUT_VEH_ATTACK", "INPUT_VEH_AIM", "INPUT_VEH_DUCK", "INPUT_VEH_ROOF", "INPUT_VEH_JUMP",
        "INPUT_VEH_SHUFFLE", "INPUT_LOOK_BEHIND", "INPUT_HUD_SPECIAL", "INPUT_MAP", "INPUT_ENTER", "INPUT_CONTEXT",
        "INPUT_CONTEXT_A", "INPUT_CONTEXT_B", "INPUT_CONTEXT_X", "INPUT_CONTEXT_Y", "INPUT_CONTEXT_ACTION",
        "INPUT_ATTACK", "INPUT_AIM", "INPUT_JUMP", "INPUT_SPRINT", "INPUT_RELOAD", "INPUT_COVER", "INPUT_DUCK",
        "INPUT_MELEE_ATTACK_LIGHT", "INPUT_NEXT_CAMERA", "INPUT_SPECIAL_ABILITY", "INPUT_WEAPON_SPECIAL",
        "INPUT_DETONATE",
    }
    local blocked_controls: { number } = {}
    for _, name in ipairs(BLOCKED_CONTROL_NAMES) do
        table.insert(blocked_controls, vise.joaat(name))
    end
    local GAME_MENU = {
        up = vise.joaat("INPUT_GAME_MENU_UP"),
        down = vise.joaat("INPUT_GAME_MENU_DOWN"),
        left = vise.joaat("INPUT_GAME_MENU_LEFT"),
        right = vise.joaat("INPUT_GAME_MENU_RIGHT"),
        accept = vise.joaat("INPUT_GAME_MENU_ACCEPT"),
        cancel = vise.joaat("INPUT_GAME_MENU_CANCEL"),
    }
    local block_failed = false

    local function block_game_controls()
        if block_failed then
            return
        end
        for _, control in ipairs(blocked_controls) do
            local ok, err = pcall(vise.native.call, "PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, control, true)
            if not ok then
                block_failed = true
                log("could not switch off game controls under the menu: " .. tostring(err))
                return
            end
        end
    end

    local function game_pressed(control: number): boolean
        local ok, v = pcall(vise.native.call, "PAD::IS_CONTROL_JUST_PRESSED", "i32,u32->b", 0, control)
        return ok and v == true
    end

    -- One menu action from the keyboard or the game's own menu controls, at
    -- most once per press.
    local function menu_input(action: string, keys: { string }, control: number): boolean
        local hit = false
        for _, k in ipairs(keys) do
            if vise.input.just_pressed(k) then
                hit = true
            end
        end
        if not hit and game_pressed(control) then
            hit = true
        end
        if not hit then
            return false
        end
        local last = last_fire[action]
        if last ~= nil and menu_clock - last < MENU_REPEAT_S then
            return false
        end
        last_fire[action] = menu_clock
        return true
    end

    -- Fallback when the VISE overlay is off: the same pages shown in the
    -- game's own list menu (D-pad / A / B), titles in the game's hint box.
    local fallback = { open = false, start = 0, page = "", pick = nil :: number? }

    local function menu_close()
        menu.open = false
        menu.confirm = ""
        table.clear(menu.stack)
        if fallback.open then
            fallback.open = false
            pcall(GameUI.close_menu)
        end
        fallback.page = ""
    end

    local function menu_show(page: string?)
        menu.open = true
        menu.page = page or "main"
        menu.sel = 1
        menu.scroll = 0
        menu.confirm = ""
        menu.opened_tick = true
        table.clear(menu.stack)
    end

    local function menu_go(page: string)
        table.insert(menu.stack, { page = menu.page, sel = menu.sel, scroll = menu.scroll })
        menu.page = page
        menu.sel = 1
        menu.scroll = 0
        menu.confirm = ""
    end

    local function menu_back()
        local prev = table.remove(menu.stack)
        if prev == nil then
            menu_close()
            return
        end
        menu.page, menu.sel, menu.scroll = prev.page, prev.sel, prev.scroll
        menu.confirm = ""
    end

    local function on_off(v: boolean): string
        return if v then "ON" else "OFF"
    end

    local function toggle_item(id: string, label: string, key: string, hint_text: string): MenuItem
        local function flip()
            settings[key] = not settings[key]
            save_setting(key, settings[key])
            if key == "fonts" then
                ctx.set_fonts(settings.fonts)
            end
        end
        return { id = id, label = label, value = on_off(settings[key]), hint = hint_text, act = flip, left = flip, right = flip }
    end

    local function set_radius(delta: number)
        settings.radius = Math.clamp(settings.radius + delta, MIN_RADIUS, MAX_RADIUS)
        save_setting("radius", settings.radius)
    end

    local function build_main(): { MenuItem }
        local items: { MenuItem } = {}
        if ctx.mode() == "create" then
            local n = #draft.cps
            local need = if draft.circuit then 3 else 2
            menu.title = "RACE CREATOR"
            menu.subtitle = string.format("%s  -  %d checkpoint%s  -  %s", if draft.circuit then "Circuit" else "Sprint",
                math.max(n - 1, 0), if n - 1 == 1 then "" else "s", format_km(route_length(draft.cps, draft.circuit)))
            menu.theme = "create"
            table.insert(items, {
                id = "add",
                label = if n == 0 then "SET START LINE" else "ADD CHECKPOINT",
                value = if n == 0 then nil else "#" .. n,
                hint = if n == 0 then "Places the start line where your car is, facing the way you face"
                    else "Drops a checkpoint where your car is. The menu stays open: keep driving",
                act = creator_add,
            })
            table.insert(items, {
                id = "undo", label = "UNDO LAST CHECKPOINT", hint = "Removes the most recent checkpoint",
                act = creator_undo, disabled = n == 0,
            })
            table.insert(items, {
                id = "type", label = "RACE TYPE", value = if draft.circuit then "CIRCUIT" else "SPRINT",
                hint = if draft.circuit then "Laps: the finish is the start line" else "Point to point: the last checkpoint is the finish",
                act = creator_toggle_type, left = creator_toggle_type, right = creator_toggle_type,
            })
            table.insert(items, {
                id = "size", label = "CHECKPOINT SIZE", value = string.format("%.0f m", settings.radius),
                hint = "How close you must drive to a checkpoint for it to count",
                left = function() set_radius(-2) end, right = function() set_radius(2) end,
            })
            table.insert(items, {
                id = "save", label = "SAVE RACE",
                hint = if n < need then string.format("A %s needs %d checkpoints including the start",
                    if draft.circuit then "circuit" else "sprint", need) else "Saves it and names it after its districts",
                act = creator_save, disabled = n < need,
            })
            table.insert(items, {
                id = "quit", label = "EXIT WITHOUT SAVING", hint = "Throws this race away",
                act = function() creator_stop("Creator cancelled") end, confirm = n > 0, danger = true,
            })
            table.insert(items, { id = "close", label = "CLOSE MENU", act = menu_close })
        elseif (ctx.mode() == "warping" or ctx.mode() == "countdown" or ctx.mode() == "racing") and run.race ~= nil then
            local race = run.race :: any
            menu.title = string.upper(race.name)
            menu.subtitle = "Race in progress  -  " .. format_time(run.t)
            menu.theme = "race"
            table.insert(items, { id = "resume", label = "KEEP RACING", act = menu_close })
            table.insert(items, {
                id = "restart", label = "RESTART RACE", hint = "Back to the start line",
                act = function()
                    menu_close()
                    race_prepare(run.race_index, run.laps)
                end,
            })
            table.insert(items, {
                id = "abort", label = "ABORT RACE", confirm = true, danger = true,
                act = function()
                    menu_close()
                    race_abort("Race aborted")
                end,
            })
        else
            menu.title = "STREET RACING"
            menu.subtitle = string.format("%d race%s saved", #races, if #races == 1 then "" else "s")
            menu.theme = if ctx.mode() == "finished" then "finish" else "main"
            if ctx.mode() == "finished" and run.race ~= nil then
                table.insert(items, {
                    id = "again", label = "RACE AGAIN", value = format_time(run.result_time),
                    act = function()
                        menu_close()
                        race_prepare(run.race_index, run.laps)
                    end,
                })
            end
            table.insert(items, {
                id = "races", label = "RACES", value = tostring(#races), hint = "Pick a race, set laps, see records",
                act = function() menu_go("races") end, sub = true,
            })
            table.insert(items, {
                id = "create", label = "CREATE NEW RACE", hint = "Drive to where the race should start first",
                act = function()
                    creator_start()
                    menu.sel = 1
                end,
            })
            table.insert(items, { id = "settings", label = "SETTINGS", act = function() menu_go("settings") end, sub = true })
            table.insert(items, { id = "close", label = "CLOSE MENU", act = menu_close })
        end
        return items
    end

    local function build_races(): { MenuItem }
        local items: { MenuItem } = {}
        menu.title = "RACES"
        menu.subtitle = string.format("%d saved  -  best times", #races)
        menu.theme = "main"
        for i, race in ipairs(races) do
            local best = best_record(race)
            table.insert(items, {
                id = "race" .. i,
                label = string.upper(race.name),
                value = if best ~= nil then format_time(best) else "NEW",
                hint = string.format("%s  -  %d checkpoints  -  %s", if race.circuit then "Circuit" else "Sprint",
                    #race.cps - 1, format_km(route_length(race.cps, race.circuit))),
                act = function()
                    menu.race = i
                    menu.race_laps = settings.laps
                    menu_go("race")
                end,
                sub = true,
            })
        end
        if #races == 0 then
            table.insert(items, { id = "none", label = "NO RACES YET", disabled = true })
            table.insert(items, {
                id = "create", label = "CREATE NEW RACE",
                act = function()
                    table.clear(menu.stack)
                    menu.page = "main"
                    creator_start()
                    menu.sel = 1
                end,
            })
        end
        table.insert(items, { id = "back", label = "BACK", act = menu_back })
        return items
    end

    local function build_race(): { MenuItem }
        local race = races[menu.race]
        if race == nil then
            menu_back()
            return {}
        end
        local items: { MenuItem } = {}
        menu.title = string.upper(race.name)
        menu.subtitle = string.format("%s  -  %d checkpoints  -  %s", if race.circuit then "Circuit" else "Sprint",
            #race.cps - 1, format_km(route_length(race.cps, race.circuit)))
        menu.theme = "main"
        local laps = if race.circuit then menu.race_laps else 1
        local index = menu.race
        table.insert(items, {
            id = "start", label = "START RACE", hint = "Takes you to the start line for a countdown",
            act = function()
                menu_close()
                race_prepare(index, laps)
            end,
        })
        if race.circuit then
            table.insert(items, {
                id = "laps", label = "LAPS", value = tostring(menu.race_laps),
                left = function() menu.race_laps = math.max(1, menu.race_laps - 1) end,
                right = function() menu.race_laps = math.min(10, menu.race_laps + 1) end,
            })
        end
        local record = race.records[lap_key(race, laps)]
        table.insert(items, { id = "rec", label = "RECORD", value = format_time(if record ~= nil then record.time else nil), info = true })
        if race.circuit then
            table.insert(items, { id = "lap", label = "BEST LAP", value = format_time(race.best_lap), info = true })
        end
        table.insert(items, { id = "runs", label = "TIMES RACED", value = tostring(race.runs), info = true })
        table.insert(items, {
            id = "reset", label = "RESET RECORDS", confirm = true, danger = true,
            act = function()
                race.records = {}
                race.best_lap = nil
                save_races()
                show_toast("RECORDS CLEARED", race.name, "warn")
            end,
        })
        table.insert(items, {
            id = "delete", label = "DELETE RACE", confirm = true, danger = true,
            act = function()
                local at = table.find(races, race)
                if at ~= nil then
                    table.remove(races, at)
                    save_races()
                    show_toast("RACE DELETED", race.name, "bad")
                end
                menu_back()
            end,
        })
        table.insert(items, { id = "back", label = "BACK", act = menu_back })
        return items
    end

    local function build_settings(): { MenuItem }
        menu.title = "SETTINGS"
        menu.subtitle = "Saved between sessions"
        menu.theme = "main"
        return {
            toggle_item("beacons", "CHECKPOINT BEACONS", "beacons", "On-screen marker and distance over the next checkpoint"),
            toggle_item("native", "GAME'S OWN RACE HUD", "native_ui", "Countdown, checkpoint banners and objective line from the game's HUD"),
            toggle_item("sounds", "SOUND EFFECTS", "sounds", "Countdown beeps, checkpoint chimes, finish and record fanfares"),
            {
                id = "screen", label = "SCREEN SIZE", value = settings.screen,
                hint = "LarpCity's output resolution: the race overlay is sized and placed for it",
                left = function() ctx.cycle_screen(-1) end, right = function() ctx.cycle_screen(1) end,
            },
            toggle_item("fonts", "PREMIUM FONTS", "fonts", "Inter typeface in this overlay (off: VISE's default font)"),
            {
                id = "laps", label = "DEFAULT LAPS", value = tostring(settings.laps),
                hint = "Laps a circuit starts with",
                left = function()
                    settings.laps = math.max(1, settings.laps - 1)
                    save_setting("laps", settings.laps)
                end,
                right = function()
                    settings.laps = math.min(10, settings.laps + 1)
                    save_setting("laps", settings.laps)
                end,
            },
            {
                id = "size", label = "CHECKPOINT SIZE", value = string.format("%.0f m", settings.radius),
                hint = "Size used for new races",
                left = function() set_radius(-2) end, right = function() set_radius(2) end,
            },
            { id = "back", label = "BACK", act = menu_back },
        }
    end

    local function build_menu()
        local items: { MenuItem }
        if menu.page == "races" then
            items = build_races()
        elseif menu.page == "race" then
            items = build_race()
        elseif menu.page == "settings" then
            items = build_settings()
        else
            items = build_main()
        end
        menu.view = items
    end

    local function selectable(item: MenuItem?): boolean
        return item ~= nil and not item.disabled and not item.info
    end

    -- Keeps the cursor on a selectable row and the row on screen.
    local function fix_selection()
        local items = menu.view
        local n = #items
        if n == 0 then
            menu.sel = 1
            return
        end
        menu.sel = Math.clamp(menu.sel, 1, n)
        if not selectable(items[menu.sel]) then
            for i = 1, n do
                local j = ((menu.sel - 1 + i) % n) + 1
                if selectable(items[j]) then
                    menu.sel = j
                    break
                end
            end
        end
        if menu.sel <= menu.scroll then
            menu.scroll = menu.sel - 1
        elseif menu.sel > menu.scroll + MENU_ROWS then
            menu.scroll = menu.sel - MENU_ROWS
        end
    end

    local function move_selection(dir: number)
        local items = menu.view
        local n = #items
        for _ = 1, n do
            menu.sel = ((menu.sel - 1 + dir) % n) + 1
            if selectable(items[menu.sel]) then
                break
            end
        end
        menu.confirm = ""
    end

    local function run_item(fn: (() -> ())?)
        if fn == nil then
            return
        end
        local ok, err = pcall(fn)
        if not ok then
            log("menu action failed: " .. tostring(err))
        end
    end

    local FALLBACK_ROWS = 12

    local function fallback_pick(index: number)
        fallback.open = false -- the list closes itself after a pick
        if index == -1 then -- "MORE"
            fallback.start += FALLBACK_ROWS - 1
            if fallback.start >= #menu.view then
                fallback.start = 0
            end
            return
        end
        local item = menu.view[index]
        if item == nil or item.disabled or item.info then
            return
        end
        menu.sel = index
        if item.act == nil then
            run_item(item.right) -- a value row: picking it steps it
        elseif item.confirm and menu.confirm ~= item.id then
            menu.confirm = item.id
        else
            menu.confirm = ""
            run_item(item.act)
            if item.id == "add" then
                menu_close() -- back to driving; F2 brings it back
            end
        end
    end

    local function show_fallback()
        local view = menu.view
        local rows, map = {}, {}
        local paged = #view > FALLBACK_ROWS
        local first = if paged then fallback.start + 1 else 1
        local last = if paged then math.min(#view, first + FALLBACK_ROWS - 2) else #view
        local highlight = 1
        for i = first, last do
            local item = view[i]
            local text = item.label
            if menu.confirm == item.id then
                text = "CONFIRM: " .. item.label
            elseif item.value ~= nil then
                text = item.label .. ":  " .. item.value
            end
            if item.disabled or item.info then
                table.insert(rows, { text = text, enabled = false })
            else
                table.insert(rows, text)
            end
            table.insert(map, i)
            if i == menu.sel then
                highlight = #rows
            end
        end
        if paged then
            table.insert(rows, "MORE...")
            table.insert(map, -1)
        end
        if #rows == 0 then
            return
        end
        local ok, err = GameUI.menu(rows, {
            highlight = highlight,
            on_select = function(row)
                local index = map[row]
                if index ~= nil then
                    fallback_pick(index)
                end
            end,
            on_cancel = function()
                fallback.open = false
                menu_back()
                if not menu.open then
                    fallback.page = ""
                end
            end,
        })
        if ok then
            fallback.open = true
        else
            log("list menu failed: " .. tostring(err))
            menu_close()
        end
    end

    local function tick_fallback()
        build_menu()
        fix_selection()
        if fallback.page ~= menu.page .. "|" .. menu.title then
            fallback.page = menu.page .. "|" .. menu.title
            fallback.start = 0
            hint(menu.title, menu.subtitle, 4)
        end
        if not fallback.open and menu.open then
            show_fallback()
        end
    end

    local function tick_menu(dt: number)
        menu_clock += dt
        if not menu.open then
            return
        end
        if not ctx.overlay() then
            tick_fallback()
            return
        end
        block_game_controls()
        build_menu()
        fix_selection()
        if menu.opened_tick then
            menu.opened_tick = false -- ignore the press that opened it
            return
        end
        if menu_input("up", { "UP" }, GAME_MENU.up) then
            move_selection(-1)
        elseif menu_input("down", { "DOWN" }, GAME_MENU.down) then
            move_selection(1)
        elseif menu_input("left", { "LEFT" }, GAME_MENU.left) then
            local item = menu.view[menu.sel]
            if item ~= nil and not item.disabled then
                run_item(item.left)
            end
        elseif menu_input("right", { "RIGHT" }, GAME_MENU.right) then
            local item = menu.view[menu.sel]
            if item ~= nil and not item.disabled then
                run_item(item.right)
            end
        elseif menu_input("accept", { "RETURN", "ENTER" }, GAME_MENU.accept) then
            local item = menu.view[menu.sel]
            if item ~= nil and not item.disabled and item.act == nil and item.right ~= nil then
                run_item(item.right) -- Enter / A on a value steps it
            elseif item ~= nil and not item.disabled and item.act ~= nil then
                if item.confirm and menu.confirm ~= item.id then
                    menu.confirm = item.id
                else
                    menu.confirm = ""
                    run_item(item.act)
                end
            end
        elseif menu_input("back", { "BACKSPACE" }, GAME_MENU.cancel) then
            menu_back()
        end
        if menu.open then
            build_menu() -- show the result of this tick's action right away
            fix_selection()
        end
    end

    local function toggle_menu(page: string?)
        if menu.open and (page == nil or menu.page == page) then
            menu_close()
            log("menu closed")
        else
            log("menu opened" .. (if page ~= nil then " on " .. page else ""))
            menu_show(page)
            if page ~= nil and page ~= "main" then
                -- B from a sub-page goes back to the main page
                table.insert(menu.stack, { page = "main", sel = 1, scroll = 0 })
            end
        end
    end

    return {
        menu = menu,
        MENU_ROWS = MENU_ROWS,
        tick_menu = tick_menu,
        toggle_menu = toggle_menu,
    }
end
