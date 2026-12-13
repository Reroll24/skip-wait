# MDL3 平台事实（设置页 / 绘图 / 按键）

> 来源：MDL3 预览包 `For Modder/` 下的官方文档、实机日志、其他 mod 的公开源码。未标来源的条目按推断对待。

## 注册

本节 API 形态核对自 `CowboyBingus/ModOptionsMenu` 的 legacy 分支源码与实机日志（MDL3 用的是同一套 API，`ModOptionsMenu.version == 3`）。

```lua
ModOptionsMenu.register_option(id, {
    type = 'toggle' | 'choice' | 'slider',
    label = '行文字', mod = '分节名', mod_id = 'author.mod',
    default = ..., choices = {...}, min = ..., max = ..., step = ..., gap = true,
    description = '选中时右侧显示',
})
```

- `id` 稳定、唯一，用来存值；重复注册同 id 且描述不同会被拒（`option already registered differently`）。
- **分节**：所有带同一 `mod_id` 的项归到一节；不传 `mod_id` 时按注册脚本的 chunk 路径分组。MDL3 认的是 `mods/<author>/<mod>/<file>` 形式——所以 `mod.lua` 里 `loadstring(src, '@mods/Reroll24/skip_wait/' .. leaf)`，addon 入口用 `-- HD2-Addon: mods/Reroll24/skip_wait` + `require('mods/Reroll24/skip_wait/<file>')`。
- 入口名 = **第一节**注册时的名字；`mod_id` 保住归组，显示名可随语言变化。

## 文案函数（api version ≥ 2）

`label`、`mod`、`description`、每个 `choice` 都可以是**函数**，返回当前语言的文字。MOM 在注册时调用一次，之后刷新时再调用。

实测（MDL3 dev.33）：切换语言后**当场生效**，不需要关菜单——MDL3 的实现会重画行并重新调用函数。

注意：文案函数里不要读自己缓存的设置值。

```lua
-- 错：0.5 s 同步一次，菜单重画时拿到的还是旧语言
return text(self.values.language, key)

-- 对：每次都直接问菜单
local ok, v = pcall(menu.get, 'skipwait.language')
```

`core/settings.lua` 的 `code()` 就是这么做的。

## 版本与回退

- `menu.api == 1` 是固定字段；`menu.version` 是能力版本（2 起支持函数文案，3 起支持 `mod_id` 与分页）。
- 老版本（没有 `version`）时：文案用注册时的字符串，并且**不注册「语言」项**——否则会是一个点击后无响应的无效选项。

## 取值与写值

```lua
ModOptionsMenu.get(id)        -- 当前值：toggle=bool，choice=1 起下标，slider=number
ModOptionsMenu.set(id, value) -- 代码写值；不触发 on_change
ModOptionsMenu.on_change(id, fn)
```

- choice 的 `get` 返回 **1 起下标**，不是字符串。
- `set` 只影响之后读取，不会重画自己那一行（本 mod 只读取设置、不写回，因此不受影响）。

## 语言项设计（本项目）

- `language` 是 choice，`choices = {'zh','en'}`，`default = 1`。
- 排在第一组第一项：MOM 注册后续项时会调用文案函数，先注册它才能让后面的项读到正确语言。
- 文案表在 `core/locales.lua`，key 形如 `opt.<setting_key>.label` / `.desc`。

## 其他

- 设置持久化由 MOM 负责（`%LOCALAPPDATA%\MDL\Helldivers2\MDL.cfg` 的 `settings` 表）。
- 日志里 `mod options: registered <id> (type) for <section> [<chunk>]` 是 MDL3 打的，可用来确认分节与 chunk 路径。

## MDL3.gui（屏幕绘制）

来源：官方《MDL3 绘图接口 MDL3.gui》（api 1）、实机日志，以及「像素蓝粉 HUD」v1.2.5 的 Lua 源码
（一个充分使用 MDL3.gui 的参考实现）。

- 取得：`MDL3.gui`，回退 `MDL.gui`；`gui.api >= 1` 才可用，更早的 MDL3 没有这个接口。`gui` 为 nil 时必须静默降级。
- 坐标：默认 `units = 'reference'`，以 1080 高为基准、左上角原点、y 向下，4K 自动放大。布局用 `canvas:screen()`
  返回的 `{w, h, scale, pixel_w, pixel_h}`——`w`/`h` 已经是本画布单位下的屏幕尺寸，宽屏时 `w > 1920`；不要写死 1920×1080。
- **文字依赖 MDL3 的原生界面服务**：服务没起来时形状和图片照常显示、文字不显示，`canvas:status().font == false`。
  所以「整块标识没出现」和「标识在但没字」是两类问题，先看这个字段。
- 画布生命周期由 MDL3 托管：换场景自动重建，mod 被关闭或重载时自动清除；官方示例在 `on_enable` 里建画布。
  每个 mod 最多 16 个画布、每个画布最多 4000 个图元。
- 性能：只改位置、尺寸、颜色是原地更新；**文字内容或位置变了会整块重建画布，并连带重建层级更高的画布**。
  频繁变化的文字应放进单独的高层画布，且无需每帧修改（每秒一次足够）。
- 参数错误只抛 Lua 错误进 MDL 日志，不会崩游戏——但绘制错误的表现就是画不出来，没有别的报错。
- **方法的返回值要当信号看**：`begin()` / `finish()` / `show(bool)` / `clear()` / `destroy()` 都可能返回 `false`
  表示这次被拒（参考实现按 `== false` 判失败并重建画布）。只看有没有抛错是不够的。
- **`measure`、`status`、`screen` 都是方法**，必须 `canvas:measure(text, size)` 这样调；用 `.` 传错 self
  不会报错，只会静默返回 `nil` —— 诊断日志会因此变成一片 `items=nil font=nil`，掩盖真正的问题。
- **画布不要在自己的 chunk 加载期（构造期）建**：实机上那样建出来的画布，`rect`/`text`/`finish`/`show` 全部返回成功
  （首帧日志有记录），但屏幕上什么都没有；同一时段 `WATCH` 的 `MDL3.gui` 图元计数在增加，与「提交进了 MDL3、
  画布本身却没进合成」一致。现在的做法是帧内懒建 + 建完先用 `screen()` 校验 + `screen()` 失效时丢弃重建
  （与参考实现的 `make_canvases` / `retry_broken_canvas` 同思路）。
- **`WATCH` 心跳行里的 `gui: <owner>=N MDL3.gui=M`** 是各 owner 每帧的图元计数，可用来验证自己的画布到底有没有
  提交成功：`MDL3.gui` 那一段增加说明提交到了 MDL3，剩下的才是「提交成功但看不见」。
- 不想依赖原生字体时，可以用 5×7 点阵、纯 `rect()` 直接绘制文字（参考实例：`CFG.px_font` / `CFG.px_text`，
  加载期把每行连续亮格合并成矩形，数字每字 4~9 个图元）。字体服务不可用时这类文字照常显示。

## ModBindingsMenu（按键绑定）

来源：BFV Hit and Kill Feedback 的 Lua 源码（逐行对照）+ 本项目 `core/keys.lua`。没有官方文档。

- 取得：`_G.ModBindingsMenu`；取不到再试 `MDL3` / `MDL` 上的 `mod_bindings_menu`、`mod_bindings`、`bindings_menu`、
  `bindings`、`binding`、`keybinds`。可用性判据是 `api >= 1` 且 `register_binding`、`is_down` 都是函数。
- `register_binding(id, label, default, { category = <本 mod 的 mod_id> })`：成功返回 `true`，失败返回 `false, reason`；
  **宿主未就绪时也会拒绝**（实机上表现为日志里没有 `bindings: registered <id> …` 行），必须重试而不是一次性放弃。
  传 `category` 才能让绑定行落进对应设置分组。
- `api.version >= 3` 时 `label` 可以是函数，每次打开菜单按当前语言重新取。
- `api.revision` 是宿主侧的版本号：变化说明绑定表被重建（重载、换配置），要重新注册一遍。
- `is_down(id)` 返回 boolean，或 number（`> 0.5` 算按下）。**这个接口只有电平、没有按下事件**：
  `hubprobe` 的 env scan 拿到的全部方法就是 `is_down`、`poll`、`ready`、`register_binding`，没有 `pressed`。
  所以边沿需自行实现，而且不能只写 `down and not was`——采样抖动和连点都会被当成第二次「按下」。现在的做法是
  按下需重新置位（距上次接受 ≥ 0.25 s）+ 松开需连续 0.10 s 都没读到按下才算真正松开（`core/keys.lua`）。
- **注册接口没有默认键参数**：默认键要写 `MDL.bindings.set(id, { device = 'keyboard', button = … })` 配 `set_mode`，
  且只在 `describe(id)` 为空时写——绝不覆盖玩家自己绑的键。MDL 在有人往它的存储里写过按键之前，一直把这个 id
  报成「未绑定」。
- `MDL.bindings` 的读写面：`set(id, {device, button})`、`describe(id)`（返回当前 button 或 nil）、
  `set_mode(id, 'tap'|'hold')`、`mode_of(id)`；`set_mode` 只在绑定注册成功之后才生效。
- 落盘格式：`MDL.cfg` 的 `bindings[id] = { device = 'keyboard', button = 'space', mode = 'tap' }`。
- 日志后缀能确认绑定真的生效：注册成功是 `bindings: registered <id> for <category>`，之后按键被改/写入是
  `bindings: <id> bound to keyboard <button>`——排查「按下无响应」时先看这一行里实际是哪个键。
- 读回当前绑定可以用 `menu.binding_info(id)` / `menu.binding(id)`；给不出时按 `MDL.cfg` 里自己那条兜底。
- 拿不到时把按键视为「从未按下」，该功能降级为不可用，不得影响加速本体。
