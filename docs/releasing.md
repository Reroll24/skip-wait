# 发版流程

## 版本规则

- 每次对外发版 **patch +1**，`-beta.1` 重置：`0.12.0-beta.1` → `0.12.1-beta.1` → `0.12.2-beta.1`。
- 版本号三处：`mod.lua`、`addon/entry.lua`、`README.md` 状态行；`CHANGELOG.md` 加新条目。
- 修 bug 和加功能都按 patch 走；`-beta.1` 只在同一 patch 内二次发版才递增（目前没用过）。

## 分支模型

- `dev`：逐笔开发历史，随便 commit，但**不推**（历史里可能有内部笔记）。
- `main`：发布快照。**只增不改**（0.12.2 起不 amend、不 force-push）。

每次发布：

```bash
git checkout main
git checkout dev -- .            # 或 git merge --squash --allow-unrelated-histories dev
git add -A && git commit -m "release: x.y.z-beta.1"
git tag -a vX.Y.Z-beta.1 -m "Skip Wait X.Y.Z-beta.1 (日期)"
git push origin main
git push origin refs/tags/vX.Y.Z-beta.1
```

> 早期版本曾用 amend + force-push 覆写发布提交；从 0.12.2 起改成只增。旧 tag 不要动。

## GitHub Release

```bash
gh release create vX.Y.Z-beta.1 --prerelease \
  --title "vX.Y.Z-beta.1 — <一句话主题>" \
  --notes-file docs/release-notes/vX.Y.Z-beta.1.md \
  dist/skip_wait-addon-X.Y.Z-beta.1.zip dist/skip_wait-X.Y.Z-beta.1.zip
```

- 一律 **Pre-release**（还在 beta）。
- 正文写短：本版改动、目前支持、安装、反馈、English 短段。不要写成长篇手册。
- 附件两个包都要传；先 `pack_addon.py` + `pack_local.py`，再发。
- `gh` 和 `git push` 在沙箱里需要 `danger-full-access`，否则报管道创建失败。

## Release 正文模板

```markdown
# vX.Y.Z-beta.1

早期预览版，可能有 bug，欢迎反馈。

## 本版改动
- 尝试修复：<一句话>
- <最多两条补充>

## 目前支持
- <场景一行带默认值>
- 每段独立倍速，可跳过的段另有「跳过」开关

## 安装
- 管理器：导入 addon zip，启用并 Deploy
- 本地：解压后放进 %LOCALAPPDATA%\MDL\Helldivers2\Mods\
- 二选一，不要同时装；需要 MDL3 3.0.0-dev.33 或更新

## 反馈
- Issue：https://github.com/Reroll24/skip-wait/issues
- 附 SkipWait.log 或 MDL.log 里 [skipwait] 开头的行

## English
<5 行以内>
```

## 发布渠道

| 渠道 | 注意 |
|---|---|
| GitHub Release | 主发布点，两个 zip + tag |
| Nexus | 描述不能出现 ayakamods 链接；权限页按 MIT 之外再加一层「需署名」 |
| AyakaMods（A 网） | XenForo BBCode：列表用 `[*]` + `[/list]`，**不要**写 `[/*]`，否则会显示成文字 |
| B 站 | 演示视频（BV1vg4B6NEWz） |

三个渠道的文案留在本地 `docs/nexus-page.md` / `docs/ayaka-page.md`，被 gitignore，**不要提交、不要打进包**。

## 发版前检查

1. `python tools/run_lua51.py` 全绿（当前 103 条）
2. `mod.lua` / `entry.lua` / README 版本一致
3. CHANGELOG 有本次条目
4. 两个 zip 重建，`gh release view` 确认附件大小
5. README 与 release notes 里没有未验证的「已修复」措辞（不确定就写「尝试修复」）
