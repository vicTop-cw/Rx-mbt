# 2026-12-31 单 main 收口清理与全项目复核执行汇报

- 状态：完成
- 执行者：openseek
- 完成时间：2026-12-31（本地时间）

## 结果摘要

清理了仓外两份旧的 rx-mbt 副本（`rx-mbt-sandbox`、`rx-mbt-t0r76-verify`），确认仓库本身始终只有单 `main` 分支、无 git worktree；在当前工作树（含 deveco 已完成任务 T0r4 的 BUG-66 修复）上重新跑通全量验证链并同步文档基线。

## 清理与分支/worktree 证据

- 仓内：`git show-ref` 仅 `refs/heads/main`（`8a90d01`），无其他本地分支；`git worktree list --porcelain` 仅 `E:/IDEProjects/AI/rx-mbt`；`.git/worktrees` 不存在；`git stash list` 为空。
- 仓外：全盘扫描 `E:/IDEProjects/AI` 未发现指向 rx-mbt 的 `.git/worktrees` 指针或其它 rx-mbt worktree。发现两份 0.4.6 旧版本副本：
  - `E:/IDEProjects/AI/rx-mbt-sandbox/`（380 文件；与当前差异 97 个，独有 53 个均为旧 probe 日志/临时脚本：`probe*_test.mbt`、`jstest_*.log`、`gen_probe*.py` 等）
  - `E:/IDEProjects/AI/rx-mbt-t0r76-verify/`（329 文件；与当前差异 93 个，独有 6 个为旧 run-log 与 `_probe_async.mbtx`）
  - 两份均无 `.git`（非 git worktree）、版本 0.4.6 明显早于当前 0.5.1，无新于主干的源码改动可合入；按 owner 指令已递归删除，现仅保留 `E:/IDEProjects/AI/rx-mbt`。
- 工作区当前包含 deveco 任务 T0r4 已完成但未提交的修复：`rx/ops_itor_haskell.mbt`（BUG-66：zip/zip3/zip4~zip7/zip_with 家族改为顺序 match 短路，不再提前消费其它迭代器）、`test-suit/itor/itor_haskell_test.mbt`（+2 回归锁）、`memory/bugs.md`（BUG-66 入账）。本轮复核通过后一并提交到单 main。

## 全量复核读数（moon 0.1.20261207 / moonc v1.0.0-rc2，Windows + MSVC）

- `moon fmt --check` → exit 0
- `moon check` → 0 errors（236 warnings 存量）
- `moon check --target wasm-gc` → 0 errors（237 warnings）
- `moon build --target js` → exit 0
- `moon test --target js` → Total 971, passed 964, failed 0, skipped 7
- `moon test --target native`（PATH 前置 `sqlite/vendor`）→ Total 749, passed 742, failed 0, skipped 7
- `moon test --target wasm` → Total 697, passed 690, failed 0, skipped 7
- `moon info` → exit 0（0 errors）；`moon fmt --check` 收口 → exit 0
- `moon run cmd/main` → exit 0

## 文档同步

- `README.md` / `README.mbt.md`：测试基线 native 747 / js 969 / wasm 695 → 749 / 971 / 697，复核日期 2026-12-31。
- `docs/DOC.md`：头部 2026-12-31 复核读数 697 / 971 / 749。
- `AGENTS.md`：验证链基线日期 2026-12-31，用例数 971 / 749 / 697。
- `docs/competition/项目申报书.md`：测试数与复核日期同步，记录 BUG-66 zip 短路修复。

## 资源消耗

- 执行者：openseek；使用 fist-mbt CLI 查询任务/worktree 状态，moon 验证链全量复跑；未统计 token/cost。

## 任务分配记录

- 仓内分支/worktree：无需合并（仅单 main）。
- fist-mbt `wt_status`（project_dir=rx-mbt）确认仅单 worktree；`get T0r4` 确认 deveco 任务已完成且改动即当前工作区 3 文件。
- 其它已认领任务（`T0r2` 等）未触碰。

## 遗留风险

- 未执行 `git push`（未获授权），远端 `main` 仍在 `25c6f65`；本地 main 已将本轮及 T0r4 改动提交。
- `docs/competition/` 被 `.gitignore` 忽略，申报书更新仅本地可见。
- `fist-mbt/reports/TEST_REPORT.md/json` 仍为 2026-11-26 历史快照，未改写历史。

## 后续建议

- owner 验收前按需推送本地 main。
- 验收前可再跑一次 `bash scripts/test_all.sh` 做最终门禁。

## 超额内容

- 同步了 T0r4 的 BUG-66 修复与两条回归锁，保持单 main 干净完整。

## 来源

- `AGENTS.md` 验证链
- fist-mbt `wt_status` / `get T0r4`（namespace=rx-mbt）
- `docs/competition/项目申报书.md`
