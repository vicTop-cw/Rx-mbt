# T0r162 · fist-mbt/plans/ 未结计划清点报告

> 日期：2026-11-26 ｜ 执行身份：autoclaw ｜ 任务池：fist-mbt（namespace autoplan）
> 任务卡要求：逐份判定「已实际实现可关闭」或「需实施」；可关闭给证据后标记完成；
> 需实施的按计划正文实施至 `bash scripts/test_all.sh` 四步全绿；draft 不定案，只列定案问题清单。

## 结论总表

| # | 计划 | 任务卡口径 | 判定 | 处置 |
|---|---|---|---|---|
| 1 | `PLAN-2026-11-23-prerequisite-dependencies.md` | 待实施 | **需实施（P2 半成品 + P3 部分）** | **已实施**：P2 native SQLite 接线 + P3 文档同步全部落地，四步门禁全绿；P1 此前已提交（`6b2598b`）；P4 前置未满足未做；P5 即 clipboard draft |
| 2 | `PLAN-clipboard-input-monitor.md` | draft 待 human_steward 定案 | **不定案**（draft 纪律） | 文件末尾新增「§9 清点定案问题清单」：4 个定案问题（P1 范围与既有 `rhop/clipboard.mbt` 的关系、P2 合规边界、P3 可行性、总体拍板）；状态保持 draft |
| 3 | `PLAN-mcp-watcher-native-gaps.md` | draft | **主体已实现（P0/P1 主链路/P2），1 项残留** —— 是否 superseded 关闭属 human_steward 决策 | 文件末尾新增「§5 清点定案问题清单」：3 个定案问题（关闭与否、`duration_ms` 残留归口、P3 是否另立计划）；状态保持 draft |
| 4 | `PLAN-rhop-native-fs.md` | 仅 M1 完成 | **已实际实现，可关闭**（任务卡口径滞后：计划抬头本已记 M1/M2/M3 全完成，本次核实证据齐全） | 状态行更新为「✅ 已关闭（2026-11-26 T0r162 清点判定）」，附 M1/M2/M3 逐条证据 |

另（P3 附带）：`PLAN-2026-11-18-gap-audit.md` 按 11-23 计划 §P3-5 加「已被取代」头部标注，
R1/R2 标记已完成（保留原文）。

## 一、11-23 计划实施详情（P2 native SQLite + P3 文档）

### P2 接线（本次实施）

- **`sqlite/` 包**：`SqlValue::from_json` / `to_json`（Number 整值 `|n|<2^63` 走 `Int64` 否则 `Double`，
  Blob→`Json::null`）、`SQLITE_OK` 提 `pub`、`moon.pkg` 加 `core/json` 依赖。
- **`rhop/mirror.mbt`**：native 登记表（`native_db_registry` + seq + 句柄）+ 5 个 native 真实现
  （open / upsert / get / rows / raw_run 等）+ wasm-only 可诊断 Err 桩 + 头注释更新；
  公共签名零变更。
- **`rhop_task/task_store.mbt`**：`ts_db_registry/seq/last_error` + `ts_db_get/ts_params/
  ts_row_of/ts_rows_of` + 7 个 native 真实现 + 头注释更新；native 行对象按列名键
  （与 js `node:sqlite .all()` 同形）；`sqlite_open` 对齐 C2 BUG-6 顺序
  （busy_timeout → journal_mode 失败降级 DELETE → synchronous）。
- **native 真实现关键判据（实测踩坑）**：写语句成功码是 `SQLITE_DONE`（101）而非
  `SQLITE_OK`——统一改用 `Statement::execute()`（含 DONE 判据）；SELECT 循环结束以
  `errcode() == SQLITE_DONE` 判成功（详见 11-23 计划「附带发现」2）。
- **链接 flag 传播（实证）**：MoonBit 不跨包传播 `link.native.cc-link-flags`——凡引用
  `@sqlite` 的最终可执行包（含 blackbox 测试二进制）必须自带 `sqlite/vendor/sqlite3.lib`，
  共 13 个 moon.pkg 各自携带；运行时 `sqlite/vendor` 进 PATH 定位 `sqlite3.dll`。
- **新增回归包 `test-suit/sqlite_native/`**（5 用例，native-only）：mirror 内存往返 /
  真实文件持久化 / 事务 ROLLBACK；store 内存主链路 / 真实文件持久化（close/reopen 后数据
  仍在，测试自动清理文件）。
- **`rhop/relay.mbt`** 加 `port_file_path()` 诊断访问器（纯新增）。
- **js 门禁红根治**：relay C2 BUG-1 回归用例原统计 os.tmpdir() 下全局 `rhop-relay-*`
  目录数，与并行包 `rhop_interact` 起停 relay 服务竞态（实测 before=1 误红）；
  改写为本服务自有临时目录的存在性断言（断言语义不变：stop 必须清干净）。
  根因是测试竞态，非产品 bug（产品 `stop()` 清理逻辑正确）。
- **`nonjs_test.mbt` 契约随 P2 更新**：「建库必须 Err」/「业务构造必须 Err」两用例
  门控 wasm/wasm-gc（`#cfg`）；native 侧 DB 契约由 `test-suit/sqlite_native` 覆盖；
  建库文案断言 `contains("js")` → `contains("SQLite")`。
- **`probe_sqlite_run/` 修复转正**：main 门控 native + 非 native 占位 main（pkgtype
  executable 每目标需 main）+ `@utf8` import + link flag；
  `moon run --target native probe_sqlite_run` 输出 `ID=1 NAME=hello` + `PROBE OK`。

### P3 文档（本次实施）

- `CHANGELOG.md`：补 0.4.5（R1 native AES-GCM 收口，按 git log `4a40264`/`d2198d8`）与
  0.4.6（monitor js fs 五原语 / BUG-1 同族根治 / wasm-gc 门控修复 / GHASH fixture 转正，
  按 git log `ed87b52`..`6b2598b`）两个缺失条目 + 新增 0.4.8 条目（本次 P2+P3 全量变更）。
- `moon.mod`：0.4.7 → **0.4.8**。
- `TEST_REPORT.md` / `.json`：按 2026-11-26 实测重生成（环境表 + 权威快照块）。
- `README.md`：工具链 0.1.20261104、库版本 0.4.8、全模块计数刷新；跨平台可用性矩阵
  拆出「镜像 SQLite（js + native）」行、新增「AES-256-GCM（js + native）」行；
  差异表第 6 项与计数表项目级行去「仅 js」/过期口径。
- `docs/DOC.md`：库版本 0.4.8、头部实测读数刷新、mirror.mbt 节标题改「js + native」、
  业务 API / P2b / GCM 各节去「仅 js」口径。

### 完成判据实测（2026-11-26，Windows + MSVC，moon 0.1.20261104 (940aa18)）

| 步骤 | 读数 | 判定 |
|---|---|---|
| check（`moon check`） | 0 errors | PASS |
| wasm（`moon test --target wasm`） | 638 / 638 / 0 | PASS |
| js（`moon test --target js`） | 893 / 893 / 0 | PASS |
| native（`moon test --target native`） | 675 / 675 / 0 | PASS |
| `moon check --target wasm-gc`（P1 验收补测） | 167 warnings / 0 errors | PASS |
| `moon test --target wasm-gc`（P1 验收补测） | 633 / 633 / 0 | PASS |
| `moon run --target native probe_sqlite_run` | `ID=1 NAME=hello` + `PROBE OK` | PASS |

门禁日志：`fist-mbt/reports/run-logs/20261126-222349/`（全绿终轮）。
native 计数口径：干净 HEAD 基线 654（0.4.7 条目）+ `sqlite` 包 native 测试 16 +
新 `test-suit/sqlite_native` 5 = 675。

## 二、rhop-native-fs 关闭证据（#4）

| 里程碑 | 证据 |
|---|---|
| M1 | `monitor/{fs_native_stubs.c, fs_native.mbt, watcher_native.mbt, fs_native_wbtest.mbt}` 五 fs 原语 native C FFI + js 双实现，native wbtest 真跑全绿（含门禁 native 675/675） |
| M2 | `rhop/{rhop_native.mbt, rhop_native_wbtest.mbt}` send/receive 全链路真实现，js/native 双目标测试电池一致全绿（含门禁） |
| M3 | 本轮 DOC/README 同步 + 0.4.7 CHANGELOG：`watch_folder` 双进程物料 9/9、`watch_file` modify×2+delete 全命中（`tests/harness/`，原始证据 `run_file_clean/results.jsonl`） |

## 三、遗留项与风险（不阻塞本任务交付）

1. **mcp-watcher 侧 wasm-gc 联动验证未做**（11-23 P1 验收第 4 条为条件项；本仓侧
   wasm-gc check/test 均绿）。
2. **`run_command` `duration_ms` 残留**：js / 非 js 两版均写死 `0L`
   （`task_exec.mbt` L589 / L670），mcp-watcher-native-gaps 验收表 #4「duration_ms > 0」
   当前不成立且无用例锁定；已列入该计划定案问题 2。
3. **Linux/WSL 边界**：`sqlite/vendor/sqlite3.lib` 为 Windows 导入库，Linux 链接器不可链接
   （`sqlite/moon.pkg` 头注已记录；后续选项：stub 改 dlopen 或等 moon 按 OS 的 link flags）。
4. **P4（cron 上游化）未实施**：前置「与 mcp-watcher cron 包 API 对齐评审」未进行，
   且 11-23 计划自述低优先级可选。
5. 两份 draft 的定案问题清单已落盘（见结论总表），等待 human_steward 拍板。

## 四、范围纪律执行记录

- 只改 11-23 计划涉及文件面（sqlite / rhop / rhop_task / test-suit / probe / 文档 / 计划文件）；
  顺手发现（link flags 不传播、SQLITE_DONE 判据、check 默认目标仅 js、js 竞态根因、
  Linux 边界、无 util 版本号项）全部记入 11-23 计划「附带发现」，不顺手修。
- 未做 git 提交；未动生成物（`app.css` 类产物 / `pkg.generated.mbti` / `_build` / `.mooncakes`）。
- 修失败一律修根因（竞态、类型错误、链接缺口、成功码判据），无删测试 / 弱断言。
