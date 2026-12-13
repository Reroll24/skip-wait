-- core/hub.lua · HD2Data 的窄封装
-- 只包我们实机验证过的字段（mission().in_mission）。没验证过的一律不碰：
-- 姿态、相机 FOV、电梯几何 Hub 都不提供，那几样继续走引擎。
-- 设计原则：取不到就返回 nil，让调用方回落到引擎值——绝不让 Hub 的缺席变成功能缺失。
local M = {}

local RETRY = 5   -- 找不到 Hub 时，多久再试一次

function M.new(now)
    local self = { now = now or os.clock, next_try = 0, D = nil, source = nil }

    local function resolve()
        -- MDL3 的 _G 是代理表：普通索引能用，rawget 不一定。两种都试。
        local ok, D = pcall(function() return _G.HD2Data end)
        if ok and type(D) == 'table' then return D, 'index' end
        local ok2, D2 = pcall(rawget, _G, 'HD2Data')
        if ok2 and type(D2) == 'table' then return D2, 'rawget' end
        return nil
    end

    function self.get()
        local t = self.now()
        if self.D then
            local ok, ready = pcall(self.D.ready)
            if ok and ready == true then return self.D end
            self.D = nil                       -- 加载器重启 / 游戏更新后会变成不可用
        end
        if t < self.next_try then return nil end
        self.next_try = t + RETRY
        local D, how = resolve()
        if not D then return nil end
        local ok, ready = pcall(D.ready)
        if ok and ready == true then
            self.D, self.source = D, how
            return D
        end
        return nil
    end

    -- 'hub' / 'none'，给日志用
    function self.name()
        return self.get() and 'hub' or 'none'
    end

    -- 我们到底在不在任务里。nil = Hub 给不了，调用方回落到引擎判据。
    function self.in_mission()
        local D = self.get()
        if not D then return nil end
        local ok, m = pcall(D.mission)
        if not ok or type(m) ~= 'table' then return nil end
        if type(m.in_mission) ~= 'boolean' then return nil end
        return m.in_mission
    end

    -- 本地玩家的相机世界坐标（{x,y,z}）；取不到返回 nil。
    -- 用途：引擎里可能有好几台 camera 单位，用它挑出真正跟随玩家的那一台。
    function self.aim_camera()
        local D = self.get()
        if not D then return nil end
        local ok, a = pcall(D.aim)
        if not ok or type(a) ~= 'table' then return nil end
        local c = a.camera
        if type(c) ~= 'table' then return nil end
        if type(c.x) ~= 'number' or type(c.y) ~= 'number' or type(c.z) ~= 'number' then return nil end
        return { c.x, c.y, c.z }
    end

    -- 输入是不是被游戏冻住了（过场里冻、交还控制后解冻）。
    -- 字段来自 D.aim().frozen；同一个工作区的 ds2_hud 也拿它挡过场。
    -- true = 过场还在，false = 已经能操作，nil = Hub 给不了（调用方回落到时间窗）。
    function self.aim_frozen()
        local D = self.get()
        if not D then return nil end
        local ok, a = pcall(D.aim)
        if not ok or type(a) ~= 'table' then return nil end
        if type(a.frozen) ~= 'boolean' then return nil end
        return a.frozen
    end

    -- 本地玩家（确定身份，不是启发式）：entity = 化身实体 id，unit = 化身单位 id，pos = 化身根节点坐标。
    -- 字段见 hd2data_field_reference §2；第二个返回值是数据年龄（秒，越大越旧）。
    -- 化身不存在 / 加载中会返回 nil——调用方必须能接受 nil，别把它当成错误。
    function self.player()
        local D = self.get()
        if not D then return nil end
        local ok, p, age = pcall(D.player)
        if not ok or type(p) ~= 'table' then return nil end
        local r = p.position
        local pos = nil
        if type(r) == 'table' and type(r.x) == 'number' and type(r.y) == 'number' and type(r.z) == 'number' then
            pos = { r.x, r.y, r.z }
        end
        return { peer = p.peer, slot = p.slot, entity = p.entity, unit = p.unit, life = p.life,
                 pos = pos, age = (type(age) == 'number') and age or nil }
    end

    return self
end

return M
