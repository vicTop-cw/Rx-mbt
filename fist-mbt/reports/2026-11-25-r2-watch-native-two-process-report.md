# rx-mbt R2 闭合 · watch_folder_native / watch_file_native 双进程物料验证报告

- **任务**：FIST-Mbt `autoplan` 池 `T0r76`（rx-mbt R2 闭合 · PLAN-mcp-watcher-native-gaps P0/P1）
- **执行身份**：agent
- **日期**：2026-11-25
- **对象仓**：`E:/IDEProjects/AI/rx-mbt`
- **结论**：**R2 两条 native 监听面的双进程物料验证均已实测通过**；ISS-3 已关闭；
  `@process` 接线**不成立**（见 §3 判定）；`moon.mod` 版本推进 **0.4.6 → 0.4.7**。

---

## 1. 结果摘要

| 验收项 | 口径 | 实测 |
|---|---|---|
| `watch_folder_native` 双进程验证 | 外部 server 起监听，第二进程造事件，对拍 | **rc=0，9 条事件全命中** |
| `watch_file_native` 双进程验证 | 同上（单文件版） | **rc=0，3 条事件全命中**（modify×2 + delete） |
| 锁有牙（变异对照） | 改坏语义后判据必须变红 | **已证红**（`delete`→`deleted` ⇒ 对拍缺失 `delete`，rc=1） |
| 后台化机制是否真缺 | 查 monitor 包 async 引入面 + 消费方任务组 | **不成立**，无需补 `@process`（§3） |
| 版本号 | `moon.mod` | **0.4.7** |

### 1.1 产出物路径

| 产出物 | 路径 |
|---|---|
| 本报告 | `rx-mbt/fist-mbt/reports/2026-11-25-r2-watch-native-two-process-report.md` |
| 单文件 server 源码 | `rx-mbt/cmd/watch_file_server/main.mbt` |
| 单文件 server 包声明 | `rx-mbt/cmd/watch_file_server/moon.pkg` |
| 单文件启动器 | `rx-mbt/tests/harness/start_file_server.bat` |
| 单文件对拍脚本 | `rx-mbt/tests/harness/run_file_harness.py` |
| 既有目录版 harness（复用） | `rx-mbt/tests/harness/{run_harness.py,start_server.bat}` |
| 原始证据（目录版） | `rx-mbt/tests/harness/run_folder/results.jsonl`（9 行） |
| 原始证据（单文件版） | `rx-mbt/tests/harness/run_file_clean/results.jsonl`（3 行） |
| ISS-3 关闭记录 | `rx-mbt/docs/ISSUES-mcp-watcher-gap-audit.md` |
| CHANGELOG 条目 | `rx-mbt/CHANGELOG.md` `[0.4.7]` |

---

## 2. 复现命令与读数

### 2.1 目录版（`watch_folder_native`）—— 既有 harness，复跑留证

```bash
cd E:/IDEProjects/AI/rx-mbt
EXE=_build/native/debug/build/cmd/watch_server/watch_server.exe
TMP=tests/harness/run_folder ; rm -rf $TMP ; mkdir -p $TMP/watch
cmd //c "tests\\harness\\start_server.bat \"$EXE\" $(cygpath -w $TMP)"
# 等 .ready 落盘后
python tests/harness/run_harness.py --server "$EXE" --skip-launch \
  --watch-dir "$TMP/watch" --keep
```

读数（`--keep` 保留的 `results.jsonl`）：

```
create  ...\watch\a.txt
modify  ...\watch\a.txt   (×3)
delete  ...\watch\a.txt
create  ...\watch\b.txt
delete  ...\watch\b.txt
create  ...\watch\sub
delete  ...\watch\sub
```

⇒ **9 条事件全部命中，rc=0**。原文件：`tests/harness/run_folder/results.jsonl`。

### 2.2 单文件版（`watch_file_native`）—— 本轮新增

```bash
cd E:/IDEProjects/AI/rx-mbt
EXE=_build/native/debug/build/cmd/watch_file_server/watch_file_server.exe
TMP=tests/harness/run_file_clean ; rm -rf $TMP ; mkdir -p $TMP
printf 'v0' > $TMP/target.txt
cmd //c "tests\\harness\\start_file_server.bat \"$EXE\" $(cygpath -w $TMP)"
python tests/harness/run_file_harness.py --server "$EXE" --skip-launch \
  --target "$TMP/target.txt" --keep
```

读数（`results.jsonl`）：

```json
{"event":"modify","path":"...\\run_file_clean\\target.txt","raw":"poll_diff","ts":...}
{"event":"modify","path":"...\\run_file_clean\\target.txt","raw":"poll_diff","ts":...}
{"event":"delete", "path":"...\\run_file_clean\\target.txt","raw":"poll_diff","ts":...}
```

⇒ **`['modify','modify','delete']` 全部命中，rc=0**。原文件：`tests/harness/run_file_clean/results.jsonl`。

### 2.3 变异对照（证明判据不是恒绿）

把 `cmd/watch_file_server/main.mbt` 的事件名映射 `Removed => "delete"`
改成 `"deleted"`（编译通过、语义错），重建后同一套流程：

```
[file-harness] 对拍失败，缺失种类: ['delete']（实际: ['modify','modify','deleted']）
HARNESS_RC=1
```

⇒ 判据对语义错敏感，**会红**；随后已恢复源码并复跑绿（§2.2）。

### 2.4 门禁读数

| 命令 | 读数 |
|---|---|
| `moon check --target native monitor/ cmd/watch_server/` | Finished, 2 warnings, 0 errors |
| `moon build --target native cmd/watch_file_server` | Finished，产物 `.exe` 生成 |
| `moon test --target native monitor/` | **Total tests: 1, passed: 1, failed: 0** |
| `moon test --target native`（HEAD 干净树 worktree `/tmp/rx-head-check`） | **Total tests: 654, passed: 654, failed: 0** |

> 注：**当前工作树的整包 `moon test --target native` 拿不到汇总行**——根因是**未跟踪的诊断残留目录**
> `sqlite/`（约 103 处错误）与 `probe_sqlite_run/`（约 14 处），二者 `git ls-files` 计数为 **0**
> （不在任何人的 scope 内），解析失败即报 Parse error / unbound `init`。
> 该红**不是 monitor/R2 的红**：同一 HEAD 的干净树 worktree 上 **654/654 全绿**（rc=0）。
> 本任务的改动不含这两个目录，也**未清理**它们（遵守「不得清理工作区」约束）。
> 权威门槛读数仍以汇总行为准（FIST-Mbt BUG-142：`moon test` 退出码不可靠）。

---

## 3. 后台化机制是否真缺：判定「不成立」

任务原文：「若真缺后台化机制按 P0/P1 修法补 @process 接线」。**结论：不缺，故未补。**

证据链：

1. **rx 侧不需要 `monitor` 自己后台化。** `watch_*_native` 的订阅闭包按设计就是
   **同步阻塞**（folder 是 C 拉取循环、file 是 C FFI 真实睡眠轮询），
   由**消费方在后台 async 任务里持有它**。`monitor/moon.pkg` 只 import
   `RX-MBT/rx` / `debug` / `utf8` / `json` —— **刻意不引 async**，
   因此 `monitor` 包没有 `@process`/`with_task_group` 依赖。这是分层决策，不是缺口。
2. **消费方已经自持后台任务组。** `mcp-watcher/watch/backend.mbt` 提供
   `spawn_watch_task` / `spawn_watch_task_multi`，内部即
   `@async.with_task_group(fn(group){ group.spawn(...) })`，并在
   `backend.mbt:15` 明写「调用方不应直接 subscribe（会阻塞）」。
   `cmd/main/main.mbt` 与 `scheduler/scheduler.mbt` 都经该封装接入。
3. **P1 原计划的 `@process` 写法已被实现取代。** `rhop_task/task_exec.mbt` 的 native
   分支走的是 **C FFI `moonbit_cmd_run`**（协议 v2 + `"timeout"` 哨兵），
   不是 `moonbitlang/async` 的 `@process`。⇒「R3 未接 @process」这条原始缺口已不存在，
   重做接线只会引入第二份实现（判例「同一规则多份实现」）。

⇒ 本任务的实际缺口只有**单文件面零物料**，已由 §2.2 补齐。

---

## 4. ISS-3 关闭口径

`docs/ISSUES-mcp-watcher-gap-audit.md` 的 **ISS-3**（`watcher_native` 轮询循环零等待 /
subscribe 即阻塞）**已于 2026-11-15 复核中标注失效**（R2 改为 Windows
`ReadDirectoryChangesW` 内核事件驱动）。本轮在此基础上**实测坐实**并正式标记关闭：

- ISS-3「零覆盖」一项 ⇒ 由 §2.2 补齐（`watch_file_native` 双进程 3/3 命中）；
- ISS-3「双进程物料验证未做」一项 ⇒ 目录版 §2.1（9/9）+ 单文件版 §2.2（3/3）；
- 「subscribe 即阻塞」的处置口径 ⇒ 消费方自持 `with_task_group`（§3），非 rx 侧职责。

**如实标注的边界**：
1. `watch_file_native` 的**可达事件集只有 `Modified` / `Removed`**。实现里 `fs_stat` 在
   订阅时失败即 `on_error(NotFound)` 并返回空订阅 ⇒ **`create` 不可达**（要求「订阅时
   文件不存在」，而本实现不支持从「不存在」起监听到「出现」）。故本次未断言 create，
   判据按真实语义构造，未虚称覆盖。
2. `watch_file_native` 删除后 `stopped.val = true` ⇒ **监听单向终止**，不可恢复；
   这是实现的既定语义，本次对拍据此构造（末步即 delete）。
3. 事件 `ts` 走**虚拟时钟**（`watch_clock.advance`），不是墙钟；本报告不做时间语义推断。

---

## 5. 遗留风险与后续建议

| # | 风险 | 建议 |
|---|---|---|
| R1 | 单文件面仍无白盒测试（`monitor` 仅 `fs_native_wbtest.mbt`），双进程对拍只在 Windows 手工/CI 触发 | 后续轮次补 `watch_file_native` 的白盒测试（`#cfg(target="native")`），把 poll-diff 语义钉在库里 |
| R2 | 工作树整包 native 门禁被未跟踪残留 `sqlite/`、`probe_sqlite_run/` 挡住（非本任务引入） | 由责任方清理或归档；清理前整包读数不可作为门禁依据，以 HEAD 干净树 654/654 为准 |
| R3 | `moon fmt` / `moon info` 未在本机对新增 `cmd/watch_file_server` 执行（该目录受 `.gitignore:7 cmd/` 约束） | 若需纳入版本发布面，先确认 `cmd/` 的 ignore 约定是否应调整（**超出本任务最小改动范围，未擅动**） |
| R4 | `README.md` / `README.mbt.md` 的「库版本」行仍写 `0.4.0`，落后于 `moon.mod` | 属文档自述漂移，建议后续轮次统一；本任务未改（最小改动） |

---

## 6. 资源消耗

- 工具链：`moon 0.1.20261104 (940aa18 2026-11-04)`、node v25.2.1、MSVC cl（PATH 可用）；
  本机 `MOONC_OVERRIDE` 为空且无 `~/.moon-shim/shim.exe`（不需要 shim）。
- 主要开销：两次 native 构建 + 三发 native 测试运行 + 两轮双进程对拍（含一次变异对照）。
- 全程**只读盘点 + 最小改动**：新增 4 个文件，未修改任何既有实现文件（`monitor/` 下的
  两处未提交 WIP 为他人所有，**未触碰**；中途做过变异对照并已逐字还原，§2.3）。

---

## 7. 来源

- `rx-mbt/monitor/watcher_native.mbt`、`monitor/fs_native.mbt`、`monitor/watch_event.mbt`
- `rx-mbt/cmd/watch_server/main.mbt`（既有）、`cmd/watch_file_server/main.mbt`（新增）
- `rx-mbt/tests/harness/*`、`mcp-watcher/tests/harness/server_contract.md`
- `rx-mbt/docs/ISSUES-mcp-watcher-gap-audit.md`、`docs/REQUIREMENTS-mcp-watcher-native-gaps.md`
- `rx-mbt/fist-mbt/plans/PLAN-mcp-watcher-native-gaps.md`
- `mcp-watcher/watch/backend.mbt`、`mcp-watcher/cmd/main/main.mbt`
- FIST-Mbt 池 `T0r76` 任务体（`get {task_id:"T0r76"}`）
