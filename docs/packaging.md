# 打包与包格式

两套发布包，装法不同、不能同时装。

| 包 | 脚本 | 用途 |
|---|---|---|
| `dist/skip_wait-addon-<ver>.zip` | `tools/pack_addon.py` | Arsenal / HD2MM / Quick Deploy 导入，MDL3 运行时加载 |
| `dist/skip_wait-<ver>.zip` | `tools/pack_local.py` | 解压出 `skip_wait/` 文件夹，放进 MDL3 的 Mods |

两者都由 `mod.lua` 的 `local VERSION` 取版本号，改版本只改这一处（`addon/entry.lua` 里那份是给 addon 用的副本，也要同步）。

## HD2 patch 归档（`.patch_N`）

由 `tools/hd2_archive.py` 读写（MIT，来自 MrChengl11/hd2-lua-mod-skill）。小端：

```
0    72 字节头   <III20sQQ24s   magic=0xF0000011, version=1, count, ...
72   32 字节/类型
104  80 字节/资源  <7Q6I: name_hash, type, offset, ..., len, ..., index
data 资源体，16 字节对齐：u32 len + u32 version(=2) + body
```

- 资源名不存明文，只存 **MurmurHash64A（seed 0）** 的 64 位哈希。
- 资源路径：`mods/<author>/<mod>` 为入口，模块为 `mods/<author>/<mod>/<core_xxx|detectors_xxx>`。
- addon 入口第一行必须是 `-- HD2-Addon: mods/<author>/<mod>`；模块不能自己声明。

## addon zip 结构

```
manifest.json                 {Version, Guid, Name, Author, Description}
Addon/9ba626afa44a3aa3.patch_0          patch 归档
Addon/9ba626afa44a3aa3.patch_0.stream   （空）
Addon/9ba626afa44a3aa3.patch_0.gpu_resources （空）
README.md LICENSE NOTICE CHANGELOG.md   （放包根，给人看）
```

- `Guid` 固定 `8f5a3c61-7d2e-4b9a-9c41-2f6d1e8a3b57`，升级被视为同一 mod。
- `Options` 字段不是部署必需，实测去掉后管理器仍能正常部署（本项目已不写）。
- 当前 18 个资源：1 个入口 + 7 个 core + 10 个 detector。

## 本地 mod zip 结构

```
skip_wait/
  mod.lua manifest.json README.md LICENSE NOTICE CHANGELOG.md
  core/*.lua detectors/*.lua
```

排除 `tests/`、`tools/`、`addon/`、`dist/`、`.git`、`HANDOFF.md`、`.gitignore`、以及 `docs/nexus*` / `docs/ayaka*`（发布页文案只留本地）。

## 注意

- `mod.lua` 用 `ctx.dir` 定位模块，所以本地 mod 必须是「整个文件夹」，不能只放一个 lua。
- addon 打包时模块名会被摊平成 `<core|detectors>_<文件名>`（见 `pack_addon.py` 的 `modules()`）。
- 打包前先跑测试；`dist/` 被 gitignore，发布物只挂在 GitHub Release 上。
