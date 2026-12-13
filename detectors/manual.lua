-- detectors/manual.lua · 在自家舰队上手动开一段加速（赶路用）
-- 优先级 10（最低）：任何场景检测器（登录 80 / FTL 70 / 空降舱 66 / 电梯 60 / 结算 50）都能压过它，
-- 所以不需要在别处加互斥条件——仲裁器取的是最高优先级。
--
-- 两种触发方式（设置里选，默认「按住」）：
--   hold   按住快捷键时加速，松开就停——直接用绑定的电平（is_down），没有边沿可丢
--   toggle 按一下开、再按一下关
--
-- 停机条件（任一满足就关）：
--   * 松开键（hold）/ 再按一次键（toggle）
--   * 不在自家舰队上（mode 不是 ship，或船标记不足）
--   * 已经进了空降舱（pod_enter / pod_in 出现）——必须抢在空降舱检测器接管之前停
--   * 超过硬上限
local M = {}

local BIND_ID = 'skipwait.manual_boost'
local BIND_CATEGORY = 'skipwait.manual'   -- 与「06 手动加速」那节的 mod_id 相同，绑定行就落在那节里
local DEFAULT_KEY = 'space'
-- 默认按住，所以绑定也按 hold 存：tap 语义下 is_down 可能只给一次脉冲，按住会变成一闪一闪
local DEFAULT_MODE = 'hold'
local CAP_SECONDS = 300        -- 硬上限：真实秒，防止忘了关

function M.new(settings, log, keys, locales, lang)
    local self = { id = 'manual', priority = 10, settings = settings, log = log,
                   keys = keys, on = false, since = 0 }

    local function text(key)
        local code = 'zh'
        if type(lang) == 'function' then code = lang() or 'zh' end
        return locales and locales.text(code, key) or key
    end

    if keys then
        keys.register(BIND_ID, {
            label = function() return text('opt.manual_boost.label') end,
            category = BIND_CATEGORY,
            default_key = DEFAULT_KEY,
            mode = DEFAULT_MODE,
        })
    end

    local function rate()
        local v = settings.get('manual_multiplier')
        if type(v) ~= 'number' then return 1 end
        return v
    end

    -- 「我在不在舱里」只看我自己：队友坐进空降舱（别人的船、房主在舱里）不该让我这边被拒
    local function in_pod(snap)
        local mine = snap.ours_posture
        if mine ~= nil then return mine == 15 or mine == 17 end
        if (snap.avatars or 0) <= 1 then
            return (snap.pod_enter or 0) > 0 or (snap.pod_in or 0) > 0
        end
        return false       -- 认不出自己、船上又有别人：不猜，别把队友的舱算到我头上
    end

    -- 允许开的前提：在自家舰队上、且（单人 或 已允许多人）
    local function allowed(snap)
        if settings.get('enabled') ~= true then return false, 'master off' end
        if rate() <= 1 then return false, 'multiplier off' end
        if snap.mode ~= 'ship' then return false, 'not on the ship' end
        if (snap.markers or 0) < 2 then return false, 'ship not loaded' end
        if in_pod(snap) then return false, 'in the pod' end
        local players = snap.players
        if players ~= nil and players > 1 and settings.get('manual_mp') ~= true then
            return false, 'multiplayer not allowed'
        end
        return true
    end

    local function stop(why)
        self.on = false
        self.log.fmt('MANUAL off (%s)', why)
    end

    -- 1 = 按住（默认），2 = 切换
    local function hold_mode() return settings.get('manual_mode') ~= 2 end

    function self.reset() self.on = false end

    local function start(snap, how)
        self.on = true
        self.since = snap.now
        if how == 'hold' then
            self.log.fmt('MANUAL on x%s (hold)', tostring(rate()))
        else
            local press, down = 1, 1
            if type(self.keys.counters) == 'function' then
                press, down = self.keys.counters(BIND_ID)
            end
            -- press < down 说明有按下被去抖挡掉了，跑日志时能一眼看出来
            self.log.fmt('MANUAL on x%s (press #%d, down %d)', tostring(rate()), press, down)
        end
    end

    -- 被拒也要留痕：以前是「同一原因只记一次」，第一次发生在十分钟前的任务里，
    -- 之后每次被拒都静默，日志里就只剩「我按了但什么都没发生」。
    local refuse = { why = nil, at = -1e9 }
    local function ignored(why, now)
        local key = tostring(why)
        local t = tonumber(now) or 0
        if refuse.why == key and t - refuse.at < 10 then return end
        refuse.why, refuse.at = key, t
        self.log.fmt('MANUAL ignored (%s)', key)
    end

    function self.poll(snap)
        if hold_mode() then
            local down = self.keys and type(self.keys.held) == 'function'
                         and self.keys.held(BIND_ID)
            if down then
                if not self.on then
                    local ok, why = allowed(snap)
                    if ok then start(snap, 'hold') else ignored(why, snap.now) end
                end
            elseif self.on then
                stop('released')
            end
        elseif self.keys and self.keys.pressed(BIND_ID) then
            if self.on then
                stop('key')
            else
                local ok, why = allowed(snap)
                if ok then start(snap, 'toggle') else ignored(why, snap.now) end
            end
        end

        if not self.on then return nil end

        -- 已经在开：每帧复查一遍停机条件
        if snap.mode ~= 'ship' or (snap.markers or 0) < 2 then stop('left the ship')
        elseif in_pod(snap) then stop('entered the pod')
        elseif rate() <= 1 or settings.get('enabled') ~= true then stop('turned off')
        elseif snap.now - self.since > CAP_SECONDS then stop('cap')
        else return { mode = 'fast', speed = rate(), reason = 'manual' } end
        return nil
    end

    return self
end

return M
