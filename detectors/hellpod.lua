-- detectors/hellpod.lua · 进入空降舱 → 投放地图
-- 判据：姿态层 14 的 15（踏进）与 17（舱内）；镜头拉到投放地图（1.222）就结束。
-- 「我」用离主相机最近的那个 Helldiver 判定，队友去坐舱不会连累我（多人认不出来就不动）。
--
-- 进舱动画只有两三游戏秒（踏进 → 关门 → 配装页）。超过 RUN 还没到投放地图，就不是过场了，
-- 而是在等别人：多人房里房主不放行时，玩家会一直停在舱内的配装页。这种情况按 30 真实秒
-- 兜底会一路 x8，表现为「准备界面一直保持 x8」——所以这里按游戏秒记账，到点必停。
local M = {}

local POD_ENTER, POD_IN = 15, 17
local MAP_FOV = 1.2       -- 绝对值可以：投放地图是游戏写死的镜头，不随玩家 FOV 设置变（见 docs/game-facts.md）
-- 这一段只管「走进舱 + 舱门关」的过场（两三游戏秒）。舱内选任务 / 等别人放行不是过场，
-- 一律不加速；发射前的推镜由 hellpod-drop 单独负责。曾经把这里按身份分成 4/120 秒，
-- 结果是把舱内等待也一起 8x 了（实机反馈）。
local RUN = 6             -- 进舱过场的窗口（游戏秒）
local PROBE_SECONDS = 0.3 -- 舱内诊断探针的间隔（真实秒）
local PROBE_MOST = 120    -- 单次进舱最多打这么多行：配装页可以停很久，别把日志灌满

function M.new(settings, log)
    local self = { id = 'hellpod', priority = 66, scene = nil, latched = false,
                   settings = settings, log = log }

    function self.reset() self.scene = nil end

    function self.poll(snap)
        if not self.settings.get('enabled') then self.reset(); self.latched = false; return nil end
        local rate = self.settings.get('hellpod_entry') or 1
        if rate <= 1 then self.reset(); self.latched = false; return nil end
        local instant = self.settings.get('skip_hellpod') == true

        local mine = snap.ours_posture
        if mine == nil and (snap.avatars or 0) <= 1 then
            if (snap.pod_enter or 0) > 0 then mine = POD_ENTER
            elseif (snap.pod_in or 0) > 0 then mine = POD_IN end
        end
        if mine == nil then self.reset(); self.latched = false; return nil end

        -- 诊断探针：舱内每 PROBE_SECONDS 真实秒一行，把「发射推镜到底怎么动」记下来。
        -- 目标是给发射段找一条不依赖相机 FOV、也不依赖投放地图世界的判据（用户建议看镜头行为）。
        -- 只读快照；详细日志关闭时不输出；单次进舱最多 PROBE_MOST 行。
        if self.log.verbose and (mine == POD_ENTER or mine == POD_IN) then
            local t = snap.now
            if t >= (self.next_probe or 0) and (self.probes or 0) < PROBE_MOST then
                self.next_probe = t + PROBE_SECONDS
                self.probes = (self.probes or 0) + 1
                local function xyz(p)
                    if not p then return '?' end
                    return string.format('%.1f,%.1f,%.1f', p[1], p[2], p[3])
                end
                local function num(v, f) return v ~= nil and string.format(f, v) or '?' end
                self.log.fmt('POD probe posture=%s fov=%s cam=%s move=%s path=%s still=%s ' ..
                    'pod_st=[%s] units=%d avatars=%d ours_gap=%s map=%s',
                    tostring(mine), num(snap.cam_fov, '%.3f'), xyz(snap.cam_pos),
                    num(snap.cam_move, '%.3f'), num(snap.cam_path, '%.2f'), num(snap.cam_still, '%.1f'),
                    tostring(snap.pod_sig), snap.units or 0, snap.avatars or 0,
                    num(snap.ours_gap, '%.1f'), tostring(snap.mapfloor_world ~= nil))
            end
        else
            self.next_probe, self.probes = nil, 0
        end

        local entering, inside = mine == POD_ENTER, mine == POD_IN
        if not entering and not inside then
            if self.scene then
                self.log.fmt('HELLPOD over (%.1f s)', snap.now - self.scene.start)
                self.reset()
            end
            self.latched = false
            return nil
        end

        -- 镜头已经在投放地图上：这一段结束，并锁住直到姿态变化。
        -- 不锁的话每帧都会「开始→立刻结束」，日志刷爆、加速也停不下来。
        if inside and snap.cam_fov and snap.cam_fov >= MAP_FOV then
            if self.scene then
                self.log.fmt('HELLPOD over (camera on the drop map, %.1f s)', snap.now - self.scene.start)
                self.reset()
            end
            self.latched = true
            return nil
        end
        if self.latched then return nil end

        if not self.scene then
            self.scene = { start = snap.now, last = snap.now, game = 0 }
            self.log.fmt('HELLPOD starts (%s)', entering and 'stepping in' or 'inside the pod')
        end

        local sc = self.scene
        local dt = snap.now - sc.last
        if dt < 0 then dt = 0 end
        sc.last = snap.now
        sc.game = sc.game + (instant and 1 or dt * rate)
        if sc.game >= RUN then
            self.log.fmt('HELLPOD over (window %ds game time, posture %d, fov %s)',
                         RUN, mine, snap.cam_fov and string.format('%.3f', snap.cam_fov) or 'nil')
            self.reset()
            self.latched = true
            return nil
        end

        if instant then
            return { mode = 'instant', jump = 1, budget = 12, key = sc.start,
                     reason = entering and 'hellpod-enter' or 'hellpod-in' }
        end
        return { mode = 'fast', speed = rate, reason = entering and 'hellpod-enter' or 'hellpod-in' }
    end

    return self
end

return M
