# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed（DevEco 巡检批 13 · 打码溢出 / 退避溢出 / epoch 饱和 / 提交不校验）

- **BUG-62（`rhop_task` `mask_value` 超大 keep 原样泄露明文，high）**：
  `rhop_task/task_secrets.mbt` 的 `mask_value` 用 `len <= keep * 2` 判短值。
  `keep` 极大时 `keep * 2` 在 Int32 上回绕成负数（`keep = 2_000_000_000` ⇒
  `2*keep = -294967296`），判据恒假；随后 `take_prefix` 的 `n >= len` 守卫因
  `n` 远超长度而直接返回整串，`drop_prefix` 拿到负下标返回 `""` ⇒ 打码函数
  吐出 `"secret-token***"`（明文原样）。与 BUG-61（负 keep）同族的另一半：
  上次只钳了负数，没防乘法溢出。现先把 `k` 收敛到 `value.length()`，再用
  **减法**判短值（`k >= ceil(len/2)`），彻底不碰乘法。
- **BUG-63（`rx` `retry_with_backoff` 位移溢出 → 负延迟重试风暴，medium）**：
  `rx/ops_error.mbt` 的 `retry_with_backoff_on` 用 `1 << attempts` 算退避倍数。
  Int32 位移在 `attempts = 31` 时回绕成 `-2147483648`，延迟变**负数** ⇒ 定时器
  到期时刻落在过去，下一次 `advance` 立刻再触发重试，指数退避退化为重试风暴
  （之后每 32 次重演一次）；`initial_ms` 很大时乘法本身也会溢出。现指数封顶 30，
  倍数改用 Int64 位移并做饱和乘法（上限 1e12 ms），负/零初始值按 0 处理。
- **BUG-64（`rhop_task` `parse_iso` 溢出 epoch 静默饱和到 Int64 上限，medium）**：
  `rhop_task/task_models.mbt` 的 epoch 分支直接 `v.to_int64()`。超出 Int64 可
  表达域的数字文本被夹到 `9223372036854775807`（实测 `parse_iso("99999999999999999999")
  == Some(Int64 上限)`），一个伪造的巨大时间戳就此变成「很久以后」——锁到期 /
  心跳存活的比较永远为假（锁永不回收、死节点被判活着）。现按公历可表示域
  （公元 1 年 ~ 9999-12-31）显式拒绝，与本仓 envelope「绝不静默截断/改值」同口径。
- **BUG-65（`rhop_task` 提交边界不校验记录，medium）**：`TaskRecord::validate`
  在文档里是「写入前调用」的校验入口，但**全仓零调用**（死代码）——`TaskQueue::submit`
  直接封包落库。于是 `timeout_min = 0` / `Infinity`、`retry_count > max_retries`
  之类非法记录照单全收：`claim_next` 用 `timeout_min * 60` 算租约，`Inf` 会让
  `iso_add_seconds` 产出 Int64 上限的 `expire_time`（锁永不回收），`0` 则让租约
  瞬间过期（任务被反复回收重派）。现 `submit` 先 `validate()`（拒绝文案带原因），
  并让 `validate` 显式拒绝 NaN/Inf（`<= 0.0` 对 NaN 恒假，旧守卫被绕过）。

### Added（DevEco 巡检批 13）

- `test-suit/rhop_task/task_secrets_test.mbt`：新增「`mask_value` 超大 keep 不得
  原样泄露明文」（修复前 `"secret-token***" != "***"`）。
- `test-suit/core/core_test.mbt`：新增「`retry_with_backoff` 退避延迟不得因位移
  溢出回绕成负数」（修复前第 33 次尝试被立刻触发，`33 != 32`）。
- `test-suit/rhop_task/task_models_test.mbt`：新增「`parse_iso` 拒绝溢出 epoch」
  （修复前 `Some(9223372036854775807) != None`）。
- `test-suit/rhop_task/task_queue_test.mbt`：新增「`submit` 必须校验记录」
  （修复前 `timeout_min=0` 的提交返回 `Ok`）。
- 变异对照（备份均落仓内 `temp/`、跑完即删）：分别去掉 `k` 钳制并还原乘法判据、
  还原 Int32 位移退避、关掉 epoch 区间守卫、关掉 `submit` 校验，逐项实测红后再
  还原转绿。

### Fixed（DevEco 巡检批 12 · 早停收口 / 取消回收 / 路径根 / 打码边界）

- **BUG-58（`rx` `is_empty` 无早停，high）**：`rx/ops_conditions.mbt` 的 `is_empty`
  在首个值到达时结论就已确定（非空 ⇒ `false`），却只翻转标志位、不置 `stopped`、
  不调用 `interrupt`，一路把源读到底。对同步无限源（`iterate` / `repeat_infinite` /
  `cycle` / `unfoldr`）即 `while` 永不退出 —— 订阅 100% CPU 空转挂死；它还是
  BUG-43 早停家族里唯一漏网的操作符（`every` / `some` / `find` / `find_index` 已收口）。
  现自建 `interrupt` 通道，首值到达即 `next(false)` → 优先中断上游、无通道退回
  `dispose`，再 `complete`；`error` / `complete` 一并加 `stopped` 守卫。
- **BUG-59（失效锁回收忽略取消请求，medium）**：`rhop_task/task_store.mbt` 的
  `clean_stale_locks` 对 `cancel_requested = 1` 的过期锁任务仍按「未超重试 →
  `RETRY_PENDING`」处理，而 `claim_next` 过滤 `cancel_requested = 0` ⇒ 既永远领不到、
  也永远不落终态（僵尸任务，还白耗一次重试预算）。现回收时先判 `cancel_requested`：
  为真直接落 `CANCELLED`（清锁字段、写 `end_time`、不动 `retry_count`）；为假才走
  原有 `RETRY_PENDING` / `FAILED` 分支。
- **BUG-60（盘符根被削成 `C:`，medium）**：`rhop/transport_local.mbt` 的
  `normalize_path`（及 `monitor/watcher_js.mbt` 的同口径 `normalize_root`）注释承诺
  「保留 `C:/` 这类根形态」，实际把 `C:/` 削成 `C:` —— Windows 上 `C:` 是「C 盘当前
  目录」，归一化静默改了指向。现判盘符根（`len == 3` 且第 2 字符为 `:`）时不削，
  裸 UNC 前缀 `//` 也不再被削成 `/`。
- **BUG-61（`mask_value` 负数 keep 泄露原文，low）**：`rhop_task/task_secrets.mbt` 的
  `mask_value` 在 `keep < 0` 时 `len <= keep*2` 恒假、`take_prefix` 的 `n >= len`
  守卫失效，`get_view(end=负数)` 返回 `None` 后回落整串 ⇒ 打码函数原样吐出明文。
  现负数一律按 0 处理，`keep == 0` 直接返回全量打码形态（`***` / `***CIPHER***`）。

### Added（DevEco 巡检批 12）

- `test-suit/filter/interrupt_stop_test.mbt`：新增「`is_empty` 必须停止同步无限源」
  （修复前 120s 超时挂死）。
- `test-suit/rhop_task/task_store_test.mbt`：新增「已请求取消的任务在锁过期回收时
  必须落 `CANCELLED`（不得留僵尸）」（修复前 `RetryPending != Cancelled`）。
- `test-suit/rhop_js/transport_test.mbt`：新增 `C:/`、`E:\`、`C:` 三条 `normalize_path`
  盘符根断言（修复前 `"C:" != "C:/"`）；`monitor/watcher_js_wbtest.mbt` 把盘符根
  期望由 `C:` 更正为 `C:/` 并补 `E:\`。
- `test-suit/rhop_task/task_secrets_test.mbt`：新增「`mask_value` 负 keep 不得原样
  泄露」（修复前 `"secret-token***" != "***"`）。
- 变异对照（备份均落仓内 `temp/`、跑完即删）：分别把 `cancel_requested` 分支关掉、
  把 `is_drive_root` 恒置 false、把 `keep` 还原为未钳制值，逐项实测红后再还原转绿。

### Fixed（DevEco 巡检批 11 · 组合操作符终止收口 / 结果截断字节预算）

- **BUG-56（组合操作符终止后仍订阅/不中断第二个同步源，high）**：
  `rx/ops_composite.mbt` 的 `zip` / `amb` / `combine_latest` / `with_latest_from` /
  `sequence_equal` 都是「先订阅 a、再无条件订阅 b」，且终止时只 `dispose` 句柄：
  ① a 在订阅期就完成/报错（空源、同步错误）后 b 仍被订阅并被完整消费；
  ② 同步源在 `subscribe_fn` 返回前根本没有句柄可 dispose，终止时也不唤醒
  `interrupt` 通道 ⇒ `repeat_infinite` / `iterate` / `cycle` / `unfoldr` 在
  「结果已收口」的保护下空转到死，订阅永不返回（与 BUG-43/53 同族）。
  现新增 `stop_subscription`（先唤醒 interrupt 再 dispose），终止路径统一走它；
  并在 a 已收口/胜负已定后不再订阅 b。另按 Rx 语义补齐：
  `combine_latest` / `with_latest_from` 的「某源从未发值即完成 ⇒ 结果立即完成」。
- **BUG-57（结果截断按 UTF-16 码元当字节，medium）**：`rhop_task/task_queue.mbt`
  的 `encode_result` 用 `String::length()`（码元数）对比 `result_max_bytes`，再用
  `get_view(end=result_max_bytes)` 切片：① CJK 文本 1 码元 3 字节 ⇒ 预算最多被放宽
  3 倍；② 切点落在代理对中间时 `get_view` 返回 `None`，旧实现回落成**整段原文**
  塞进「截断摘要」，超限保护彻底失效。现新增 `truncate_utf8_head`：按 UTF-8 字节
  判、按字节裁，回退到字符边界后解码；摘要新增 `result_bytes`（码元数仍记在
  `result_chars`）。

### Added（DevEco 巡检批 11）

- `test-suit/composite/composite_termination_test.mbt`：8 例 —— zip 空 a 不消费 b、
  zip 配对耗中断同步 b、zip 同步无限 b 必须返回、amb 一方完成后不订阅 b、amb 同步
  无限 b 必须返回、combine_latest 空源即终止、with_latest_from 次源空即终止、
  sequence_equal 左源同步报错后不订阅右源。变异对照（分别关掉 interrupt 唤醒、
  以及 zip / amb / combine_latest / with_latest_from / sequence_equal 的订阅守卫）
  逐项实测红（`50 != 0` / `50 != 2`），还原后绿。
- `test-suit/rhop_task/task_queue_test.mbt`：2 例 —— CJK 结果截断按 UTF-8 字节预算
  （head ≤ 10 字节且不得回落整段），代理对边界不得切断、也不得回落整段。
  变异对照（还原旧的 `get_view` 码元切片）实测两例红，还原后绿。

### Fixed（DevEco T0r12 巡检批 10 · debounce 窗口 / element_at 负下标 / 日期校验 / watcher stop 竞态）

- **BUG-52（debounce 窗口不随新值重置，medium）**：`rx/ops_time.mbt` 的
  `debounce_on` 只在「没有在跑的定时器」时起表，新值只覆盖缓冲、不重排定时器 ⇒
  窗口不被延长，退化成「固定窗口尾值节流」（ms=10、值在 t=0/t=5 时旧实现 t=10 就
  吐值，真防抖应在 t=15）。现改为每次来值都 dispose 旧定时器并重排，并用 `gen`
  代号兜住「旧定时器已在 `Clock::advance` 的到期快照里、dispose 拦不住」的窗口。
- **BUG-53（element_at 负下标一路消费源，medium）**：`rx/ops_filter.mbt` 的
  `element_at` 命中判据只有 `pos == index`，`index < 0` 时永不成立 —— 有限源被整条
  消费完才发默认错误，同步无限源（iterate / repeat_infinite / cycle / unfoldr）上
  没有早停点，订阅永不返回（与 BUG-43 同族的空转）。现改为订阅即发
  `E::default()` 并返回空订阅，一个值都不取（与 `take(n<=0)` 口径一致）。
- **BUG-54（parse_iso 接受不存在的日期并静默滚动，medium）**：`rhop_task/task_models.mbt`
  只判 `dd <= 31`，`2026-02-30` / `2026-04-31` / 非闰年 `2026-02-29` 都会被
  `days_from_civil` 静默推成 3 月 2 日 / 5 月 1 日 / 3 月 1 日；受影响的是
  lock 过期时间、`scheduled_at` 这类 `iso_add_seconds` 往返生成的字段。现新增
  `is_leap_year` + `days_in_month`，按当月真实天数校验（闰年 2 月 29 日仍放行）。
- **BUG-55（native watcher stop 竞态：线程泄漏 + 后续 start 永久放弃，high）**：
  `monitor/watch_native_stubs.c` 的 `moonbit_watch_stop` 单发
  `CancelSynchronousIo`；线程落在「解析/派发事件」段（此刻没有在途 I/O）时打不断，
  随后重新阻塞进 `ReadDirectoryChangesW` ⇒ stop 等满 2s 超时、`g_active_threads`
  停在 1，且 `g_thread` 非 NULL 让 `moonbit_watch_start` 的「宁可不启动」分支把
  本进程后续所有 start 全部放弃（watcher 永久失效）。现改为：线程每轮进 I/O 前先
  检查 `g_stop_event`（stop 落在处理窗口时自觉退出）+ stop 走「有限轮 Cancel + 短等」
  （40×50ms ≈ 2s 预算，线程一进 I/O 就被打断）。

### Added（DevEco T0r12 巡检批 10）

- `test-suit/core/debounce_window_test.mbt`：3 例 —— 窗口必须由最新值重置
  （ms=10、t=0/t=5 → t=10 不得发射、t=15 才吐 [2]）；连续值只吐末值且窗口后移；
  完成时立即吐挂起值。变异对照（删 dispose + gen 守卫，复现旧实现）实测
  `[2] != []` 两例红，还原后绿。
- `test-suit/filter/element_at_negative_test.mbt`：3 例 —— `element_at(-1)` 不消费
  源（tap 计数必须 0）且立即发默认错误；正下标行为不变；越界仍发默认错误。
  变异对照（`if false && index < 0`）实测 `3 != 0` 红，还原后绿。
- `test-suit/rhop_task/parse_iso_calendar_test.mbt`：2 例 —— 拒绝 02-30 / 04-31 /
  06-31 / 非闰年 02-29 / 13 月；放行 2024-02-29、2000-02-29、01-31、12-31。
  变异对照（`days_in_month` 恒 31）实测 `Some(1772409600) != None` 红，还原后绿。
- `monitor/fs_native_wbtest.mbt`：两例既有回归锁（stop 零残留 / 换目录重启不泄漏）
  改为「有限等待后必须归零」——把「线程正在退出」与「线程泄漏」区分开，真泄漏仍打红。

### Fixed
（DevEco T0r11 巡检批 9 · 密文信封降级 + concat 错误终止 + 剪贴板失败原因）

- **BUG-49（不可解密文被当明文载荷返回，high）**：`rhop_task/task_queue.mbt` 的
  `TaskQueue::unseal` 对形如 fernet 信封（`{v, alg:"fernet", ct}`）但解不开的
  `payload_enc` 一律 fallthrough 到明文 JSON 解析 —— 信封本身是合法 JSON，于是
  「无主密钥 / 密文被篡改」都静默返回 `Ok(信封对象)`（native 目标无 `node:crypto`
  恒 BAD_TOKEN，问题必现）。现在只有 `MALFORMED`（不是 fernet 信封）回落明文；
  `BAD_TOKEN` / `NOT_JSON` 一律 Err；`crypto=None` 时仅在强信封特征下 Err。
- **BUG-50（concat/merge 源报错后不终止整链，medium）**：`rx/ops_composite.mbt`
  的 `concat` 把源 `on_error` 原样透传却不置停止态；源若随后（违约地）
  `on_completed`，仍会订阅 `other` 并在终止错误之后继续发射值。现在统一 fail
  闭包（置 done/stopped、释放源与 other、只转发一次错误），next/complete 加守卫。
- **BUG-51（剪贴板读失败原因恒为空，low）**：`rhop/clipboard.mbt` 的
  `CommandClipboardBackend::read` 失败时 `ignore(err)`，而 `read_clipboard`
  又在读后无条件清空 `last_read_reason` —— trait 文档承诺的「失败原因由
  `last_read_reason()` 承载」形同虚设。现在命令后端失败时写入 err/退出码，
  `read_clipboard` 改为读前清空（成功路径不变）。

### Added（DevEco T0r11 巡检批 9）

- `test-suit/rhop_task/task_queue_test.mbt`：不可解密密文信封（无密钥 / 篡改）
  必须 `Err`，修复前实测返回 `Ok({"v":1,"alg":"fernet","ct":"AAAA"})` 红。
- `test-suit/composite/composite_test.mbt`：`concat` 源 next→error→complete 后
  不得再订阅 `other`，修复前实测 `[1, 99] != [1]` 红。
- `test-suit/rhop_clipboard/clipboard_test.mbt`：命令后端读失败时
  `last_read_reason()` 必须非空，修复前实测为空串红。

### Fixed（DevEco T0r10 巡检批 8 · switch 完成时序 + 剪贴板尾部换行 + 同步版本收敛）

- **BUG-47（switch/switch_map 提前完成并丢值，high）**：`rx/ops_utility.mbt` 的
  `switch` 与 `rx/ops_transform.mbt` 的 `switch_map` 在外流 `complete` 时立即
  `dispose` 当前内层并 `complete()`。外流完成只代表「不会再有新的内层」，活跃内层
  必须跑完才完成整链（与 BUG-40 收口后的 `flat_map` 同口径）。旧实现下
  `switch(from_iter([subject]))` 会立刻完成，subject 之后的值被丢弃。现在改为
  `outer_done + 代际计数`：内层完成且外流已完成才 `complete()`；同步内层在
  subscribe 期间完成/报错时不登记过期订阅。
- **BUG-46（剪贴板尾部换行剥不掉，medium）**：`rhop/clipboard.mbt` 的
  `rstrip_crlf` 算出了 `end` 却返回 `text[:]`（整串），剥离分支等于空操作。
  PowerShell `Get-Clipboard -Raw` 的尾部换行因此被保留，与文档「只剥尾部 CR/LF」
  契约相反。现在返回 `0..end` 视图切片。
- **BUG-48（同步版本不收敛，medium）**：`rhop_task/task_store.mbt` 的
  `apply_task` 判 `rec.version > cur.version` 后走 `set_state`，而后者只做
  `version = version + 1`；对端版本跳跃时本地追不上，同一同步包重放仍判 `updated`
  而非 `ignored`，违背「按 version 收敛（新者胜）」与幂等契约。现在 `set_state`
  成功后把 `version` 单调抬到 `rec.version`（`WHERE version < ?`，只升不降）。

### Added（DevEco T0r10 巡检批 8）

- `rhop/clipboard_wbtest.mbt`（7 断言）：`rstrip_crlf` 必须剥掉尾部连续 CR/LF 且
  保留文本内换行。变异对照（仓内 `temp/` 备份 → 改回 `text[:]` → 跑 → 还原 → 删）
  实测红 `"hello\r\n" != "hello"`。
- `test-suit/composite/switch_outer_complete_test.mbt` 与
  `test-suit/transform/switch_map_completion_test.mbt`：外流同步完成后、内层仍活跃时
  不得提前 `complete`，内层值必须到达下游。修复前均实测 `1 != 0` 红。
- `test-suit/rhop_task/task_store_test.mbt` 扩展：`apply_task` 后 `version` 必须等于
  对端版本（3），同一新版本重放必须 `ignored`。修复前实测 `2 != 3` 红。

### Fixed（DevEco T0r9 巡检批 7 · 早停操作符中断同步无限源 + retry_failed 状态门禁 + 同步版本水位）

- **BUG-43（早停操作符挂死同步无限源，high）**：`rx` 的同步无限源
  （`iterate` / `repeat_infinite` / `cycle` / `unfoldr`）只能通过 `Observer.interrupt`
  通道跳出 `while` 循环，而此前**只有 `take` / `take_while` 接了这个通道**：
  `first(predicate)` / `contains` / `element_at` / `sample_first` / `take_until_data` /
  `every` / `some` / `find` / `find_index` 一律传 `interrupt: Ref::Ref(None)`，
  于是 `iterate(f, 0).find(x > 2)` 这类「文档里推荐」的用法订阅后 100% CPU 空转、
  `moon test` 永不返回。现在 9 个早停操作符都自建中断通道并在早停时调用它
  （异步源无该通道时退回 `dispose`），同时把各操作符向上游透传的
  `Ref::Ref(None)` 统一改为 `downstream.interrupt` —— 中断通道得以穿过
  `map` / `filter` / `tap` / `scan` 等中间层到达同步源（`rx/ops_*.mbt` 共 10 个文件）。
- **BUG-44（重试复活终态任务，high）**：`rhop_task/task_queue.mbt` 的
  `TaskQueue::retry_failed` 只判 `retry_count < max_retries`，随后用 `force=true`
  调 `set_state` 绕过流转校验 ⇒ **COMPLETED / CANCELLED 也能被改成 RETRY_PENDING**：
  已交付的结果会被重新领取、重复执行，一次 `retry_failed` 就能把「取消」整体推翻。
  现在非 `FAILED` 状态一律返回可诊断 `Err`，且库里状态与 `retry_count` 不被改动。
- **BUG-45（同步水位从不生效，medium）**：`rhop_task/task_sync.mbt` 的
  `pending_count` / `pending_tasks` 只做 `task_name NOT IN (SELECT task_name FROM
  _sync_log WHERE peer = ?)`，**从不读 `_sync_log.version`** —— 一条任务只要同步过
  一次，本端之后再更新（version 自增）也永远不再进入待同步包，对端库停在旧版本，
  与文件头「按 version 收敛成同样的库」的契约相反（水位列写进库却从未被读）。
  现在判据改为 `sync_log.version == 当前 version` 才算已同步：更新过的任务重新入包，
  `mark_synced` 推进水位后再归零。

### Added（DevEco T0r9 巡检批 7）

- `test-suit/filter/interrupt_stop_test.mbt`（10 例）：`iterate` / `repeat_infinite`
  + 9 个早停操作符 + 一条 `map` 中间层链路，断言都能在上游无限时正常返回并给出正确值。
  修复前 `moon test -p test-suit/filter` 100s 超时不返回（空转挂死，RED 实测）。
- `test-suit/rhop_task/retry_state_guard_test.mbt`（2 例）：`retry_failed` 对
  COMPLETED / CANCELLED 必须 Err 且不改库；顺带锁住「取消后领不到活」。
  修复前实测 2 例红（`已完成任务不得重试（应 Err）` / `已取消任务不得重试（应 Err）`）。
- `test-suit/rhop_task/sync_watermark_test.mbt`（1 例）：同步过的任务被本端更新后
  必须重新进入待同步；`mark_synced` 后 pending 再归零。
  修复前实测 `Ok(0) != Ok(1)` 红。

### Fixed（DevEco T0r8 巡检批 6 · cycle 空数组死循环 + flat_map 完成时序 + Subject 退订即时性 + file:// UNC）

- **BUG-39（空数组死循环，high）**：`rx/ops_haskell.mbt` 的 `Observable::cycle`
  用 `while !stopped && !finished { for v in values { ... } }` 实现：`values` 为空时
  循环体一次都不执行，既不发射也不置 `finished`；而 `take`/`take_while` 的 interrupt
  只能由 `next` 触发 ⇒ 订阅直接 100% CPU 空转、进程挂死（`Itor::cycle([])` 的契约是
  立即结束）。现在空数组先 `on_completed()` 再返回空订阅。
- **BUG-40（完成时序错误，high）**：`rx/ops_transform.mbt` 的 `flat_map` 在外流
  `complete` 时立刻向下游 `complete()`，但内层仍在跑：内层 `next` 是原样的下游 `next`
  （无守卫），挂在虚拟时钟上的 `timer` 到期后仍被转发 ⇒ `on_next` 出现在
  `on_completed` 之后；内层句柄也留在 `inner_subs` 里永不释放。现在改为
  `outer_done + active` 计数：外流完成且全部内层完成才 `complete()`，内层 `next` 加
  `stopped` 守卫。
- **BUG-41（退订被推迟一轮，medium）**：`rx/subject.mbt` 的
  `SubjectState::on_next / on_error / on_completed` 按 `observers.val.copy()` 快照直投，
  先订阅者在回调里 `dispose` 后面的观察者时，后者仍会收到本次值/终止信号。现在每次
  投递前用 `is_live(id)` 复核活体列表（终止路径的列表清空挪到派发之后，避免
  `is_live` 恒假导致终止信号丢失）。
- **BUG-42（UNC 退化成相对路径，medium）**：`rhop/transport_endpoint.mbt` 的
  `file_url_to_path` 只处理 `file:///abs` 与 `file://C:/x`，函数文档承诺的第三种形态
  `file://server/share` 被当成相对路径返回（`server/share/x.rhop`）—— 语义从网络共享
  变成进程 cwd 下的相对目录，与 BUG-24/25 的「UNC 保留 `//`」口径分叉。现在按
  authority 段判别：盘符照旧，`localhost` 折成本机路径，其余主机名前缀 `//`。

### Added（DevEco T0r8 巡检批 6）

- `test-suit/haskell/cycle_empty_test.mbt`：`cycle([])` 必须立即完成（修复前该用例
  45s 超时不返回，实测空转挂死）。
- `test-suit/transform/flat_map_completion_test.mbt`：外流先完成时，内层未跑完不得
  先发 `complete`，跑完后恰好一个值一次完成（修复前实测 `completes == 1`，期望 0）。
- `test-suit/core/subject_unsubscribe_test.mbt`：`on_next` 派发中途被退订的观察者
  不得再收到本次值（修复前实测 `1 != 0`）。
- `test-suit/rhop_js/transport_test.mbt`：补 `file://server/share/x.rhop` → 
  `//server/share/x.rhop` 与 `file://localhost/tmp/rhop` → `/tmp/rhop` 两条断言
  （变异对照把 `is_drive_prefixed` 改成恒 `true` 时实测红）。

### Fixed（DevEco T0r7 巡检批 5 · 失效锁重试预算 + 加密结果截断 + 终态取消语义）

- **BUG-36（重试预算永不消耗，high）**：`rhop_task/task_store.mbt` 的
  `SqliteTaskStore::clean_stale_locks` 回收过期锁时只换状态不动 `retry_count`，
  于是 `retry_count < max_retries` 恒成立 ⇒ `FAILED` 分支永远够不着：worker 反复
  猝死（锁一直过期）时任务被无限重领、永不落终态，`max_retries` 形同虚设。
  现在回收即消耗一次预算（`retry_count + 1` 随状态一起落库），预算耗尽转 `FAILED`。
- **BUG-37（密文截断 = 静默丢结果，high）**：`rhop_task/task_queue.mbt` 的
  `TaskQueue::encode_result` 在 `encrypt_result=true` 时**先封包再截断**，超限截的是
  Fernet 信封本身 ⇒ `back_info` 变成半截密文，`decrypt_verify` 一律 BAD_TOKEN，
  调用方既拿不到结果、也读不到 `truncated`/`truncate_hint` 标记（静默丢结果）。
  现在顺序固定为「明文 → 判超限 → 截断/包摘要 → 再按需封包」，截断摘要始终可解。
- **BUG-38（取消谎报成功，medium）**：`TaskQueue::cancel` 对 `COMPLETED`/`FAILED`/
  `CANCELLED` 落到兜底分支，只打 `cancel_requested` 就返回 `Ok(true)` —— 对一条
  永远不会再跑的任务「取消成功」是假承诺（调用方据此以为已取消，实际零效果）。
  现在终态一律返回可诊断 `Err`（与 `Requester::cancel` 的判据一致）。

### Added（DevEco T0r7 巡检批 5）

- `test-suit/rhop_task/task_store_test.mbt`：既有失效锁用例补 `retry_count == 1` 断言；
  新增「失效锁反复回收必须耗尽重试预算（无限重领 = 缺陷）」—— 第二轮回收后 `FAILED`
  且不再出现在可领队列（修复前实测 `retry_count` 恒 0、任务无限可领）。
- `test-suit/rhop_task/task_queue_test.mbt`：新增「加密结果超限：截断必须发生在明文侧
  （密文截断 = 解不开）」（修复前实测 `decrypt_verify.ok == false`）与「终态任务取消
  必须报错（不能谎报已取消）」（修复前实测返回 `Ok`）。

### Fixed（DevEco T0r6 巡检批 4 · 切流终止语义 + 单文件 watch 路径 + submit 落盘顺序）

- **BUG-32（内层错误未终止，medium）**：`rx/ops_transform.mbt` 的 `switch_map` 把内层
  `on_error` 原样透传，不置 `stopped`、不释放当前内层与外流 ⇒ 错误之后外流仍会继续
  订阅新内层并向下游发值（实测终止错误后仍收到 `20`）。现在统一走 `fail` 闭包：
  置 `stopped`、dispose 当前内层与外流、只转发一次错误；同步源订阅期即报错时补一次释放。
- **BUG-33（同源缺陷，medium）**：`rx/ops_utility.mbt` 的 `switch` 与 `switch_map` 同源
  （此前无任何测试覆盖）。现在同口径收口（`stopped` + dispose 当前/外流 + 单次 error）。
- **BUG-34（事件路径错位，medium）**：`monitor/watcher_js.mbt` 的 `watch_file` 对
  node `fs.watch` 文件回调的 `filename`（就是该文件 basename）再 `join_path` 一次，
  产出 `C:/dir/a.rhop/a.rhop` 这种不存在路径。现在抽出 `event_path_for(is_file, root, fname)`：
  单文件形态与 `fname` 为空时回落监控根，只有目录形态才拼接。
- **BUG-35（Err 与磁盘状态矛盾，medium）**：`rhop/requester.mbt` 的 `Requester::submit`
  先写 inbox 文件、后写镜像库 —— 重复 `task_id` 被乐观锁拒绝时，inbox 已被改写成新载荷的
  Pending v1（调用方拿到 `Err`，投递通道里躺着一条从未提交成功的消息）。现在写文件前
  先查重（可诊断文案含「已存在」），并在 upsert 失败分支回滚刚写的 inbox 文件。
- **清理**：`rhop/daemon.mbt` `run_once` 里的死语句 `self.rounds = self.rounds + 0` 删除。

### Added（DevEco T0r6 巡检批 4）

- `test-suit/transform/transform_test.mbt` 一把锁：`switch_map` 内层报错终止整链
  （修复前实测 `[20] != []`）。
- `test-suit/composite/switch_inner_error_test.mbt` 一把锁：`switch` 内层报错终止整链
  （修复前实测 `[2] != []`）。
- `monitor/watcher_js_wbtest.mbt` 一把锁：`event_path_for` 单文件 watch 不重复拼文件名
  （修复前实测 `"C:/dir/a.rhop/a.rhop" != "C:/dir/a.rhop"`）。
- `test-suit/rhop_business/requester_test.mbt` 一把锁：重复 `submit` 被拒时不得改写
  已投递的 inbox 信封（修复前 before/after 内容不等）。

### Fixed（DevEco T0r5 巡检批 3 · Rx 终止语义收口 + relay 轮询死循环）

- **BUG-26（Rx 终止语义）**：`rx/ops_utility.mbt` 的 `buffer_time_on` 在源 `on_error`
  后不停 tick 定时器，窗口到期仍 `next(chunk)`（终止后还有值），且 tick 每轮自我重排
  ⇒ 定时器永久空转。现在 error 时置 `stopped`、取消 timer、清空缓冲后再转发。
- **BUG-27（Rx 终止语义）**：`window_on` 同源缺陷，error 后仍会下发一个窗口子流。
  现在与 `buffer_time_on` 同口径收口，complete 分支也取消 timer。
- **BUG-28（内层错误未终止）**：`flat_map` 的内层 `on_error` 只转发、不置 `stopped`、
  不取消外流与内层订阅 ⇒ 错误后继续订阅并向下游发值（可收到多次终止错误）。
  现在统一走 `fail` 闭包：置 `stopped`、dispose 外流与全部内层、只转发一次错误
  （与 `switch_map` 契约对齐）。
- **BUG-29 / BUG-30（notifier 错误被吞）**：`skip_until` / `take_until` 把 trigger 的
  `on_error` 写成空回调，下游永远收不到终止信号（skip_until 值被永久丢弃、
  take_until 触发即停永不生效）。现在 trigger 错误直接下发并终止整条链，
  源 error/complete 分支同时 dispose trigger（顺带消除 trigger 订阅泄漏）。
- **BUG-31（轮询死循环，high）**：`rhop/relay.mbt` 端口文件轮询在 `catch` 分支里
  `continue`，跳过循环尾部的 `sleep_ms(50)` 与 `waited` 自增 ⇒ `while waited < 100`
  永真，5 秒超时永不触发 —— 端口文件出现半截 JSON 时 `start()` 100% CPU 死循环。
  现在解析失败一律回落 `Json::null()`（视为未就绪），每次尝试都走完睡眠与计数，
  错误文案带实际尝试次数；轮询体抽为 `relay_wait_port` 以便白盒测试。

### Added（DevEco T0r5 巡检批 3）

- `test-suit/core/core_test.mbt` 两把锁：`buffer_time_on` / `window_on` 源报错后停 tick。
- `test-suit/transform/transform_test.mbt` 一把锁：`flat_map` 内层报错终止整链。
- `test-suit/filter/filter_test.mbt` 两把锁：`skip_until` / `take_until` trigger 报错下发。
- `rhop/rhop_js_wbtest.mbt` 一把锁：`relay_wait_port` 坏端口文件不无限自旋
  （修复前实测直接挂死超时，修复后 150ms 内返回 `Err`）。

### Fixed（DevEco T0r4 巡检批 · Rx 终止语义与 Windows UNC 路径）

- **BUG-19（Rx 终止语义）**：`rx/ops_time.mbt` 的 `delay_on` 在源 `on_error`
  后只转发错误、不置 `stopped`，挂起的延迟 timer 到期仍会 `next` —— 下游在
  终止之后还能收到值。现在 error 立即终止并取消全部挂起 timer（延迟值丢弃）。
- **BUG-20（Rx 终止语义）**：`debounce_on` 的 error 分支不取消 timer、不清
  `last_val`，窗口到期后 `flush` 会把「终止前的值」补发出去。现在 error 时清空
  挂起值并取消 timer。
- **BUG-21（重复终止信号）**：`timeout_on` 在源报错后未取消超时 timer，推进时钟
  越过到期点会再发一次 `E::default()`，下游收到**两次**终止错误。现在 error
  取消 timer 并终止。
- **BUG-22（终止后仍吐值 + 定时器空转）**：`sample_on` 的 error 分支不停采样
  timer，终止后仍会吐出最近值，且 tick 每轮自我重排、永久空转。现在 error
  取消 timer 并终止。
- **BUG-23（状态污染）**：`BehaviorSubject::on_next` 在主题已终止后仍先写
  `current`，`value()` 会读到「终止之后从未发生过的值」。现在终止后整体忽略。
- **BUG-24（Windows UNC 路径）**：`rhop/transport_local.mbt` 的 `normalize_path`
  把 `\\\\server\\share` 转换后的 `//server/share` 折叠成 `/server/share`（当前
  盘根相对路径），共享介质路径整体错位。现在保留 UNC 前缀 `//`。
- **BUG-25（Windows UNC 路径）**：`monitor/watcher_js.mbt` 的 `normalize_root`
  同样的 UNC 折叠缺陷，事件路径与真实文件失配（seen 键比对、skip_existing
  重放都受影响）。现在与 rhop 同口径保留 `//`。

### Added（DevEco T0r4 巡检批）

- `test-suit/core/core_test.mbt` 五把 Rx 回归锁：`delay_on` 报错丢弃挂起值、
  `debounce_on` 报错不 flush、`timeout_on` 不重复报错、`sample_on` 报错停采样、
  `BehaviorSubject` 终止后不改写当前值（均实测修复前红、修复后绿）。
- `test-suit/rhop_js/transport_test.mbt` 与 `monitor/watcher_js_wbtest.mbt`
  各一把 UNC 前缀回归锁（`//server/share` 不被折叠）。

### Fixed（DevEco T0r3 巡检批 · monitor native 文件系统与 watcher）

- **BUG-12（functional）**：`monitor/fs_native_stubs.c` 的 `fs_write_atomic` 只建
  **一层**父目录（`CreateDirectoryW` / `mkdir` 单层），父目录缺多级时直接
  `FS_ERR_IO`；js 轨用 `mkdirSync(dirname, {recursive:true})` 可以写 —— 同一 API
  两轨行为分叉（BUG-10 的反向缺口）。现改为递归建目录（盘符根 / UNC / 连续
  分隔符 / 已存在目录都按「不失败」处理）。
- **BUG-13（memory safety + 平台一致性）**：同一函数的 Windows 分支在
  `_wfopen` 之后立刻 `free(wide_tmp)`，写失败路径再 `_wremove(wide_tmp)` ——
  **use-after-free**；且 rename 失败时直接返回、把 `<path>.tmp` 留在原地，
  而 POSIX 分支会 `unlink`。现在宽字符缓冲统一在函数出口释放，rename/写
  失败两个分支都清理 `.tmp`（顺带删掉重复构造的 `wide_tmp2`）。
- **BUG-14（cleanup）**：`moonbit_fs_stat` Windows 分支里的
  `GetFileTime(NULL, ...)` 占位调用与 `GetFileAttributesExW` 预检均为死代码
  （前者传 NULL handle 恒失败、返回值被 `(void)` 丢弃），删除；时间/大小仍
  来自 `BY_HANDLE_FILE_INFORMATION`。
- **BUG-15（watcher 事件正确性）**：`monitor/watch_native_stubs.c` 用固定
  `char full[1024]` 承接 UTF-8 路径，而中文路径字节数是宽字符数的 3–4 倍 ⇒
  `WideCharToMultiByte` 返回 0 时**仍派发 `path=""` 的事件**（静默假事件）。
  改为按真实所需字节数动态 sizing，转不出来就跳过该条事件；`WATCH_PATH_MAX`
  抬到 4096（宽字符与 UTF-8 两条边界各自留余量）。
- **BUG-16（FFI 所有权契约）**：`monitor/fs_native.mbt` 的五个 C 绑定标的是
  `#owned(...)`（=C 侧负责 decref），但 stub 从不 `moonbit_decref` ⇒ 每次调用
  泄漏一个 Bytes（`watcher_native.mbt` 的 `moonbit_watch_start` 同病）。同仓
  `rhop/rhop_fs_native.mbt` 调**同一批 C 符号**时标的是 `#borrow(...)`。现全部
  统一为 `#borrow(...)`。
- **BUG-17（字节流解析边界）**：`monitor/watcher_native.mbt` 解析 C 侧事件流时
  直接读 4 字节长度再按长度消费，缺「头 5 字节 + 载荷都在 `n` 内」的检查；
  记录被缓冲上限截断时会拿残留字节当长度/路径，派发乱码路径事件。现残缺
  记录直接停止本轮解析（宁可丢一条，不递假事件）。
- **BUG-18（fs 契约分叉）**：`fs_list_rhop` 旧 native 实现只按 `.rhop` 后缀
  匹配、不判类型，**以 `.rhop` 结尾的目录**会被当成待消费信封列出（js 轨
  `d.isFile()` 会排除）。现在 Windows 跳过 `FILE_ATTRIBUTE_DIRECTORY`，POSIX
  跳过 `DT_DIR` / `DT_LNK`（`DT_UNKNOWN` 退到 `stat` 判 `S_ISREG`）。

### Added

- `monitor/fs_native_wbtest.mbt` 三把 native 回归锁：多级父目录递归创建、
  rename 失败不留 `.tmp`、列目录跳过同名目录（BUG-12/13/18；前两条在修复前
  实测红、修复后绿）。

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