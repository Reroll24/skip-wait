-- detectors/ftl.lua · FTL 跳跃 / 进出大厅时的飞船外景
-- 判据来自 Impatient Diver（MIT）：小世界里挂着 se_destroyer_supportcannon_* 就是超光速的外景世界，
-- 单位数 584~593；进出大厅的外景世界只有 11~30 个，空降舱发射的那个带 launch kind。
--
-- 2026-12-13 修：原来「FTL 世界一消失就撒手」，但实机加入队伍时是这样走的：
--   15:51:27 FTL 世界 578 单位出现 → 同一秒缩到 <300（到达镜头）→ 15:51:28 世界消失，
--   只剩一个 20 单位的过渡世界 → 15:51:29 目的地船开始加载 → 15:51:31 才出化身。
--   中间那 2~4 秒是玩家眼里「跃迁动画」，却没有任何检测器覆盖，于是一直观看到 1 倍速。
-- 现在把这段锁存（铁律 13）：一旦 FTL 命中，就加速到目的地船加载出化身为���（真实秒兜底）。
--
-- 另一条：到达镜头一律用倍速，不再用 `jump`。
--   * `jump` 推不动「镜头/加载」这类过场（冷冻舱出舱镜头已经吃过一次亏：24 次 jump 姿态表不动）；
--   * instant 模式下倍率恒为 1，屏幕上不会有 x8 标识——玩家会以为根本没生效。
-- 所以「跳过 FTL」只作用于 FTL 大世界那一段；世界一缩就切回倍速。
local M = {}

local FTL_UNITS = 300      -- 低于这个数的小世界不是 FTL（可能是大厅切换或发射）
local SHIP = 1000          -- 主世界比这个大 = 船已加载
local REAL_CAP = 8         -- 锁存后最多再加速这么多真实秒（这是加载窗口，不是过场动画）

function M.new(settings, log)
    local self = { id = 'ftl', priority = 70, scene = nil, settings = settings, log = log }

    function self.reset() self.scene = nil end

    local function finish(why)
        local sc = self.scene
        if sc then
            self.log.fmt('FTL over (%s, %.1f s real, %d frames)', why, sc.real, sc.frames)
        end
        self.reset()
    end

    function self.poll(snap)
        if not self.settings.get('enabled') then self.reset(); return nil end
        local rate = self.settings.get('ftl_multiplier') or 1
        if rate <= 1 then self.reset(); return nil end
        local instant = self.settings.get('skip_ftl') == true

        if snap.mode == 'mission' then
            if self.scene then finish('left for mission') end
            return nil
        end

        local d = snap.destroyer
        if d and d.launch then
            if self.scene then finish('launch world') end
            return nil
        end

        local sc = self.scene
        if not sc then
            -- 只有「炮舰小世界够大」才算开始；到达镜头里的缩小世界由锁存接手
            if not d or d.count < FTL_UNITS then return nil end
            sc = { start = snap.now, last = snap.now, real = 0, frames = 0,
                   index = d.index, phase = 'ftl' }
            self.scene = sc
            self.log.fmt('FTL starts (world %d, %d units)', d.index, d.count)
        end

        local dt = snap.now - sc.last
        if dt < 0 then dt = 0 end
        sc.last = snap.now
        sc.real = sc.real + dt
        sc.frames = sc.frames + 1

        -- 还在大世界 = FTL 本体；世界缩小或消失 = 到达镜头 / 目的地加载
        if d and d.index == sc.index and d.count >= FTL_UNITS then
            sc.phase = 'ftl'
        elseif sc.phase == 'ftl' then
            sc.phase = 'arrival'
            self.log.fmt('FTL arrival (main %d units, world %s)',
                         snap.units or -1,
                         (d and d.index == sc.index) and ('shrunk to ' .. tostring(d.count)) or 'gone')
        end

        -- 目的地船加载出来（原来的 FTL 世界已经不在了）就算收工
        local settled = (not d) or d.index ~= sc.index
        if sc.phase == 'arrival' and settled and snap.mode == 'ship'
            and (snap.units or 0) > SHIP and (snap.avatars or 0) >= 1 then
            finish('ship loaded')
            return nil
        end
        if sc.real >= REAL_CAP then
            finish('cap')
            return nil
        end

        if sc.phase == 'ftl' and instant then
            return { mode = 'instant', jump = 1, budget = 20, key = sc.index, reason = 'ftl' }
        end
        return { mode = 'fast', speed = rate, reason = sc.phase == 'ftl' and 'ftl' or 'ftl-arrival' }
    end

    return self
end

return M
