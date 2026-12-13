-- core/hud.lua · 左下角的倍速提示（纯视图，绝不参与任何判定）
-- 画法照抄实机验证过的做法（像素蓝粉 HUD / mods/hd2demo/ds2_hud）：
--   1. 画布在帧里懒建，首次真要画时才建；建完先用 screen() 校验，不合格就丢掉重来；
--   2. begin/finish/show/clear/destroy 返回 false 表示「被拒」，不是成功；
--   3. 文字一律 5x7 点阵、用矩形现画，不依赖 MDL3 的原生字体服务
--      （字体服务没起来时原生文字不显示，矩形照常）；顺带这就是参考 mod 的视觉风格；
--   4. 只在倍速变化时重画：MDL3 对相同内容本来就去重，我们连提交都省了。
local M = {}

local LAYER = 99           -- 顶层：夹在其他 mod 的画布之上，免得每次重画把它们一起级联重建
local HEARTBEAT = 0.7      -- 文案没变也隔这么久重画一次：画布会被过场/加载器收走，一次 show 不保证一直在
local BASE_HEIGHT = 1080
local MARGIN_BOTTOM = 96
local BIG = 30             -- 倍率字高（基准单位）
local SMALL = 11           -- 标签字高
local PAD_X, PAD_Y = 10, 8
local GAP = 6
local ACCENT_W = 4
local RETRY = 0.5          -- 建画布失败后多久再试

-- 黄色主题：暖黑底 + 琥珀竖条 + 亮黄倍率（比蓝粉更醒目）
local COL_BLOCK  = { 14, 11, 4, 200 }
local COL_EDGE   = { 255, 213, 0, 130 }
local COL_ACCENT = { 255, 170, 0, 245 }
local COL_BIG    = { 255, 214, 10, 255 }
local COL_SMALL  = { 255, 240, 190, 220 }
local COL_SHADOW = { 18, 10, 0, 200 }

local GLYPHS = {
    ['0'] = { '.###.', '#...#', '#..##', '#.#.#', '##..#', '#...#', '.###.' },
    ['1'] = { '..#..', '.##..', '..#..', '..#..', '..#..', '..#..', '.###.' },
    ['2'] = { '.###.', '#...#', '....#', '...#.', '..#..', '.#...', '#####' },
    ['3'] = { '####.', '....#', '....#', '.###.', '....#', '....#', '####.' },
    ['4'] = { '...#.', '..##.', '.#.#.', '#..#.', '#####', '...#.', '...#.' },
    ['5'] = { '#####', '#....', '####.', '....#', '....#', '#...#', '.###.' },
    ['6'] = { '..##.', '.#...', '#....', '####.', '#...#', '#...#', '.###.' },
    ['7'] = { '#####', '....#', '...#.', '..#..', '.#...', '.#...', '.#...' },
    ['8'] = { '.###.', '#...#', '#...#', '.###.', '#...#', '#...#', '.###.' },
    ['9'] = { '.###.', '#...#', '#...#', '.####', '....#', '...#.', '.##..' },
    ['x'] = { '.....', '.....', '#...#', '.#.#.', '..#..', '.#.#.', '#...#' },
    ['-'] = { '.....', '.....', '.....', '#####', '.....', '.....', '.....' },
    [' '] = { '.....', '.....', '.....', '.....', '.....', '.....', '.....' },
    ['S'] = { '.####', '#....', '#....', '.###.', '....#', '....#', '####.' },
    ['P'] = { '####.', '#...#', '#...#', '####.', '#....', '#....', '#....' },
    ['E'] = { '#####', '#....', '####.', '#....', '#....', '#....', '#####' },
    ['D'] = { '####.', '#...#', '#...#', '#...#', '#...#', '#...#', '####.' },
    ['M'] = { '#...#', '##.##', '#.#.#', '#.#.#', '#...#', '#...#', '#...#' },
    ['A'] = { '.###.', '#...#', '#...#', '#####', '#...#', '#...#', '#...#' },
    ['N'] = { '#...#', '##..#', '#.#.#', '#.#.#', '#..##', '#...#', '#...#' },
    ['U'] = { '#...#', '#...#', '#...#', '#...#', '#...#', '#...#', '.###.' },
    ['L'] = { '#....', '#....', '#....', '#....', '#....', '#....', '#####' },
}

-- 加载时把每行连续的亮格合并成一个矩形（数字约 4~9 个矩形/字），运行时不再逐格判断
local RUNS = {}
do
    local function runs(rows)
        local out, open = {}, {}
        for ry = 1, #rows do
            local row, rx, n, nopen = rows[ry], 1, #rows[ry], {}
            while rx <= n do
                if row:sub(rx, rx) == '#' then
                    local x0 = rx
                    while rx <= n and row:sub(rx, rx) == '#' do rx = rx + 1 end
                    local key = x0 * 64 + (rx - x0)
                    local r = open[key]
                    if r then
                        r[4] = r[4] + 1
                    else
                        r = { x0 - 1, ry - 1, rx - x0, 1 }
                        out[#out + 1] = r
                    end
                    nopen[key] = r
                else
                    rx = rx + 1
                end
            end
            open = nopen
        end
        return out
    end
    for ch, rows in pairs(GLYPHS) do RUNS[ch] = runs(rows) end
end

local function snap(value, scale)
    return math.floor(value * scale + 0.5) / scale
end

-- 一格边长：按屏幕像素取整，1080 / 1440 / 4K 下都是硬边
local function cell(height, scale)
    local px = math.floor(height / 7 * scale + 0.5)
    if px < 1 then px = 1 end
    return px / scale
end

local function text_width(str, pw)
    local n = #str
    if n <= 0 then return 0 end
    return n * 6 * pw - pw
end

local function px_text(cv, str, x, y, pw, scale, color, shadow, shadow_off)
    local cx, cy = snap(x, scale), snap(y, scale)
    local adv = 6 * pw
    for i = 1, #str do
        local glyph = RUNS[str:sub(i, i)] or RUNS['-']
        for j = 1, #glyph do
            local q = glyph[j]
            if shadow then
                cv:rect(cx + q[1] * pw + shadow_off, cy + q[2] * pw + shadow_off,
                        q[3] * pw, q[4] * pw, shadow)
            end
        end
        for j = 1, #glyph do
            local q = glyph[j]
            cv:rect(cx + q[1] * pw, cy + q[2] * pw, q[3] * pw, q[4] * pw, color)
        end
        cx = cx + adv
    end
end

local function multiplier_text(rate)
    local n = math.floor((tonumber(rate) or 1) + 0.5)
    return 'x' .. tostring(n)
end

local function tag_text(reason)
    if reason and tostring(reason):match('^manual') then return 'MANUAL' end
    return 'SPEED'
end

-- screen() 给的 h 是画布单位下的高度；万一某个实现给的是像素高度，按 scale 折回来
local function screen_height(s, scale)
    local h = tonumber(type(s) == 'table' and s.h or nil)
    if not h or h < 200 then return BASE_HEIGHT end
    if h > 1600 and scale > 0 then h = h / scale end
    if h < 200 then return BASE_HEIGHT end
    return h
end

function M.new(log, settings, clock)
    local self = { log = log, settings = settings,
                   canvas = nil, visible = false, last = nil,
                   retry_at = 0, probed = false, gui = nil, broken = false,
                   logged_first = false }

    local now = clock or os.clock

    local function api()
        if self.probed then return self.gui end
        self.probed = true
        local ok, mdl3 = pcall(function() return _G.MDL3 end)
        local gui = (ok and type(mdl3) == 'table' and type(mdl3.gui) == 'table') and mdl3.gui or nil
        if not gui then
            local ok2, mdl = pcall(function() return _G.MDL end)
            gui = (ok2 and type(mdl) == 'table' and type(mdl.gui) == 'table') and mdl.gui or nil
        end
        if gui and (tonumber(gui.api) or 0) >= 1 then
            self.gui = gui
            self.log.write('hud: MDL3.gui ' .. tostring(gui.api) .. ' 可用')
        else
            self.log.write('hud: 没有可用的 MDL3.gui，屏幕提示关闭（加速不受影响）')
        end
        return self.gui
    end

    local function drop(cv, why)
        if cv then
            pcall(function() cv:clear() end)
            pcall(function() cv:destroy() end)
        end
        self.canvas, self.visible, self.last = nil, false, nil
        self.retry_at = now() + RETRY
        self.log.once('hud-drop', 'hud: 画布失效（' .. tostring(why) .. '），稍后重建')
    end

    -- 懒建 + 校验：screen() 必须给出合理的 w/h，否则这个画布不算数
    local function ensure()
        if self.canvas then return self.canvas end
        if self.broken then return nil end
        local t = now()
        if t < self.retry_at then return nil end
        local gui = api()
        if not gui then self.broken = true; return nil end
        local ok, cv = pcall(gui.canvas, { layer = LAYER })
        if not ok or type(cv) ~= 'table' then
            self.retry_at = t + RETRY
            self.log.once('hud-make', 'hud: 建画布失败，稍后再试')
            return nil
        end
        local oks, s = pcall(function() return cv:screen() end)
        if not oks or type(s) ~= 'table' or type(s.w) ~= 'number' or type(s.h) ~= 'number'
            or s.w < 1 or s.h < 1 or s.w > 20000 or s.h > 20000 then
            drop(cv, 'screen() 返回 ' .. tostring(s))
            return nil
        end
        self.canvas, self.last = cv, nil
        return cv
    end

    function self.hide()
        if self.canvas and self.visible then
            -- show(false) 未必清内容，两个都做一遍，藏起来这件事不留余地
            pcall(function() self.canvas:clear() end)
            pcall(function() self.canvas:show(false) end)
            if self.log.verbose then self.log.write('hud: 隐藏') end
        end
        self.visible, self.last = false, nil
    end

    -- rate <= 1 时隐藏；否则只在文案变化时重画
    function self.update(rate, reason)
        if self.settings and self.settings.get('hud_prompt') == false then
            self.hide(); return
        end
        if type(rate) ~= 'number' or rate <= 1 then self.hide(); return end

        local cv = ensure()
        if not cv then return end

        local ok, s = pcall(function() return cv:screen() end)
        if not ok or type(s) ~= 'table' or type(s.w) ~= 'number' or type(s.h) ~= 'number'
            or s.w < 1 or s.h < 1 then
            drop(cv, 'screen() 失效')
            return
        end

        local big, tag = multiplier_text(rate), tag_text(reason)
        local signature = big .. '|' .. tag
        local t = now()
        -- 同一份文案也要定期重画 + 重新 show：实测加速中途标识会整段不出现或者一闪就没，
        -- 原因是画布被游戏/加载器收走或盖上，而我们只在文案变化时才重画。
        if self.visible and self.last == signature and (t - (self.drawn_at or -1e9)) < HEARTBEAT then
            return
        end

        local scale = tonumber(s.scale)
        if not scale or scale <= 0 then scale = 1 end

        local pw_big = cell(BIG, scale)
        local pw_small = cell(SMALL, scale)
        local content_w = math.max(text_width(big, pw_big), text_width(tag, pw_small))
        local block_w = ACCENT_W + PAD_X * 2 + content_w
        local block_h = PAD_Y * 2 + 7 * pw_small + GAP + 7 * pw_big
        local h = screen_height(s, scale)
        local width = tonumber(s.w)
        if not width or width < 1 then width = BASE_HEIGHT * 16 / 9 end
        local x = snap((width - block_w) / 2, scale)   -- 水平居中
        local y = snap(h - MARGIN_BOTTOM - block_h, scale)
        local tx = x + ACCENT_W + PAD_X
        local ty_small = y + PAD_Y
        local ty_big = ty_small + 7 * pw_small + GAP
        local shadow_off = snap(pw_big * 0.6, scale)

        local drawn, err = pcall(function()
            if cv:begin() == false then error('canvas begin rejected') end
            cv:rect(x, y, block_w, block_h, COL_BLOCK)
            cv:frame(x, y, block_w, block_h, 1, COL_EDGE)
            cv:rect(x, y, ACCENT_W, block_h, COL_ACCENT)
            px_text(cv, tag, tx, ty_small, pw_small, scale, COL_SMALL, nil, 0)
            px_text(cv, big, tx, ty_big, pw_big, scale, COL_BIG, COL_SHADOW, shadow_off)
            if cv:finish() == false then error('canvas finish rejected') end
        end)

        if not drawn then
            drop(cv, tostring(err))
            return
        end

        -- show 被拒不算致命：内容已经提交，下一帧还会再来一次
        local shown, shown_res = pcall(function() return cv:show(true) end)
        if not shown or shown_res == false then
            self.log.once('hud-show', 'hud: 画布 show(true) 被拒：' .. tostring(shown_res))
        end

        self.visible, self.last, self.drawn_at = true, signature, t
        -- 详细日志：把画布状态一起记下来。有的过场（鹈鹕起飞、结算画面）里 MDL3.gui 收下了图元
        -- （WATCH 的 MDL3.gui 计数在涨）但屏幕上没有——那种情况 Lua 侧无解，先留证据。
        if self.log.verbose then
            local okst, st = pcall(function() return cv:status() end)
            if okst and type(st) == 'table' then
                self.log.fmt('hud: 状态 items=%s font=%s problem=%s',
                             tostring(st.items), tostring(st.font), tostring(st.problem))
            end
        end
        if self.log.verbose then self.log.fmt('hud: 显示 %s', signature) end

        if not self.logged_first then
            self.logged_first = true
            local oks, st = pcall(function() return cv:status() end)
            st = (oks and type(st) == 'table') and st or {}
            self.log.fmt('hud: 首帧 %s 屏幕=%sx%s scale=%s 位置=%s,%s 底块=%sx%s 图元=%s 字体=%s 问题=%s',
                signature, tostring(s.w), tostring(s.h), tostring(scale),
                tostring(x), tostring(y), tostring(block_w), tostring(block_h),
                tostring(st.items), tostring(st.font), tostring(st.problem))
            if st.font == false then
                self.log.write('hud: 原生字体服务不可用（不影响：这里是点阵字）')
            end
        end
    end

    function self.destroy()
        if self.canvas then
            pcall(function() self.canvas:destroy() end)
        end
        self.canvas, self.visible, self.last = nil, false, nil
    end

    -- 不预建画布：构造期（chunk 加载中）建的画布在实机上不可见，改成帧里懒建
    return self
end

return M
