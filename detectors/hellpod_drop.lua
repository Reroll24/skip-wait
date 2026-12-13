-- detectors/hellpod_drop.lua · 空投发射（只加速「舰桥内镜头向前推」那一段）
-- 用户实测的发射镜头顺序：
--   1. 舰桥内镜头向前推（这一小段要加速）
--   2. 飞船外看空投仓发射（不加速）
--   3. 空投仓往下坠落（不加速）
-- 判据：投放地图关上 = 点了确认 → 开始；带 launch kind 的小世界出现 = 镜头切到船外 → 停。
-- 取消空投也会关地图，但人会在 0.3 秒内离开 17、且永远等不到 launch 世界，这段交给 hellpod_exit。
-- 窗口按游戏秒计（和 hellpod_exit 同一套算法），8 游戏秒兜底。
local M = {}

local MAP_FOV = 1.2       -- 投放地图镜头（实测 1.222）；绝对值可以：该镜头游戏写死，不随玩家 FOV 设置变
local BACK_FOV = 1.15     -- 低于它就算离开了投放地图（正常 1.134、舱内特写 0.698）
local RUN = 15.0          -- 舰桥推进实测 6~7 游戏秒起步、有时更长；到点必停（launch 世界出现会更早收）
local AWAY_SECONDS = 0.3  -- 姿态离开 17 持续这么久才认定是「取消」
local ARM_STABLE = 0.3    -- 投放地图要连续存在这么久才武装（秒）：地图世界会闪，见 poll 注释
local GONE_STABLE = 0.5   -- 地图要连续消失这么久才算「点了确认」（秒）
local POD_STILL = 2.0     -- 舱内镜头静止这么久 = 停在选择/待发画面（秒）
local CAM_MOVE_METERS = 0.05 -- 一帧位移超过这个米数算「镜头在动」
local CAM_MOVE_SECONDS = 0.2 -- 镜头要连续动这么久才算推镜开始（秒）

local POD_ENTER, POD_EXIT, POD_IN, NORMAL = 15, 16, 17, 36

function M.new(settings, log)
    local self = { id = 'hellpod_drop', priority = 68, stage = nil,
                   settings = settings, log = log }

    function self.reset()
        self.stage, self.seen_map, self.away = nil, false, nil
        self.run, self.started, self.last_now = 0, nil, nil
        self.last_key, self.last_posture, self.last_log = nil, nil, nil
        self.on_map_since, self.gone_since, self.latched = nil, nil, false
        self.cam_armed, self.cam_since = false, nil
    end

    local function our_posture(snap)
        local mine = snap.ours_posture
        if mine == nil and (snap.avatars or 0) <= 1 then
            if (snap.pod_enter or 0) > 0 then mine = POD_ENTER
            elseif (snap.pod_in or 0) > 0 then mine = POD_IN end
        end
        return mine
    end

    function self.note(mine, fov, snap)
        local posture_changed = self.last_posture ~= mine
        if not posture_changed and self.last_log and snap.now - self.last_log < 0.4 then return end
        local bucket = fov and string.format('%.2f', fov) or 'nil'
        local key = tostring(mine) .. '|' .. bucket
        if key == self.last_key and not posture_changed then return end
        self.last_key, self.last_posture, self.last_log = key, mine, snap.now
        self.log.fmt('HELLPOD DROP posture %s, fov %s', tostring(mine),
                     fov and string.format('%.3f', fov) or 'nil')
    end

    local function fov_text(fov) return fov and string.format('%.3f', fov) or 'nil' end

    local function leave(why, snap)
        self.log.fmt('HELLPOD DROP over (%s, %d game s / %.1f s real)',
                     why, math.floor((self.run or 0) + 0.5), snap.now - (self.started or snap.now))
        self.reset()
        -- 同一次舱内停留不再重新武装：地图世界会闪、fov 也会抖，不锁住就会
        -- 「武装 → 立刻判确认 → 加速 8 游戏秒 → 再武装」地空转（实机 00:39 连转十几次）。
        self.latched = true
    end

    function self.poll(snap)
        if not self.settings.get('enabled') then self.reset(); return nil end
        local rate = self.settings.get('hellpod_drop') or 1
        if rate <= 1 then self.reset(); return nil end
        local instant = self.settings.get('skip_hellpod_drop') == true
        local now = snap.now

        -- 镜头切到船外（launch 世界出现）= 舰桥推进结束，立刻停；外面那两段不加速
        if snap.launcher then
            if self.stage == 'run' then leave('launch shot begins', snap) end
            self.reset()
            return nil
        end
        if snap.mode ~= 'ship' then
            if self.stage == 'run' then leave('left the ship', snap) end
            self.reset()
            return nil
        end

        local mine = our_posture(snap)
        local fov = snap.cam_fov

        -- 这次舱内停留已经开过一段了：等离开舱位（或整段场景结束）才允许重新武装
        if self.latched then
            if mine == POD_IN or mine == POD_ENTER then return nil end
            self.latched = false
        end

        -- 投放地图**只看相机 FOV**（实测地图上是 1.222、确认后掉到 0.698）。
        -- 之前用「带 mapfloor 的小世界」判，实机发现那个世界是常驻的：确认之后它还在，
        -- 于是「地图关了」永远不成立，检测器武装上却从不发射（00:49 就是这样）。
        local on_map = fov and fov >= MAP_FOV
        if on_map then
            self.on_map_since = self.on_map_since or now
            self.gone_since = nil
        else
            self.on_map_since = nil
            self.gone_since = self.gone_since or now
        end

        -- 第二条路（不依赖投放地图）：在舱里停住（镜头静 ≥ 2 秒），然后在推送镜时镜头会开始动。
        -- 实测舱内静止 move=0.000、推镜时 0.12~0.75 米/帧，分得很开。
        local cam_moving = (snap.cam_move or 0) > CAM_MOVE_METERS
        if cam_moving then self.cam_since = self.cam_since or now else self.cam_since = nil end
        local cam_run = self.cam_since and (now - self.cam_since) >= CAM_MOVE_SECONDS

        if self.stage == nil then
            -- 人在舱里、投放地图开稳了才武装，然后等玩家点确认
            if mine == POD_IN and self.on_map_since and now - self.on_map_since >= ARM_STABLE then
                self.stage, self.seen_map = 'armed', true
                self.log.fmt('HELLPOD DROP armed (drop map, fov %s)', fov_text(fov))
            elseif mine == POD_IN and snap.cam_still and snap.cam_still >= POD_STILL then
                self.stage, self.cam_armed = 'armed', true
                self.log.fmt('HELLPOD DROP armed (pod idle, cam still %.1f s)', snap.cam_still)
            end
            return nil
        end

        if self.stage == 'armed' then
            -- 只有当「地图确实开过」时，地图消失才算确认；走镜头那条路时 seen_map 是 false
            local map_gone = self.seen_map and self.gone_since and now - self.gone_since >= GONE_STABLE
            if map_gone or (self.cam_armed and cam_run) then
                self.stage, self.started = 'run', now
                self.run, self.last_now, self.away = 0, now, nil
                self.last_key, self.last_posture, self.last_log = nil, nil, nil
                self.log.fmt('HELLPOD DROP starts (drop confirmed, posture %s, fov %s)',
                             tostring(mine), fov_text(fov))
            end
            return nil
        end

        -- stage == 'run'
        self.note(mine, fov, snap)

        -- 取消空投：人会离开舱内姿态并保持一小会儿，这段交给 hellpod_exit
        if mine == POD_EXIT or mine == POD_ENTER or mine == NORMAL then
            self.away = self.away or now
            if now - self.away >= AWAY_SECONDS then
                leave('cancelled', snap)
                return nil
            end
        else
            self.away = nil
        end

        local dt = now - (self.last_now or now)
        self.last_now = now
        self.run = (self.run or 0) + (instant and 1 or dt * rate)

        if self.run >= RUN then
            leave('window', snap)
            return nil
        end
        if instant then
            return { mode = 'instant', jump = 1, budget = 6, key = self.started, reason = 'hellpod-bridge' }
        end
        return { mode = 'fast', speed = rate, reason = 'hellpod-bridge' }
    end

    return self
end

return M
