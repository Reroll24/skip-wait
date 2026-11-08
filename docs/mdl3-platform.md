# MDL3 平台事实（ModOptionsMenu）

来源：`CowboyBingus/ModOptionsMenu` legacy 分支源码 + 实机日志。MDL3 用的是同一套 API（`ModOptionsMenu.version == 3`）。

## 注册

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
- 入口名 = **第一节**注册时的名字；`mod_id` 保住归组，显示名可随语言变。

## 文案函数（api version ≥ 2）

`label`、`mod`、`description`、每个 `choice` 都可以是**函数**，返回当前语言的文字。MOM 在注册时调用一次，之后刷新时再调。

实测（MDL3 dev.33）：切换语言后**当场生效**，不需要关菜单——MDL3 的实现会重画行并重新调用函数。

关键坑：文案函数里不要读自己缓存的设置值。

```lua
-- 错：0.5 s 同步一次，菜单重画时拿到的还是旧语言
return text(self.values.language, key)

-- 对：每次都直接问菜单
local ok, v = pcall(menu.get, 'skipwait.language')
```

`core/settings.lua` 的 `code()` 就是这么做的。

## 版本与回退

- `menu.api == 1` 是固定字段；`menu.version` 是能力版本（2 起支持函数文案，3 起支持 `mod_id` 与分页）。
- 老版本（没有 `version`）时：文案用注册时的字符串，并且**不注册「语言」项**——否则会是个点了没反应的死选项。

## 取值与写值

```lua
ModOptionsMenu.get(id)        -- 当前值：toggle=bool，choice=1 起下标，slider=number
ModOptionsMenu.set(id, value) -- 代码写值；不触发 on_change
ModOptionsMenu.on_change(id, fn)
```

- choice 的 `get` 返回 **1 起下标**，不是字符串。
- `set` 只影响之后读取，不会重画自己那一行（与我们无关，我们只读）。

## 语言项设计（本项目）

- `language` 是 choice，`choices = {'zh','en'}`，`default = 1`。
- 排在第一组第一项：MOM 注册后续项时会调用文案函数，先注册它才能让后面的项读到正确语言。
- 文案表在 `core/locales.lua`，key 形如 `opt.<setting_key>.label` / `.desc`。

## 其他

- 设置持久化由 MOM 负责（`%LOCALAPPDATA%\MDL\Helldivers2\MDL.cfg` 的 `settings` 表）。
- 日志里 `mod options: registered <id> (type) for <section> [<chunk>]` 是 MDL3 打的，可用来确认分节与 chunk 路径。
