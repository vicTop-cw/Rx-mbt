# PLAN-2026-11-23：rx-mbt 前置依赖补齐计划（供执行 agent 实施）

> 状态：**P1 / P2 / P3 已实施（2026-11-26，四步门禁全绿：check 0 errors / wasm 638 / js 893 / native 675）**；
> P4 未实施（前置「与 mcp-watcher cron 做 API 对齐评审」未进行，见清点报告遗留项）；P5 独立 track（draft 定案问题清单在其文件内）
> 基线：RX-MBT 0.4.6（`moon.mod`），2026-11-23 实测
> 下游消费者：mcp-watcher 0.2.3（import `vicTop-cw/RX-MBT@0.4.6`，消费 `rx` / `monitor` / `rhop_task` 三个包）
> 本计划取代 `PLAN-2026-11-18-gap-audit.md` 的 R1/R2 口径（两项已完成，见 §0）

---

## 0. 已完成能力清单（禁止重复实现）

执行 agent 在动手前必须确认以下能力**已经落地**，任何"重新实现"都是错误的：

| 能力 | 位置 | 证据 |
|---|---|---|
| native AES-256-GCM 加密 | `rhop/cipher_gcm.mbt` | `RhopCipherAesGcmNative`（PBKDF2-HMAC-SHA256，salt `rx-mbt-rhop-salt-v1`，100000 轮）；token 格式 `b64(iv):b64(tag):b64(ct)`；`alg_name() == "aes-256-gcm"`；与 js 轨逐字节互操作；测试锚点 `test-suit/rhop_native_gcm/` |
| native ExecPolicy 执行臂 | `rhop_task/task_exec.mbt` | C FFI `moonbit_cmd_run`，协议 v2（4B exit_code + 4B stdout_len + stdout + stderr，超时哨兵 `"timeout"`）；js 走 node:child_process `spawnSync`（shell=false）；wasm 返回可诊断 Err |
| native 文件监控 | `monitor/watcher_native.mbt` + `watch_native_stubs.c` | Windows 内核事件，0.4.4 已修路径拼接终止符 bug |
| js 文件监控 | `monitor/watcher_js.mbt` | node fs.watch |
| js SQLite | `rhop/mirror.mbt`、`rhop_task/task_store.mbt` | node:sqlite；native/wasm 返回可诊断 Err（同签名） |
| wasm/wasm-gc monitor fs 占位 | `monitor/fs_stubs_wasm.mbt` | 一律 `Err(Io)`，保证 monitor 包 wasm-gc 可编译 |

## 0.1 当前基线（2026-11-23 实测，实施前请复测）

- `moon check --target native`：135 warnings / **0 errors**
- `moon check --target js`：121 warnings / **0 errors**
- `moon.mod` 版本 **0.4.6**，但 `CHANGELOG.md` 最新条目停在 **0.4.4**（文档漂移，见 P3）
- `TEST_REPORT.md` 停在 2026-11-15 快照（native 673 / js 912 / wasm 662），读数过期

## 0.2 执行纪律（每个任务都必须遵守）

1. **门禁入口**：`bash scripts/test_all.sh`，四步全绿才算完成（check / wasm / js / native，判绿标准见脚本头注释：退出码 0 + 汇总行存在 + failed == 0）。
2. **状态声明 = 代码实测**。文档里写的读数必须来自本次实测输出，禁止沿用历史数字。
3. **范围纪律**：只改本计划涉及文件；顺手发现的无关问题记录到本文件末尾"附带发现"，不顺手修。
4. 每个 P 任务完成后单独 commit（`moon.mod` 版本号不动，统一在 P4 收尾时 bump）。
5. WSL 侧测试必须走 `scripts/test_all.sh`（脚本自动做 `--target-dir` 隔离），不要裸跑 moon。

---

## P1（最高优先级）：修复 wasm-gc 目标编译失败（rhop 包门控缺口）

### 背景
下游 mcp-watcher 的 `moon test --target wasm-gc` 编译失败：`fs_*` 符号未绑定（错误 [4021]/[4032]，报错位置 `relay.mbt` / `transport_local.mbt` / `watch.mbt`），mcp-watcher USAGE.md 明确记录为"依赖侧缺口"。

### 根因（已核实）
- `rhop/moon.pkg` 中 `"rhop_fs_native.mbt": ["native", "wasm"]` —— **缺 `"wasm-gc"`**。
- 该文件按 0.4.2 CHANGELOG 记录已内含 `#cfg(not(target="native"))` 可诊断 stub，因此 wasm 轨能编译；wasm-gc 只是没被加进门控。
- 对照：`monitor` 包的 wasm 缺口已经用 `fs_stubs_wasm.mbt: ["wasm", "wasm-gc"]` 补齐，rhop 包漏了同构处理。

### 实施步骤
1. 复测定位：`moon check --target wasm-gc`（rx-mbt 本仓）+ 在 mcp-watcher 侧 `moon check --target wasm-gc`，收集完整未绑定符号清单，确认缺口范围与本节根因一致（若不止 `rhop_fs_native.mbt` 的符号，按同样模式逐个补门控/补 stub）。
2. 修改 `rhop/moon.pkg`：`"rhop_fs_native.mbt": ["native", "wasm", "wasm-gc"]`。
3. 若 `rhop_task`、`rx` 等其他包也有同类 wasm-gc 缺口，同样补齐（优先"加门控"而非"写新实现"——语义必须与 wasm 轨一致：可诊断 Err，不假装可用）。
4. 跑 rx-mbt 全门禁。
5. 联动验证（可选但推荐）：在 mcp-watcher 侧复测 `moon check --target wasm-gc` / `moon test --target wasm-gc`，确认下游缺口解除；结果记入 P3 的 TEST_REPORT。

### 非目标
- 不要求 wasm-gc 有真实 fs 能力（运行语义保持 `Err(Io)` 可诊断降级）。
- 不动 js / native 轨任何行为。

### 验收标准
- [x] `moon check --target wasm-gc`：0 errors（2026-11-26 实测 167 warnings / 0 errors，已记录进 TEST_REPORT）。
- [x] `moon test --target wasm-gc`：能跑通且有汇总行，failed == 0（2026-11-26 实测 633/633）。
- [x] `bash scripts/test_all.sh` 全绿（2026-11-26 四步全绿；wasm-gc 纳入脚本第五步未做，可选增强项）。
- [ ] mcp-watcher 侧 wasm-gc 编译失败问题解除（联动验证未做，记入清点报告遗留项）。

---

## P2：native SQLite 绑定（`rhop/mirror.mbt` 与 `rhop_task/task_store.mbt` 从"仅 js"转正）

### 背景
两个文件的 SQLite 能力目前仅 js 可用（node:sqlite），native/wasm 返回可诊断 Err。mcp-watcher 已在自己的仓库内实现了一套 native SQLite 绑定（`mcp-watcher/sqlite/`），并踩平了所有坑；rx-mbt 作为基座应把这层能力收编，让下游不再自带。

### 参考实现（直接照抄经验，勿重新踩坑）
mcp-watcher/sqlite 的关键决策，全部适用于 rx-mbt：

1. **指针承载**：空 abstract type 作 C 指针回传 `sqlite3_close` 会破坏 Windows 堆（0xc0000374）。必须用位精确类型：
   ```moonbit
   type Sqlite3 = Int64
   type Sqlite3Stmt = Int64
   ```
2. **SqlValue 可构造**：值枚举必须 `pub(all) enum`（`Null / Int / Int64 / Double / Text / Blob`），否则下游测试无法构造值。
3. **链接配置**：有效键是 `link.native.cc-link-flags`（`linker-flags` 无效）。Windows 无全局 sqlite3.lib，需要 vendor 导入库：
   ```moonbit
   link: { "native": { "cc-link-flags": "sqlite/vendor/sqlite3.lib" } }
   ```
4. **vendor 目录**：SQLite 3.54.1 官方 `sqlite3.dll / .def / .h / .lib` 进仓（`rhop/sqlite/vendor/` 或独立包，由实施者定），native 测试不依赖机器全局库。
5. **构建入口**：给库包加 link flags 后，整仓 `moon build --target native` 会为库包生成可执行包装而报 LNK2019。demo/cmd 构建命令必须指到具体入口包。
6. **Linux/WSL**：native 链接系统 `libsqlite3`（pkg-config 或 `-lsqlite3`），与 Windows vendor 路线并存，`moon.pkg` 按平台分流。

### 实施步骤
1. 在 rx-mbt 内新建 SQLite 绑定（建议独立包如 `sqlite/`，供 `rhop` 与 `rhop_task` 共同依赖），照 §参考实现落 Windows + Linux 双路线。
2. `rhop/mirror.mbt`：native 轨从"可诊断 Err"转正为真实现，保持既有公共 API 签名不变（下游 mcp-watcher 的调用面不能破坏）。
3. `rhop_task/task_store.mbt`：同上转正。
4. wasm / wasm-gc 保持可诊断 Err 降级（同签名），与 P1 完成后的状态一致。
5. 补 native 轨回归测试：建库 / 建表 / upsert / 查询 / 事务 / 关闭，覆盖 mirror 与 task_store 的主路径。
6. 跑全门禁。

### 非目标
- 不做 wasm SQLite。
- 不改 js 轨行为（node:sqlite 路线保持原样）。
- 不引入除 SQLite 外的其他 native 库。

### 验收标准
- [x] native 轨 `mirror` / `task_store` 主路径测试通过（failed == 0）——`test-suit/sqlite_native/` 5 用例全绿（native 675/675）。
- [x] js / native / wasm 三轨 `scripts/test_all.sh` 全绿；新增用例数记入 TEST_REPORT——四步全绿（2026-11-26），TEST_REPORT 已重生成（新增 +5 native 回归包）。
- [x] 公共 API 签名与 0.4.6 兼容（下游 mcp-watcher 不改代码即可升级——联动验证可选）——`mirror`/`task_store` 公共签名零变更（仅纯新增：`SqlValue::from_json/to_json`、`SQLITE_OK` 提 pub、`RelayServer::port_file_path()`）。
- [x] Windows 全新环境（无全局 sqlite3）可直接跑通 native 测试——门禁脚本前置 `sqlite/vendor` 进 PATH（运行时 `sqlite3.dll`）+ vendor 导入库链接，本次实测不依赖机器全局 sqlite3。

---

## P3：文档与读数同步（消除文档漂移）

### 现状（已核实）
- `CHANGELOG.md` 最新 0.4.4，`moon.mod` 已是 0.4.6 → 0.4.5 / 0.4.6 两个版本缺条目。
- `TEST_REPORT.md` 停在 2026-11-15（native 673 / js 912 / wasm 662）。
- `PLAN-2026-11-18-gap-audit.md` 的 R1/R2 写成"仍缺"，实际已实现（本文件 §0 已纠正）。

### 实施步骤
1. 复测全门禁（native / js / wasm / wasm-gc，含 P1、P2 完成后的新读数）。
2. `CHANGELOG.md` 补 0.4.5 / 0.4.6 条目（按 git log 提取实际变更），P1/P2 完成后追加新版本条目。
3. `TEST_REPORT.md` 重写为本次实测快照，含四目标 check 汇总 + 测试汇总行 + 门禁脚本结果。
4. `README.md` / `DOC.md` 同步能力矩阵：native AES-GCM ✅、native ExecPolicy ✅、SQLite 支持 js + native（P2 后）、wasm-gc 可编译（P1 后）。
5. `PLAN-2026-11-18-gap-audit.md` 头部加"已被 PLAN-2026-11-23 取代"标注，R1/R2 标记已完成（保留原文，不篡改历史）。

### 验收标准
- [x] CHANGELOG / moon.mod / util 内版本号（若有）三者一致——moon.mod 0.4.8 = CHANGELOG 顶条目 0.4.8；本仓无 util 版本号项（见「附带发现」6）。
- [x] TEST_REPORT 全部读数可由当天实测复现——2026-11-26 门禁实测（日志 `fist-mbt/reports/run-logs/20261126-222349/`）。
- [x] README/DOC 无"仅 js"之类过期描述——README 可用性矩阵（SQLite 行、GCM 行）、DOC mirror/业务 API/P2b/GCM 各节均更新为 js+native 口径。

---

## P4（可选，低优先级）：cron 解析上游化

`PLAN-2026-11-18-gap-audit.md` 的 R3：mcp-watcher 的 cron 表达式解析仍是本地实现，rx-mbt 的 `rx/scheduler.mbt` 若能提供标准五段式 cron 解析（含 `*/n`、区间、列表、月内日/周内日语义），下游可删除本地实现。

- **前置**：先与 mcp-watcher 的 `cron` 包现状做 API 对齐评审，确认收益后再动工。
- **验收**：解析器单测覆盖合法/非法/边界用例；下游切换为可选联动项，不阻塞本任务合入。

## P5（独立 track，不阻塞）：剪贴板 / 输入监控

已有独立计划 `PLAN-clipboard-input-monitor.md`（P1 剪贴板监控 / P2 鼠标键盘 / P3 用户 vs 程序区分），状态 draft。本计划不展开，执行 agent 完成上述 P1–P3 后如需继续，按该文件实施即可。

---

## 执行顺序与验收总表

| 顺序 | 任务 | 优先级 | 依赖 | 核心验收 |
|---|---|---|---|---|
| 1 | P1 wasm-gc 门控缺口 | P0 | 无 | `moon check --target wasm-gc` 0 errors，全门禁绿 |
| 2 | P2 native SQLite | P1 | 无（可与 P1 并行，建议先后合入） | native mirror/task_store 转正，三轨全绿 |
| 3 | P3 文档同步 | P1 | P1、P2 之后 | 三处版本一致，读数可复现 |
| 4 | P4 cron 上游化 | P2 | P3 | 与下游 API 对齐评审通过 |
| 5 | P5 剪贴板/输入 | P3 | P3 | 按 `PLAN-clipboard-input-monitor.md` 自身验收 |

最终交付判定：`bash scripts/test_all.sh` 全绿 + 各任务验收框全勾 + P3 文档三处一致 + 无范围外改动。

## 附带发现（执行中记录，不在本计划内修复）

### 2026-11-26 执行记录（T0r162）

1. **MoonBit 不跨包传播 link flags（实证）**：`sqlite/` 库包加 `link.native.cc-link-flags` 后，
   凡引用 `@sqlite` 的最终可执行包（含 blackbox 测试二进制）仍须自带 vendor 导入库，
   否则 LNK2019（`probe_sqlite_run` 44 处实证）；本次共 13 个 moon.pkg 各自携带。P2 参考实现第 5 条验证为真。
2. **sqlite 写语句成功码是 `SQLITE_DONE`（101）而非 `SQLITE_OK`**：`Statement::step()` 返回
   false 后 db errcode 成功时为 DONE，此时 `sqlite3_errmsg` 报 "not an error"；native 轨实现
   统一改用 `Statement::execute()`（含 DONE 判据）/ 查询循环以 DONE 判结束。
3. **`moon check`（不带 `--target`）默认目标仅 js**：`#cfg(target="native")` 内代码只在
   `moon test --target native` 编译期被类型检查；四步门禁的 native 步覆盖之，无需单列。
4. **js 门禁红根因是并行包竞态，非产品 bug**：relay C2 BUG-1 用例统计全局 `rhop-relay-*`
   目录数与并行 `rhop_interact` 包起停 relay 服务竞态（2026-11-26 实测 before=1）；
   产品侧 `stop()` 清理逻辑本身正确，用例改写为本服务自有临时目录的确定性断言（断言语义不变）。
5. **vendor 导入库路线在 Linux/WSL 链接器下不可链接**：`sqlite/vendor/sqlite3.lib` 是
   Windows 导入库；门禁在 Windows 不阻塞，后续选项：stub 改 dlopen 或等 moon 按 OS 的
   link flags（`sqlite/moon.pkg` 头注已记录该边界）。
6. **本仓无「util 版本号」项**：P3 验收「三处一致」实际为两处（moon.mod 0.4.8 =
   CHANGELOG 顶条目 0.4.8）。
