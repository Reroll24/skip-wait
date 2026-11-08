# 沙箱与本地环境

## 写不进去的地方

`%LOCALAPPDATA%\MDL\Helldivers2\Mods\` 在工作区之外：

- `ops_bash` 的 `cp` / `cat >` / `touch` 一律 `Permission denied`（即使申请 `danger-full-access`）。
- PowerShell 的 `Copy-Item` 同样被拒。
- 只有 DSH 的 `write` 工具能**新建**文件；覆盖已有脚本也会被拒。
- 结论：**部署让用户自己做**，给一条命令即可：

```powershell
robocopy "E:\Tools\HD2\HD2_MOD_QUICK_LOAD\LuaModDev\mods\skip_wait" "$env:LOCALAPPDATA\MDL\Helldivers2\Mods\skip_wait" /E /XD tests tools docs addon .git /XF HANDOFF.md .gitignore *.zip
```

或者让用户解压 `dist/skip_wait-<ver>.zip` 覆盖。

- 删文件同样被拒（例如测试残留的 `.write_test.lua` 需要用户手动删）。

## 需要提权的操作

| 操作 | 现象 | 解法 |
|---|---|---|
| `git push` | `cannot create standard input pipe for remote-https` | `sandbox_permissions: danger-full-access` |
| `gh release create/view` | `failed to run git: pipe: Access is denied` | 同上 |
| `git ls-remote` | 同上 | 同上 |

提权请求被拒时不要换个工具绕，直接告诉用户需要执行什么命令。

## 离线测试

```bash
python tools/run_lua51.py
```

- 需要 `lupa`（Lua 5.1）：解包到 `tools/pyenv/`（已 gitignore），或 `PYTHONPATH` 指过去。
- 本机没有 `lupa` 时用 wheel 离线装：下载 `lupa-2.8-cp312-cp312-win_amd64.whl`，用 python `zipfile` 解到 `tools/pyenv/`（pip 在此环境会卡住）。
- 测试是纯 Lua（`tests/run.lua`），没有 lupa 也可以换任何 Lua 5.1 解释器跑。

## 出图

- 本机 Python 没有 Pillow，`load_workspace_dependencies` 也可能报 EPERM。
- 可行方案：**PowerShell + System.Drawing（GDI+）**，脚本在 `LuaModDev/dist/banner/`：
  - `make_banner.ps1` → `assets/banner-1920x1080.png`
  - `make_icon.ps1` → `assets/icon-512.png`（透明）+ `icon-512-solid.png`
- 注意 `ColorTranslator` 没有 `FromArgb`，要用 `[System.Drawing.Color]::FromArgb(...)`；透明位图要显式 `Format32bppArgb`。

## Git 身份

- 仓库本地配置：`Reroll24 <41948123+Reroll24@users.noreply.github.com>`。
- GitHub 只按 commit 里的 **email** 关联账号；换邮箱要 amend / filter-repo，`user.name` 不影响关联。
- noreply 地址从 GitHub → Settings → Emails 取，别猜。

## 日志位置

| 装法 | 文件 |
|---|---|
| 管理器（addon） | `%LOCALAPPDATA%\MDL\Helldivers2\Logs\SkipWait.log` |
| 本地 mod | `%LOCALAPPDATA%\MDL\Helldivers2\Logs\MDL.log`，搜 `[skipwait]` |

启动时会打一行 `Skip Wait vX.Y.Z started; modules: ...`，用来自检部署版本。
