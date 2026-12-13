-- core/snapshot.lua · 唯一碰引擎的层
-- 三级刷新：每帧 O(1) / 单位数变化触发 / 慢节流。
-- 未知字段一律给默认值，detector 里不要写 if nil then。
local M = {}

local CENSUS_SECONDS = 0.2
local SESSION_SECONDS = 0.5
local CAM_RETRY = 1
local SLOW_MS = 8          -- 一次普查超过这个毫秒数就记一笔
local DIAG_SECONDS = 15    -- verbose 普查明细的心跳间隔（状态一变就立刻记，不等心跳）
local DIAG_CHANGE = 1      -- 状态变化触发的最快行距：抖动时按秒合并，每秒最多一行
local OURS_DIAG_SECONDS = 2 -- 身份诊断（Hub 说你是谁 vs 引擎认的人）的心跳间隔（真实秒）
local CAM_MOVED = 0.01     -- 一帧里主相机位移超过这个米数就算「镜头在动」
local ID_KEEP = 3.0        -- 「我」的粘性：已认定的化身不比最近的远出这么多米，就继续用它

local SMALL = 1200         -- 到这个规模的小世界才数 kind
local SHIP = 1000          -- 主世界比这个大：船
local MAX_WORLDS = 32

-- 「我们这个本地玩家的正常可操作姿态」。实测：更新到 build 27243501 之后，
-- 自己的化身多数时候是 3，旧版实测值是 36，两个都认，避免再被编号变化打穿。
local NORMAL_POSTURE = { [3] = true, [36] = true }

local KIND = {
    avatar   = '4d1c334d294dfa97',   -- content/fac_helldivers/cha_avatar/avatar_helldiver
    marker1  = '9dfd0e3b5172e41c',
    marker2  = 'f74fde620b7c9e60',
    marker3  = 'b91cc2ab0cfb2540',
    elevator = '02016f98826cc83c',
    camera   = '465f4895f3dc98d1',   -- core/units/camera
    cryo     = '5367951cd4da72d9',   -- content/env_ship/hangar/cryo_chamber/cryo_chamber
    hellpod  = '583ecde0d7718126',   -- content/fac_helldivers/hellpod/hellpod/hellpod（诊断：舱本体状态机）
    podship  = '4821cf7aafea1419',   -- .../hellpod/hellpod_ship
    podlid   = '24c8eaf5c4695696',   -- .../hellpod/hellpod_lid/hellpod_lid
    launch   = 'e93e9835bce95d4a',   -- 只有空降舱发射那个小世界有
    mapfloor = '96af7d6acb949f34',   -- content/art_shared/meshes/plane_2x2m（配装页地面）
}
-- content/env_ship/hangar/se_destroyer_supportcannon_*
local CANNONS = { '03544419135a9935', '26ef7da30b82246d', '35035d21c9b68391', 'c8ccd4986bf70c7c' }

local function pack(...) return { n = select('#', ...), ... } end

function M.new(sr, log, now, hub, backend)
    local self = { sr = sr, log = log, now = now or os.clock, snap = {}, entries = {}, next_index = 1,
                   next_census = 0, next_session = 0, next_cam = 0, next_diag = 0, cam_unit = nil,
                   next_ours_diag = 0,
                   ship_seen = false, sig = nil, hub = hub, backend_of = backend,
                   backend = 'engine', backend_said = nil }

    local snap = self.snap
    snap.units, snap.avatars, snap.markers = 0, 0, 0
    snap.normal, snap.boarding, snap.seated = 0, 0, 0
    snap.pod_loop, snap.pod_out = 0, 0
    snap.elevator, snap.elevator_state = nil, nil
    snap.players, snap.is_host = nil, nil
    snap.world_index, snap.mode, snap.ship_at = 0, 'unknown', nil
    snap.worlds, snap.destroyer, snap.cam_fov = {}, nil, nil
    -- 诊断用的只读字段（见 docs/local/cryo-end-signals.md）：认人、舱本体、镜头运动
    snap.divers, snap.ours_pos = nil, nil
    snap.cryo_n, snap.cryo_sm, snap.cryo_sig, snap.cryo_gap = nil, nil, nil, nil
    snap.cam_pos, snap.cam_move, snap.cam_still, snap.cam_path = nil, nil, nil, nil

    local function idstring(hex)
        local IdString64 = sr.IdString64
        if IdString64 and IdString64.from_hex then return IdString64.from_hex(hex) end
        return hex
    end

    local function by_resource(world, hex)
        local f = sr.World and sr.World.units_by_resource
        if type(f) ~= 'function' then return nil end
        local ok, list = pcall(f, world, idstring(hex))
        if ok and type(list) == 'table' then return list end
        return nil
    end

    local function alive(u)
        local Unit = sr.Unit
        if not Unit or type(Unit.alive) ~= 'function' then return true end
        local ok, v = pcall(Unit.alive, u)
        return ok and v == true
    end

    local function any_alive(list)
        if not list then return false end
        for _, u in pairs(list) do if alive(u) then return true end end
        return false
    end

    -- 一个单位的整张姿态表（层 0 起，pcall 的 true 占 [1]），有没有状态机先说清楚。
    -- 化身的判据要第 14 层，其它单位（电梯、冷冻舱）只想知道「动没动」。
    local function anim_state(u)
        local Unit = sr.Unit
        if type(Unit.has_animation_state_machine) ~= 'function' then return nil end
        local ok, has = pcall(Unit.has_animation_state_machine, u)
        if not ok or has ~= true then return nil end
        local r = pack(pcall(Unit.animation_get_state, u))
        if r[1] ~= true or r.n < 2 then return nil end
        return r
    end

    local function posture(u)
        local r = anim_state(u)
        if r and r.n >= 15 then return r[15], r end
        return nil
    end

    function self.read_elevator(u)
        local Unit, Vector3 = sr.Unit, sr.Vector3
        if type(Unit.num_scene_graph_items) ~= 'function' then return nil, nil end
        local ok, nodes = pcall(Unit.num_scene_graph_items, u)
        if not ok or type(nodes) ~= 'number' then return nil, nil end
        local z = {}
        for node = 0, math.min(nodes - 1, 63) do
            local ok2, pos = pcall(Unit.world_position, u, node)
            if ok2 and pos then z[node + 1] = Vector3.z(pos) end
        end
        local state
        local ok3, has = pcall(Unit.has_animation_state_machine, u)
        if ok3 and has == true then
            local ok4, s = pcall(Unit.animation_get_state, u)
            if ok4 then state = s end
        end
        return z, state
    end

    local function ensure(world)
        for _, e in ipairs(self.entries) do
            if e.w == world then return e end
        end
        if #self.entries >= MAX_WORLDS then
            table.remove(self.entries, 1)
        end
        local e = { w = world, index = self.next_index, count = -1, cannons = false,
                    launch = false, mapfloor = false, diver = false }
        self.next_index = self.next_index + 1
        self.entries[#self.entries + 1] = e
        return e
    end

    -- 小世界：单位数变了才重数 kind（原版 Impatient Diver 的做法）
    local function recount(e)
        local had = e.cannons
        e.cannons, e.launch, e.mapfloor, e.diver = false, false, false, false
        for _, hex in ipairs(CANNONS) do
            if any_alive(by_resource(e.w, hex)) then e.cannons = true; break end
        end
        e.launch = any_alive(by_resource(e.w, KIND.launch))
        e.mapfloor = any_alive(by_resource(e.w, KIND.mapfloor))
        e.diver = any_alive(by_resource(e.w, KIND.avatar))
        if e.cannons and not had then
            e.cannons_at = self.now()
            -- 这次外景冒出来时我们是不是站在船上：加入/离开队伍符合；
            -- 任务结束回来时我们还在任务或空场景里
            e.from_ship = (self.last_mode == 'ship')
            self.log.fmt('WORLD %d outside shot, %d units%s%s%s', e.index, e.count,
                e.launch and ', launch kind' or '', e.mapfloor and ', map floor' or '',
                e.from_ship and ', from ship' or '')
        end
    end

    local function main_census(world)
        local avatars = 0
        local list = by_resource(world, KIND.avatar)
        if list then for _, u in pairs(list) do if alive(u) then avatars = avatars + 1 end end end
        local markers = 0
        for _, hex in ipairs({ KIND.marker1, KIND.marker2, KIND.marker3 }) do
            local l = by_resource(world, hex)
            if l then for _, u in pairs(l) do if alive(u) then markers = markers + 1 end end end
        end
        snap.avatars, snap.markers = avatars, markers
        snap.normal, snap.boarding, snap.seated = 0, 0, 0
        snap.pod_loop, snap.pod_out, snap.pod_enter, snap.pod_in = 0, 0, 0, 0
        snap.ours_posture, snap.ours_gap, snap.ours_state = nil, nil, nil
        snap.divers, snap.ours_pos = nil, nil

        -- 第三人称下我们的 Helldiver 就在相机附近几米：用它把「我」认出来，
        -- 免得队友去坐空降舱时把我这边也加速。
        local cam_pos = nil
        if self.cam_unit and alive(self.cam_unit) then
            local Unit, Camera, Vector3 = sr.Unit, sr.Camera, sr.Vector3
            local ok, c = pcall(Unit.camera, self.cam_unit, 1)
            if ok and c then
                local ok2, p = pcall(Camera.world_position, c)
                if ok2 and p then
                    local ok3, x, y, z = pcall(Vector3.to_elements, p)
                    if ok3 then cam_pos = { x, y, z } end
                end
            end
        end

        if list then
            local best_gap, best_posture, best_state, best_pos, best_unit = nil, nil, nil, nil, nil
            -- 认不出「我」的时候，逐个化身的位置是唯一能对上的证据（CENSUS 只有全场计数）
            local divers = (avatars >= 2) and {} or nil
            local prev_gap, prev_posture, prev_state, prev_pos = nil, nil, nil, nil
            for _, u in pairs(list) do
                if alive(u) then
                    local p, raw = posture(u)
                    local gap, x, y, z = nil, nil, nil, nil
                    if cam_pos then
                        local okp, pos = pcall(sr.Unit.world_position, u, 1)
                        if okp and pos then
                            local okv, px, py, pz = pcall(sr.Vector3.to_elements, pos)
                            if okv and type(px) == 'number' then
                                x, y, z = px, py, pz
                                local dx, dy, dz = x - cam_pos[1], y - cam_pos[2], z - cam_pos[3]
                                gap = math.sqrt(dx * dx + dy * dy + dz * dz)
                            end
                        end
                    end
                    if divers then divers[#divers + 1] = { p = p, gap = gap } end
                    if u == self.ours_unit and gap then
                        prev_gap, prev_posture, prev_state, prev_pos = gap, p, raw, { x, y, z }
                    end
                    if gap and (not best_gap or gap < best_gap) then
                        best_gap, best_posture, best_state, best_pos = gap, p, raw, { x, y, z }
                        best_unit = u
                    end
                    if p == 36 then snap.normal = snap.normal + 1
                    elseif p == 89 then snap.boarding = snap.boarding + 1
                    elseif p == 90 then snap.seated = snap.seated + 1
                    elseif p == 0 then snap.pod_loop = snap.pod_loop + 1
                    elseif p == 6 then snap.pod_out = snap.pod_out + 1
                    elseif p == 15 then snap.pod_enter = snap.pod_enter + 1
                    elseif p == 17 then snap.pod_in = snap.pod_in + 1 end
                end
            end
            if divers then
                -- 按离相机由近到远：排序后第一个就是「我们」（即 ours），日志里拿它对齐
                table.sort(divers, function(a, b)
                    if a.gap and b.gap then return a.gap < b.gap end
                    if a.gap then return true end
                    return false
                end)
                snap.divers = divers
            end
            -- 认人带粘性：多人大厅里两个化身距离接近时，逐帧重算会在他们之间来回跳
            -- （实测四人房里 ours 在「3/7.7」和「15/11.6」之间振荡，空降舱检测器于是被队友启动）。
            -- 已经认定过的那个化身只要还在、且不比最近的远出 ID_KEEP 米，就继续用它。
            local keep = prev_gap and best_gap and prev_gap <= best_gap + ID_KEEP
            if keep then
                snap.ours_posture, snap.ours_gap = prev_posture, prev_gap
                snap.ours_state, snap.ours_pos = prev_state, prev_pos
            else
                snap.ours_posture, snap.ours_gap = best_posture, best_gap
                snap.ours_state, snap.ours_pos = best_state, best_pos
                self.ours_unit = best_unit
            end
        end
        -- 电梯可能有不止一个单位，挑节点最多的那个（31 节点的才是平台）
        local elev = by_resource(world, KIND.elevator)
        snap.elevator, snap.elevator_state = nil, nil
        if elev then
            local best_z, best_state, best_n = nil, nil, -1
            for _, u in pairs(elev) do
                if alive(u) then
                    local z, state = self.read_elevator(u)
                    local n = z and #z or 0
                    if n > best_n then best_z, best_state, best_n = z, state, n end
                end
            end
            snap.elevator, snap.elevator_state = best_z, best_state
        end

        -- 空降舱本体（诊断）：舱在发射时自己有没有动作。只在有人进舱时读，平时不花查询。
        snap.pod_sig = nil
        if ((snap.pod_enter or 0) + (snap.pod_in or 0)) > 0 then
            -- 三种候选资源都试：舱体、舰上那台、舱盖。谁有状态机就用谁的（实测只试第一种拿不到）。
            for _, hex in ipairs({ KIND.hellpod, KIND.podship, KIND.podlid }) do
                local pods = by_resource(world, hex)
                if pods then
                    for _, u in pairs(pods) do
                        if alive(u) then
                            local r = anim_state(u)
                            if r then
                                local sig = {}
                                for i = 2, math.min(r.n, 5) do sig[#sig + 1] = tostring(r[i]) end
                                if #sig > 0 then snap.pod_sig = table.concat(sig, ',') end
                            end
                            if snap.pod_sig then break end
                        end
                    end
                end
                if snap.pod_sig then break end
            end
        end

        -- 冷冻舱本体：加入别人房间的解冻过场里，舱自己的运动有可能和「交还控制」同步，
        -- 而化身的姿态层 14 明显比镜头早。只在舰上读（任务世界没有这个单位，别白花一次查询）。
        snap.cryo_n, snap.cryo_sm, snap.cryo_sig, snap.cryo_gap = nil, nil, nil, nil
        if (snap.units or 0) > SHIP then
            local cryo = by_resource(world, KIND.cryo)
            if cryo then
                local n, sm, best, best_gap = 0, 0, nil, nil
                for _, u in pairs(cryo) do
                    if alive(u) then
                        n = n + 1
                        local r = anim_state(u)
                        if r then sm = sm + 1 end
                        local gap = nil
                        if cam_pos then
                            local okp, pos = pcall(sr.Unit.world_position, u, 1)
                            if okp and pos then
                                local okv, x, y, z = pcall(sr.Vector3.to_elements, pos)
                                if okv and type(x) == 'number' then
                                    local dx, dy, dz = x - cam_pos[1], y - cam_pos[2], z - cam_pos[3]
                                    gap = math.sqrt(dx * dx + dy * dy + dz * dz)
                                end
                            end
                        end
                        -- 有几个舱时挑离相机最近的那台（我们躺的就是它）
                        if r and (best_gap == nil or (gap and gap < best_gap)) then
                            best, best_gap = r, gap or best_gap
                        end
                    end
                end
                snap.cryo_n, snap.cryo_sm = n, sm
                if best then
                    local sig = {}
                    for i = 2, math.min(best.n, 6) do sig[#sig + 1] = tostring(best[i]) end
                    snap.cryo_sig, snap.cryo_gap = table.concat(sig, ','), best_gap
                end
            end
        end
    end

    -- 一台相机单位的世界坐标（读不到给 nil）
    local function cam_world_pos(u)
        local Unit = sr.Unit
        if not Unit or type(Unit.camera) ~= 'function' then return nil end
        local ok, c = pcall(Unit.camera, u, 1)
        if not ok or not c then return nil end
        local ok2, p = pcall(sr.Camera.world_position, c)
        if not ok2 or not p then return nil end
        local ok3, x, y, z = pcall(sr.Vector3.to_elements, p)
        if not ok3 or type(x) ~= 'number' then return nil end
        return { x, y, z }
    end

    local function refresh_cam(world, t)
        local Unit = sr.Unit
        if not Unit or type(Unit.camera) ~= 'function' then return end
        -- 世界一换就立刻重找相机：否则会继续用上一个世界的相机、或空等最多 CAM_RETRY 秒。
        -- 这期间如果过场已经收窄，FOV 的基准就会被锁成一个窄值，
        -- 「先窄后宽」这条判据再也立不起来（实测登录段就是这样只能靠兜底上限收工）。
        if self.cam_world ~= world then
            self.cam_world = world
            self.cam_unit = nil
            self.ours_unit = nil
            self.next_cam = 0
            self.cam_at, self.cam_born, self.cam_moved_at = nil, nil, nil
        end
        -- Hub 给的「本地玩家相机」位置：用它从候选里挑真正跟随玩家的那台。
        -- 没有它就退回旧口径（第一个活着的 camera 单位）——实机上那样常常挑到一台固定展示相机
        -- （坐标恒定、fov 0.873、离化身 8.5 m），于是所有靠 FOV / 镜头运动的判据都是假的：
        -- 冷冻舱的「镜头变宽」、空投推镜的「镜头开始动」全都读不到。
        local want = nil
        if self.hub and type(self.hub.aim_camera) == 'function' then
            local okw, w = pcall(self.hub.aim_camera)
            if okw and type(w) == 'table' then want = w end
        end
        if self.cam_unit and alive(self.cam_unit) then
            if not want then return end
            local p = cam_world_pos(self.cam_unit)
            if p then
                local dx, dy, dz = p[1] - want[1], p[2] - want[2], p[3] - want[3]
                if dx * dx + dy * dy + dz * dz <= 36 then return end   -- 6 m 内就认，不每帧重挑
            end
            self.cam_unit = nil
        end
        if t < self.next_cam then return end
        self.next_cam = t + CAM_RETRY
        local list = by_resource(world, KIND.camera)
        if not list then return end
        local best, best_d = nil, nil
        for _, u in pairs(list) do
            if alive(u) then
                if not best then best = u end
                if want then
                    local p = cam_world_pos(u)
                    if p then
                        local dx, dy, dz = p[1] - want[1], p[2] - want[2], p[3] - want[3]
                        local d = dx * dx + dy * dy + dz * dz
                        if not best_d or d < best_d then best, best_d = u, d end
                    end
                end
            end
        end
        self.cam_unit = best
    end

    -- 身份诊断（verbose，每 OURS_DIAG_SECONDS 真实秒一行）：把 HD2Data 的「确定身份」和
    -- 引擎侧认的人摆在一起。看两件事：
    --   1. hub 的坐标和引擎的 epos 是不是同一套坐标、差几米——0.5 m 内就能拿它当身份判据；
    --   2. 世界里到底有几台 camera 单位、各自离「本地玩家相机」多远（以前只挑一台，没数过）。
    -- 只读，不改任何判据；Hub 缺席时 hub=absent，其余照常。
    -- **不要在这里对化身调 `Unit.camera(avatar, 1)`**：diag37 加过这一行（想问「化身上挂不挂相机」），
    -- 实机在第一次拿到化身句柄的那一帧整个游戏进程直接退出（Lua 的 pcall 挡不住原生层崩溃）。
    -- 想验证这类新引擎接口，去 lab 里拿新句柄单独试，别塞进常跑的诊断。
    function self.ours_diag()
        local has_hub = self.hub and type(self.hub.player) == 'function'
        local pl
        if has_hub then
            local ok, p = pcall(self.hub.player)
            if ok then pl = p end
        end
        local function xyz(v)
            if type(v) ~= 'table' then return '?' end
            return string.format('%.1f,%.1f,%.1f', v[1], v[2], v[3])
        end
        local hub_text
        if not has_hub then
            hub_text = 'absent'
        elseif not pl then
            hub_text = 'nil'                     -- 有 Hub，但这一帧拿不到玩家（加载中 / 不在任务）
        else
            hub_text = string.format('%s/%s %s', tostring(pl.entity), tostring(pl.unit), xyz(pl.pos))
            if pl.age then hub_text = hub_text .. string.format(' age=%.2f', pl.age) end
        end
        local d = '?'
        if pl and pl.pos and snap.ours_pos then
            local dx = pl.pos[1] - snap.ours_pos[1]
            local dy = pl.pos[2] - snap.ours_pos[2]
            local dz = pl.pos[3] - snap.ours_pos[3]
            d = string.format('%.2f', math.sqrt(dx * dx + dy * dy + dz * dz))
        end
        local want
        if self.hub and type(self.hub.aim_camera) == 'function' then
            local ok, w = pcall(self.hub.aim_camera)
            if ok and type(w) == 'table' then want = w end
        end
        local cams, near = 0, {}
        local list = snap.main and by_resource(snap.main, KIND.camera)
        if list then
            for _, u in pairs(list) do
                if alive(u) then
                    cams = cams + 1
                    local p = cam_world_pos(u)
                    if p and want then
                        local dx, dy, dz = p[1] - want[1], p[2] - want[2], p[3] - want[3]
                        near[#near + 1] = math.sqrt(dx * dx + dy * dy + dz * dz)
                    end
                end
            end
        end
        -- 按距离排序只取前 4：pairs() 的顺序是哈希序，不排的话跨行对比会看到一串乱跳的数
        table.sort(near)
        local info = {}
        for i = 1, math.min(4, #near) do info[i] = string.format('%.1f', near[i]) end
        self.log.fmt('OURS hub=%s ours=%s/%.1f epos=%s d=%s cams=%d dcam=[%s]',
            hub_text,
            snap.ours_posture ~= nil and tostring(snap.ours_posture) or 'nil',
            snap.ours_gap or -1,
            xyz(snap.ours_pos), d, cams, table.concat(info, ' '))
    end

    function self.census()
        local t0 = self.now()
        local Application = sr.Application
        snap.now = t0
        local main = Application.main_world()
        snap.main = main

        local seen = {}
        for _, w in pairs(Application.worlds()) do
            local e = ensure(w)
            seen[e] = true
            local ok, n = pcall(sr.World.num_units, w)
            n = (ok and type(n) == 'number') and n or 0
            if n ~= e.count then
                if e.count >= 0 then
                    if n > SHIP and e.count <= SHIP then
                        e.loaded_at = t0
                        if self.ship_seen then e.reloaded_at = t0 end
                    elseif n <= SHIP and e.count > SHIP then
                        e.emptied_at = t0
                    end
                elseif n > SHIP then
                    e.loaded_at = t0       -- 第一次见到就已经是船
                end
                if e.count < 0 then
                    -- 世界出现时我们是否正站在船上：加入/离开队伍的外景符合；
                    -- 任务结束回来的外景出现时，我们还在任务或空场景里
                    e.born_from_ship = (self.last_mode == 'ship')
                    self.log.fmt('WORLD %d new, %d units%s', e.index, n,
                                 e.born_from_ship and ' (from ship)' or '')
                end
                e.count = n
                if n > (e.max_count or 0) then e.max_count = n end
                if n >= 300 then e.big_at = t0 end
                if n <= SMALL then recount(e) end
            end
            if n > SHIP then self.ship_seen = true end
        end
        for i = #self.entries, 1, -1 do
            if not seen[self.entries[i]] then table.remove(self.entries, i) end
        end

        snap.ship_seen = self.ship_seen
        snap.worlds = self.entries

        local main_e, destroyer, launcher = nil, nil, nil
        for _, e in ipairs(self.entries) do
            if e.w == main then main_e = e end
            if e.cannons and e.count <= SMALL and (not destroyer or e.count < destroyer.count) then
                destroyer = e
            end
            if e.launch and (not launcher or e.count < launcher.count) then launcher = e end
        end
        snap.destroyer = destroyer
        snap.launcher = launcher
        -- 配装/投放地图那个小世界（带 mapfloor kind）：舱内选任务的依据，比相机 FOV 可靠
        local mapw = nil
        for _, e in ipairs(self.entries) do
            if e.mapfloor and e.count <= SMALL and (not mapw or e.count < mapw.count) then mapw = e end
        end
        snap.mapfloor_world = mapw
        snap.main_index = main_e and main_e.index or 0

        if not main then
            snap.world_index, snap.mode = 0, 'none'
            snap.units, snap.avatars, snap.markers = 0, 0, 0
            snap.normal, snap.boarding, snap.seated = 0, 0, 0
            snap.ours_posture, snap.ours_normal = nil, nil
            snap.elevator, snap.elevator_state = nil, nil
            snap.ship_at = self.ship_at
            snap.cam_fov = nil
            snap.cam_pos, snap.cam_move, snap.cam_still, snap.cam_path = nil, nil, nil, nil
            snap.cryo_n, snap.cryo_sm, snap.cryo_sig, snap.cryo_gap = nil, nil, nil, nil
            snap.divers, snap.ours_pos = nil, nil
            snap.frozen, snap.pod_sig = nil, nil
            return
        end

        snap.world_index = main_e.index
        snap.units = main_e.count
        main_census(main)

        -- 「我们自己是不是可操作状态」：优先看认出来的那个化身，
        -- 认不出（相机距离算不出来）就退回旧口径「任意人有正常姿态」。
        if snap.ours_posture ~= nil then
            snap.ours_normal = NORMAL_POSTURE[snap.ours_posture] == true
        else
            snap.ours_normal = (snap.normal or 0) > 0
        end

        if snap.markers >= 2 then snap.mode = 'ship'
        elseif snap.markers == 0 and snap.avatars >= 1 and snap.units >= 256 then snap.mode = 'mission'
        else snap.mode = 'transition' end

        -- backend=auto/hub 时，用 HD2Data 的 in_mission 给「是不是在任务里」投一票：
        -- 它只做两件事——说不清时不动；说「不是任务」就撤掉我们的 mission 误判。
        -- 不管哪一档，取不到都回落到上面的引擎判据（Hub 缺席不能让功能消失）。
        self.backend, self.backend_said = 'engine', nil
        local wanted = (self.backend_of and self.backend_of()) or 'engine'
        if self.hub and wanted ~= 'engine' then
            local said = self.hub.in_mission()
            if said ~= nil then
                self.backend, self.backend_said = 'hub', said
                if said == true then snap.mode = 'mission'
                elseif snap.mode == 'mission' then snap.mode = 'transition' end
            end
        end
        snap.backend = self.backend

        -- 输入冻结（过场）：只在启用 Hub 时问一票。拿不到就是 nil，
        -- 检测器自己回落到时间窗——Hub 缺席不能让功能消失。
        snap.frozen = nil
        if self.hub and wanted ~= 'engine' and type(self.hub.aim_frozen) == 'function' then
            local okf, frozen = pcall(self.hub.aim_frozen)
            if okf and type(frozen) == 'boolean' then snap.frozen = frozen end
        end
        if self.backend ~= self.backend_logged then
            self.backend_logged = self.backend
            self.log.fmt('BACKEND %s (wanted %s, hub=%s)', self.backend, wanted,
                         self.hub and self.hub.name() or 'nil')
        end

        self.last_mode = snap.mode
        if snap.mode == 'mission' then
            self.last_mission_at = t0
            self.ship_at = nil
            -- snap.extracted 只是「这一帧还坐得上撤离椅」，大厅检测器用它区分中途放弃
            self.extracted = false
            if (snap.seated or 0) > 0 then
                self.extracted = true
                -- 「这次是撤离走的」要锁存到回船为止：撤离镜头（上机之后的空场景）
                -- 里已经没有 seat 了，逐帧重算会把这件事抹掉，电梯窗口就永远开不出来。
                self.left_by_extraction = true
            end
        elseif snap.mode == 'ship' then
            -- 只有真的上机撤离的回船才开电梯窗口；中途放弃任务没有这段动画
            if not self.ship_at and self.last_mission_at and self.left_by_extraction
                and t0 - self.last_mission_at <= 60 then
                self.ship_at = t0
            end
            self.left_by_extraction = false
        end
        snap.ship_at = self.ship_at
        snap.last_mission_at = self.last_mission_at
        snap.extracted = self.extracted

        refresh_cam(main, t0)
        -- 这一轮普查里镜头一共走了多远（上一轮普查之后清零）
        snap.cam_path = self.cam_path or 0
        self.cam_path = 0

        local ms = (self.now() - t0) * 1000
        if ms > SLOW_MS then
            self.log.fmt('CENSUS %.1f ms (%d units, mode=%s)', ms, snap.units, snap.mode)
        end
        -- verbose 下的普查明细：定位「化身数不对」「姿态认不出我」这类问题的唯一手段。
        -- 只读快照，不额外碰引擎；状态一变立刻记，稳定时每 DIAG_SECONDS 秒补一行心跳。
        -- 不要改成固定行距：一整局下来会把日志撑到几 MB，反而挤掉要查的历史会话。
        -- 状态变化本身也要合并：镜头/姿态连续抖动时按「最快 DIAG_CHANGE 秒一行」出，
        -- 被挡掉的那次不记签名，下一次轮询仍然看到变化，补出来的是合并后的最新状态。
        if self.log and self.log.verbose then
            local dsig = table.concat({ snap.mode, snap.world_index, snap.avatars, snap.markers,
                snap.normal, snap.boarding, snap.seated, snap.pod_loop, snap.pod_out,
                snap.pod_enter, snap.pod_in, snap.ours_posture or 'n',
                snap.ship_seen and 1 or 0, snap.cam_fov and math.floor(snap.cam_fov * 100) or 'n',
                tostring(snap.frozen), tostring(snap.players), tostring(snap.is_host),
                tostring(snap.pod_sig) }, ',')
            local changed = dsig ~= self.diag_sig
            local change_now = changed and t0 >= (self.diag_change_at or 0) + DIAG_CHANGE
            if change_now or t0 >= self.next_diag then
                self.diag_sig = dsig
                self.diag_change_at = t0
                self.next_diag = t0 + DIAG_SECONDS
                self.log.fmt('CENSUS mode=%s src=%s world=%d units=%d avatars=%d markers=%d ' ..
                    'normal=%d board=%d seat=%d pod=%d/%d/%d/%d ours=%s/%.1f mine_normal=%s fov=%s ' ..
                    'frozen=%s players=%s host=%s pod_st=[%s] worlds=%d ship=%s',
                    snap.mode, tostring(snap.backend), snap.world_index, snap.units, snap.avatars, snap.markers,
                    snap.normal, snap.boarding, snap.seated,
                    snap.pod_loop, snap.pod_out, snap.pod_enter, snap.pod_in,
                    snap.ours_posture ~= nil and tostring(snap.ours_posture) or 'nil',
                    snap.ours_gap or -1,
                    tostring(snap.ours_normal),
                    snap.cam_fov and string.format('%.3f', snap.cam_fov) or 'nil',
                    tostring(snap.frozen), tostring(snap.players), tostring(snap.is_host),
                    tostring(snap.pod_sig),
                    #snap.worlds, tostring(snap.ship_seen))
            end
        end
        -- 身份诊断：跟普查明细分开节流，2 秒一行，别被状态变化挤掉。
        if self.log and self.log.verbose and t0 >= (self.next_ours_diag or 0) then
            self.next_ours_diag = t0 + OURS_DIAG_SECONDS
            pcall(self.ours_diag)
        end
        self.sig = tostring(main) .. ':' .. snap.units
    end

    function self.session()
        local Network, GameSession = sr.Network, sr.GameSession
        if not Network or not GameSession then return end
        local ok, s = pcall(Network.game_session)
        if not ok or not s then snap.players, snap.is_host = nil, nil; return end
        local ok2, peers = pcall(GameSession.peers, s)
        if ok2 and type(peers) == 'table' then snap.players = #peers end
        local ok3, host = pcall(GameSession.game_session_host, s)
        local ok4, me = pcall(Network.peer_id)
        if ok3 and ok4 and host ~= nil then snap.is_host = (host == me) end
    end

    -- 每帧：主相机 FOV + 世界坐标。过场镜头还在不在动，是「这段过场播完没有」的一条独立线索：
    -- 它和动画长度无关，也不会被 jump 骗。静下来的时长自己累，检测器直接读。
    function self.read_cam()
        local Unit, Camera, Vector3 = sr.Unit, sr.Camera, sr.Vector3
        snap.cam_fov, snap.cam_pos, snap.cam_move, snap.cam_still = nil, nil, nil, nil
        if not self.cam_unit or not alive(self.cam_unit) then return end
        if type(Unit.camera) ~= 'function' or type(Camera) ~= 'table' then return end
        local ok, c = pcall(Unit.camera, self.cam_unit, 1)
        if not ok or not c then return end
        local ok2, fov = pcall(Camera.vertical_fov, c)
        if ok2 and type(fov) == 'number' then snap.cam_fov = fov end
        if type(Camera.world_position) ~= 'function' or not Vector3 then return end
        local ok3, p = pcall(Camera.world_position, c)
        if not ok3 or not p then return end
        local ok4, x, y, z = pcall(Vector3.to_elements, p)
        if not ok4 or type(x) ~= 'number' then return end
        snap.cam_pos = { x, y, z }
        -- 「静了多久」在没有过位移记录时也要给数：从这台相机第一次被读到算起，
        -- 否则「舱内停住」这类判据在相机一次都没动过时永远拿不到值（实测 still=nil）。
        self.cam_born = self.cam_born or snap.now
        local last = self.cam_at
        if last then
            local dx, dy, dz = x - last[1], y - last[2], z - last[3]
            local d = math.sqrt(dx * dx + dy * dy + dz * dz)
            snap.cam_move = d
            self.cam_path = (self.cam_path or 0) + d
            if d >= CAM_MOVED then self.cam_moved_at = snap.now end
        end
        self.cam_at = { x, y, z }
        snap.cam_still = snap.now - (self.cam_moved_at or self.cam_born)
    end

    function self.update()
        local t = self.now()
        snap.now = t
        if t >= self.next_census then
            self.next_census = t + CENSUS_SECONDS
            self.census()
        end
        if t >= self.next_session then
            self.next_session = t + SESSION_SECONDS
            self.session()
        end
        self.read_cam()
        return snap
    end

    function self.force_census() return self.census() end

    return self
end

return M
