-- core/keys.lua · MDL3 的 Mod Bindings Menu 薄封装
-- 契约按实机源码核对（参考 BFV Hit and Kill Feedback，见 lab/ref-extract）：
--   api.register_binding(id, label, default, { category = <本 mod 的 mod_id> })
--   成功返回 true；失败返回 false, reason（宿主没就绪时也会拒），必须重试。
--   api.version >= 3 时 label 可以是函数（每次打开菜单按当前语言重新取）。
--   api.is_down(id) 返回 boolean，或 number（>0.5 算按下）。
-- 默认按键不在注册时给（注册没有 default-key 参数，第三位是 label 的备用写法）：
-- 走 MDL 的绑定存储 MDL.bindings（set / describe / set_mode / mode_of），
-- 且只在「这个 id 还没绑过」时写，绝不覆盖玩家自己绑的键。
-- 原则：拿不到就把按键当成"永远没按"，功能降级成不可用，绝不抛错影响加速本体。
local M = {}

local RETRY = 3            -- 宿主没就绪时多久再试一次（秒）
local SEED_TRIES = 20      -- 默认键最多尝试写几次
local DEBOUNCE = 0.25      -- 两次「按下」至少间隔这么久，按住抖动/连点都只算一次
local RELEASE = 0.10       -- 松开要保持这么久才算真松开（按住时的状态抖动不算）
local HOLD_GAP = 0.12      -- 按住模式下，电平掉这么久才认定玩家真的松手

function M.new(log, now)
    local self = {
        log = log, now = now or os.clock,
        api = nil, source = nil, version = 0,
        pending = {}, registered = {}, refused = {},
        seeds = {}, seed_tries = 0,
        was = {}, hold = {},
        next_try = 0, logged_absent = false, logged_source = false,
    }

    local function usable(t)
        return type(t) == 'table' and (tonumber(t.api) or 1) >= 1
            and type(t.register_binding) == 'function' and type(t.is_down) == 'function'
    end

    local function find_api()
        local ok, direct = pcall(function() return _G.ModBindingsMenu end)
        if ok and usable(direct) then return direct, 'ModBindingsMenu' end
        for _, host_name in ipairs({ 'MDL3', 'MDL' }) do
            local okh, host = pcall(function() return _G[host_name] end)
            if okh and type(host) == 'table' then
                for _, field in ipairs({ 'mod_bindings_menu', 'mod_bindings', 'bindings_menu',
                                         'bindings', 'binding', 'keybinds' }) do
                    local cand = host[field]
                    if usable(cand) then return cand, host_name .. '.' .. field end
                end
            end
        end
        return nil
    end

    -- MDL 的绑定存储：MDL.bindings.set / describe / set_mode / mode_of
    local function binding_store()
        local ok, mdl = pcall(function() return _G.MDL end)
        local store = (ok and type(mdl) == 'table') and mdl.bindings or nil
        if type(store) == 'table' and type(store.set) == 'function'
            and type(store.describe) == 'function' then
            return store
        end
        return nil
    end

    -- 只给「描述为空」的 id 写默认键；玩家自己绑过的一律不动
    local function seed_defaults()
        if #self.seeds == 0 then return end
        local store = binding_store()
        if not store then return end
        self.seed_tries = self.seed_tries + 1
        local left = {}
        for _, seed in ipairs(self.seeds) do
            local ok, bound = pcall(store.describe, seed.id)
            if not ok then
                left[#left + 1] = seed          -- 读不到状态就别动玩家的绑定，下次再来
            elseif bound ~= nil then
                if type(store.set_mode) == 'function' and seed.mode then
                    local okm, mode = pcall(store.mode_of, seed.id)
                    if okm and mode ~= seed.mode and tostring(bound):lower() == seed.button then
                        pcall(store.set_mode, seed.id, seed.mode)
                        self.log.once('mode-' .. seed.id,
                            string.format('keys: 绑定 %s 的模式改为 %s（原来是 %s）',
                                          seed.id, tostring(seed.mode), tostring(mode)))
                    end
                end
            elseif self.seed_tries <= SEED_TRIES then
                pcall(store.set, seed.id, { device = 'keyboard', button = seed.button })
                if type(store.set_mode) == 'function' and seed.mode then
                    pcall(store.set_mode, seed.id, seed.mode)
                end
                self.log.once('seed-' .. seed.id,
                    string.format('keys: 默认键 %s（%s）写入 %s',
                                  tostring(seed.button):upper(), tostring(seed.mode or 'tap'), seed.id))
                left[#left + 1] = seed
            end
        end
        self.seeds = left
    end

    -- 声明一个绑定。真正的注册在 sync() 里做：宿主可能还没就绪，不能在这里一次性放弃。
    function self.register(id, spec)
        if type(id) ~= 'string' or id == '' then return false end
        if self.registered[id] or self.pending[id] then return self.registered[id] == true end
        self.pending[id] = spec or {}
        return false
    end

    function self.is_registered(id) return self.registered[id] == true end

    -- 每帧调用（内部按 RETRY 节流）：注册 + 写默认键
    function self.sync()
        local t = self.now()
        if t < self.next_try then return end
        self.next_try = t + RETRY

        local waiting = false
        for _ in pairs(self.pending) do waiting = true; break end
        if not waiting and #self.seeds == 0 then return end

        local api, source = find_api()
        if api ~= self.api then
            self.api, self.source = api, source
            self.was = {}
        end
        if not api then
            if not self.logged_absent then
                self.logged_absent = true
                self.log.write('keys: 没有 Mod Bindings Menu，按键功能不可用（设置里也绑不到）')
            end
            return
        end
        self.logged_absent = false
        self.version = tonumber(api.version) or 0
        if not self.logged_source then
            self.logged_source = true
            self.log.fmt('keys: 绑定服务 -> %s（api %s, version %s）',
                         tostring(source), tostring(api.api), tostring(api.version))
        end

        local as_function = self.version >= 3
        for id, spec in pairs(self.pending) do
            local label = spec.label
            if as_function and type(label) == 'string' then
                local fixed = label
                label = function() return fixed end
            end
            local ok, accepted, reason = pcall(api.register_binding, id,
                label, nil, { category = spec.category })
            if ok and accepted == true then
                self.registered[id] = true
                self.pending[id] = nil
                self.log.fmt('keys: 绑定已注册 %s（分组 %s）', id, tostring(spec.category))
                if spec.default_key then
                    self.seeds[#self.seeds + 1] = { id = id, button = spec.default_key,
                                                    mode = spec.mode or 'tap' }
                end
            elseif not self.refused[id] then
                self.refused[id] = true
                self.log.fmt('keys: 绑定注册被拒 %s：%s', id,
                             tostring(ok and (reason or 'false') or accepted))
            end
        end

        seed_defaults()
    end

    -- 边沿检测：这一帧刚按下才算一次（按住不会连发）。
    -- MDL3 只给 is_down（电平），没有 pressed 事件，所以采样抖动、连点、按住都会被我们挡在这里：
    --   按下要「上一帧是松的」+ 距上次接受超过 DEBOUNCE；
    --   松开要连续 RELEASE 秒都没读到按下才算真松开，否则按住的抖动会被当成第二次按下。
    function self.pressed(id)
        local api = self.api
        if not self.registered[id] or not api then return false end
        if type(api.poll) == 'function' then pcall(api.poll) end
        local ok, down = pcall(api.is_down, id)
        if not ok then return false end
        if type(down) == 'number' then down = down > 0.5 end
        if type(down) ~= 'boolean' then return false end

        local t = self.now()
        local st = self.was[id]
        if type(st) ~= 'table' then
            st = { down = false, at = -1e9, released = 0, raw = 0, taken = 0 }
            self.was[id] = st
        end

        if down then
            st.released = 0
            if st.down then return false end
            st.down = true
            st.raw = st.raw + 1
            if self.log.verbose then
                self.log.fmt('key %s down #%d', tostring(id), st.raw)
            end
            if t - st.at < DEBOUNCE then return false end
            st.at = t
            st.taken = st.taken + 1
            return true
        end

        if st.down then
            if st.released == 0 then st.released = t end
            if t - st.released >= RELEASE then st.down = false end
        end
        return false
    end

    -- 按住模式：is_down 本来就是电平，直接用它，只给松开留一点容错
    -- （电平掉一帧就当松手会把加速打成断续，所以要求持续 HOLD_GAP 秒没读到按下）
    function self.held(id)
        local api = self.api
        if not self.registered[id] or not api then return false end
        if type(api.poll) == 'function' then pcall(api.poll) end
        local ok, down = pcall(api.is_down, id)
        if not ok then return false end
        if type(down) == 'number' then down = down > 0.5 end
        if type(down) ~= 'boolean' then return false end

        local t = self.now()
        local st = self.hold[id]
        if type(st) ~= 'table' then
            st = { on = false, released = 0 }
            self.hold[id] = st
        end
        if down then
            st.on, st.released = true, 0
        elseif st.on then
            if st.released == 0 then st.released = t end
            if t - st.released >= HOLD_GAP then st.on = false end
        end
        return st.on
    end

    -- 诊断用：返回 (算了几次, 收到几次「按下」)。两者不相等说明有按下被去抖挡掉了。
    function self.counters(id)
        local st = self.was[id]
        if type(st) ~= 'table' then return 0, 0 end
        return st.taken or 0, st.raw or 0
    end

    -- 诊断用：游戏 VM 里到底怎么读原始输入。要把「玩家动了没有」当判据之前，先用它确认签名。
    -- 只跑一次；哪种调用失败都只记一行，不影响任何功能。
    function self.probe_raw()
        if self.raw_probed then return end
        self.raw_probed = true
        -- 三条找表的路都试一遍并记下类型：上一次只试了 _G.Keyboard，结果报「没有 Keyboard 表」，
        -- 但别的 mod（MDL3 的探针）在同一个 VM 里能读到，说明是我们这边取的路径不对。
        local cands = {
            { '_G.Keyboard', function() return _G.Keyboard end },
            { 'Keyboard', function() return Keyboard end },
            { 'stingray.Keyboard', function() return _G.stingray and _G.stingray.Keyboard end },
        }
        local kb = nil
        for _, c in ipairs(cands) do
            local ok, v = pcall(c[2])
            self.log.fmt('raw input: %s -> %s (type %s)', c[1],
                         ok and tostring(v) or ('ERR ' .. tostring(v)), type(v))
            if ok and v ~= nil and kb == nil then kb = v end
        end
        if kb == nil then
            self.log.write('raw input: 三条路都拿不到 Keyboard，读不了原始输入')
            return
        end
        local okid, v = pcall(function() return kb.button_id('w') end)
        self.log.fmt('raw input: button_id("w") -> %s', okid and tostring(v) or ('ERR ' .. tostring(v)))
        local id = okid and tonumber(v) or nil
        if not id then return end
        local tries = {
            { 'pressed(1, id)', function() return kb.pressed(1, id) end },
            { 'button_down(1, id)', function() return kb.button_down(1, id) end },
            { 'button(1, id)', function() return kb.button(1, id) end },
            { 'pressed(0, id)', function() return kb.pressed(0, id) end },
        }
        for _, t in ipairs(tries) do
            local ok, r = pcall(t[2])
            self.log.fmt('raw input: %s -> %s', t[1], ok and tostring(r) or ('ERR ' .. tostring(r)))
        end
    end

    return self
end

return M
