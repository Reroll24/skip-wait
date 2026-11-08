# 检测器与仲裁

## 运行模型

```
snapshot.update()   -- 唯一读引擎：世界、单位、姿态、相机 FOV，按 0.2 s 节流
      ↓ snap
arbiter.step()      -- 依次 poll 所有 detector，取 priority 最高的请求
      ↓ request
clock               -- 唯一写时间步：external_multiplier 或 jump
```

- `poll(snap)` 必须**纯**：不写引擎、不读全局可变状态，只返回请求或 nil。
- 请求格式：`{ mode = 'fast', speed = n, reason = '...' }` 或 `{ mode = 'instant', jump = 1, budget = n, key = ..., reason = '...' }`。
- 同一请求内容不重复下发；没有请求时 `clock.restore('scene over')` 回 1x。
- 新增场景 = 新增一个 detector 文件 + `mod.lua`/`addon/entry.lua` 各加一行 `need(...)` + `tests/run.lua` 加场景。

## 优先级

| detector | priority | 说明 |
|---|---|---|
| login | 80 | 登录外景 + 走舰桥 |
| ftl / lobby | 70 | FTL 跃迁、队伍外景 |
| hellpod_drop | 68 | 空投发射（舰桥推进） |
| hellpod_exit | 67 | 投放地图按 ESC 后的出舱 |
| hellpod | 66 | 进空降舱 |
| cryo | 65 | 冷冻舱 |
| elevator | 60 | 回船电梯 |
| debrief | 50 | 任务结算 |
| pelican | 45 | 鹈鹕起飞（单人） |

## 各检测器

### login（登录进船）
- 起始：主世界是带炮的小世界且 `not snap.ship_seen`。
- 第一段到 `snap.units > 1000`（船加载）为止。
- 第二段靠相机：相对本场最宽 FOV，先窄（<55%）再宽（>85%）；另接受「姿态 36 + 镜头已宽」。
- 上限：**游戏秒**——整段 12 s、走桥段 4 s；jump 模式走桥最多 40 帧。
- 失败模式：用绝对 FOV 阈值 → 玩家 FOV 调小后永不收工 → 加速溢出；用真实秒做上限 → 溢出 40+ 秒。

### cryo / hellpod / pelican
- 靠姿态层与单位数进入，`CAP = 30` 游戏秒兜底（这三段不会超过）。
- 跳过开关走 `instant`，额度按场景 key 记账（`clock.budgets`）。

### hellpod_drop（空投发射）
- 前置：姿态 17 + 投放地图。
- 起：相机离开投放地图；止：出现 `launch` kind 的世界、姿态离开 17 持续 0.3 s、或 `RUN = 8` 游戏秒。
- 只加速舰桥内推进，船外发射与坠落不碰。

### hellpod_exit（取消空投后出舱）
- 起：姿态 16 / 15 / 36 且离开舱内；`AWAY_SECONDS = 0.25` 防止抖动。
- 止：回到投放地图、真投放、离开飞船、或回到 36 + 正常镜头（SETTLE = 3 游戏秒）。

### debrief（任务结算）
- 判据移植自 QuickDebrief 的 Gate：船上 arm（markers==3 + avatar≥1，持续 2 s）→ mission → boarding(89) → seated(90) → 等新世界 → 空场景确认 → 2x 快放（可配 4x）。
- 上限 `debrief_cap`（默认 20 真实秒）。
- 已知：船上会长期停在 `armed`，这是设计（等结算），本身不产生加速。

### elevator（回船电梯）
- 只在任务返回后观察，几何探针判断电梯上升；`OBSERVE_LIMIT` / `WINDOW_LIMIT` 90 s，`BOOST_CAP` 8。

### ftl / lobby
- 识别「已加载船之上的小外景」与 FTL 世界（584），避免把发射外景误判成大厅切换。

## 调试

日志里每条都有前缀与原因，先看这几类：

```
LOGIN outside / walk / stop (...)
DEBRIEF armed / <stage>:<why>
RATE x8 (reason)  /  RATE x1 (scene over)
CMD x8 <reason>
```

排查顺序：`RATE` 是否回 1x → 哪个 `reason` 在持有 → 对应 detector 的退出条件。
