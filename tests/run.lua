-- tests/run.lua · 离线跑 detector + 仲裁链，不需要游戏
-- 用法：在 mods/skip_wait 下执行  lua tests/run.lua
local ROOT = (arg and arg[1]) or '.'

local function load(rel)
    local chunk = assert(loadfile(ROOT .. '/' .. rel))
    return chunk()
end

local fake      = load('tests/fake.lua')
local LogM      = load('core/log.lua')
local LocalesM  = load('core/locales.lua')
local SettingsM = load('core/settings.lua')
local SnapshotM = load('core/snapshot.lua')
local ClockM    = load('core/clock.lua')
local ArbiterM  = load('core/arbiter.lua')
local DebriefM  = load('detectors/debrief.lua')
local ElevatorM = load('detectors/elevator.lua')
local LoginM    = load('detectors/login.lua')
local FtlM      = load('detectors/ftl.lua')
local LobbyM    = load('detectors/lobby.lua')
local CryoM     = load('detectors/cryo.lua')
local HellpodM  = load('detectors/hellpod.lua')
local ExitM     = load('detectors/hellpod_exit.lua')
local DropM     = load('detectors/hellpod_drop.lua')
local PelicanM  = load('detectors/pelican.lua')
local DEFS      = load('core/defaults.lua')

local fails = 0
local function ok(cond, what)
    if cond then
        print('PASS  ' .. what)
    else
        fails = fails + 1
        print('FAIL  ' .. what)
    end
end

local function has_line(h, needle)
    for _, raw in ipairs(h.lines) do
        if raw:find(needle, 1, true) then return true end
    end
    return false
end

local function harness(hub)
    local g = fake.new()
    local lines = {}
    local log = LogM.new({ log = function(text) lines[#lines + 1] = text end })
    local clock2 = function() return g.time end

    local settings = SettingsM.new(log, clock2, LocalesM)
    settings.register(DEFS)

    local snapshot = SnapshotM.new(g.sr, log, clock2, hub, function() return 'auto' end)
    local clock = ClockM.new(g.sr, log, clock2)
    local arbiter = ArbiterM.new(clock, log)
    arbiter.add(DebriefM.new(settings, log))
    arbiter.add(ElevatorM.new(settings, log))
    arbiter.add(LoginM.new(settings, log))
    arbiter.add(FtlM.new(settings, log))
    arbiter.add(LobbyM.new(settings, log))
    arbiter.add(CryoM.new(settings, log))
    arbiter.add(HellpodM.new(settings, log))
    arbiter.add(ExitM.new(settings, log))
    arbiter.add(DropM.new(settings, log))
    arbiter.add(PelicanM.new(settings, log))

    local h = { g = g, log = log, settings = settings, clock = clock,
                snapshot = snapshot, arbiter = arbiter, lines = lines }

    function h.tick(dt)
        g.time = g.time + dt
        local snap = snapshot.update()
        arbiter.step(snap, dt)
        log.flush()
    end

    function h.step_to(t)
        local guard = 0
        while g.time < t - 1e-9 do
            h.tick(0.1)
            guard = guard + 1
            if guard > 100000 then error('runaway loop at ' .. tostring(g.time)) end
        end
    end

    return h
end

-- 1. 结算：船上 → 任务 → 上机 → 入座 → 空场景 → 4x → 20 秒上限
local function scenario_debrief()
    local h = harness()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36 }
    h.step_to(2.5)                                     -- 船上挂 2 秒 → armed
    ok(h.g.rate == 1, 'debrief: 船上不加速')

    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 36 }
    h.step_to(8.0)                                     -- 任务内稳定 5 秒 → mission

    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 89 }
    h.step_to(9.0)                                     -- 89 → boarding

    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 90 }
    h.step_to(12.0)                                    -- 90 坐稳 → seated / transit

    h.g.new_world()                                    -- 换世界：空结算场景
    h.g.set_units{ markers = 0, avatars = 0, total = 12 }
    h.step_to(15.0)
    ok(h.g.rate == 4, 'debrief: 空结算场景加速到 4x')

    h.step_to(34.0)
    ok(h.g.rate == 1, 'debrief: 20 秒上限后回 1x')
end

-- 1b. 结算：实测的结算世界是 96 单位（旧上限 64 把整段结算挡在门外，玩家看到的是 1x）
local function scenario_debrief_big_empty()
    local h = harness()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36 }
    h.step_to(2.5)
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 36 }
    h.step_to(8.0)
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 89 }
    h.step_to(9.0)
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 90 }
    h.step_to(12.0)
    h.g.new_world()
    h.g.set_units{ markers = 0, avatars = 0, total = 96 }
    h.step_to(15.0)
    ok(h.g.rate == 4, 'debrief: 96 单位的结算世界也要加速')
end

-- 1d. 相机挑选：引擎里有多台 camera 单位时，用 Hub 给的玩家相机位置挑出真正那台
local function scenario_cam_pick()
    local g = fake.new()
    local log = LogM.new({ log = function() end })
    local hub = { aim_camera = function() return { 100, 0, 0 } end,
                  in_mission = function() return nil end,
                  name = function() return 'hub' end }
    local snapshot = SnapshotM.new(g.sr, log, function() return g.time end, hub,
                                   function() return 'auto' end)
    local CAM = '465f4895f3dc98d1'
    g.set_units{ markers = 3, avatars = 1, total = 3000, state = 3 }
    -- 两台相机：原点那台是固定展示机（fov 0.2），100 m 那台才是玩家相机（fov 1.5）
    table.insert(g.world.units, { kind = CAM, alive = true, pos = { 0, 0, 0 }, fov = 0.2 })
    table.insert(g.world.units, { kind = CAM, alive = true, pos = { 100, 0, 0 }, fov = 1.5 })
    g.time = 0.2
    local snap = snapshot.update()
    ok(snap.cam_fov == 1.5, 'camera: 有 Hub 的玩家相机位置时，挑的是跟随玩家那台')
end
-- 1c. ours 认人带粘性：两名玩家距离接近时不许在两个化身之间来回跳
local function scenario_ours_sticky()
    local g = fake.new()
    local log = LogM.new({ log = function() end })
    local snapshot = SnapshotM.new(g.sr, log, function() return g.time end)
    local AVATAR = '4d1c334d294dfa97'
    g.set_units{ markers = 3, avatars = 2, total = 3000, state = 3, camera = true }
    for _, u in ipairs(g.world.units) do
        if u.kind == AVATAR and u.pos[1] == 20 then u.state = 15 end   -- 队友在踏进空降舱
    end
    g.time = 0.2
    snapshot.update()                        -- 第一轮普查才把相机认出来
    g.time = 0.4
    local snap = snapshot.update()
    ok(snap.ours_posture == 3, 'ours 粘性: 起初认的是近处那个（姿态 3）')

    -- 我挪到 14 m、队友挪到 12 m：队友更近，但只近 2 m，不该抢走「我」
    for _, u in ipairs(g.world.units) do
        if u.kind == AVATAR then
            if u.pos[1] == 10 then u.pos = { 14, 0, 0 } else u.pos = { 12, 0, 0 } end
        end
    end
    g.time = 0.6
    local snap2 = snapshot.update()
    ok(snap2.ours_posture == 3, 'ours 粘性: 近 2 m 的队友不该顶掉「我」')
end
local function scenario_elevator()
    local h = harness()
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 36 }
    for _ = 1, 10 do h.tick(0.1) end                    -- 先处于任务世界
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 90 }
    for _ = 1, 5 do h.tick(0.1) end                     -- 上机撤离（这是回船电梯的前提）
    h.g.new_world()
    h.g.set_units{ markers = 3, avatars = 1, total = 300, elevator = true, floor = 5.0, rise = 0 }
    for _ = 1, 10 do h.tick(0.1) end                    -- 回船 → ship_at 落定

    for i = 1, 12 do
        h.g.set_units{ markers = 3, avatars = 1, total = 300, elevator = true, floor = 5.0, rise = 0.01 * i }
        h.tick(0.2)
    end
    ok(h.g.rate == 2, 'elevator: 平台同步抬升时 2x')

    for _ = 1, 8 do h.tick(0.2) end
    ok(h.g.rate == 1, 'elevator: 平台停下后回 1x')
end

-- 3. 没经历任务就不该盯电梯（上一版在船上一挂机就每 15 秒刷两条日志）
local function scenario_no_spurious_elevator()
    local h = harness()
    h.g.set_units{ markers = 3, avatars = 1, total = 300, elevator = true, floor = 5.0, rise = 0 }
    for _ = 1, 60 do h.tick(0.1) end
    local watched = 0
    for _, line in ipairs(h.lines) do
        if line:find('ELEVATOR watching') then watched = watched + 1 end
    end
    ok(watched == 0, 'elevator: 没经历任务时不上岗')
end

-- 4. 一次回船只开一个观察窗：窗口到期后不该原地重开
local function scenario_single_window()
    local h = harness()
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 36 }
    for _ = 1, 10 do h.tick(0.1) end
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 90 }
    for _ = 1, 5 do h.tick(0.1) end
    h.g.new_world()
    h.g.set_units{ markers = 3, avatars = 1, total = 300, elevator = true, floor = 5.0, rise = 0 }
    for _ = 1, 1100 do h.tick(0.1) end          -- 110 秒：跨过 60 秒窗口和 90 秒总窗
    local watched = 0
    for _, line in ipairs(h.lines) do
        if line:find('ELEVATOR watching') then watched = watched + 1 end
    end
    ok(watched == 1, 'elevator: 一次回船只开一个观察窗')
end

-- 5. 任务世界：一次都不该写非 1x
local function scenario_no_mission_boost()
    local h = harness()
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 36 }
    for _ = 1, 100 do h.tick(0.1) end
    ok(h.g.rate == 1, '任务世界内不加速')
    local writes = 0
    for _, c in ipairs(h.g.calls) do
        if c.kind == 'external_multiplier' and c.value ~= 1 then writes = writes + 1 end
    end
    ok(writes == 0, '任务世界内没有写过非 1x')
end

-- 6. FTL：主世界之外的小世界挂着炮 → 8x；外景结束 → 1x
local function scenario_ftl()
    local h = harness()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36, camera = true }
    local ftl = h.g.add_world{ total = 600, cannon = true }
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 8, 'ftl: 炮舰小世界 600 单位 → 8x')

    ftl.units = {}
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 1, 'ftl: 外景结束（炮没了）→ 1x')
end

-- 7. 登录：外景（主世界就是炮舰）→ 船加载 → 相机先窄后宽
local function scenario_login()
    local h = harness()
    h.g.set_units{ total = 60, cannon = true }
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 8, 'login: 登录外景 8x')

    h.g.new_world()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36, camera = true }
    h.g.fov = 0.262
    for _ = 1, 2 do h.tick(0.1) end
    ok(h.g.rate == 8, 'login: 船加载后走舰桥 8x')

    h.g.fov = 1.134
    for _ = 1, 3 do h.tick(0.1) end
    ok(h.g.rate == 1, 'login: 相机放开 → 1x')
end

-- 7b. 玩家把游戏 FOV 调小：正常视角低于旧的绝对值 1.0，也必须能收工
local function scenario_login_low_fov()
    local h = harness()
    h.g.fov = 0.95
    h.g.set_units{ total = 60, cannon = true }
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 8, 'login low fov: 外景 8x')

    h.g.new_world()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36, camera = true }
    h.g.fov = 0.22
    for _ = 1, 2 do h.tick(0.1) end
    ok(h.g.rate == 8, 'login low fov: 走桥段 8x')

    h.g.fov = 0.95                       -- 仍是 < 1.0，旧判据在这里会卡死
    for _ = 1, 4 do h.tick(0.1) end
    ok(h.g.rate == 1, 'login low fov: 比例判据认出相机变宽 → 1x')
end

-- 7c. 整段一次都没看到镜头收窄：靠姿态 + 宽镜头收工，不能等到 45 秒
local function scenario_login_no_narrow()
    local h = harness()
    h.g.set_units{ total = 60, cannon = true }
    for _ = 1, 4 do h.tick(0.1) end
    h.g.new_world()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36, camera = true }
    h.g.fov = 1.13                       -- 从外景到走桥一直是宽镜头
    for _ = 1, 6 do h.tick(0.1) end
    ok(h.g.rate == 1, 'login no narrow: 宽镜头 + 姿态 36 收工')
end

-- 7d. 姿态先回到正常、镜头还窄着：别立刻收工，给 2 游戏秒等镜头交还（实测 15:34 那局差 2 秒）
local function scenario_login_narrow_grace()
    local h = harness()
    h.g.set_units{ total = 60, cannon = true, camera = true }
    for _ = 1, 6 do h.tick(0.1) end
    ok(h.g.rate == 8, 'login grace: 登录外景 8x')

    h.g.new_world()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 18, camera = true }
    h.g.fov = 0.349                      -- 走桥镜头：窄
    for _ = 1, 3 do h.tick(0.1) end
    ok(h.g.rate == 8, 'login grace: 走桥段 8x')

    -- 姿态 3 先出现（镜头还是窄的）：旧判据在第 4 个 tick 就收工，现在要多等约 2 游戏秒
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 3, camera = true }
    for _ = 1, 4 do h.tick(0.1) end
    ok(h.g.rate == 8, 'login grace: 姿态已正常但镜头还窄 → 不立刻收工')
    for _ = 1, 4 do h.tick(0.1) end     -- 宽限 2 游戏秒用完
    ok(h.g.rate == 1, 'login grace: 镜头一直不放开 → 宽限用完按姿态收工')
    ok(has_line(h, 'normal control back'), 'login grace: 收工原因仍记为姿态恢复')

    -- 另一局：宽限内镜头自己变宽 → 记成「镜头变宽」，不是「姿态恢复」
    local h2 = harness()
    h2.g.set_units{ total = 60, cannon = true, camera = true }
    for _ = 1, 6 do h2.tick(0.1) end
    h2.g.new_world()
    h2.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 18, camera = true }
    h2.g.fov = 0.349
    for _ = 1, 3 do h2.tick(0.1) end
    h2.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 3, camera = true }
    for _ = 1, 1 do h2.tick(0.1) end
    h2.g.fov = 1.134                     -- 镜头交还
    for _ = 1, 3 do h2.tick(0.1) end
    ok(h2.g.rate == 1, 'login grace: 宽限内镜头变宽 → 1x')
    ok(has_line(h2, 'camera wide again'), 'login grace: 收工原因记成镜头变宽')
end

-- 7d. 走桥段一直不收窄也不变宽：4 游戏秒兜底，且上限按游戏秒算
local function scenario_login_walk_cap()
    local h = harness()
    h.g.set_units{ total = 60, cannon = true }
    for _ = 1, 4 do h.tick(0.1) end
    h.g.new_world()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 18, camera = true }
    h.g.fov = 0.06                       -- 一直窄着，既不变宽、姿态也不恢复正常
    for _ = 1, 3 do h.tick(0.1) end
    ok(h.g.rate == 8, 'login cap: 走桥段仍在加速')
    -- 上限已放宽：再走 4 游戏秒还得在加速（旧的 4 秒上限这里已经收工）
    for _ = 1, 5 do h.tick(0.1) end
    ok(h.g.rate == 8, 'login cap: 走桥段 6 游戏秒后仍在加速')
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 1, 'login cap: 上限用完后收工')
end

-- 8. 加入/离开大厅：11~30 单位的小外景，发生在我们已加载的船之上 → 8x
local function scenario_lobby()
    local h = harness()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36, camera = true }
    for _ = 1, 10 do h.tick(0.1) end              -- 船先加载好

    local shot = h.g.add_world{ total = 13, cannon = true }
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 8, 'lobby: 加入大厅的小外景 8x')

    h.g.drop_world(shot)
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 1, 'lobby: 外景结束 → 1x')
end

-- 9. 回归：真实循环是每帧调用、快照 0.2 秒才刷新。
--    上一版每帧都拿同一份快照采样，零位移把 samples 清零，电梯永远确认不了。
local function scenario_elevator_frame_poll()
    local h = harness()
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 36 }
    for _ = 1, 10 do h.tick(0.1) end
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 90 }
    for _ = 1, 5 do h.tick(0.1) end
    h.g.new_world()
    h.g.set_units{ markers = 3, avatars = 1, total = 300, elevator = true, floor = 5.0, rise = 0 }
    for _ = 1, 10 do h.tick(0.1) end

    for step = 1, 120 do
        if step % 12 == 0 then
            h.g.set_units{ markers = 3, avatars = 1, total = 300, elevator = true,
                           floor = 5.0, rise = (step / 12) * 0.02 }
        end
        h.tick(1 / 60)
    end
    ok(h.g.rate == 2, 'elevator: 60fps 轮询下也能确认抬升')
end

-- 10. FTL 到达时同一个世界会缩到 23 单位，不能被大厅检测器抢走
local function scenario_ftl_arrival_not_lobby()
    local h = harness()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36, camera = true }
    local w = h.g.add_world{ total = 584, cannon = true }
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 8, 'ftl: 584 单位 → 8x')

    w.units = { { kind = '03544419135a9935', alive = true } }
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 8, 'ftl: 缩成到达镜头仍是 8x')
    local lobby = 0
    for _, line in ipairs(h.lines) do
        if line:find('LOBBY outside shot') then lobby = lobby + 1 end
    end
    ok(lobby == 0, 'lobby: 不抢 FTL 的世界')
end

-- 10b. FTL 到达：FTL 世界消失、剩一个 20 单位的过渡世界时也要继续加速（实机 15:51:27 那 4 秒）
local function scenario_ftl_arrival_latch()
    local h = harness()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36, camera = true }
    local w = h.g.add_world{ total = 584, cannon = true }
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 8, 'ftl latch: FTL 世界 8x')

    -- 世界整个消失，只剩 20 单位的过渡世界（实机 15:51:28 就是这个状态）
    h.g.drop_world(w)
    h.g.new_world()
    h.g.set_units{ total = 20 }
    for _ = 1, 6 do h.tick(0.1) end
    ok(h.g.rate == 8, 'ftl latch: FTL 世界消失后到达镜头仍加速')
    ok(has_line(h, 'FTL arrival'), 'ftl latch: 记了到达阶段')

    -- 目的地船加载出来、化身出现 → 收工
    h.g.new_world()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36, camera = true }
    for _ = 1, 6 do h.tick(0.1) end
    ok(h.g.rate == 1, 'ftl latch: 目的地船加载后收工')
    ok(has_line(h, 'ship loaded'), 'ftl latch: 结束原因记为船已加载')
end

-- 10c. FTL 到达段用倍速，不用 jump：instant 模式下倍率恒为 1，屏幕上没有 x8，玩家会以为没生效
local function scenario_ftl_arrival_fast()
    local h = harness()
    h.settings.values.skip_ftl = true
    h.settings.values.ftl_multiplier = 8
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36, camera = true }
    local w = h.g.add_world{ total = 584, cannon = true }
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.jumps > 0, 'ftl fast: 大世界那段仍按「跳过」走 jump')

    h.g.drop_world(w)
    h.g.new_world()
    h.g.set_units{ total = 20 }
    for _ = 1, 6 do h.tick(0.1) end
    ok(h.g.rate == 8, 'ftl fast: 到达段切成 8 倍速')
end

-- 10d. 同一个外景世界刚当过 FTL：紧跟着的到达镜头不抢（大厅避开），
--      但十几秒后它再来当「加入队伍外景」，必须照样加速（实机 15:59:26 就是被 60 秒记忆吞掉的）
local function scenario_lobby_after_recent_ftl()
    local h = harness()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36, camera = true }
    local w = h.g.add_world{ total = 584, cannon = true }
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 8, 'lobby 复用: 先当 FTL 8x')

    -- 缩成到达镜头：这时不该有 LOBBY 抢
    w.units = { { kind = '03544419135a9935', alive = true } }
    for _ = 1, 10 do h.tick(0.1) end
    local lobby = 0
    for _, line in ipairs(h.lines) do
        if line:find('LOBBY outside shot') then lobby = lobby + 1 end
    end
    ok(lobby == 0, 'lobby 复用: 紧跟着的到达镜头不抢')

    -- 15 秒后同一个世界再来当加入外景（95 单位）
    w.units = {}
    for _ = 1, 150 do h.tick(0.1) end
    local units = {}
    for i = 1, 94 do units[i] = { kind = 'ffffffffffffffff', alive = true } end
    units[95] = { kind = '03544419135a9935', alive = true }
    w.units = units
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 8, 'lobby 复用: 15 秒后同一个世界当加入外景仍加速')
    ok(has_line(h, 'LOBBY outside shot'), 'lobby 复用: 认出来了')
end

-- 11. 冷冻舱：舱内循环 → 出舱动画 → 结束
local function scenario_cryo()
    local h = harness()
    h.g.set_players(1)                                  -- 自己的船：只有我一个
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 0, camera = true }
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 8, 'cryo: 舱内循环 8x')

    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 6, camera = true }
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 8, 'cryo: 出舱动画 8x')

    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36, camera = true }
    for _ = 1, 6 do h.tick(0.1) end
    ok(h.g.rate == 1, 'cryo: 出舱结束 → 1x')
end

-- 11b. 冷冻舱（回自己的船）：姿态回到 3 时过场还没完，但这段很短——窗口给 3 游戏秒
local function scenario_cryo_tail()
    local h = harness()
    h.g.set_players(1)                                  -- 自己的船：只有我一个
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 3, camera = true }
    for _ = 1, 5 do h.tick(0.1) end                 -- 正常视角跑一会儿，立住「最宽视角」

    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 0, camera = true }
    h.g.fov = 0.576
    for _ = 1, 5 do h.tick(0.1) end
    ok(h.g.rate == 8, 'cryo tail: 舱内循环 8x')

    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 6, camera = true }
    h.g.fov = 0.262                                 -- 出舱镜头：特写
    for _ = 1, 5 do h.tick(0.1) end
    ok(h.g.rate == 8, 'cryo tail: 出舱动画 8x')

    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 3, camera = true }
    for _ = 1, 2 do h.tick(0.1) end                 -- 1.6 游戏秒：还在窗口内
    ok(h.g.rate == 8, 'cryo tail: 姿态已回到 3、镜头还是特写 → 继续加速')

    for _ = 1, 6 do h.tick(0.1) end                 -- 累计 6.4 游戏秒：3 秒窗口早用完
    ok(h.g.rate == 1, 'cryo tail: 回自己船的窗口短，走完就回 1x')
    ok(has_line(h, 'own ship'), 'cryo tail: 日志标明这是回自己船')
    local away = 0
    for _, line in ipairs(h.lines) do
        if line:find('CRYO pose away') then away = away + 1 end
    end
    ok(away == 1, 'cryo tail: 进窗口只记一行诊断')
end

-- 11b2. 冷冻舱（加入别人房间）：同一艘船上还有别人 → 过场长，窗口放宽到 24 游戏秒
local function scenario_cryo_join()
    local h = harness()
    h.g.set_players(2, 'other')                         -- 在别人的船上（自己不是房主）
    h.g.set_units{ markers = 3, avatars = 2, total = 3000, state = 0, camera = true }
    h.g.fov = 0.349
    for _ = 1, 5 do h.tick(0.1) end
    ok(h.g.rate == 8, 'cryo join: 舱内循环 8x')

    h.g.set_units{ markers = 3, avatars = 2, total = 3000, state = 3, camera = true }
    for _ = 1, 20 do h.tick(0.1) end                -- 16 游戏秒：早就超过回自己船的 3 秒
    ok(h.g.rate == 8, 'cryo join: 加入别人房间时继续加速（超过 3 秒）')

    for _ = 1, 14 do h.tick(0.1) end                -- 累计 27 游戏秒：24 秒上限到了
    ok(h.g.rate == 1, 'cryo join: 长窗口走完才回 1x')
    ok(has_line(h, 'client (someone else ship)'), 'cryo join: 日志标明这是加入别人房间')
end

-- 11b3. 冷冻舱：姿态表中途跳变**不能**当「动画结束」（实测它会来回翻：1,43,73 ↔ 0,43,72）
local function scenario_cryo_state_noise()
    local h = harness()
    h.g.set_players(2, 'other')
    h.g.set_units{ markers = 3, avatars = 2, total = 3000, state = 0, camera = true }
    h.g.fov = 0.349
    for _ = 1, 5 do h.tick(0.1) end
    h.g.set_units{ markers = 3, avatars = 2, total = 3000, state = 3, camera = true }
    for _ = 1, 2 do h.tick(0.1) end                 -- 1.6 游戏秒，还在窗口里
    ok(h.g.rate == 8, 'cryo noise: 窗口内继续加速')

    local AVATAR = '4d1c334d294dfa97'
    for _, u in ipairs(h.g.world.units) do
        if u.kind == AVATAR then u.layer0 = 1 end   -- 姿态表翻了一下身份层
    end
    for _ = 1, 10 do h.tick(0.1) end                -- 又 8 游戏秒（共 9.6，窗口 24）
    ok(h.g.rate == 8, 'cryo noise: 姿态表跳变不结束场景')
end

-- 11c. 冷冻舱：镜头真的从窄变回宽 → 立刻收工；一直不动的窄值不算数（窗口说了算）
local function scenario_cryo_wide()
    local h = harness()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 3, camera = true }
    for _ = 1, 4 do h.tick(0.1) end                 -- 正常视角跑一会儿，立住「最宽视角」1.134

    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 0, camera = true }
    h.g.fov = 0.9                                   -- 窄（低于最宽的 85%）
    for _ = 1, 3 do h.tick(0.1) end
    ok(h.g.rate == 8, 'cryo wide: 舱内循环 8x')

    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 3, camera = true }
    h.g.fov = 1.13                                  -- 真的变宽了：过场结束
    for _ = 1, 2 do h.tick(0.1) end
    ok(h.g.rate == 1, 'cryo wide: 镜头从窄变宽 → 立刻 1x')
    ok(has_line(h, 'camera wide again'), 'cryo wide: 收工原因记为镜头变宽')
end

-- 11c2. 冷冻舱：镜头全程不动（本场最宽就是舱区那个窄值）→ 不许当成「已经变宽」
local function scenario_cryo_wide_flat()
    local h = harness()
    h.g.set_players(1)
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 0, camera = true }
    h.g.fov = 0.349
    for _ = 1, 4 do h.tick(0.1) end
    ok(h.g.rate == 8, 'cryo flat: 舱内循环 8x')

    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 3, camera = true }
    for _ = 1, 2 do h.tick(0.1) end
    ok(h.g.rate == 8, 'cryo flat: 镜头一直没动 → 不提前收工')
    for _ = 1, 6 do h.tick(0.1) end
    ok(h.g.rate == 1, 'cryo flat: 交给窗口收工')
end

-- 11d. 冷冻舱：认不出我们自己时不在正常操作里久留
local function scenario_cryo_lost_avatar()
    local h = harness()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 0, camera = true }
    for _ = 1, 5 do h.tick(0.1) end
    ok(h.g.rate == 8, 'cryo lost: 舱内循环 8x')

    h.g.set_units{ markers = 3, avatars = 0, total = 3000, camera = true }
    for _ = 1, 3 do h.tick(0.1) end
    ok(h.g.rate == 1, 'cryo lost: 认不出自己就先收工')
    ok(has_line(h, 'CRYO over (lost our avatar'), 'cryo lost: 记了原因')
end

-- 11e/11f. 冷冻舱：有 Hub 时用「输入冻结」判断过场有没有结束，时间窗只做兜底
local function fake_hub()
    local h = { frozen = nil }
    function h.name() return 'hub' end
    function h.in_mission() return nil end
    function h.aim_frozen() return h.frozen end
    return h
end

local function scenario_cryo_frozen()
    local hub = fake_hub()
    local h = harness(hub)
    hub.frozen = true                                -- 加入队伍：过场里输入是冻住的
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 0, camera = true }
    for _ = 1, 2 do h.tick(0.1) end
    ok(h.g.rate == 8, 'cryo frozen: 舱内循环 8x')

    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 3, camera = true }
    for _ = 1, 15 do h.tick(0.1) end                 -- 12 游戏秒，早就过了 6 秒兜底窗
    ok(h.g.rate == 8, 'cryo frozen: 输入还冻着就继续加速（超过兜底窗）')

    hub.frozen = false                               -- 过场结束，交还控制
    for _ = 1, 3 do h.tick(0.1) end
    ok(h.g.rate == 1, 'cryo frozen: 输入解冻 → 收工')
    ok(has_line(h, 'input back'), 'cryo frozen: 收工原因记为输入解冻')
end

local function scenario_cryo_frozen_stuck()
    local hub = fake_hub()
    local h = harness(hub)
    hub.frozen = true
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 0, camera = true }
    for _ = 1, 2 do h.tick(0.1) end
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 3, camera = true }
    for _ = 1, 30 do h.tick(0.1) end                 -- 24 游戏秒，标志一直冻着
    ok(h.g.rate == 1, 'cryo frozen: 冻结标志卡住也有上限')
    ok(has_line(h, 'frozen cap'), 'cryo frozen: 记了卡死上限')
end

-- 11g. 冷冻舱诊断探针：一次上机要能同时看到「认人 / 舱本体 / 镜头运动」三类证据
local function scenario_cryo_probe()
    local h = harness()
    h.log.verbose = true                                -- 探针只在详细日志下输出
    h.g.set_players(2, 'other')                         -- 在别人的船上，场上有两个化身
    -- 舱就放在最近那个化身脚下（自己的解冻就是这样：舱离相机 == 我离相机）
    h.g.set_units{ markers = 3, avatars = 2, total = 3000, state = 0, camera = true, cryo = true,
                   cryo_pos = { 10, 0, 0 } }
    h.g.fov = 0.349
    for _ = 1, 6 do h.tick(0.1) end
    ok(has_line(h, 'CRYO probe'), 'cryo probe: 冷冻舱段打出诊断行')
    ok(has_line(h, 'cryo=1/1'), 'cryo probe: 舱数 / 有状态机的舱数')
    ok(has_line(h, 'divers=['), 'cryo probe: 逐个化身的姿态与距离')
    ok(has_line(h, '0@10.0*'), 'cryo probe: 最近的那个带 * 标成「我们」')
    ok(has_line(h, 'path='), 'cryo probe: 这一轮普查里镜头走了多远')
    ok(has_line(h, 'OURS hub=absent'), 'cryo probe: 没有 Hub 时身份诊断照常出一行（hub=absent）')
end

-- 11h. 冷冻舱认人：镜头先跟着房主（站着的），切到正在解冻的我之后才开始加速
local function scenario_cryo_pick_joiner()
    local h = harness()
    h.g.set_players(2, 'other')
    h.g.set_units{ markers = 3, avatars = 2, total = 3000, state = 3, camera = true }
    h.g.fov = 0.349
    local AVATAR = '4d1c334d294dfa97'
    local CAMERA = '465f4895f3dc98d1'
    -- 近处（10 m）那个是房主，姿态 3；远处（20 m）那个是我，正在舱内循环
    for _, u in ipairs(h.g.world.units) do
        if u.kind == AVATAR and u.pos[1] == 20 then u.state = 0 end
    end
    for _ = 1, 5 do h.tick(0.1) end
    ok(h.g.rate == 1, 'cryo joiner: 镜头还在房主身上 → 先不加速')
    local starts = 0
    for _, line in ipairs(h.lines) do
        if line:find('CRYO starts') then starts = starts + 1 end
    end
    ok(starts == 0, 'cryo joiner: 镜头没对着舱里的人，场景不开')

    -- 镜头切到舱里的我（实测 0.2 秒就切）：相机挪到 20 m 那个化身旁边
    for _, u in ipairs(h.g.world.units) do
        if u.kind == CAMERA then u.pos = { 18.5, 0, 0 } end
    end
    for _ = 1, 4 do h.tick(0.1) end
    ok(h.g.rate == 8, 'cryo joiner: 镜头切到舱里的我 → 该加速')
    ok(has_line(h, 'CRYO starts'), 'cryo joiner: 场景从「舱内循环」开始')

    -- 我真的出舱：姿态 0 → 6
    for _, u in ipairs(h.g.world.units) do
        if u.kind == AVATAR and u.pos[1] == 20 then u.state = 6 end
    end
    for _ = 1, 3 do h.tick(0.1) end
    ok(has_line(h, 'CRYO walk-out'), 'cryo joiner: 出舱动画被识别')
end

-- 11i. 冷冻舱：我们自己开始走动 = 玩家拿到控制（和动画长度、jump 与否都无关）
local function scenario_cryo_walk_away()
    local h = harness()
    h.g.set_players(2, 'other')                     -- 在别人的船上 = 长窗口
    h.g.set_units{ markers = 3, avatars = 2, total = 3000, state = 0, camera = true }
    h.g.fov = 0.349
    for _ = 1, 5 do h.tick(0.1) end
    h.g.set_units{ markers = 3, avatars = 2, total = 3000, state = 3, camera = true }
    for _ = 1, 3 do h.tick(0.1) end
    ok(h.g.rate == 8, 'cryo walk: 尾巴里还在加速')

    local AVATAR = '4d1c334d294dfa97'
    for _, u in ipairs(h.g.world.units) do
        if u.kind == AVATAR and u.pos[1] == 10 then u.pos = { 16, 0, 0 } end
    end
    for _ = 1, 3 do h.tick(0.1) end
    ok(h.g.rate == 1, 'cryo walk: 我们自己动了就收工')
    ok(has_line(h, 'we started moving'), 'cryo walk: 收工原因记为「我们动了」')
end

-- 11j. 冷冻舱：队友在机库另一头解冻，不该把我这边的场景开起来
local function scenario_cryo_teammate_pod_far()
    local h = harness()
    h.g.set_players(3, 'other')
    h.g.set_units{ markers = 3, avatars = 2, total = 3000, state = 3, camera = true }
    h.g.fov = 0.873
    local AVATAR = '4d1c334d294dfa97'
    -- 近处（10 m）那个是我，站着（姿态 3）；40 m 外那个是队友，正在舱内循环
    for _, u in ipairs(h.g.world.units) do
        if u.kind == AVATAR and u.pos[1] == 20 then u.state = 0; u.pos = { 40, 0, 0 } end
    end
    for _ = 1, 6 do h.tick(0.1) end
    ok(h.g.rate == 1, 'cryo 远舱: 队友在远处解冻不加速我')
    local starts = 0
    for _, line in ipairs(h.lines) do
        if line:find('CRYO starts') then starts = starts + 1 end
    end
    ok(starts == 0, 'cryo 远舱: 场景干脆没开')
end

-- 11k. 冷冻舱：队友就在我旁边解冻（我站在舱门口）——舱离我不到一米，距离救不回来
local function scenario_cryo_teammate_pod_at_door()
    local h = harness()
    h.g.set_players(3, 'other')
    h.g.set_units{ markers = 3, avatars = 2, total = 3000, state = 3, camera = true, cryo = true }
    h.g.fov = 1.571
    local AVATAR = '4d1c334d294dfa97'
    local CRYO = '5367951cd4da72d9'
    -- 我站在舱门口（离相机 1.7 m，姿态 3）；队友躺在我旁边的舱里（他离相机 2.2 m）
    for _, u in ipairs(h.g.world.units) do
        if u.kind == AVATAR and u.pos[1] == 10 then u.pos = { 1.7, 0, 0 } end
        if u.kind == AVATAR and u.pos[1] == 20 then u.pos = { 2.2, 0, 0 }; u.state = 0 end
        if u.kind == CRYO then u.pos = { 2.2, 0, 0 } end
    end
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 1, 'cryo 舱门口: 队友在旁边解冻不加速')
    local starts = 0
    for _, line in ipairs(h.lines) do
        if line:find('CRYO starts') then starts = starts + 1 end
    end
    ok(starts == 0, 'cryo 舱门口: 场景干脆没开（只看镜头前那个人在不在舱里）')
end

-- 11l. 冷冻舱：镜头对着的人在舱里，但那台舱离他 14 m —— 不是他的舱
local function scenario_cryo_pod_not_on_me()
    local h = harness()
    h.g.set_players(1)
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 0, camera = true,
                   cryo = true, cryo_pos = { 14, 0, 0 } }
    h.g.fov = 1.571
    for _, u in ipairs(h.g.world.units) do
        if u.kind == '4d1c334d294dfa97' then u.pos = { 1.7, 0, 0 } end
    end
    for _ = 1, 6 do h.tick(0.1) end
    ok(h.g.rate == 1, 'cryo 不在我身上: 舱离我 12 m 远 → 不加速')
    ok(has_line(h, 'CRYO skip'), 'cryo 不在我身上: 记了跳过原因')
end

-- 11m. 冷冻舱：开局距离读不到（加载中的哨兵值），之后读清发现舱不在我身上 → 自己收工
local function scenario_cryo_pod_off_late()
    local h = harness()
    h.g.set_players(1)
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 0, camera = true, cryo = true }
    h.g.fov = 1.571
    local AVATAR = '4d1c334d294dfa97'
    local CRYO = '5367951cd4da72d9'
    for _, u in ipairs(h.g.world.units) do
        if u.kind == AVATAR or u.kind == CRYO then u.pos = { 960, 0, 0 } end
    end
    for _ = 1, 3 do h.tick(0.1) end
    ok(h.g.rate == 8, 'cryo 晚读: 距离读不到时先按老办法开')

    for _, u in ipairs(h.g.world.units) do
        if u.kind == AVATAR then u.pos = { 1.7, 0, 0 } end
        if u.kind == CRYO then u.pos = { 14, 0, 0 } end
    end
    for _ = 1, 4 do h.tick(0.1) end
    ok(h.g.rate == 1, 'cryo 晚读: 读清发现舱不在我身上 → 收工回 1x')
    ok(has_line(h, 'not our pod'), 'cryo 晚读: 记了「不是我的舱」')
end

-- 12a. 身份诊断：HD2Data 的「确定身份」和引擎认的人摆在一起，顺带数相机台数
local function scenario_ours_diag()
    local hub = fake_hub()
    hub.aim_camera = function() return { 0, 0, 0 } end
    hub.player = function() return { entity = 437, unit = 2345, pos = { 10.5, 0, 0 }, age = 0.01 } end
    local h = harness(hub)
    h.log.verbose = true
    h.g.set_units{ markers = 3, avatars = 2, total = 3000, state = 36, camera = true }
    for _ = 1, 12 do h.tick(0.1) end
    ok(has_line(h, 'OURS hub=437/2345 10.5,0.0,0.0'), 'ours diag: 打出 Hub 的身份与化身坐标')
    ok(has_line(h, 'cams=1'), 'ours diag: 数出世界里有几台 camera 单位')
    ok(has_line(h, 'dcam=[0.0]'), 'ours diag: 每台相机离本地玩家相机多远')
end

-- 20b. 空投发射：投放地图世界闪烁时不许空转（实机 00:39：武装→立刻确认→8 游戏秒→再武装，连转十几次）
local function scenario_hellpod_drop_no_spin()
    local h = harness()
    h.settings.values.hellpod_entry = 1
    h.settings.values.hellpod_exit = 1
    h.settings.values.hellpod_drop = 8
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 17, camera = true }
    h.g.fov = 1.134
    -- 相机读数在阈值两侧来回抖（实测地图开关时会闪）
    for i = 1, 20 do
        h.g.fov = (i % 2 == 1) and 1.222 or 1.134
        h.tick(0.1)
    end
    local starts, overs = 0, 0
    for _, line in ipairs(h.lines) do
        if line:find('HELLPOD DROP starts') then starts = starts + 1 end
        if line:find('HELLPOD DROP over') then overs = overs + 1 end
    end
    ok(starts <= 1, 'hellpod drop: 地图闪烁不许反复开推镜')
    ok(overs <= 1, 'hellpod drop: 也不许反复收工')
end

-- 20c. 空投发射：不依赖投放地图的第二条路——舱内镜头静止 → 突然开始动 = 推镜
local function scenario_hellpod_drop_camera()
    local h = harness()
    h.settings.values.hellpod_entry = 1
    h.settings.values.hellpod_exit = 1
    h.settings.values.hellpod_drop = 8
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 17, camera = true }
    h.g.fov = 0.698                                  -- 不在投放地图上：地图路线不会武装
    for _ = 1, 25 do h.tick(0.1) end                 -- 镜头静止 2.5 秒
    ok(has_line(h, 'HELLPOD DROP armed (pod idle'), 'hellpod drop: 舱内镜头静止也算武装')

    ok(h.g.rate == 1, 'hellpod drop: 只是停着不加速')

    local CAM = '465f4895f3dc98d1'
    local cam = nil
    for _, u in ipairs(h.g.world.units) do if u.kind == CAM then cam = u end end
    for i = 1, 8 do                                   -- 镜头开始往前推
        cam.pos = { i * 0.5, 0, 0 }
        h.tick(0.1)
    end
    ok(h.g.rate == 8, 'hellpod drop: 镜头一动就开始加速推镜')

    h.g.add_world{ total = 24, cannon = true, launch = true }
    for _ = 1, 4 do h.tick(0.1) end
    ok(h.g.rate == 1, 'hellpod drop: launch 世界出现就停')
end

-- 12. 电梯：平台还没动就要开始加速（用户反馈晚 1~2 秒）
local function scenario_elevator_early()
    local h = harness()
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 36 }
    for _ = 1, 10 do h.tick(0.1) end
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 90 }
    for _ = 1, 5 do h.tick(0.1) end
    h.g.new_world()
    h.g.set_units{ markers = 3, avatars = 1, total = 300, elevator = true, floor = 5.0, rise = 0 }
    for _ = 1, 5 do h.tick(0.1) end
    ok(h.g.rate == 2, 'elevator: 平台还没动就已经开始加速')

    -- 预推只有 2 秒：状态机一直没启动抬升就收手，别在船上空转
    for _ = 1, 30 do h.tick(0.1) end
    ok(h.g.rate == 1, 'elevator: 预推 2 秒后没等到抬升就回 1x')
end

-- 12b. 电梯：登鹈鹕后退出房间 → 回到自己的船，没有电梯过场（状态机一直 0）→ 不许加速
local function scenario_elevator_quit_after_boarding()
    local h = harness()
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 36 }
    for _ = 1, 10 do h.tick(0.1) end
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 90 }
    for _ = 1, 5 do h.tick(0.1) end
    h.g.new_world()
    h.g.set_units{ markers = 3, avatars = 1, total = 300, elevator = true, floor = 5.0,
                   rise = 0, elev_state = 0 }
    for _ = 1, 20 do h.tick(0.1) end
    ok(h.g.rate == 1, 'elevator: 电梯状态机没启动时不上 4x（退出房间场景）')
end

-- 12c. 撤离后回船：撤离镜头里已经没有 seat 了，电梯窗口照样要开
--      （实机 2026-12-12 凌晨：撤机之后回船，ELEVATOR 一条都没出现，电梯上升段完全不加速）
local function scenario_elevator_after_extraction()
    local h = harness()
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 36 }
    for _ = 1, 10 do h.tick(0.1) end          -- 任务里正常打
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 90 }
    for _ = 1, 5 do h.tick(0.1) end           -- 上机撤离（seat=1）
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 36 }
    for _ = 1, 5 do h.tick(0.1) end           -- 撤离镜头：任务世界还在，但已经不在椅子上
    h.g.new_world()
    h.g.set_units{ markers = 3, avatars = 1, total = 300, elevator = true, floor = 5.0, rise = 0 }
    for _ = 1, 10 do h.tick(0.1) end
    ok(has_line(h, 'ELEVATOR watching'),
       'elevator: 撤离镜头里 seat 已经没了，回船仍然开窗口')

    for i = 1, 12 do
        h.g.set_units{ markers = 3, avatars = 1, total = 300, elevator = true,
                       floor = 5.0, rise = 0.01 * i }
        h.tick(0.2)
    end
    ok(h.g.rate == 2, 'elevator: 这种情况下平台抬升照样 2x')
end

-- 12d. 中途放弃任务（从没坐上撤离椅）回船，不该开电梯窗口
local function scenario_elevator_abandon_keeps_quiet()
    local h = harness()
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 36 }
    for _ = 1, 10 do h.tick(0.1) end
    h.g.new_world()
    h.g.set_units{ markers = 3, avatars = 1, total = 300, elevator = true, floor = 5.0, rise = 0 }
    for _ = 1, 30 do h.tick(0.1) end
    ok(not has_line(h, 'ELEVATOR watching'), 'elevator: 中途放弃任务回船不开窗口')
end

-- 13. 空降舱：踏进（15）→ 舱内（17）→ 结束；以及鹈鹕起飞默认关闭
local function scenario_hellpod()
    local h = harness()
    h.settings.values.hellpod_exit = 1                    -- 只测进舱，出舱另有一条
    -- 窗口按游戏秒算：8x 下每 tick 是 0.8 游戏秒，进舱整段只有 4 秒的额度
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 15, camera = true }
    for _ = 1, 2 do h.tick(0.1) end
    ok(h.g.rate == 8, 'hellpod: 踏进空降舱 8x')

    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 17, camera = true }
    for _ = 1, 2 do h.tick(0.1) end
    ok(h.g.rate == 8, 'hellpod: 舱内循环 8x')

    h.g.fov = 1.222                      -- 镜头拉到投放地图
    for _ = 1, 6 do h.tick(0.1) end
    ok(h.g.rate == 1, 'hellpod: 镜头到投放地图 → 1x')

    h.g.fov = 1.134
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36, camera = true }
    for _ = 1, 6 do h.tick(0.1) end
    ok(h.g.rate == 1, 'hellpod: 人出舱 → 1x')
end

local function scenario_pelican()
    local h = harness()
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 90 }
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 1, 'pelican: 默认关闭，上机也不加速')

    h.settings.values.pelican_solo = 8
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 8, 'pelican: 单人档打开 → 8x')

    h.g.set_players(2)
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 1, 'pelican: 多人时一律不碰')
end

-- 14. 世界对象是复用的：FTL 用过的小世界，之后当「加入队伍外景」还要能加速
local function scenario_rejoin_after_ftl()
    local h = harness()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36, camera = true }
    local w = h.g.add_world{ total = 584, cannon = true }
    for _ = 1, 20 do h.tick(0.1) end
    ok(h.g.rate == 8, 'rejoin: 先当 FTL 8x')

    w.units = {}
    for _ = 1, 700 do h.tick(0.1) end          -- 70 秒后（超过 60 秒的 FTL 记忆）

    local units = {}
    for i = 1, 22 do units[i] = { kind = 'ffffffffffffffff', alive = true } end
    units[23] = { kind = '03544419135a9935', alive = true }
    w.units = units
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 8, 'rejoin: 同一个世界再当加入外景仍加速')
end

-- 15. 空投发射：只加速「确认投放 → 舰桥镜头推进」；船外发射/坠落不碰
local function scenario_hellpod_drop()
    local h = harness()
    h.settings.values.hellpod_entry = 1
    h.settings.values.hellpod_exit = 1
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 17, camera = true }
    h.g.fov = 1.222
    for _ = 1, 6 do h.tick(0.1) end
    ok(h.g.rate == 1, 'hellpod drop: 默认关闭（投放地图上不加速）')

    h.settings.values.hellpod_drop = 8
    for _ = 1, 6 do h.tick(0.1) end                       -- 地图连着开 0.3 秒以上才武装
    h.g.fov = 1.134                                       -- 点确认，地图收起，舰桥镜头推进
    for _ = 1, 10 do h.tick(0.1) end                      -- 地图连着消失 0.5 秒以上才算确认
    ok(h.g.rate == 8, 'hellpod drop: 确认后舰桥推进 8x')

    h.g.add_world{ total = 24, cannon = true, launch = true }   -- 镜头切到船外
    for _ = 1, 6 do h.tick(0.1) end
    ok(h.g.rate == 1, 'hellpod drop: launch 世界出现（船外镜头）→ 1x')

    local over = 0
    for _, line in ipairs(h.lines) do
        if line:find('launch shot begins') then over = over + 1 end
    end
    ok(over == 1, 'hellpod drop: 在船外镜头开始处收工')
end

-- 15b. 空投发射：等不到 launch 世界（一直 17）也有 8 游戏秒兜底
local function scenario_hellpod_drop_window()
    local h = harness()
    h.settings.values.hellpod_entry = 1
    h.settings.values.hellpod_exit = 1
    h.settings.values.hellpod_drop = 8
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 17, camera = true }
    h.g.fov = 1.222
    for _ = 1, 6 do h.tick(0.1) end
    h.g.fov = 1.134
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 8, 'hellpod drop: 舰桥推进中')

    for _ = 1, 20 do h.tick(0.1) end                      -- 2 秒真实 = 16 游戏秒
    ok(h.g.rate == 1, 'hellpod drop: 8 游戏秒后收工')
    local stopped = 0
    for _, line in ipairs(h.lines) do
        if line:find('HELLPOD DROP over (window', 1, true) then stopped = stopped + 1 end
    end
    ok(stopped == 1, 'hellpod drop: 兜底只报一次')
end

-- 15c. 空投发射：取消空投也会关地图，但不该一直占着（交给 hellpod_exit）
local function scenario_hellpod_drop_cancel()
    local h = harness()
    h.settings.values.hellpod_entry = 1
    h.settings.values.hellpod_exit = 8
    h.settings.values.hellpod_drop = 8
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 17, camera = true }
    h.g.fov = 1.222
    for _ = 1, 6 do h.tick(0.1) end
    h.g.fov = 1.134
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 16, camera = true }
    for _ = 1, 6 do h.tick(0.1) end
    ok(h.g.rate == 8, 'hellpod drop: 取消时出舱检测器继续 8x')

    for _ = 1, 30 do h.tick(0.1) end
    ok(h.g.rate == 1, 'hellpod drop: 取消段结束后 1x')
end

-- 16. 瞬时跳过：登录外景用 jump 推进，倍率保持 1x，额度用完退回 8x
local function scenario_instant()
    local h = harness()
    h.g.set_units{ total = 60, cannon = true }
    for _ = 1, 40 do h.tick(0.1) end
    ok(h.g.jumps == 0, 'instant: 开关关着时一次 jump 都不发')

    h.settings.values.skip_login = true
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.jumps > 0, 'instant: 打开后用 jump 推进')
    ok(h.g.rate == 1, 'instant: 跳的时候倍率保持 1x')

    for _ = 1, 40 do h.tick(0.1) end
    ok(h.g.jumps == 22, 'instant: 额度用完就停（正好 22 次）')
    ok(h.g.rate == 8, 'instant: 额度用完后退回 8x')
end

-- 17. 「我」的判定：队友进空降舱不该让我加速
local function scenario_other_player_pod()
    local h = harness()
    h.g.set_units{ markers = 3, avatars = 2, total = 3000, state = 36, camera = true }
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 1, 'ours: 两个人都在正常状态时不加速')

    local AVATAR = '4d1c334d294dfa97'
    for _, u in ipairs(h.g.world.units) do
        if u.kind == AVATAR and u.pos[1] == 20 then u.state = 15 end   -- 队友进舱
    end
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 1, 'ours: 队友进空降舱不加速我')
end

-- 18. 投放地图上不许反复启停（上一版每帧「开始→立刻结束」，日志刷了几万行）
local function scenario_hellpod_latch()
    local h = harness()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 17, camera = true }
    h.g.fov = 0.611
    for _ = 1, 2 do h.tick(0.1) end
    ok(h.g.rate == 8, 'hellpod: 舱内 8x')

    h.g.fov = 1.222
    for _ = 1, 30 do h.tick(0.1) end
    ok(h.g.rate == 1, 'hellpod: 到投放地图后回 1x')
    local starts = 0
    for _, line in ipairs(h.lines) do
        if line:find('HELLPOD starts') then starts = starts + 1 end
    end
    ok(starts == 1, 'hellpod: 到地图后不再反复启停')
end

-- 18b. 多人房：进了舱一直等房主放行（配装页没开、镜头也不是投放地图）
--      不能一路 x8 —— 进舱窗口到点就得停（玩家反馈：加入别人房间后在准备界面一直 x8）
local function scenario_hellpod_wait_host()
    local h = harness()
    h.settings.values.hellpod_exit = 1
    h.g.set_players(2, 'other')                 -- 在别人的船上 = 等房主放行
    h.g.set_units{ markers = 3, avatars = 4, total = 3000, state = 17, camera = true }
    h.g.fov = 0.785
    for _ = 1, 3 do h.tick(0.1) end
    ok(h.g.rate == 8, 'hellpod wait: 刚进舱还是 8x')

    for _ = 1, 10 do h.tick(0.1) end          -- 1 真实秒 = 8 游戏秒：客人档 4 秒早就用完
    ok(h.g.rate == 1, 'hellpod wait: 客人等放行时窗口很快就停，不挂 x8')
    ok(has_line(h, 'HELLPOD over (window'), 'hellpod wait: 记了窗口收工原因')
    local starts = 0
    for _, line in ipairs(h.lines) do
        if line:find('HELLPOD starts') then starts = starts + 1 end
    end
    ok(starts == 1, 'hellpod wait: 窗口收工后不再反复重启')
end

-- 18a2. 空降舱：自己的空投流程（进舱 → 关门 → 预备画面）要一路推，别半路收工
local function scenario_hellpod_own_drop()
    local h = harness()
    h.settings.values.hellpod_exit = 1
    h.g.set_players(1)                          -- 自己是主机
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 15, camera = true }
    h.g.fov = 0.785
    for _ = 1, 3 do h.tick(0.1) end              -- 2.4 游戏秒：还在进舱过场里
    ok(h.g.rate == 8, 'hellpod own: 进舱过场在加速')

    for _ = 1, 10 do h.tick(0.1) end             -- 累计 10 游戏秒：进舱过场早该收工
    ok(h.g.rate == 1, 'hellpod own: 舱内等待/选任务不再加速')
end

-- 19. 出空降舱：投放地图上按 ESC 取消 → 镜头离开地图 → 8x；回到正常 → 1x
local function scenario_hellpod_exit()
    local h = harness()
    h.settings.values.hellpod_entry = 1                   -- 只测出舱，别让进舱检测器掺和
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 17, camera = true }
    h.g.fov = 1.222
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 1, 'hellpod exit: 投放地图上不加速')

    h.g.fov = 1.134                                       -- 按 ESC，镜头离开投放地图
    for _ = 1, 4 do h.tick(0.1) end
    ok(h.g.rate == 8, 'hellpod exit: 镜头离开投放地图 → 8x')

    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36, camera = true }
    for _ = 1, 30 do h.tick(0.1) end
    ok(h.g.rate == 1, 'hellpod exit: 人回到正常 → 1x')

    local starts = 0
    for _, line in ipairs(h.lines) do
        if line:find('HELLPOD EXIT starts') then starts = starts + 1 end
    end
    ok(starts == 1, 'hellpod exit: 一次取消只开一段')
end

-- 19b. 出空降舱：地图还没出来就按 ESC（舱内 17 → 爬出 16 → 正常 36），也要跳
local function scenario_hellpod_exit_premap()
    local h = harness()
    h.settings.values.hellpod_entry = 1
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 17, camera = true }
    h.g.fov = 0.611                                       -- 舱内特写，地图还没开
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 1, 'hellpod exit: 舱内等地图时不加速')

    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 16, camera = true }
    for _ = 1, 8 do h.tick(0.1) end
    ok(h.g.rate == 8, 'hellpod exit: 地图出来前取消（姿态 16）也 → 8x')

    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36, camera = true }
    for _ = 1, 30 do h.tick(0.1) end
    ok(h.g.rate == 1, 'hellpod exit: 地图出来前取消，回正常后 → 1x')
end

-- 20. 出空降舱：真投放（launch 世界）不能被当成取消，也不跟 hellpod_drop 抢
local function scenario_hellpod_exit_launch()
    local h = harness()
    h.settings.values.hellpod_entry = 1
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 17, camera = true }
    h.g.fov = 1.222
    for _ = 1, 6 do h.tick(0.1) end
    h.g.add_world{ total = 30, cannon = true, launch = true }
    for _ = 1, 4 do h.tick(0.1) end                       -- 先让快照看到 launch 世界
    h.g.fov = 1.134                                       -- 点发射，地图收起
    for _ = 1, 15 do h.tick(0.1) end
    ok(h.g.rate == 1, 'hellpod exit: 真投放默认不加速（发射段开关关着）')
    local starts = 0
    for _, line in ipairs(h.lines) do
        if line:find('HELLPOD EXIT starts') then starts = starts + 1 end
    end
    ok(starts == 0, 'hellpod exit: 发射不启出舱段')
end

-- 21. 出空降舱：队友在舱里、我在船上，不该加速我
local function scenario_hellpod_exit_other_player()
    local h = harness()
    h.settings.values.hellpod_entry = 1
    h.g.set_units{ markers = 3, avatars = 2, total = 3000, state = 36, camera = true }
    local AVATAR = '4d1c334d294dfa97'
    for _, u in ipairs(h.g.world.units) do
        if u.kind == AVATAR and u.pos and u.pos[1] == 20 then u.state = 17 end
    end
    h.g.fov = 1.222
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 1, 'hellpod exit: 队友在投放准备里不加速我')

    h.g.fov = 1.134
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 1, 'hellpod exit: 队友那段结束也不误加速')
end

-- 22. 出空降舱：跳过开关用 jump；窗口到点必停（不再等 36）
local function scenario_hellpod_exit_skip()
    local h = harness()
    h.settings.values.hellpod_entry = 1
    h.settings.values.skip_hellpod_exit = true
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 17, camera = true }
    h.g.fov = 1.222
    for _ = 1, 6 do h.tick(0.1) end
    h.g.fov = 1.134                                       -- 按 ESC，姿态一直停在 17
    for _ = 1, 5 do h.tick(0.1) end
    ok(h.g.jumps > 0, 'hellpod exit: 打开「跳过」后改用 jump')
    ok(h.g.rate == 1, 'hellpod exit: 跳的时候倍率保持 1x')

    for _ = 1, 60 do h.tick(0.1) end                      -- 6 秒后窗口必须已经收了
    ok(h.g.rate == 1, 'hellpod exit: 窗口到点后不再申请')
    local over = 0
    for _, line in ipairs(h.lines) do
        if line:find('HELLPOD EXIT over') then over = over + 1 end
    end
    ok(over == 1, 'hellpod exit: 窗口只收一次')
end

-- 22b. 出空降舱：出舱途中又进舱（地图重开）→ 立刻收工，不去加速地图
local function scenario_hellpod_exit_reenter()
    local h = harness()
    h.settings.values.hellpod_entry = 1
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 17, camera = true }
    h.g.fov = 1.222
    for _ = 1, 6 do h.tick(0.1) end
    h.g.fov = 1.134
    for _ = 1, 5 do h.tick(0.1) end
    ok(h.g.rate == 8, 'hellpod exit: 出舱窗口 8x')

    h.g.fov = 1.222                                       -- 又进舱，投放地图重新打开
    for _ = 1, 4 do h.tick(0.1) end
    ok(h.g.rate == 1, 'hellpod exit: 重新进舱、地图重开就收工')

    local why = 0
    for _, line in ipairs(h.lines) do
        if line:find('back on the drop map') then why = why + 1 end
    end
    ok(why == 1, 'hellpod exit: 收工原因记为地图重开')
end

-- 23. 出空降舱：镜头还挂着投放地图、人先动起来（相机切得慢）也要认
local function scenario_hellpod_exit_camera_late()
    local h = harness()
    h.settings.values.hellpod_entry = 1
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 17, camera = true }
    h.g.fov = 1.222
    for _ = 1, 6 do h.tick(0.1) end
    ok(h.g.rate == 1, 'hellpod exit: 地图上先不动')

    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36, camera = true }
    for _ = 1, 6 do h.tick(0.1) end                    -- 镜头还没切回来
    ok(h.g.rate == 8, 'hellpod exit: 镜头没切回来也跟着动')

    h.g.fov = 1.134
    for _ = 1, 25 do h.tick(0.1) end
    ok(h.g.rate == 1, 'hellpod exit: 镜头回到正常后收工')
end

-- 25. 设置分类：每项都有 group，分类连续且编号有序
local function scenario_settings_groups()
    local order, all = {}, true
    for _, d in ipairs(DEFS) do
        if type(d.group) ~= 'string' or d.group == '' then all = false end
        if d.group ~= order[#order] then order[#order + 1] = d.group end
    end
    ok(all, 'settings: 每一项都有分类')
    ok(#order == 7, 'settings: 分成 7 组')
    ok(order[1] == 'group.entry' and order[#order] == 'group.manual',
       'settings: 第一节是入口名，最后一节是手动加速')
    ok(LocalesM.text(1, 'group.entry') == 'Skip Wait / 跳过人生'
       and LocalesM.text(2, 'group.entry') == 'Skip Wait',
       'settings: 入口名有中英两版')
end

-- 26. 设置只注册一个 mod 入口；文案以函数注册，跟随「语言」选项
local function scenario_settings_group_spec()
    local seen = {}
    local saved = _G.ModOptionsMenu
    _G.ModOptionsMenu = {
        api = 1, version = 3,
        register_option = function(id, spec) seen[id] = spec; return true end,
        get = function() return nil end,
    }
    local log = LogM.new({ log = function() end })
    local settings = SettingsM.new(log, function() return 0 end, LocalesM)
    settings.register(DEFS)
    settings.sync()
    _G.ModOptionsMenu = saved

    local groups, ids, count = {}, {}, 0
    for _, spec in pairs(seen) do
        local name = type(spec.mod) == 'function' and spec.mod() or spec.mod
        groups[name] = true
        ids[spec.mod_id] = true
        count = count + 1
    end
    local ng, ni = 0, 0
    for _ in pairs(groups) do ng = ng + 1 end
    for _ in pairs(ids) do ni = ni + 1 end
    ok(ng == 7, 'settings: 7 个分节（spec.mod = 分节标题）')
    ok(ni == 7, 'settings: 每节一个稳定 mod_id')
    ok(count == 24, 'settings: 24 项都注册上了（含语言）')

    local entry = seen['skipwait.hellpod_entry']
    ok(entry and entry.mod_id == 'skipwait.hellpod', 'settings: 空降舱项归到 skipwait.hellpod')
    ok(type(entry.mod) == 'function' and entry.mod() == '04 空降舱',
       'settings: 分节名按当前语言取')
    ok(type(entry.label) == 'function' and entry.label() == '进空降舱 · 快放倍数',
       'settings: 行文案按当前语言取')
    ok(type(entry.description) == 'function', 'settings: 说明也是函数')

    local language = seen['skipwait.language']
    ok(language and language.type == 'choice' and #language.choices == 2
       and language.choices[1]() == '中文' and language.choices[2]() == 'English',
       'settings: 语言选项是中文/English 两选一')

    settings.values.language = 2
    ok(entry.mod() == '04 Hellpod' and entry.label() == 'Enter hellpod · speed'
       and language.label() == 'Language',
       'settings: 切到 English 后文案跟着变')
    settings.values.language = 1
    ok(entry.label() == '进空降舱 · 快放倍数' and language.label() == '语言',
       'settings: 切回中文')

    ok(entry.gap == true, 'settings: 空降舱组前留空行')
    ok(seen['skipwait.hellpod_exit'].gap ~= true, 'settings: 组内不留空行')
end

-- 27. 老版本 MOM（没有 api version 2 的文案函数）不注册语言项，退回中文文本
local function scenario_settings_legacy_mom()
    local seen = {}
    local saved = _G.ModOptionsMenu
    _G.ModOptionsMenu = {
        api = 1,
        register_option = function(id, spec) seen[id] = spec; return true end,
        get = function() return nil end,
    }
    local log = LogM.new({ log = function() end })
    local settings = SettingsM.new(log, function() return 0 end, LocalesM)
    settings.register(DEFS)
    settings.sync()
    _G.ModOptionsMenu = saved

    local count = 0
    for _ in pairs(seen) do count = count + 1 end
    ok(count == 23, 'settings: 老 MOM 上只注册 23 项')
    ok(seen['skipwait.language'] == nil, 'settings: 老 MOM 上不注册语言项')
    ok(type(seen['skipwait.enabled'].label) == 'string'
       and seen['skipwait.enabled'].label == '总开关',
       'settings: 老 MOM 用字符串文案')
end

-- 24. 每个场景的独立开关
local function scenario_scene_skip()
    local h = harness()
    h.settings.values.skip_cryo = true
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 0, camera = true }
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.jumps > 0, 'skip: 打开「冷冻舱 · 跳过」后改用 jump')
    ok(h.g.rate == 1, 'skip: 跳的时候倍率保持 1x')

    -- 出舱镜头阶段必须切回倍速：jump 推不动那段镜头，按帧记账会把窗口骗空
    local jumps_before = h.g.jumps
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 3, camera = true }
    for _ = 1, 4 do h.tick(0.1) end
    ok(h.g.jumps == jumps_before, 'skip: 出舱镜头不再用 jump')
    ok(h.g.rate == 8, 'skip: 出舱镜头改用倍速（8x）')
end

-- 20. 中途放弃任务：没有上机姿态，回船不该开电梯窗口，也不该加速
local function scenario_abandon()
    local h = harness()
    h.g.set_units{ markers = 0, avatars = 1, total = 3000, state = 36 }
    for _ = 1, 20 do h.tick(0.1) end
    h.g.new_world()
    h.g.set_units{ markers = 3, avatars = 1, total = 300, elevator = true, floor = 5.0, rise = 0 }
    for _ = 1, 10 do h.tick(0.1) end                    -- 先让船稳定下来
    h.g.add_world{ total = 28, cannon = true }          -- 放弃任务时冒出的回船外景
    for _ = 1, 40 do h.tick(0.1) end
    ok(h.g.rate == 1, 'abandon: 中途放弃回船不加速')
    local watched = 0
    for _, line in ipairs(h.lines) do
        if line:find('ELEVATOR watching') then watched = watched + 1 end
    end
    ok(watched == 0, 'abandon: 不开电梯观察窗')
end

-- 22e. backend 三档：hub 会撤掉 mission 误判，engine 不碰 Hub，Hub 缺席时自动回落
local function scenario_backend()
    local function snap_with(hub, wanted)
        local g = fake.new()
        local log = LogM.new({ log = function() end })
        local s = SnapshotM.new(g.sr, log, function() return g.time end, hub,
                                function() return wanted end)
        -- 无标记 + 有化身 + 600 单位：引擎判据会认为「在任务里」
        g.set_units{ markers = 0, avatars = 1, total = 600, state = 36, camera = true }
        return s.update()
    end

    local hub_says_no = { in_mission = function() return false end, name = function() return 'hub' end }
    local hub_silent = { in_mission = function() return nil end, name = function() return 'none' end }

    local a = snap_with(hub_says_no, 'hub')
    ok(a.mode == 'transition', 'backend: Hub 说不在任务 → 撤掉引擎的 mission 误判')
    ok(a.backend == 'hub', 'backend: 日志里能看出数据源是 hub')

    local b = snap_with(hub_says_no, 'engine')
    ok(b.mode == 'mission', 'backend: 仅引擎档完全不看 Hub')
    ok(b.backend == 'engine', 'backend: 仅引擎档标记为 engine')

    local c = snap_with(hub_silent, 'hub')
    ok(c.mode == 'mission' and c.backend == 'engine', 'backend: Hub 读不到时自动回落引擎')
end

-- 22c. 登录：镜头还收窄着就是过场没结束，预算要放开，让「变宽」自己收工
local function scenario_login_narrow_budget()
    local h = harness()
    h.g.fov = 1.5
    h.g.set_units{ total = 60, cannon = true }
    for _ = 1, 4 do h.tick(0.1) end
    h.g.new_world()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 18, camera = true }
    for _ = 1, 2 do h.tick(0.1) end                 -- 先看到宽镜头，fov_max 才立得住
    h.g.fov = 0.3                                   -- 收窄：还在过场里
    for _ = 1, 3 do h.tick(0.1) end
    ok(h.g.rate == 8, 'login 收窄: 仍在加速')
    for _ = 1, 13 do h.tick(0.1) end                -- 又走了 10 游戏秒
    ok(h.g.rate == 8, 'login 收窄: 超过 8 游戏秒仍在加速（预算已放宽）')
    h.g.fov = 1.5                                   -- 镜头变宽 → 真判据收工
    for _ = 1, 5 do h.tick(0.1) end
    ok(h.g.rate == 1, 'login 收窄: 镜头变宽后收工')
end

-- 22d. 结算：只看「我自己」是不是正常姿态，队友的 36 不算
local function scenario_debrief_our_posture()
    local h = harness()
    h.g.set_units{ markers = 3, avatars = 2, total = 3000, state = 36, camera = true }
    h.g.world.units[1].state = 18                   -- 离相机最近的（我）不在正常姿态
    for _ = 1, 30 do h.tick(0.1) end                -- 船上 arm
    h.g.set_units{ markers = 0, avatars = 2, total = 3000, state = 36, camera = true }
    h.g.world.units[1].state = 18
    for _ = 1, 90 do h.tick(0.1) end
    ok(not has_line(h, 'DEBRIEF mission'), 'debrief: 队友 normal 而我不在正常姿态 → 不进 mission')
    h.g.world.units[1].state = 3
    for _ = 1, 90 do h.tick(0.1) end
    ok(has_line(h, 'DEBRIEF mission'), 'debrief: 我回到正常姿态（3）→ 进 mission')
end

-- 16. 空降舱发射的小外景（带 launch kind）不该被当成大厅切换
local function scenario_launch_not_lobby()
    local h = harness()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36, camera = true }
    for _ = 1, 10 do h.tick(0.1) end
    h.g.add_world{ total = 30, cannon = true, launch = true }
    for _ = 1, 15 do h.tick(0.1) end
    ok(h.g.rate == 1, 'lobby: 发射外景不加速')
end

-- 22b. verbose 下的普查明细：定位「化身数不对 / 认不出我」唯一的手段
local function scenario_census_diag()
    local h = harness()
    h.log.verbose = true
    h.g.set_units{ markers = 3, avatars = 2, total = 300, elevator = true, floor = 5.0, rise = 0 }
    for _ = 1, 14 do h.tick(0.1) end
    local found
    for _, raw in ipairs(h.lines) do
        for line in raw:gmatch('[^\n]+') do
            if line:find('CENSUS mode=', 1, true) then found = line; break end
        end
        if found then break end
    end
    ok(found ~= nil, 'census: verbose 下输出普查明细')
    ok(found ~= nil and found:find('avatars=2', 1, true) ~= nil, 'census: 明细里带化身数')
    ok(found ~= nil and found:find('ours=', 1, true) ~= nil, 'census: 明细里带「我是谁」的判定结果')
end

-- 22f. 屏幕提示：倍速时画点阵「xN」，回到 1x 就熄掉；没有 GUI 时安全跳过
local function scenario_hud()
    local HudM = load('core/hud.lua')
    local t = 0
    local function clock() return t end
    local draws = { created = 0, rects = 0, frames = 0, texts = 0 }
    local screen_bad = false
    local canvas = {
        begin = function() return true end,
        finish = function() return true end,
        rect = function(_, x, y, w, h)
            draws.rects = draws.rects + 1
            if draws.block == nil then draws.block = { x = x, y = y, w = w, h = h } end
            draws.min_x = math.min(draws.min_x or x, x)
            draws.max_x = math.max(draws.max_x or (x + w), x + w)
            draws.min_y = math.min(draws.min_y or y, y)
            draws.max_y = math.max(draws.max_y or (y + h), y + h)
        end,
        frame = function() draws.frames = draws.frames + 1 end,
        text = function() draws.texts = draws.texts + 1 end,
        screen = function()
            if screen_bad then return { w = 0, h = 0 } end
            return { w = 1920, h = 1080, scale = 1 }
        end,
        show = function(_, v) draws.shown = v end,
        status = function() return { font = false, items = draws.rects } end,
        clear = function() draws.cleared = true end,
        destroy = function() draws.destroyed = true end,
    }
    _G.MDL3 = { gui = { api = 1, canvas = function()
        draws.created = draws.created + 1
        return canvas
    end } }

    local log = LogM.new({ log = function() end })
    local settings = SettingsM.new(log, clock, LocalesM)
    settings.register(DEFS)
    local hud = HudM.new(log, settings, clock)
    ok(draws.created == 0, 'hud: 不在构造期建画布（实机上那样建出来看不见）')

    hud.update(8, 'login-walk')
    ok(draws.created == 1, 'hud: 第一次真要画时才建画布')
    ok(draws.rects > 10 and draws.frames == 1, 'hud: 画出底块、描边和点阵字')
    ok(draws.texts == 0, 'hud: 不依赖原生字体（一次 text 都不调）')
    ok(draws.shown == true, 'hud: 画完显示画布')
    ok(draws.min_y >= 900 and draws.max_y <= 1080, 'hud: 贴在屏幕下方')
    ok(draws.block ~= nil and math.abs((draws.block.x + draws.block.w / 2) - 960) < 2,
       'hud: 水平居中（s.w 的一半）')

    local rects = draws.rects
    hud.update(8, 'login-walk')
    ok(draws.rects == rects, 'hud: 同一个倍速不重画（交给 MDL3 去重）')

    -- 但画布会被过场/加载器收走：同一份文案隔一会儿也要重画 + 重新 show
    t = t + 1.0
    draws.shown = nil
    hud.update(8, 'login-walk')
    ok(draws.rects > rects and draws.shown == true, 'hud: 过一会儿同一份文案也重画并重新显示')

    draws.shown = nil
    hud.update(1, nil)
    ok(draws.shown == false, 'hud: 回到 1x 立即隐藏')

    hud.update(3, 'manual')
    ok(draws.shown == true and draws.rects > rects, 'hud: 手动模式也画')

    settings.values.hud_prompt = false
    draws.shown = nil
    hud.update(8, 'x')
    ok(draws.shown == false, 'hud: 关掉「加速提示」后隐藏')
    settings.values.hud_prompt = true

    screen_bad = true
    hud.update(8, 'login-walk')
    ok(draws.created == 1 and draws.destroyed == true, 'hud: screen() 异常时丢掉画布')
    screen_bad = false
    t = t + 1
    draws.shown = nil
    hud.update(8, 'login-walk')
    ok(draws.created == 2 and draws.shown == true, 'hud: 重试窗口过后重建画布')

    _G.MDL3 = nil
    local hud2 = HudM.new(log, settings, clock)
    local okrun = pcall(function() hud2.update(8, 'x') end)
    ok(okrun, 'hud: 没有 MDL3.gui 时不报错')
end

-- 22g. 手动加速：按住/切换两种触发、任务里无效、进舱自动停、多人开关、硬上限
local function scenario_manual()
    local ManualM = load('detectors/manual.lua')
    local log = LogM.new({ log = function() end })
    local settings = SettingsM.new(log, function() return 0 end, LocalesM)
    settings.register(DEFS)
    local presses, holding = 0, false
    local bound_id, bound_spec
    local keys = {
        register = function(id, spec)
            bound_id, bound_spec = id, spec
            return true
        end,
        pressed = function()
            if presses > 0 then presses = presses - 1; return true end
            return false
        end,
        held = function() return holding end,
    }
    local m = ManualM.new(settings, log, keys, LocalesM)
    ok(bound_id == 'skipwait.manual_boost', 'manual: 绑定 id 稳定')
    ok(bound_spec ~= nil and bound_spec.category == 'skipwait.manual',
       'manual: 绑定归到「06 手动加速」那节（category = 该节 mod_id）')
    ok(bound_spec ~= nil and bound_spec.default_key == 'space' and bound_spec.mode == 'hold',
       'manual: 默认键 space + hold（按住语义），只在没绑过时写入')
    ok(bound_spec ~= nil and type(bound_spec.label) == 'function',
       'manual: 绑定行文案是函数（跟着语言变）')
    local snap = { now = 0, mode = 'ship', markers = 3, players = 1, pod_enter = 0, pod_in = 0 }

    -- 默认是「按住」：按下就在开，松开就停
    ok(settings.values.manual_mode == 1, 'manual: 默认触发方式是按住')
    holding = true
    local req = m.poll(snap)
    ok(req ~= nil and req.reason == 'manual' and req.speed == 3, 'manual 按住: 按住就是 3x')
    ok(m.poll(snap) ~= nil, 'manual 按住: 一直按住就一直加速')
    holding = false
    ok(m.poll(snap) == nil, 'manual 按住: 松开就停')
    ok(m.poll(snap) == nil, 'manual 按住: 松开之后保持停止')

    -- 按住时离开舰队/进舱照样自动停
    holding = true
    m.poll(snap)
    snap.mode = 'mission'
    ok(m.poll(snap) == nil, 'manual 按住: 任务里按住也不加速')
    snap.mode = 'ship'
    holding = true
    m.poll(snap)
    snap.pod_enter = 1
    ok(m.poll(snap) == nil, 'manual 按住: 进空降舱后自动停')
    snap.pod_enter = 0
    holding = false
    m.poll(snap)

    -- 切到「切换」：按一下开、再按一下关（老行为兜底）
    settings.values.manual_mode = 2
    presses = 1
    local treq = m.poll(snap)
    ok(treq ~= nil and treq.reason == 'manual', 'manual 切换: 按一下开')
    ok(m.poll(snap) ~= nil, 'manual 切换: 松手之后还开着')
    presses = 1
    ok(m.poll(snap) == nil, 'manual 切换: 再按一下关')

    presses = 1
    snap.mode = 'mission'
    ok(m.poll(snap) == nil, 'manual 切换: 任务里按键无效')

    snap.mode = 'ship'
    presses = 1
    m.poll(snap)
    snap.pod_enter = 1
    ok(m.poll(snap) == nil, 'manual 切换: 进空降舱后自动停')

    snap.pod_enter = 0
    snap.players = 4
    settings.values.manual_mp = false
    presses = 1
    ok(m.poll(snap) == nil, 'manual 切换: 关掉多人开关后多人房不生效')

    settings.values.manual_mp = true
    presses = 1
    ok(m.poll(snap) ~= nil, 'manual 切换: 打开多人开关后多人房可用')

    snap.now = 1000
    ok(m.poll(snap) == nil, 'manual 切换: 超过硬上限自动停')

    -- 队友在空降舱里（别人的船、房主进了舱）：不能因为全场有人坐舱就把我这边拒掉。
    -- 实测 2026-12-12 晚：在好友驱逐舰上按空格完全没反应，日志里是 MANUAL ignored (in the pod)。
    local other = { now = 2000, mode = 'ship', markers = 3, players = 3,
                    pod_enter = 0, pod_in = 2, avatars = 3, ours_posture = 3 }
    settings.values.manual_mode = 1                 -- 回到「按住」语义
    presses = 0
    holding = true
    ok(m.poll(other) ~= nil, 'manual 按住: 队友在舱里也允许我加速')
    local mine_in = { now = 2001, mode = 'ship', markers = 3, players = 3,
                      pod_enter = 0, pod_in = 1, avatars = 3, ours_posture = 17 }
    ok(m.poll(mine_in) == nil, 'manual 按住: 自己在舱里（姿态 17）立刻停')
    holding = false
    m.poll{ now = 2002, mode = 'ship', markers = 3, avatars = 3, ours_posture = 3 }
end

-- 22h. 登录：我们自己的姿态恢复正常就收工，不依赖镜头有没有收窄
local function scenario_login_own_posture()
    local h = harness()
    h.g.fov = 1.2
    h.g.set_units{ total = 60, cannon = true }
    for _ = 1, 4 do h.tick(0.1) end
    h.g.new_world()
    h.g.set_units{ markers = 3, avatars = 1, total = 3000, state = 18, camera = true }
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 8, 'login 姿态: 过场中（姿态 18）仍在加速')

    h.g.world.units[1].state = 3                  -- 镜头交还玩家
    for _ = 1, 10 do h.tick(0.1) end
    ok(h.g.rate == 1, 'login 姿态: 姿态恢复正常后收工')
    ok(has_line(h, 'LOGIN stop (normal control back'), 'login 姿态: 收工走的是姿态判据，不是上限')
end

-- 22i. 按键绑定：注册参数形状、被拒后重试、默认键只写没绑过的、按下取边沿
local function scenario_keys()
    local KeysM = load('core/keys.lua')
    local t = 0
    local log = LogM.new({ log = function() end })
    local calls, bound, mode = {}, {}, nil
    local accept_from = 99            -- 前几次注册先拒，模拟宿主没就绪
    local menu
    menu = {
        api = 1, version = 3, revision = 1,
        register_binding = function(id, label, def, opts)
            calls[#calls + 1] = { id = id, label = label, def = def, opts = opts }
            if #calls < accept_from then return false, 'not ready' end
            return true
        end,
        is_down = function(id) return bound[id] end,
        poll = function() end,
    }
    local store = {
        describe = function(id) return bound[id] end,
        set = function(id, spec) bound[id] = spec.button; bound.device = spec.device end,
        set_mode = function(id, m) if bound[id] then mode = m end end,
        mode_of = function() return mode end,
    }
    _G.ModBindingsMenu = menu
    _G.MDL = { bindings = store }

    local keys = KeysM.new(log, function() return t end)
    ok(keys.register('skipwait.manual_boost', { label = 'Manual boost', category = 'skipwait.manual',
                                                default_key = 'f', mode = 'tap' }) == false,
       'keys: register 只是排队，真注册在 sync 里做')
    ok(keys.pressed('skipwait.manual_boost') == false, 'keys: 还没注册时按键永远算没按')

    keys.sync()
    ok(#calls == 1 and calls[1].id == 'skipwait.manual_boost', 'keys: sync 里调 register_binding')
    ok(calls[1].def == nil, 'keys: 第三位留空（不是默认键）')
    ok(type(calls[1].label) == 'function', 'keys: version >= 3 时 label 传函数')
    ok(type(calls[1].opts) == 'table' and calls[1].opts.category == 'skipwait.manual',
       'keys: 第四位给 category = 本节的 mod_id')

    t = t + 5
    keys.sync()
    ok(#calls == 2 and not keys.is_registered('skipwait.manual_boost'), 'keys: 被拒之后会重试')
    t = t + 5
    accept_from = 0
    keys.sync()
    ok(keys.is_registered('skipwait.manual_boost'), 'keys: 宿主接受了就算注册成功')
    ok(bound['skipwait.manual_boost'] == 'f' and mode == 'tap', 'keys: 没绑过时写入默认键 F + tap')

    bound['skipwait.manual_boost'] = 'g'
    local keys2 = KeysM.new(log, function() return t end)
    keys2.register('skipwait.manual_boost', { label = 'x', category = 'skipwait.manual',
                                              default_key = 'f', mode = 'tap' })
    local calls_before = #calls
    keys2.sync()
    ok(#calls == calls_before + 1, 'keys: 新实例重新注册一次')
    ok(bound['skipwait.manual_boost'] == 'g', 'keys: 玩家自己绑过的键不会被默认值覆盖')

    -- 边沿 + 去抖：新实例，时间线干净
    local kt = 0
    local id = 'skipwait.manual_boost'
    local keys4 = KeysM.new(log, function() return kt end)
    keys4.register(id, { label = 'x', category = 'skipwait.manual' })
    keys4.sync()
    ok(keys4.is_registered(id), 'keys: 新实例同样能注册')

    bound[id] = false
    ok(keys4.pressed(id) == false, 'keys: 没按下不算一次')
    kt = kt + 1
    bound[id] = true
    ok(keys4.pressed(id) == true, 'keys: 刚按下算一次')
    ok(keys4.pressed(id) == false, 'keys: 按住不连发')

    -- 松开要稳住 RELEASE 秒才会重新武装
    kt = kt + 1
    bound[id] = false
    ok(keys4.pressed(id) == false, 'keys: 松开的那一帧还不算重新武装')
    kt = kt + 1
    keys4.pressed(id)
    bound[id] = 1
    ok(keys4.pressed(id) == true, 'keys: is_down 返回数字时按 >0.5 判定')

    -- 去抖：距上次「算过的那次按下」不足 DEBOUNCE 的连点只算一次
    local base = kt
    bound[id] = false
    kt = base + 0.11                                 -- 松开第 1 帧
    keys4.pressed(id)
    kt = base + 0.22                                 -- 松开稳住了，重新武装
    keys4.pressed(id)
    local press_before, down_before = keys4.counters(id)
    kt = base + 0.24                                 -- 只隔 0.24 s，还在去抖窗口里
    bound[id] = true
    ok(keys4.pressed(id) == false, 'keys: 去抖窗口内的连点不算一次')
    local press_after, down_after = keys4.counters(id)
    ok(down_after == down_before + 1 and press_after == press_before,
       'keys: 诊断计数能分出「收到几次按下」和「算了几次」')

    -- 按住模式：直接用 is_down 的电平，只给松开留容错
    local ht = 0
    local keys5 = KeysM.new(log, function() return ht end)
    keys5.register(id, { label = 'x', category = 'skipwait.manual' })
    keys5.sync()
    bound[id] = false
    ok(keys5.held(id) == false, 'keys 按住: 没按下不加速')
    bound[id] = true
    ok(keys5.held(id) == true, 'keys 按住: 按下就加速')
    ok(keys5.held(id) == true, 'keys 按住: 一直按着就一直加速')
    bound[id] = false
    ht = ht + 0.05
    ok(keys5.held(id) == true, 'keys 按住: 松手瞬间的电平抖动不算松开')
    ht = ht + 0.2
    ok(keys5.held(id) == false, 'keys 按住: 松手稳住之后停')

    _G.ModBindingsMenu = nil
    _G.MDL = nil
    local keys3 = KeysM.new(log, function() return t end)
    keys3.register('skipwait.manual_boost', { label = 'x', category = 'skipwait.manual' })
    local okrun = pcall(function() keys3.sync() end)
    ok(okrun and keys3.pressed('skipwait.manual_boost') == false,
       'keys: 没有绑定服务时不报错、按键恒为没按')
end

print('-- Skip Wait offline tests --')
scenario_manual()
scenario_login_own_posture()
scenario_census_diag()
scenario_backend()
scenario_hud()
scenario_keys()
scenario_login_narrow_budget()
scenario_debrief_our_posture()
scenario_debrief()
scenario_debrief_big_empty()
scenario_ours_sticky()
scenario_cam_pick()
scenario_elevator()
scenario_no_spurious_elevator()
scenario_single_window()
scenario_no_mission_boost()
scenario_ftl()
scenario_login()
scenario_login_low_fov()
scenario_login_no_narrow()
scenario_login_walk_cap()
scenario_login_narrow_grace()
scenario_lobby()
scenario_elevator_frame_poll()
scenario_ftl_arrival_not_lobby()
scenario_ftl_arrival_latch()
scenario_ftl_arrival_fast()
scenario_lobby_after_recent_ftl()
scenario_cryo()
scenario_cryo_tail()
scenario_cryo_join()
scenario_cryo_state_noise()
scenario_cryo_wide()
scenario_cryo_wide_flat()
scenario_cryo_lost_avatar()
scenario_cryo_frozen()
scenario_cryo_frozen_stuck()
scenario_cryo_probe()
scenario_cryo_pick_joiner()
scenario_cryo_walk_away()
scenario_cryo_teammate_pod_far()
scenario_cryo_teammate_pod_at_door()
scenario_cryo_pod_not_on_me()
scenario_cryo_pod_off_late()
scenario_ours_diag()
scenario_hellpod_drop_no_spin()
scenario_hellpod_drop_camera()
scenario_elevator_early()
scenario_elevator_quit_after_boarding()
scenario_elevator_after_extraction()
scenario_elevator_abandon_keeps_quiet()
scenario_hellpod()
scenario_hellpod_wait_host()
scenario_hellpod_own_drop()
scenario_pelican()
scenario_rejoin_after_ftl()
scenario_hellpod_drop()
scenario_hellpod_drop_window()
scenario_hellpod_drop_cancel()
scenario_instant()
scenario_other_player_pod()
scenario_hellpod_latch()
scenario_hellpod_exit()
scenario_hellpod_exit_premap()
scenario_hellpod_exit_launch()
scenario_hellpod_exit_other_player()
scenario_hellpod_exit_skip()
scenario_hellpod_exit_reenter()
scenario_hellpod_exit_camera_late()
scenario_scene_skip()
scenario_settings_groups()
scenario_settings_group_spec()
scenario_settings_legacy_mom()
scenario_abandon()
scenario_launch_not_lobby()

-- 27. addon 入口（给 Bingus Loader 打包用）：require 打包模块 + 挂全局 update
local function scenario_addon_entry()
    local saved_clock, saved_print = os.clock, _G.print
    local saved_stingray, saved_require = _G.stingray, _G.require
    local saved_update, saved_shutdown = _G.update, _G.shutdown

    local g = fake.new()
    local cache = {}
    local PREFIX = 'mods/Reroll24/skip_wait/'
    local function fake_require(name)
        if cache[name] then return cache[name] end
        if name:sub(1, #PREFIX) ~= PREFIX then error('unexpected require ' .. name) end
        local suffix = name:sub(#PREFIX + 1)
        local folder = suffix:find('^core_') and 'core' or 'detectors'
        local stem = suffix:sub(suffix:find('_', 1, true) + 1)
        local chunk = assert(loadfile(folder .. '/' .. stem .. '.lua'))
        cache[name] = chunk()
        return cache[name]
    end

    os.clock = function() return g.time end
    -- addon 入口会把日志写进 %LOCALAPPDATA%\MDL\...\SkipWait.log；测试里必须掐掉，
    -- 否则每跑一次离线测试就往玩家的日志里灌一批假事件（排查时会被当成「装了两套」）。
    local saved_getenv = os.getenv
    os.getenv = function() return nil end
    _G.stingray, _G.require, _G.print = g.sr, fake_require, function() end
    _G.update, _G.shutdown = nil, nil

    local chunk = assert(loadfile('addon/entry.lua'))
    local loaded, err = pcall(chunk)
    ok(loaded and type(_G.update) == 'function',
       'addon: 入口可加载并挂上 update' .. (loaded and '' or (' — ' .. tostring(err))))

    g.set_units{ markers = 3, avatars = 1, total = 3000, state = 0, camera = true }
    for _ = 1, 10 do
        g.time = g.time + 0.1
        _G.update(0.1)
    end
    ok(g.rate == 8, 'addon: 冷冻舱同样 8x')

    g.set_units{ markers = 3, avatars = 1, total = 3000, state = 36, camera = true }
    for _ = 1, 18 do                      -- 身份未知那一档窗口是 12 游戏秒
        g.time = g.time + 0.1
        _G.update(0.1)
    end
    ok(g.rate == 1, 'addon: 出舱后 1x')

    os.clock = saved_clock
    os.getenv = saved_getenv
    _G.stingray, _G.require, _G.print = saved_stingray, saved_require, saved_print
    _G.update, _G.shutdown = saved_update, saved_shutdown
end
scenario_addon_entry()

print(string.format('%s (%d failed)', fails == 0 and 'ALL PASS' or 'FAILED', fails))
os.exit(fails == 0 and 0 or 1)
