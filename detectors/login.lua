-- detectors/login.lua · 登录后飞入飞船 + 走向舰桥
-- 判据来自 Impatient Diver（MIT）：
--   第一段：主世界就是那个带炮的小世界，而且还没见过船（登录外景，54~63 单位）；
--   第二段：船加载后主相机视角先收窄、再变宽，就是走完了舰桥。
--
-- 2026-11-06 修：原来的「宽」是绝对值（fov > 1.0），玩家把游戏 FOV 调小之后，
-- 正常视角本身就可能低于 1.0，于是永远等不到收工，只能靠 45 秒（真实时间）兜底，
-- 玩家恢复操作后还带着 x8。现在改成：
--   * 视角阈值按本场过场里见过的最宽视角取比例，跟玩家 FOV 设置无关；
--   * 上限按「游戏秒」记账（每帧 dt * 倍率），走桥段最多 4 游戏秒、整段 12 游戏秒；
--   * 另外接受「姿态回到 36（normal）+ 镜头已经很宽」作为恢复操作的信号。
local M = {}

local WIDE_RATIO = 0.85     -- 相对本场最宽视角，超过就算「已经变宽」
local NARROW_RATIO = 0.55   -- 低于这个比例算「镜头收窄」
local WALK_GRACE = 0.6      -- 进入走桥段后至少观察这么久才认「变宽」（游戏秒）
local NARROW_HOLD = 2       -- 姿态已正常、镜头还窄着：最多再等这么多游戏秒（实测差约 2 秒）
local WALK_CAP = 12         -- 没收到窄时：走桥段最多加速 12 游戏秒（8x 下约 1.5 真实秒）
local WALK_CAP_NARROW = 20  -- 镜头还收窄着就说明过场没结束，这时候放宽，等它自己变宽
local GAME_CAP = 16         -- 整段（外景 + 走桥）没收到窄时的上限
local GAME_CAP_NARROW = 24  -- 收窄期间的整段上限

function M.new(settings, log)
    local self = { id = 'login', priority = 80, scene = nil, settings = settings, log = log }

    function self.reset() self.scene = nil end

    function self.poll(snap)
        if not self.settings.get('enabled') then self.reset(); return nil end
        local rate = self.settings.get('login_multiplier') or 1
        if rate <= 1 then self.reset(); return nil end
        local instant = self.settings.get('skip_login') == true
        local now = snap.now
        local d = snap.destroyer

        if not self.scene then
            if d and d.index == snap.main_index and not snap.ship_seen then
                self.scene = { start = now, last = now, game = 0, walk_at = nil, walk_game = nil,
                               fov_max = snap.cam_fov or 0, narrowed = false, normals = 0, walk_frames = 0 }
                self.log.fmt('LOGIN outside (world %d, %d units)', d.index, d.count)
            end
            return nil
        end

        local sc = self.scene

        -- 游戏秒记账：真实 dt * 当前倍率。所有上限都按它算，跟帧率、倍率无关。
        local dt = now - sc.last
        if dt < 0 then dt = 0 end
        sc.last = now
        -- 瞬时跳过时实际倍率是 1（靠 jump 推），别按 rate 记账
        sc.game = sc.game + dt * (instant and 1 or rate)


        local fov = snap.cam_fov
        if fov and fov > sc.fov_max then sc.fov_max = fov end
        -- 收窄是一次性事件：记下来才能知道「先窄后宽」这条判据到底有没有机会成立
        if fov and sc.fov_max > 0 and fov < sc.fov_max * NARROW_RATIO and not sc.narrowed then
            sc.narrowed = true
            self.log.fmt('LOGIN saw narrow phase (fov %.3f of %.3f)', fov, sc.fov_max)
        end

        -- 收窄本身就能证明过场还没结束：这时候给宽预算，让「镜头变宽」这条真判据自己收工，
        -- 而不是被兜底上限提前掐掉（实测停的那一刻 fov 还是 0.349，0.2 秒后就变宽了）。
        local walk_cap = sc.narrowed and WALK_CAP_NARROW or WALK_CAP
        local game_cap = sc.narrowed and GAME_CAP_NARROW or GAME_CAP

        if not instant and sc.game > game_cap then
            self.log.fmt('LOGIN stop (cap %ds game time) fov %.3f of %.3f narrowed=%s normal=%d avatars=%d',
                         game_cap, fov or 0, sc.fov_max, tostring(sc.narrowed), snap.normal, snap.avatars)
            self.reset(); return nil
        end

        -- 第一段：外面还没船
        if not sc.walk_at then
            if snap.units > 1000 then
                sc.walk_at = now
                sc.walk_game = sc.game
                self.log.fmt('LOGIN walk to the bridge (ship up, %.1f s game time, fov %.3f of %.3f) avatars=%d ours=%s',
                             sc.walk_game, fov or 0, sc.fov_max, snap.avatars,
                             snap.ours_posture ~= nil and tostring(snap.ours_posture) or 'nil')
            elseif not d or d.index ~= snap.main_index then
                self.log.write('LOGIN stop (outside shot gone)')
                self.reset(); return nil
            end
            if not sc.walk_at then
                if instant then
                    return { mode = 'instant', jump = 1, budget = 22, key = sc.start, reason = 'login-outside' }
                end
                return { mode = 'fast', speed = rate, reason = 'login-outside' }
            end
        end

        -- 第二段：走舰桥。收工的判据按「先便宜、后兜底」排。
        local since_walk = sc.game - sc.walk_game
        if instant then
            -- jump 模式的兜底：走桥段最多再跳这么多帧，额度用完后别继续按 8x 播
            sc.walk_frames = sc.walk_frames + 1
            if sc.walk_frames > 40 then
                self.log.fmt('LOGIN stop (instant walk %d frames) fov %.3f of %.3f narrowed=%s normal=%d',
                             sc.walk_frames, fov or 0, sc.fov_max, tostring(sc.narrowed), snap.normal)
                self.reset(); return nil
            end
        end
        -- 「变宽」必须真的先见过收窄，否则 fov 一路不动也会被当成变宽
        local wide = sc.narrowed and fov and sc.fov_max > 0 and fov > sc.fov_max * WIDE_RATIO

        if since_walk >= WALK_GRACE then
            -- 1. 镜头回到宽角（比例判据；不要求之前一定见过 narrow）
            if wide then
                self.log.fmt('LOGIN stop (camera wide again, fov %.3f of %.3f) narrowed=%s normal=%d avatars=%d',
                             fov, sc.fov_max, tostring(sc.narrowed), snap.normal, snap.avatars)
                self.reset(); return nil
            end
            -- 2. 我们自己的姿态恢复正常：玩家已经能操作了。
            -- 比「任意人有姿态 36」可靠得多——36 常常只出现在队友身上；
            -- 而且它不依赖镜头有没有收窄（有些局登录过场压根不收窄）。
            -- snapshot.ours_normal 在认不出我们自己时会自动退回旧口径。
            if snap.ours_normal then
                sc.normals = sc.normals + dt
                if sc.normals >= 0.3 then
                    -- 姿态已经正常，但本场见过收窄、镜头现在还窄着：很可能只是镜头还没交还。
                    -- 实测（15:34 那局）姿态 3 比镜头变宽早约 2 游戏秒，原判据在这里就砍了，
                    -- 剩下的走桥镜头按 1 倍速播完。给 NARROW_HOLD 游戏秒等镜头变宽；
                    -- 超时仍按「姿态恢复」收工，低 FOV 玩家不会因此卡住。
                    local still_narrow = sc.narrowed and fov and sc.fov_max > 0
                                         and fov <= sc.fov_max * WIDE_RATIO
                    if still_narrow then
                        sc.hold = (sc.hold or 0) + dt * (instant and 1 or rate)
                    else
                        sc.hold = 0
                    end
                    if not still_narrow or sc.hold >= NARROW_HOLD then
                        self.log.fmt('LOGIN stop (normal control back) fov %.3f of %.3f narrowed=%s ours=%s hold=%s',
                                     fov or 0, sc.fov_max, tostring(sc.narrowed),
                                     snap.ours_posture ~= nil and tostring(snap.ours_posture) or 'nil',
                                     string.format('%.1f', sc.hold or 0))
                        self.reset(); return nil
                    end
                end
            else
                sc.normals = math.max(0, sc.normals - dt * 2)
                sc.hold = 0
            end
        end

        -- 3. 走桥段自己的游戏秒上限（兜底，比原来的 45 真实秒短一个数量级）
        if not instant and since_walk > walk_cap then
            self.log.fmt('LOGIN stop (walk cap %ds game time) fov %.3f of %.3f narrowed=%s normal=%d avatars=%d ours=%s',
                         walk_cap, fov or 0, sc.fov_max, tostring(sc.narrowed), snap.normal, snap.avatars,
                         snap.ours_posture ~= nil and tostring(snap.ours_posture) or 'nil')
            self.reset(); return nil
        end

        if instant then
            return { mode = 'instant', jump = 1, budget = 22, key = sc.start, reason = 'login-walk' }
        end
        return { mode = 'fast', speed = rate, reason = 'login-walk' }
    end

    return self
end

return M
