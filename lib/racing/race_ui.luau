--!nonstrict
-- Overlay for street_race_creator.luau: the pop-up race menu, toasts and the
-- on-screen checkpoint beacon, in the race overlay's own look
-- (lib/race_theme.luau). The race timer, countdown and banners are the game's
-- own HUD.
--
-- Created with the script's state in `ctx`. UI.tick(dt) runs on the script's
-- tick (animation clocks only); UI.draw() runs in vise.ui.on_hud and reads
-- cached state: no native calls here.

return function(ctx: any)
    local Theme = ctx.Theme
    local CP = ctx.CP
    local settings = ctx.settings
    local menu = ctx.menu
    local MENU_ROWS: number = ctx.MENU_ROWS
    local player = ctx.player
    local toast = ctx.toast
    local TOAST_S: number = ctx.TOAST_S
    local dist2d = ctx.dist2d
    local countdown = ctx.countdown

    local UI = {}

    -- Layout (HUD space is 1920 x 1080)
    local MW, ROW_H, HEAD_H, FOOT_H = 500, 44, 112, 78
    local MX, MY = 1920 - 56 - MW, 120
    local ASPECT = 16 / 9

    local EYEBROW = {
        main = "LEONIDA STREET RACING",
        create = "RACE CREATOR  /  BUILD MODE",
        race = "LIVE RACE",
        finish = "RESULTS",
    }

    local anim = {
        clock = 0.0,
        open = 0.0, -- menu open amount 0..1
        sel_y = 0.0, -- highlight position (pixels into the list)
        sel_snap = true,
        sel_shift = 0.0, -- selected label slide-in
        last_sel = -1,
        page = 1.0, -- page transition 0..1
        page_key = "",
        cd_seq = 0, -- the countdown step on screen
        cd_age = 99.0, -- seconds it has been up
    }

    -- -----------------------------------------------------------------------
    -- Tick: animation state
    -- -----------------------------------------------------------------------

    function UI.tick(dt: number)
        anim.clock += dt
        if menu.open then
            anim.open = math.min(1, anim.open + dt / 0.22)
        else
            anim.open = math.max(0, anim.open - dt / 0.16)
        end
        local key = tostring(menu.page) .. "|" .. tostring(menu.title)
        if key ~= anim.page_key then
            anim.page_key = key
            anim.page = 0.0
            anim.sel_snap = true
        end
        anim.page = math.min(1, anim.page + dt / 0.20)
        local target = (menu.sel - menu.scroll - 1) * ROW_H
        if anim.sel_snap or anim.open < 0.05 then
            anim.sel_y = target
            anim.sel_snap = false
        else
            anim.sel_y = Theme.approach(anim.sel_y, target, 22, dt)
        end
        if menu.sel ~= anim.last_sel then
            anim.last_sel = menu.sel
            anim.sel_shift = 0.0
        end
        anim.sel_shift = math.min(1, anim.sel_shift + dt / 0.18)
        if countdown.seq ~= anim.cd_seq then
            anim.cd_seq, anim.cd_age = countdown.seq, 0.0
        else
            anim.cd_age += dt
        end

    end

    -- -----------------------------------------------------------------------
    -- Small pieces
    -- -----------------------------------------------------------------------

    local function dist_text(m: number): string
        if m >= 1000 then
            return string.format("%.1f km", m / 1000)
        end
        return string.format("%d m", math.floor(m + 0.5))
    end

    -- A toggle switch for ON / OFF values.
    local function switch(xr: number, cy: number, on: boolean, a1, a2, a: number)
        local w, h = 40, 22
        local x, y = xr - w, cy - h / 2
        if on then
            Theme.rect(x, y, w, h, a1, 0.95 * a, h / 2)
            Theme.hgrad(x + h / 2, y + 2, w - h, h - 4, a1, 0.0, a2, 0.6 * a)
            Theme.circle(x + w - h / 2, cy, 8, Theme.white, a)
        else
            Theme.rect(x, y, w, h, Theme.white, 0.12 * a, h / 2)
            Theme.circle(x + h / 2, cy, 8, Theme.faint, a)
        end
    end

    -- -----------------------------------------------------------------------
    -- Menu
    -- -----------------------------------------------------------------------

    local function draw_menu()
        if anim.open <= 0.001 then
            return
        end
        local items = menu.view
        if items == nil or #items == 0 then
            return
        end
        local e = Theme.ease_out(anim.open)
        local A = e
        local x = MX + (1 - e) * 56
        local y = MY
        local a1, a2 = Theme.accent(menu.theme)
        local pe = Theme.ease_out(anim.page)
        local pa = A * (0.2 + 0.8 * pe) -- content alpha during a page change
        local px = (1 - pe) * 18 -- content slide
        local rows = math.max(0, math.min(#items - menu.scroll, MENU_ROWS))
        local body_h = rows * ROW_H + 16
        local total_h = HEAD_H + body_h + FOOT_H

        -- card
        local breathe = 0.82 + 0.18 * math.sin(anim.clock * 1.7)
        Theme.glow(x, y, MW, total_h, a1, 0.30 * A * breathe, 22, 8)
        Theme.rect(x, y, MW, total_h, Theme.ink, 0.93 * A, 8)

        -- header: sunset wash, darkened toward the list, gradient edge on top
        Theme.hgrad(x + 1, y + 2, MW - 2, HEAD_H - 2, a1, 0.36 * A, a2, 0.10 * A)
        Theme.vgrad(x + 1, y + HEAD_H * 0.45, MW - 2, HEAD_H * 0.55, Theme.ink, 0.0, Theme.ink, 0.6 * A)
        Theme.hgrad(x, y, MW, 3, a1, A, a2, A)
        -- a thin neon streak under the edge, sliding across while it opens
        local streak = (anim.clock * 0.25) % 1
        Theme.hgrad(x + (MW - 120) * streak, y + 3, 120, 1, Theme.white, 0.0, Theme.white, 0.35 * A)

        Theme.checker(x + 24, y + 20, 12, 3, 0.9 * A)
        Theme.text(x + 44, y + 19, EYEBROW[menu.theme or "main"] or EYEBROW.main, Theme.mix(a1, Theme.white, 0.35), A, "tiny")
        local depth = #menu.stack
        if depth > 0 then
            for i = 1, depth + 1 do
                local dx = x + MW - 24 - (depth + 1 - i) * 12
                Theme.circle(dx, y + 26, 3, if i == depth + 1 then a1 else Theme.white, (if i == depth + 1 then 1 else 0.25) * A)
            end
        end
        Theme.text(x + 24 + px, y + 40, Theme.fit(menu.title or "", MW - 48, "title"), Theme.fg, pa, "title")
        Theme.text(x + 24 + px, y + 40 + Theme.size("title") + 8, Theme.fit(menu.subtitle or "", MW - 48, "small"),
            Theme.dim, pa, "small")
        Theme.hgrad(x + 24, y + HEAD_H - 1, MW - 48, 1, a1, 0.45 * A, a2, 0.0)

        -- rows
        local by = y + HEAD_H + 8
        local sel_visible = menu.sel > menu.scroll and menu.sel <= menu.scroll + rows
        if sel_visible then
            local sy = by + anim.sel_y
            Theme.glow(x + 12, sy + 4, MW - 24, ROW_H - 8, a1, 0.16 * pa, 8, 6)
            Theme.hgrad(x + 12, sy + 4, MW - 24, ROW_H - 8, a1, 0.42 * pa, a2, 0.04 * pa)
            Theme.rect(x + 12, sy + 4, 3, ROW_H - 8, Theme.white, 0.9 * pa, 1.5)
        end
        local shift = Theme.ease_out(anim.sel_shift) * 6
        for i = 1, rows do
            local idx = menu.scroll + i
            local item = items[idx]
            local ry = by + (i - 1) * ROW_H
            local selected = idx == menu.sel
            local cy = ry + ROW_H / 2
            if i > 1 and not selected and idx - 1 ~= menu.sel then
                Theme.rect(x + 26, ry, MW - 52, 1, Theme.white, 0.05 * pa)
            end

            local kind = if selected then "bold" else "body"
            local c, ca = Theme.fg, 0.92
            if item.disabled then
                c, ca = Theme.faint, 0.8
            elseif item.info then
                c = Theme.dim
            elseif item.danger then
                c = Theme.bad
            elseif selected then
                c, ca = Theme.white, 1.0
            end
            local label = item.label
            if selected and menu.confirm == item.id then
                label = "PRESS AGAIN TO CONFIRM"
                c = Theme.bad
                ca = 0.65 + 0.35 * math.sin(anim.clock * 9)
            end
            local lx = x + 28 + px + (if selected then shift else 0)
            Theme.text(lx, cy - Theme.size(kind) / 2 - 1, Theme.fit(label, MW * 0.6, kind), c, ca * pa, kind)

            -- right side: switch, value with arrows, sub-page chevron, info value
            local xr = x + MW - 26
            local value = item.value
            local va = (if item.disabled then 0.6 else 1.0) * pa
            if (value == "ON" or value == "OFF") and item.left ~= nil then
                switch(xr, cy, value == "ON", a1, a2, va)
            elseif value ~= nil and item.left ~= nil then
                local vk = if selected then "bold" else "body"
                local vc = if selected then Theme.white else Theme.dim
                local cc = if selected then a1 else Theme.faint
                Theme.chevron(xr - 4, cy, 5, "right", cc, va, 2)
                local vw = Theme.measure(value, vk)
                Theme.text(xr - 18 - vw, cy - Theme.size(vk) / 2 - 1, value, vc, va, vk)
                Theme.chevron(xr - 30 - vw, cy, 5, "left", cc, va, 2)
            elseif item.sub then
                Theme.chevron(xr - 4, cy, 5, "right", if selected then Theme.white else Theme.faint, va, 2)
                if value ~= nil then
                    local vk = "small"
                    local vc = if value == "NEW" then a1 else (if selected then Theme.fg else Theme.dim)
                    Theme.text_right(xr - 18, cy - Theme.size(vk) / 2 - 1, value, vc, va, vk)
                end
            elseif value ~= nil then
                local vk = if item.info then "bold" else "body"
                Theme.text_right(xr, cy - Theme.size(vk) / 2 - 1, value, if item.info then Theme.fg else Theme.dim, va, vk)
            end
        end

        -- scrollbar
        if #items > MENU_ROWS then
            local th = rows * ROW_H
            local tx = x + MW - 7
            Theme.rect(tx, by, 2, th, Theme.white, 0.08 * A, 1)
            local thumb = math.max(24, th * rows / #items)
            local ty = by + (th - thumb) * menu.scroll / math.max(1, #items - rows)
            Theme.rect(tx, ty, 2, thumb, a1, 0.9 * A, 1)
        end
        if menu.scroll > 0 then
            Theme.chevron(x + MW / 2, by - 6, 6, "up", Theme.dim, 0.8 * A, 2)
        end
        if menu.scroll + rows < #items then
            Theme.chevron(x + MW / 2, by + rows * ROW_H + 4, 6, "down", Theme.dim, 0.8 * A, 2)
        end

        -- footer: what the row does, then the buttons
        local fy = y + HEAD_H + body_h
        Theme.rect(x + 1, fy, MW - 2, FOOT_H, Theme.ink2, 0.55 * A, 0)
        Theme.rect(x + 1, fy, MW - 2, 1, Theme.white, 0.06 * A)
        local sel = items[menu.sel]
        local hint_text = if sel ~= nil and sel.hint ~= nil then sel.hint else ""
        if sel ~= nil and menu.confirm == sel.id then
            hint_text = "Press again to confirm, or move away to cancel"
        end
        Theme.text(x + 24, fy + 12, Theme.fit(hint_text, MW - 48, "small"), Theme.dim, pa, "small")
        local kx = x + 24
        local ky = fy + 42
        kx = Theme.key_chip(kx, ky, "ENTER", "Select", A, a1)
        kx = Theme.key_chip(kx, ky, "BKSP", "Back", A, a1)
        kx = Theme.key_chip(kx, ky, "< >", "Change", A, a1)
        Theme.key_chip(kx, ky, "F2", "Close", A, a1)
    end

    -- -----------------------------------------------------------------------
    -- Toast (top centre)
    -- -----------------------------------------------------------------------

    local TOAST_COLOURS = { good = Theme.good, bad = Theme.bad, warn = Theme.warn, info = Theme.pink }

    local function draw_toast()
        if toast.time <= 0 then
            return
        end
        local age = TOAST_S - toast.time
        local alpha = math.min(1.0, age / 0.18, toast.time / 0.45)
        local drop = (1 - Theme.ease_out(age / 0.28)) * 28
        local kind = toast.kind or "info"
        local c = TOAST_COLOURS[kind] or { toast.r, toast.g, toast.b }
        local w = math.max(460, math.max(Theme.measure(toast.title, "bold"), Theme.measure(toast.body, "small")) + 104)
        local h = 70
        local x, y = 960 - w / 2, 60 - drop
        Theme.glow(x, y, w, h, c, 0.28 * alpha, 16, 8)
        Theme.rect(x, y, w, h, Theme.ink, 0.93 * alpha, 8)
        Theme.hgrad(x + 1, y + 1, w - 2, h - 2, c, 0.22 * alpha, Theme.purple, 0.0)
        Theme.rect(x, y + 8, 3, h - 16, c, alpha, 1.5)

        local bx, by = x + 38, y + h / 2
        Theme.circle(bx, by, 16, c, 0.20 * alpha)
        Theme.ring(bx, by, 16, c, 0.8 * alpha, 1.5)
        if kind == "good" then
            Theme.line(bx - 7, by, bx - 2, by + 5, c, alpha, 3)
            Theme.line(bx - 2, by + 5, bx + 8, by - 6, c, alpha, 3)
        elseif kind == "bad" then
            Theme.line(bx - 5, by - 5, bx + 5, by + 5, c, alpha, 3)
            Theme.line(bx - 5, by + 5, bx + 5, by - 5, c, alpha, 3)
        elseif kind == "warn" then
            Theme.line(bx, by - 7, bx, by + 2, c, alpha, 3)
            Theme.circle(bx, by + 7, 2, c, alpha)
        else
            Theme.diamond(bx, by, 6, c, alpha)
        end
        Theme.text(x + 68, y + 14, toast.title, Theme.mix(c, Theme.white, 0.25), alpha, "bold")
        Theme.text(x + 68, y + 14 + Theme.size("bold") + 6, Theme.fit(toast.body, w - 90, "small"), Theme.dim, alpha, "small")
        -- time left
        local left = math.clamp(toast.time / TOAST_S, 0, 1)
        Theme.hgrad(x + 12, y + h - 3, (w - 24) * left, 2, c, 0.7 * alpha, Theme.purple, 0.3 * alpha)
    end

    -- -----------------------------------------------------------------------
    -- Checkpoint beacons (projected from the camera the tick cached)
    -- -----------------------------------------------------------------------

    local function project(wx: number, wy: number, wz: number): (number, number, boolean, number, number, number)
        local xr, yu, zf = CP.to_camera(wx, wy, wz)
        local cam = CP.cam
        if zf <= 0.5 then
            return 0, 0, false, xr, yu, zf
        end
        local sx = 960 + xr / (zf * cam.tan_half * ASPECT) * 960
        local sy = 540 - yu / (zf * cam.tan_half) * 540
        local on = sx > 50 and sx < 1870 and sy > 50 and sy < 1030
        return sx, sy, on, xr, yu, zf
    end

    local function draw_beacons()
        if settings.beacons == false or not CP.cam.ok or not player.ok then
            return
        end
        local mode = ctx.state()
        local a1 = Theme.pink
        for i, b in ipairs(CP.beacons) do
            local primary = b.kind ~= "after"
            local d = dist2d(player.x, player.y, b.x, b.y)
            local sx, sy, on, xr, yu, zf = project(b.x, b.y, b.z + CP.LIFT)
            -- where the game itself draws the point (camera as rendered)
            local g = CP.screen[i]
            if g ~= nil and g.ok then
                sx, sy = g.x, g.y
                on = sx > 50 and sx < 1870 and sy > 50 and sy < 1030
            end
            local near = math.clamp((d - 8) / 30, 0.3, 1) -- fades when close
            local s = math.clamp(1.25 - d / 700, 0.65, 1.1)
            if on then
                if primary then
                    local a = near
                    -- a stem fading down to the checkpoint itself
                    local gx, gy, gon = project(b.x, b.y, b.z + CP.STEM)
                    if g ~= nil and g.gok then
                        gx, gy, gon = g.gx, g.gy, true
                    end
                    local top = sy + 34 * s + Theme.size("bold") + 6
                    if gon and gy > top + 8 then
                        local mid = top + (gy - top) * 0.5
                        Theme.line(sx, top, (sx + gx) / 2, mid, a1, 0.55 * a, 2)
                        Theme.line((sx + gx) / 2, mid, gx, gy, a1, 0.18 * a, 2)
                    end
                    local pulse = (anim.clock * 0.9) % 1
                    Theme.ring(sx, sy, (20 + 22 * pulse) * s, a1, (1 - pulse) * 0.6 * a, 2.5)
                    Theme.glow(sx - 19 * s, sy - 19 * s, 38 * s, 38 * s, a1, 0.35 * a, 8, 19 * s)
                    Theme.circle(sx, sy, 19 * s, Theme.ink, 0.82 * a)
                    if b.kind == "finish" then
                        Theme.checker(sx - 10 * s, sy - 10 * s, 20 * s, 4, 0.95 * a)
                    else
                        Theme.diamond(sx, sy, 10 * s, a1, a)
                    end
                    Theme.ring(sx, sy, 19 * s, a1, a, 2.5)
                    Theme.tri(sx - 7 * s, sy + 22 * s, sx + 7 * s, sy + 22 * s, sx, sy + 30 * s, a1, 0.95 * a)
                    local label = dist_text(d)
                    if b.kind == "start" then
                        label = "START  " .. label
                    elseif b.kind == "finish" then
                        label = "FINISH  " .. label
                    end
                    Theme.text_center(sx, sy + 34 * s, label, Theme.fg, 0.95 * a, "bold", true)
                end
            elseif primary and (mode == "racing" or mode == "countdown" or mode == "create") then
                -- off screen: an arrow on the screen's edge toward it
                local vx, vy = xr, yu
                if zf <= 0.5 then
                    vy = -(math.abs(zf) + math.abs(yu)) -- behind: bring it to the bottom
                end
                local len = math.sqrt(vx * vx + vy * vy)
                if len > 0.001 then
                    vx, vy = vx / len, -vy / len -- screen direction (y down)
                    local rx, ry = 860, 450
                    local t = 1 / math.sqrt((vx / rx) ^ 2 + (vy / ry) ^ 2)
                    local ex, ey = 960 + vx * t, 540 + vy * t
                    local px, py = -vy, vx
                    local pulse = 0.75 + 0.25 * math.sin(anim.clock * 4)
                    Theme.circle(ex, ey, 18, Theme.ink, 0.7)
                    Theme.tri(ex + vx * 16, ey + vy * 16, ex - vx * 6 + px * 10, ey - vy * 6 + py * 10,
                        ex - vx * 6 - px * 10, ey - vy * 6 - py * 10, a1, pulse)
                    Theme.text_center(ex - vx * 30, ey - vy * 30 - 8, dist_text(d), Theme.fg, 0.9, "small", true)
                end
            end
        end
    end

    -- -----------------------------------------------------------------------
    -- Countdown: 3, 2, 1, GO! in the centre, each up the moment it happens
    -- -----------------------------------------------------------------------

    local function draw_countdown()
        local age = anim.cd_age
        local life = if countdown.go then 1.1 else 0.95
        if anim.cd_seq == 0 or age >= life then
            return
        end
        local a = math.min(1, age / 0.08) * math.clamp((life - age) / 0.25, 0, 1)
        local pop = Theme.ease_out(math.clamp(age / 0.22, 0, 1))
        local cx = Theme.screen_w() / 2
        local cy = 400
        local c = if countdown.go then Theme.good else Theme.white
        -- a ring that closes in, and a dark disc behind the number
        local r = 118 - 26 * pop
        Theme.circle(cx, cy, r, Theme.black, 0.45 * a)
        Theme.ring(cx, cy, r, if countdown.go then Theme.good else Theme.pink, a, 5)
        if not countdown.go then
            Theme.ring(cx, cy, r + 14, Theme.pink, 0.35 * a, 2, 0, 1 - math.clamp(age / life, 0, 1))
        end
        local h = Theme.size("hud")
        Theme.text_center(cx, cy - h / 2 - 4 + 18 * (1 - pop), countdown.text, c, a, "hud", true)
    end

    -- -----------------------------------------------------------------------
    -- Everything, in order (behind to front)
    -- -----------------------------------------------------------------------

    function UI.draw()
        draw_beacons()
        draw_toast()
        draw_countdown()
        draw_menu()
    end

    return UI
end
