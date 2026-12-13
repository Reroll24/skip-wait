-- detectors/cryo.lua · 冷冻舱过渡
-- 姿态层 14：0 = 舱内循环，6 = 出舱动画。
--
-- 「我」是谁：只看相机前那个化身自己的姿态。0/6 = 舱里那个人就是我；3 = 我站在外面。
-- 曾经有一条捷径——「场上唯一一个在 0/6 的化身就算我」，外加「那台舱离我 15 m 以内」的宽容。
-- 两天日志里三次误判都出自它：22:45 舱在 40 m、22:57 舱在 18.7 m、15:02 舱在 12.7 m，
-- 每次都是玩家已经站着能走、另一个玩家躺在舱里，全场被 8 倍速带走 4～7 秒（15:02 那次是
-- 玩家站在机库正中、离相机 1.7 m，队友的舱 14 m 外）。反过来，26 次真的解冻里，相机前
-- 那个化身 26 次都是舱里的人——一次例外都没有。所以捷径删掉，只认姿态。
-- 代价：加入别人房间时晚约 0.2 秒开始（实测镜头 0.2 秒后切到舱里的人），镜头始终不切
-- 就不加速——「宁可先不开」。手动加速键在舱里仍然可用，作为兜底。
-- 第二道保险是距离：舱离相机 与 我离相机 差超过 POD_ON_ME 米 = 这台舱不在我身上。
--
-- 「解冻」其实是两件事，尾巴长度差一个数量级（实测日志 2026-12-12 晚）：
--   * 回自己的船（离开别人的舰队）：自己船上一个化身都没有别人，出舱动画两三秒就完；
--   * 加入别人的房间：同一艘船上还有别人的化身，过场长得多，十几秒之后才交还控制。
-- 两类用「这条船上是不是只有我」区分（`players` / `avatars`，两个都在快照里），
-- 分别给窗口；窗口只是兜底，真正收工靠下面这条信号。
--
-- 收工信号：**姿态机整张状态表动没动**。出舱动画期间那 18 个值是钉死的，
-- 动画播完、交还控制的那一刻会跳（实测：`0,43,72,76,…` → `1,43,73,76,…`）。
-- 这条信号在两类里都出现（回自己船那次是窗口第 5 游戏秒），比时间上限靠谱。
--
-- 试过但不成立的判据：HD2Data 的 `aim().frozen`。舰上它不跟随过场，冷冻舱整段恒为 false，
-- 只留一条「见过它真 true 才启用」的后路。镜头 FOV 也不可靠（舱区会稳定在 0.349 / 0.785 这类窄值），
-- 只当"真的从窄变宽"的提前收工旁证。
local M = {}

local POD_LOOP, POD_OUT = 0, 6
local CAP = 40            -- 整段兜底（真实秒）
local TAIL_SOLO = 2       -- 确定是自己的船、船上只有我：出舱动画两三秒就完（游戏秒）
local TAIL_UNKNOWN = 12   -- 身份读数不可用（加载中很常见）：取中间档（游戏秒）
local TAIL_JOIN = 24      -- 确定在别人的船上：过场长得多（游戏秒）
local MOVE_METERS = 0.75  -- 相对尾巴起点，我们自己挪了这么远 = 玩家已经能操作
local MOVE_GRACE = 0.5    -- 尾巴开始后这么久之内不看移动（出舱动画自己也会挪一下人）
local MOVE_SETTLE = 0.2   -- 移动要持续这么久才认（游戏秒）
local POD_ON_ME = 6       -- 「舱离相机」与「我离相机」差超过这么多米 = 这台舱不在我身上（米）
local POD_OFF_SECONDS = 1 -- 开场景后才发现舱不在我们身上：持续这么久就收工（游戏秒）
local GAP_SANE = 200      -- 比这更远的距离读数是「位置还没加载」的哨兵值（实测 ~960），不当真
local TAIL_MAX = 18       -- 输入冻结生效时最多留这么久，防止标志卡死（游戏秒）
local SETTLE = 0.25       -- 输入解冻后再留这么久才收工，躲单帧抖动（游戏秒）
local WIDE_RATIO = 0.85   -- 相对本进程见过的最宽视角，超过就算镜头已回到正常
local NARROW_RATIO = 0.85 -- 低于这个比例算「镜头收窄」（「宽」必须真的是从窄变回来的）
local STATE_EVERY = 0.5   -- 详细日志里姿态层整张表的心跳间隔（游戏秒）
local PROBE_SECONDS = 0.2 -- 诊断探针的间隔（真实秒）
local PROBE_MOST = 120    -- 一次解冻最多打多少行探针，别把日志灌满（实测每次解冻只要几行）

function M.new(settings, log)
    local self = { id = 'cryo', priority = 65, scene = nil, settings = settings, log = log,
                   fov_max = 0 }

    function self.reset() self.scene = nil end

    local function fov_text(fov) return fov and string.format('%.3f', fov) or 'nil' end
    local function metres(v) return v and string.format('%.1f', v) or '?' end

    -- 舱是不是就在我们身上：返回「舱离相机」与「我离相机」的差（米）。
    -- 读不到、或者读到的是加载中的哨兵值（实测 ~960）就返回 nil——不判，宁可先不开。
    local function pod_offset(snap)
        local og, cg = snap.ours_gap, snap.cryo_gap
        if not og or not cg or og >= GAP_SANE or cg >= GAP_SANE then return nil end
        return math.abs(cg - og)
    end

    -- 诊断探针：把四条候选结束判据的证据压进一行，用来对齐「玩家真正拿到控制」的时刻。
    -- 只读快照，不改任何判据；verbose 关闭时不输出。线索与背景见 docs/local/cryo-end-signals.md。
    -- divers 里带 * 的是快照认定的「我们」（按离主相机由近到远排的第一个）。
    local function probe_text(sc, snap)
        local function num(v, f) return v ~= nil and string.format(f, v) or '?' end
        local divers = ''
        if snap.divers then
            local out = {}
            for i, d in ipairs(snap.divers) do
                out[#out + 1] = string.format('%s@%s%s', tostring(d.p), num(d.gap, '%.1f'), i == 1 and '*' or '')
            end
            divers = table.concat(out, ' ')
        end
        local pos = '?'
        if snap.ours_pos then
            pos = string.format('%.1f,%.1f,%.1f', snap.ours_pos[1], snap.ours_pos[2], snap.ours_pos[3])
        end
        local cam = '?'
        if snap.cam_pos then
            cam = string.format('%.1f,%.1f,%.1f', snap.cam_pos[1], snap.cam_pos[2], snap.cam_pos[3])
        end
        -- still：镜头静了多少秒；never = 从加载到现在一直没动过（≠ 读不到）
        local still = snap.cam_still and string.format('%.1f', snap.cam_still)
            or (snap.cam_pos and 'never' or '?')
        return string.format('CRYO probe t=%.1f/%.1f ours=%s/%s pos=%s divers=[%s] ' ..
            'cryo=%s/%s gap=%s st=[%s] cam=%s path=%s still=%s fov=%s frozen=%s players=%s host=%s',
            snap.now - sc.start, sc.tail or 0, tostring(snap.ours_posture), num(snap.ours_gap, '%.1f'), pos, divers,
            tostring(snap.cryo_n), tostring(snap.cryo_sm), num(snap.cryo_gap, '%.1f'), tostring(snap.cryo_sig),
            cam, num(snap.cam_path, '%.2f'), still, num(snap.cam_fov, '%.3f'),
            tostring(snap.frozen), tostring(snap.players), tostring(snap.is_host))
    end

    -- 这一轮解冻属于哪种情况（只用于日志与选窗口）
    local function scene_where(sc)
        if sc.client then return 'client (someone else ship)' end
        if sc.alone then return 'own ship' end
        return 'unknown'
    end

    -- 姿态层整张表：诊断与「有没有动」都看它（前 18 层，跳过 pcall 的 true）
    local function state_sig(state)
        if type(state) ~= 'table' then return nil end
        local out = {}
        for i = 2, math.min(state.n or 0, 18) do out[#out + 1] = tostring(state[i]) end
        if #out == 0 then return nil end
        return table.concat(out, ',')
    end

    function self.poll(snap)
        if not self.settings.get('enabled') then self.reset(); return nil end
        local rate = self.settings.get('cryo_multiplier') or 1
        if rate <= 1 then self.reset(); return nil end
        local instant = self.settings.get('skip_cryo') == true
        local fov = snap.cam_fov
        if fov and fov > self.fov_max then self.fov_max = fov end

        -- 「我」是谁：只看相机前那个化身自己的姿态。0/6 = 舱里那个人就是我；3 = 我站在外面。
        -- 旧版在这里留了一条捷径（「场上唯一一个在 0/6 的化身就算我」，配 15 m 距离宽容），
        -- 三次误判全是它：玩家站在机库里、队友的舱在 12.7～40 m 外，被当成玩家自己在解冻。
        -- 你站在舱门口时那台舱离你只有一两米，距离救不回来——只有「镜头前那个人是谁」分得清。
        local mine = snap.ours_posture
        if mine == nil and (snap.avatars or 0) <= 1 then
            if (snap.pod_loop or 0) > 0 then mine = POD_LOOP
            elseif (snap.pod_out or 0) > 0 then mine = POD_OUT end
        end

        if not self.scene then
            if mine ~= POD_LOOP and mine ~= POD_OUT then return nil end
            -- 第二道保险：舱必须就在我们身上（同一个位置）。自己的解冻实测最多差 3.4 m，
            -- 三次误判是 12.3 / 14.1 / 26.3 m。读不到距离（加载中的哨兵值）就不判、先放着，
            -- 由下面「反悔」那条在距离读清之后再收工。
            local off = pod_offset(snap)
            if off and off > POD_ON_ME then
                if snap.now >= (self.next_skip_note or 0) then
                    self.next_skip_note = snap.now + 2
                    self.log.fmt('CRYO skip (off %.1f m: pod %s m, me %s m — not our pod)',
                                 off, metres(snap.cryo_gap), metres(snap.ours_gap))
                end
                return nil
            end
            self.scene = { start = snap.now, last = snap.now, walk_at = nil, tail = 0, client = false, alone = false,
                           probes = 0, next_probe = 0, off = 0 }
            self.log.fmt('CRYO starts (%s, fov %s; me %s m, pod %s m, off %s m)',
                         mine == POD_OUT and 'walk-out clip' or 'pod loop', fov_text(fov),
                         metres(snap.ours_gap), metres(snap.cryo_gap),
                         off and string.format('%.1f', off) or '?')
        end

        local sc = self.scene
        if self.log.verbose and sc.probes < PROBE_MOST and snap.now >= (sc.next_probe or 0) then
            sc.next_probe = snap.now + PROBE_SECONDS
            sc.probes = sc.probes + 1
            self.log.write(probe_text(sc, snap))
        end
        -- 会话身份是粘性的。注意加载期间这些读数经常还不可用：实测在三人房里，
        -- 出舱那一刻 avatars / players 都可能还报 1，所以「不确定」必须单独一档，不能当成自己的船。
        if snap.is_host == false then sc.client = true end
        if snap.is_host == true and (snap.avatars or 0) <= 1 and (snap.players or 0) <= 1 then
            sc.alone = true
        end
        -- 「宽」必须是真的从窄回来的：否则本场最宽视角本身就是舱区那个窄值时，
        -- 一进来就被判成「镜头已经变宽」，加速立刻收工（实机里加入房间那次就是这样误收的）。
        if fov and self.fov_max > 0 and fov < self.fov_max * NARROW_RATIO then sc.saw_narrow = true end
        -- 游戏秒记账：窗口和上限都按它算（jump 模式每帧推进约 1 秒）
        local dt = snap.now - sc.last
        if dt < 0 then dt = 0 end
        sc.last = snap.now
        local step = dt * rate   -- 尾巴一律按倍速记账：出舱镜头不用 jump（理由见下）

        if mine == POD_LOOP or mine == POD_OUT then
            sc.tail = 0
            sc.saw_frozen = false
            -- 反悔：开场景时距离还没读清、之后才读清楚，发现舱其实不在我们身上 → 认错人了，收工。
            -- 只在「我们还在舱里」这段查；出舱以后人一走开，距离本来就会变大。
            local off = pod_offset(snap)
            if off and off > POD_ON_ME then sc.off = (sc.off or 0) + step else sc.off = 0 end
            if (sc.off or 0) >= POD_OFF_SECONDS then
                self.log.fmt('CRYO over (not our pod: off %s m, pod %s m, me %s m, %.1f s real)',
                             metres(off), metres(snap.cryo_gap), metres(snap.ours_gap), snap.now - sc.start)
                self.reset(); return nil
            end
            if mine == POD_OUT and not sc.walk_at then
                sc.walk_at = snap.now
                self.log.fmt('CRYO walk-out after %.1f s', snap.now - sc.start)
            end
        elseif mine == nil and sc.tail == 0 then
            -- 认不出我们自己、还没进尾巴：不猜，按旧行为收工（免得在正常操作里久留）。
            -- 已经在尾巴里就让它走完——那是过场里化身一时找不到的正常情况。
            self.log.fmt('CRYO over (lost our avatar, %.1f s)', snap.now - sc.start)
            self.reset(); return nil
        else
            local frozen = snap.frozen
            local sig = state_sig(snap.ours_state)
            if sc.tail == 0 then
                -- 尾巴起点记下我们自己站在哪：之后只要我们自己挪了位置，就说明玩家能操作了。
                -- 实测加入房间那次：尾巴第 3.8 游戏秒时位置从 11.5,-21.5,18.9 变成 8.5,…，
                -- 而姿态层从舱内出来那一刻早就已经是 3 了——位置变化才是最贴近「交还控制」的信号。
                if snap.ours_pos then
                    sc.pos0 = { snap.ours_pos[1], snap.ours_pos[2], snap.ours_pos[3] }
                end
                self.log.fmt('CRYO pose away (posture %s, fov %s of %s, frozen %s, %s, ' ..
                             'avatars=%d players=%s) — holding',
                             tostring(mine), fov_text(fov), fov_text(self.fov_max), tostring(frozen),
                             scene_where(sc),
                             snap.avatars or 0, tostring(snap.players))
            end
            sc.tail = sc.tail + step
            -- 详细日志：整张姿态表按拍打出来。**只用于诊断，不做判据**：
            -- 实测它在动画中途会来回翻（1,43,73,… ↔ 0,43,72,…），拿它收工会把过场砍掉一半。
            if self.log.verbose and sc.tail >= (sc.next_state or 0) then
                sc.next_state = sc.tail + STATE_EVERY
                self.log.fmt('CRYO state %s (tail %.1f)', sig or 'nil', sc.tail)
            end
            -- 我们自己的化身动了 = 玩家拿到控制（和动画长短、jump 与否都无关）
            local moving = false
            if sc.pos0 and snap.ours_pos and sc.tail >= MOVE_GRACE then
                local dx = snap.ours_pos[1] - sc.pos0[1]
                local dy = snap.ours_pos[2] - sc.pos0[2]
                local dz = snap.ours_pos[3] - sc.pos0[3]
                moving = (dx * dx + dy * dy + dz * dz) >= MOVE_METERS * MOVE_METERS
            end
            if moving then sc.walk = (sc.walk or 0) + step else sc.walk = 0 end
            local wide = sc.saw_narrow and fov and self.fov_max > 0
                         and fov > self.fov_max * WIDE_RATIO
            local cap = sc.client and TAIL_JOIN or (sc.alone and TAIL_SOLO or TAIL_UNKNOWN)
            local done, why
            if frozen == true then
                sc.saw_frozen = true
                if sc.tail >= TAIL_MAX then done, why = true, 'frozen cap' end
            elseif sc.saw_frozen then
                sc.clear = (sc.clear or 0) + step
                if sc.clear >= SETTLE then done, why = true, 'input back' end
            elseif sc.walk >= MOVE_SETTLE then
                done, why = true, 'we started moving'
            elseif wide then
                done, why = true, 'camera wide again'
            elseif sc.tail >= cap then
                done, why = true, sc.client and 'join window' or (sc.alone and 'solo window' or 'unknown window')
            end
            if done then
                self.log.fmt('CRYO over (%s, %.1f s real, %.1f s game tail, %s, posture %s, fov %s of %s)',
                             why, snap.now - sc.start, sc.tail,
                             scene_where(sc), tostring(mine),
                             fov_text(fov), fov_text(self.fov_max))
                self.reset(); return nil
            end
        end

        if snap.now - sc.start > CAP then
            self.log.fmt('CRYO stop (cap %ds)', CAP)
            self.reset(); return nil
        end
        local reason = sc.walk_at and 'cryo-walk-out' or 'cryo-pod'
        -- 出舱镜头用倍速播，**不用 jump**：实测 24 次 jump 之后姿态表一动不动，
        -- 说明 jump 推不动这段过场镜头。按帧记账（1 帧 = 1 游戏秒）是假的，
        -- 会把「已经跳过 24 游戏秒」当成事实、窗口被虚假消耗，结果动画还在播而加速已经收了。
        -- 倍速模式下 dt * 倍率 才是真的动画时间，窗口才有意义。
        if instant and sc.tail == 0 then
            return { mode = 'instant', jump = 1, budget = 24, key = sc.start, reason = reason }
        end
        return { mode = 'fast', speed = rate, reason = reason }
    end

    return self
end

return M
