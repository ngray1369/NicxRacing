--!nonstrict
-- The Racing app's own icon on the phone's home grid, for race_phone.luau.
--
-- How a custom icon gets onto the grid (read from VISE 0.4.0's core,
-- vise_core.dll, in its asset-load hook):
--   * the phone asks the game's asset loader for each icon by a 64-bit key;
--   * VISE's asset override answers only keys bound with
--     vise.gameui.picture_bind(asset, picture), and only for pictures of at
--     most 512 x 512 (larger: "kept on the stock asset");
--   * the two phone wallpaper assets are never overridden.
-- So the PNG is loaded with picture_load, bound to its own key (a key the game
-- has no asset for), and that key is what race_phone.luau gives app_add.
-- Passing the picture key to app_add without the bind drew a blank icon.
-- In vise.log, "game ui asset override: asset=... picture=..." confirms the
-- phone took it.
--
--   local Icon = require("racing/race_phone_icon")(log)
--   Icon.ensure()   true once decided (Icon.key = our picture, or nil = stock);
--                   false while the game's picture store is not ready yet
--   Icon.drop()     use the stock icon from now on
--   Icon.release()  give the picture back (script unload)

-- Off for now: VISE 0.4.0's phone docs (docs/ui/phone.md) say a custom picture
-- needs a picture gate this build leaves off, so the icon may draw blank while
-- the stock one shows. In game: our picture loaded and bound, the app took its
-- key, and the phone never asked VISE's asset override for it. Turn this on
-- with a VISE build that draws custom app icons.
local ENABLED = false -- true: our picture (see above); false: the stock icon
-- TEST (one run): bind our picture to the stock icon key VISE copies for our
-- app (the template: the Settings gear, 0x6FC7906F07CE87BA), and give the app
-- no key of its own so it shows that stock key too. If VISE's override answers
-- stock keys, both the Settings app and the Racing app show the car. Set to
-- nil after the test.
local TEST_STOCK_KEY: string? = nil -- the test ("0x6FC7906F07CE87BA") crashed the game at the phone's open

-- The way Ober Driver (v0.1.1) gets its own icon: it runs on a VISE build with
-- extra phone calls (armaku-mods/VISE, "VISE with the Ober additions"), loads
-- its PNG with picture_load and gives that key straight to phone.app_add, with
-- no picture_bind. That build is told apart by phone.app_focus (stock 0.4.0
-- has none). On it the icon is on whatever ENABLED says above.
local function patched_vise(): boolean
    local g = vise.gameui :: any
    return type(g) == "table" and type(g.phone) == "table" and type(g.phone.app_focus) == "function"
end

local PATH = "lib/racing/icons/racing_icon.png" -- 256 x 256, round
local NAME = "nicx_racing_icon"
local MAX_TRIES = 6 -- picture_load attempts (the caller retries every 0.5 to 5 s)

return function(log: (string) -> ())
    local Icon = { key = nil :: any }
    local state = "todo" -- "todo" | "ready" | "stock"
    local tries = 0

    local function stock(why: string)
        state = "stock"
        Icon.key = nil
        log("phone app: " .. why .. "; the Racing icon is the stock one")
    end

    function Icon.ensure(): boolean
        if state ~= "todo" then
            return true
        end
        local g = vise.gameui :: any
        local patched = patched_vise()
        if not ENABLED and TEST_STOCK_KEY == nil and not patched then
            stock("custom icon off (this VISE has no phone.app_focus: not the build with the Ober additions)")
            return true
        end
        if patched and TEST_STOCK_KEY == nil then
            -- Ober's way: the loaded picture's key goes to app_add as it is
            if type(g.picture_load) ~= "function" then
                stock("this VISE cannot load pictures")
                return true
            end
            tries += 1
            local name = if tries == 1 then NAME else NAME .. "_" .. tostring(tries)
            local okl, key, why = pcall(g.picture_load, PATH, name)
            if okl and key then
                state = "ready"
                Icon.key = key
                log("phone app: icon picture " .. tostring(key) .. " loaded for the Racing icon (VISE with phone.app_focus)")
                return true
            end
            local reason = tostring(if okl then why else key)
            if tries >= MAX_TRIES then
                stock("icon picture not loaded (" .. reason .. ")")
                return true
            end
            log("phone app: icon picture not loaded yet (" .. reason .. ")")
            return false
        end
        if type(g) ~= "table" or type(g.picture_load) ~= "function" or type(g.picture_bind) ~= "function" then
            stock("this VISE cannot bind pictures")
            return true
        end
        tries += 1
        -- a new name after a reload: the last picture may still be held by the phone
        local name = if tries == 1 then NAME else NAME .. "_" .. tostring(tries)
        local okl, key, why = pcall(g.picture_load, PATH, name)
        if not okl or (type(key) ~= "string" and type(key) ~= "number") then
            local reason = tostring(if okl then why else key)
            if tries >= MAX_TRIES then
                stock("icon picture not loaded (" .. reason .. ")")
                return true
            end
            log("phone app: icon picture not loaded yet (" .. reason .. ")")
            return false
        end
        local asset = TEST_STOCK_KEY or key
        local okb, r1, r2 = pcall(g.picture_bind, asset, key)
        if okb and r1 ~= false and not (r1 == nil and r2 ~= nil) then
            state = "ready"
            if TEST_STOCK_KEY ~= nil then
                Icon.key = nil -- the app keeps the stock key (now bound to our picture)
                log("phone app: ICON TEST: picture " .. tostring(key) .. " bound to the stock icon "
                    .. TEST_STOCK_KEY .. " (bind answered " .. tostring(r1) .. ", " .. tostring(r2) .. ")")
            else
                Icon.key = key
                log("phone app: icon picture " .. tostring(key) .. " loaded and bound for the Racing icon")
            end
        else
            pcall(g.picture_release, key)
            stock("icon picture could not be bound (" .. tostring(if okb then r2 else r1) .. ")")
        end
        return true
    end

    function Icon.drop()
        if Icon.key ~= nil then
            pcall((vise.gameui :: any).picture_release, Icon.key)
        end
        state, Icon.key = "stock", nil
    end

    function Icon.release()
        -- (in the test the picture stays: a stock icon is bound to it)
        if Icon.key ~= nil and TEST_STOCK_KEY == nil then
            pcall((vise.gameui :: any).picture_release, Icon.key)
        end
        state, Icon.key = "todo", nil
    end

    return Icon
end
