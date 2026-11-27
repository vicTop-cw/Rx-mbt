# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.5.1] - 2026-11-27

### Changed（MoonBit 1.0rc 工具链适配）

- `moon.mod` 移除 `moonbitlang/async@0.22.9` 依赖：1.0rc 起 async 并入核心（`moonbitlang/core/async`），`@async` 解析到 core。
- `rhop/envelope.mbt`：1.0rc 弃用 `@json.parse` 的 `max_nesting_depth` 参数（core #3028）且不再拒绝超深输入，`MAX_ENVELOPE_NESTING_DEPTH=1000` 契约改由本模块解析后显式执行（显式栈迭代、不递归；口径与旧核心一致——1000 层容器可读、1001 层被拒）。API 面不变，读写深度不对称的固定行为保留并有回归用例钉死。
- `rx/ops_time_real_test.mbt`：4 个真实时钟 async 测试加大时序边距（驱动 `max_ticks` 30→100，sleep 按「sleep ≫ 时间窗」口径放宽），适配 1.0rc async 运行时的驱动任务启动延迟与 sleep 粒度，消除时序竞态 flaky 假红。

### Fixed

- 版本漂移：v0.5.0 tag 打出时 `moon.mod` 仍停留在 0.4.8；本版本起 `moon.mod` 版本与 tag 对齐（0.5.1）。

## [0.5.0] - 2026-11-27

### Fixed（T0r166 审计轮清欠）

- **BUG-5 (high, breaking)**：`rhop/cipher_gcm.mbt` 短 key/iv 越界 panic——`gcm_seal` 改 `Result[(Bytes,Bytes),String]`（key32=32B/iv12=12B 入参校验），`gcm_open` 补 key32 长度校验（短 key → None）。下游 mcp-watcher 需适配。
- **BUG-8 (low)**：`rhop/relay.mbt` 子进程中转 PUT 加 8MB body 上限（超限 413）；token 为空时强制回环 127.0.0.1 监听。
- **BUG-9 (low)**：`cmd/watch_server` / `cmd/watch_file_server` flag 缺值友好报错，不再 runtime 崩溃。
- **O-2**：git origin URL 剥除内嵌 token（旧 token 吊销需在 AtomGit 侧完成）。

## [0.4.8] - 2026-11-26

### Added
- **native SQLite 真实现（PLAN-2026-11-23 P2）**：`rhop/mirror.mbt`（MirrorDB）与
  `rhop_task/task_store.mbt`（SqliteTaskStore）native 轨接入仓内 `sqlite/` 包
  （SQLite 3.54.1，vendor 导入库 `sqlite/vendor/sqlite3.lib` + 运行时 `sqlite3.dll`）；
  公共签名与 js 轨同形且零变更（下游 mcp-watcher 不改代码即可升级）；
  wasm / wasm-gc 保持可诊断 `Err` 降级（同签名）。
- **`sqlite/` 包新增共享助手**：`SqlValue::from_json` / `SqlValue::to_json`
  （int64 范围内整值保型 Int64、对象/数组序列化为 JSON 文本、Blob→null），`SQLITE_OK` 提 `pub`。
- **新 `test-suit/sqlite_native/` native 回归包**（5 用例）：覆盖 mirror 与 task_store
  建库 / 建表 / upsert / 查询 / 事务 / 关闭主路径，`:memory:` + 真实文件双轨
  （真实文件含 close/reopen 持久化验证，测试自动清理文件）。
- **`RelayServer::port_file_path()` 诊断访问器**（纯新增，`.mbti` 只增不改）。
- **`probe_sqlite_run/` 探针修复转正**：native-only 门控 + 非 native 占位 main + link flag，
  `moon run --target native probe_sqlite_run` 输出 `ID=1 NAME=hello` 与 `PROBE OK`。

### Fixed
- **js 门禁红根治（relay C2 BUG-1 回归用例竞态）**：旧用例统计 os.tmpdir() 下全局
  `rhop-relay-*` 临时目录数，与并行测试包 `rhop_interact` 起停 relay 服务竞态
  （2026-11-26 门禁实测 before=1 误红）；改为对本服务自有临时目录做存在性断言
  （确定性，断言语义不变：stop 必须清干净）。
- **`nonjs_test` 契约随 P2 更新**：「建库必须 Err」/「业务构造必须 Err」两用例
  现仅门控 wasm / wasm-gc（`#cfg`）；native 轨 DB 行为由新
  `test-suit/sqlite_native` 真实现断言取代（含空路径语言级校验）。
- **`probe_sqlite_run` LNK1120（44 处 LNK2019）修复**：MoonBit 不跨包传播 link flags——
  凡引用 `@sqlite` 的最终可执行包（含 blackbox 测试二进制）必须自带 vendor 导入库：
  共 13 个 moon.pkg 加 `link.native.cc-link-flags`
  （rhop / rhop_task / demo/rhop_demo / probe_sqlite_run / test-suit 8 包 + 新 sqlite_native 包）。
- **monitor native `moonbit_fs_list_rhop` C stub 四病症修复（台账 BUG-6 [high]，T0r166 审计轮）**：
  ①固定 65KB 栈缓冲无长度检查（约 5000 短名 / 330 长名条目即栈溢出）→ 动态增长缓冲；
  ②文件名未 JSON 转义（POSIX 特殊字符名 → 非法 JSON → MoonBit 侧静默 `Ok([])`，watcher 丢整目录）
  → RFC 8259 最小集转义；③Windows 分支 255 字节固定缓冲截断长 CJK 文件名 → 宽字符→UTF-8 动态 sizing；
  ④POSIX 分支 `st_mtv_sec` 笔误字段（从未在 POSIX 编译过）→ `st_mtim.tv_sec`。
  回归锚：`rhop/rhop_native_wbtest.mbt` 追加 2 用例（340 长名溢出 / 特殊字符回环）。
- **rhop native `moonbit_cmd_run` C stub 三病症修复（台账 BUG-7 [high]，T0r166 审计轮）**：
  ①Windows cmdline 固定 `char[4096]` 栈缓冲无边界检查（prog+args ≥ 4096 栈溢出/内存破坏，
  argv 经任务载荷可控——能提交任务者可在 mcp-watcher 进程内越界写）→ 动态增长缓冲；
  ②argv 拼接无引号（含空格参数被 CreateProcessW 解析拆分，命令语义被破坏）→
  按 CommandLineToArgvW 兼容规则逐参数加引号；③输出只在进程退出后读取
  （超管道容量（Windows 4KB / POSIX 64KB）死锁 → 误报 "timeout"，3600s 策略表现为挂一小时）
  → 等待期间并发非阻塞抽干 + 64MB 单流上限（超限只抽干不存）。
  协议 v2 与 "timeout" 哨兵不变，MoonBit 侧解码零变更。
  回归锚：新 `test-suit/rhop_task/task_exec_native_test.mbt` 3 用例（argv 含空格 / 200KB 大输出 /
  5000 字符长参数）+ native 门控。本轮修复首版曾引入一处 `grow_char_buf` cap=0 死循环
  在途缺陷，同轮定位修复（台账 BUG-7 小记）。

### Verification
- `bash scripts/test_all.sh` 四步全绿（2026-11-26，Windows + MSVC，
  moon 0.1.20261104 (940aa18)）：check 0 errors / wasm 638 / js 893 / native 675，
  failed 0。
- `bash scripts/test_all.sh` 四步全绿（2026-11-26→27，T0r166 审计轮第 3 次复跑，
  Windows + MSVC，moon 0.1.20261104 (940aa18)）：check 0 errors / wasm 638 / js 893 /
  native 680（675+5 新增回归用例），failed 0。
- `moon check --target wasm-gc`：167 warnings / 0 errors（PLAN-2026-11-23 P1 验收读数）。
- **已知边界**：vendor 导入库路线在 Linux/WSL 链接器下不可链接
  （`sqlite/moon.pkg` 头注已标注；后续选项：stub 改 dlopen 或等 moon 按 OS 的 link flags）。
- **工具链观察（非本仓缺陷）**：moon 0.1.20261104 生成的 native 测试二进制**无参直接执行**
  时驱动解析 `cli_args[1]` 越界立即 panic（生成代码特性；`moon test` 恒以
  `file:start-end/...` 格式传参）。直接执行上下文验证以带参完成
  （`task_exec_test.mbt:0-4`，4 用例全绿）。

### Security
- 无安全变更；SQLite 为 vendored 官方 3.54.1，未引入新第三方 moonbit 依赖。
- **内存安全修复（T0r166 审计轮，台账 BUG-6/BUG-7 [high]）**：两个 C stub 的栈溢出
  （固定缓冲无长度检查）、未转义输出（非法 JSON 致整目录静默丢失）、管道死锁误报超时、
  无引号 argv 拼接——其中 BUG-7① argv 经任务载荷可控（能提交任务者可在 mcp-watcher
  进程内越界写），本轮已修。
- **已知未决（台账）**：BUG-5 `cipher_gcm` 短 key/iv 越界 panic（pub 低层 API，
  breaking 需 owner 决策 0.5.0 方案）；BUG-8 relay /pkg PUT 无上限 + token=None 零鉴权
  （MVP 回环语义，需产品决策）；BUG-9 watch_server flag 末参越界（runtime error，非安全洞）。

## [0.4.7] - 2026-11-25

### Added
- **RQ-4 `watch_file_native` dual-process material verification** (the only missing
  acceptance surface): new single-file server `cmd/watch_file_server/` plus
  `tests/harness/{start_file_server.bat,run_file_harness.py}`, paired with the existing
  folder harness. Verified: `modify ×2 + delete` all hit (rc=0), raw evidence at
  `tests/harness/run_file_clean/results.jsonl`.
- **Mutation control** proving the check has teeth: renaming the `Removed` event to
  `"deleted"` makes the comparison go red (`缺失种类: ['delete']`, rc=1).

### Fixed
- No library implementation changes in this release. The `@process` wiring proposed by
  PLAN P1 is **not applicable**: `rhop_task` native command execution already uses the C FFI
  `moonbit_cmd_run`, and `monitor` deliberately does not import async — backgrounding is the
  consumer's responsibility (`mcp-watcher`'s `spawn_watch_task*` wraps subscriptions in
  `@async.with_task_group`). Report:
  `fist-mbt/reports/2026-11-25-r2-watch-native-two-process-report.md`.

### Verification
- `watch_folder_native`: two-process run 9/9 events hit (rc=0).
- `moon test --target native monitor/`: Total tests: 1, passed: 1, failed: 0.
- Clean-tree HEAD worktree `/tmp/rx-head-check`: **Total tests: 654, passed: 654, failed: 0**.

### Security
- No security changes in this release.

## [0.4.6] - 2026-11-23

### Added
- **js 后端文件系统实现**：`monitor` 包 node:fs 绑定补齐五 fs 原语
  （read / 原子写 / list / stat / remove），js + native 双实现（native 侧为
  `fs_native.mbt` C FFI 路线），wasm / wasm-gc 占位 stub（一律 `Err(Io)`，保证全目标 check 可编译）。

### Fixed
- **rhop BUG-1 同族根治**：事件侧 / 种子键 / `join_path` / `seen_key` 全链路径归一化
  （relay 临时目录残留同族缺陷根治）。
- **修复 wasm-gc 目标编译失败**：`rhop/moon.pkg` 的 `rhop_fs_native.mbt` 门控缺
  `"wasm-gc"`（fs_* 符号未绑定），补门控；`moon check --target wasm-gc` 0 errors
  （PLAN-2026-11-23 P1，提交 `6b2598b`）。

### Changed
- `monitor` 包声明 `supported_targets=js+native`。
- `test(ghash)`：node GHASH 对拍真值 fixture 转正（T0r6）。

### Security
- 无安全变更。

## [0.4.5] - 2026-11-19

### Added
- **native AES-256-GCM 加密臂（PLAN-2026-11-18 R1 收口）**：`rhop/cipher_gcm.mbt` 新增
  `RhopCipherAesGcmNative`（PBKDF2-HMAC-SHA256 100000 轮，salt `rx-mbt-rhop-salt-v1`，
  token 格式 `b64(iv):b64(tag):b64(ct)`，纯 MoonBit 实现零外部依赖），
  js(AES-GCM) ↔ native(AES-GCM) 逐字节互操作对拍全绿；测试锚点 `test-suit/rhop_native_gcm/`。

### Fixed
- 修复 native AES-256-GCM 两处 GHASH 缺陷，跨块互操作打通。

### Changed
- `docs(plan)`：R1-R3 缺口审计计划（`fist-mbt/plans/PLAN-2026-11-18-gap-audit.md`）。

### Security
- native 轨获得真实加密能力（AES-256-GCM）；未引入新外部依赖。

## [0.4.4] - 2026-11-17

### Fixed
- **Fixed native file watcher path concatenation bug** in `monitor/watch_native_stubs.c`:
  `WideCharToMultiByte` was called with an explicit length and therefore did not write a
  `'\0'` terminator, while `buf_push()` used `strlen()` on the stack buffer. Adjacent
  events could read stale stack bytes and concatenate paths (observed `keep.md` reported
  as `keep.md.tmp`). The terminator is now written explicitly and the byte length is
  passed to `buf_push()` as an explicit parameter (defense in depth).
- Verified: mcp-watcher basic multi-event scenario went from FAIL (path mismatch) to PASS.

### Changed
- No API changes; only the native C FFI stub for `monitor.watch_folder_native`.

### Security
- No security changes in this release.

## [0.4.3] - 2026-11-15

### Fixed
- Fixed FFI annotation duplicate warnings in `monitor/fs_native.mbt` and `rhop/rhop_fs_native.mbt`
- Removed unused packages (`async`, `hashmap`, `ref`) from `monitor/moon.pkg`, `cmd/watch_server/moon.pkg`, `demo/rhop_demo/moon.pkg`
- Fixed JS compilation errors by restoring required packages

### Changed
- Updated test counts: native 645, js 888
- Updated README.md and DOC.md with latest test results

### Security
- No security changes in this release

## [0.4.2] - 2026-11-15

### Fixed
- Fixed FFI annotation duplicate warnings in `monitor/fs_native.mbt` and `rhop/rhop_fs_native.mbt`
- Removed unused packages (`async`, `hashmap`, `ref`) from `monitor/moon.pkg`, `cmd/watch_server/moon.pkg`, `demo/rhop_demo/moon.pkg`
- Fixed JS compilation errors by restoring required packages
- **Fixed wasm target build break**: `rhop/rhop_fs_native.mbt` was gated to `native` only while
  `rhop/transport_local.mbt` had lost its wasm fallback, leaving `fs_read_text` / `fs_remove` /
  `fs_exists` unbound (7 errors). The file is now built for `native` and `wasm` (it already
  carries `#cfg(not(target="native"))` stubs)
- **Fixed wasm target build break**: `extern "C"` is unsupported by the wasm backend, but the R3
  command-execution FFI was gated with `#cfg(not(target="js"))` which included wasm. Narrowed to
  `#cfg(target="native")` and added a diagnosable `Err` stub for `#cfg(target="wasm")`
- **Fixed cross-package visibility of trigger/monitor types** (blocking for downstream consumers):
  `pub` is package-private in MoonBit, so `TriggerEvent`, `Trigger`, `TriggerRegistry`, `EventBus`,
  `WatchEvent`, `FsError` and `FileStat` were not reachable from other modules. Promoted to
  `pub(all)`

### Changed
- Updated test counts: native 673, js 912, wasm 662, `moon check` 0 errors
- Updated README.md and DOC.md with latest test results

### Added
- Repository hygiene: ignore rules for root-level build/test logs, the `rhop_native_test/`
  runtime directory, the `.arts/` tool config and stray Python-side content
- `ISSUES-mcp-watcher-gap-audit.md` marked as superseded (its ISS-1/2/3 findings were resolved
  by the R2/R3 landing)

### Security
- No security changes in this release

### Known constraints for downstream consumers
- Generic types must be referenced across packages with a full type annotation, e.g.
  `let bus : @rx.EventBus[Int] = @rx.EventBus::new()`. Writing `@rx.EventBus[Int]::new()`
  directly fails with "Value EventBus not found in package `rx`"
- `monitor.watch_folder` has a **blocking subscription closure**; subscribers must run in a
  background async task
- `real_now()` returns the placeholder virtual clock until `install_real_clock()` is called

## [0.4.1] - 2026-11-15

### Fixed
- Fixed R3 command execution native implementation (ISS-1)
- Fixed test gate failures (ISS-2)
- Fixed zero-wait loop issue (ISS-3)
- Fixed ledger drift issue (ISS-4)

### Added
- C FFI implementation for `moonbit_cmd_run` in `rhop/rhop_fs_native_stubs.c`
- Support for Windows (CreateProcess) and POSIX (fork/exec) platforms
- Shared `FsError` type in `rhop/rhop_fs_types.mbt`

### Changed
- R3 command execution now uses C FFI with `FixedArray[Bytes]` parameter passing
- Protocol v2 for command execution results (exit_code + stdout + stderr)

## [0.4.0] - 2026-10-28

### Added
- Initial release of RX-MBT
- Observable/Observer/Subscription core types
- Subject (Publish/Behavior/Replay)
- Scheduler (CurrentThread/Immediate/Async/ThreadPool)
- Trigger mechanism with wildcard matching
- Itor/Node controllable iterators
- 60+ operators (map, filter, aggregate, combine, etc.)
- rhop protocol implementation (vools-rhop 0.9.0 parity)

### Changed
- Based on Rx-Rust patterns
- Pure MoonBit implementation, zero external dependencies

## [0.3.0] - 2026-09-15

### Added
- Initial prototype

---

For older versions, see the [CHANGELOG archive](CHANGELOG_ARCHIVE.md).

[0.4.2]: https://github.com/vicTop-cw/Rx-mbt/compare/v0.4.1...v0.4.2
[0.4.1]: https://github.com/vicTop-cw/Rx-mbt/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/vicTop-cw/Rx-mbt/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/vicTop-cw/Rx-mbt/releases/tag/v0.3.0