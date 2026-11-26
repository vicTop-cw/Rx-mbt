# T0r166 rx-mbt 源码审计报告（hunt.md `--source-code` 轨）

- 任务：T0r166 / 执行身份：workbuddy / 日期：2026-11-26 → 11-27
- 目标仓：`E:/IDEProjects/AI/rx-mbt`（MoonBit，四步门禁判绿）
- 方法：hunt.md `--source-code` 轨（源码审计两轨制），按 hunt-*.md 审计清单逐面过；
  hunt 纪律「可复现才立项」，发现不夸大不误报。

## 一、审计面

| 面 | 覆盖文件 | 结果 |
|---|---|---|
| C stub 内存安全 / 命令执行 | `rhop/rhop_fs_native_stubs.c`、`monitor/fs_native_stubs.c`、`monitor/watch_native_stubs.c` | **BUG-6 / BUG-7（high，已修）** |
| 任务执行白名单 / 协议解码 | `rhop_task/task_exec.mbt`（白名单 L60-86、native run_cli L400-463） | 解码全路径有界，安全 |
| 路径 / SQL | `rhop/mirror.mbt`、`rhop_task/task_store.mbt`、`rhop_task/task_sync.mbt` | SQL 参数化，无拼接；路径归一化（BUG-1~3 已修族） |
| 加密 | `rhop/cipher_gcm.mbt` 四件套（key/iv/tag/token） | **BUG-5 复核（high，OPEN）** |
| 中转 / 业务 | `rhop/relay.mbt` | **BUG-8（low，OPEN）** |
| CLI 入口 | `cmd/watch_server/main.mbt`、`cmd/watch_file_server/main.mbt` | **BUG-9（low，OPEN）** |
| 密钥扫描 | 全仓硬编码密钥 / token / 凭据 | 仓内源码干净；**远端配置发现 1 处（见观察项 O-2）** |
| 响应式 | `rx/subject.mbt` | 无发现 |

## 二、发现清单

| # | 位置 | 类别 | 严重度 | 状态 |
|---|---|---|---|---|
| BUG-6 | `monitor/fs_native_stubs.c` `moonbit_fs_list_rhop`（原 L180-300 区） | C 内存安全 + 功能性 | high | **FIXED**（本轮） |
| BUG-7 | `rhop/rhop_fs_native_stubs.c` `moonbit_cmd_run`（原 L38-359） | C 内存安全 + 功能性 | high | **FIXED**（本轮） |
| BUG-5 | `rhop/cipher_gcm.mbt` native FFI 短 key/iv | C 内存安全 + 可用性 | high | OPEN（复核确认，待 owner） |
| BUG-8 | `rhop/relay.mbt` L315（`/pkg` PUT 无上限 + token=None 零鉴权） | 资源 / 鉴权（MVP 语义） | low | OPEN（待产品决策） |
| BUG-9 | `cmd/watch_server/main.mbt` L23-35、`cmd/watch_file_server/main.mbt` L36-51 | CLI 健壮性 | low | OPEN（runtime error，非安全洞） |
| O-1 | moon 0.1.20261104 生成测试驱动 `cli_args[1]` 越界 | 工具链（非本仓） | 观察 | 仅记录 |
| O-2 | `git remote` origin URL 内嵌 oauth2 token | 安全卫生 | medium | 已报告，待 owner 轮换 |

## 三、发现详情

### BUG-6（high，FIXED）monitor native `moonbit_fs_list_rhop` 四病症

- ① 固定 65KB 栈缓冲无长度检查：约 5000 短名 / 330 长名条目即栈溢出（内存破坏）。
  最小例：340 × 204 字符 `.rhop` 文件名（JSON 总量 ≈70KB > 65536）→ 旧实现崩溃测试进程。
- ② 文件名未 JSON 转义：POSIX 下 `q"uote.rhop` 类名字产生非法 JSON → MoonBit 侧
  `monitor/fs_native.mbt` L106-108 静默 `Ok([])` → watcher 丢整目录（事件静默丢失）。
- ③ Windows 分支 `WideCharToMultiByte(..., 255, ...)` 固定缓冲：100 汉字（300 UTF-8 字节）
  文件名被截断 → 下游按错路径读失败（Windows-only 现形）。
- ④（加固）POSIX 分支 `st.st_mtv_sec` 笔误字段（不存在字段，该分支从未在 POSIX 编译过）
  + stat/exists/remove 三处以 `-1` 长度调 `MultiByteToWideChar` 假设 NUL 终止。
- 修法：双平台重写——动态增长缓冲、RFC 8259 最小集转义、宽字符→UTF-8 动态 sizing、
  显式真实长度、`st_mtim.tv_sec` 修正。协议与 `.mbti` 接口零变化。

### BUG-7（high，FIXED）rhop native `moonbit_cmd_run` 三病症

- ① Windows cmdline 固定 `char[4096]` 栈缓冲无边界检查：prog+args ≥ 4096 栈溢出。
  最小例：单个 5000 字符参数 → 旧实现内存破坏。**argv 经任务载荷可控**——能提交任务者
  可在 mcp-watcher 进程内越界写（安全相关）。
- ② argv 拼接无引号：`node -e "console.log('A && B; C')"` 单参数被 CreateProcessW 解析
  拆成多参数（不经 shell，非注入，但命令语义被破坏；含空格路径静默变错参数）。
- ③ 两平台输出只在进程退出后单次读取：子进程输出超管道容量（Windows 默认 4KB /
  POSIX 64KB）时子进程阻塞 write、父进程阻塞等进程 → 死锁 → 误报 "timeout"。
  最小例：`node -e "process.stdout.write('A'.repeat(200000))"` → 旧实现 30-60s 超时误报
  （默认 3600s 策略表现为挂一小时后报错）。
- 修法：cmdline 动态缓冲；按 CommandLineToArgvW 兼容规则逐参数加引号；等待期间并发
  非阻塞抽干管道（Windows PeekNamedPipe+ReadFile / POSIX O_NONBLOCK+read）；64MB 单流
  上限（超限只抽干不存：防子进程阻塞 + 防不可控命令无界内存）；POSIX `status` 初始化。
  协议 v2 与 "timeout" 哨兵不变，MoonBit 侧解码零变更。
- **在途缺陷小记**：本轮修复首版 `grow_char_buf` 倍增从 `cap=0` 起步（0×2 恒 0）死循环，
  第 2 次门禁 native 步 600s 超时（详见 §五 调试记录）；同轮定位修复，monitor 侧同型
  `jbuf_reserve` 补防御。

### BUG-5（high，OPEN）`cipher_gcm.mbt` 短 key/iv 越界 panic（复核确认）

- 复核结论：根因在 pub 低层 API（短 key/iv 输入下 native FFI 路径越界）；仓内业务调用
  路径（固定 32B key / 12B iv 构造）不触发，故不现场修。修法需改公共签名（semver
  breaking，影响下游 mcp-watcher；0.4.8 已明示「公共签名与 js 轨同形零变更」）
  → 需 owner 决策 0.5.0 方案。维持 OPEN。

### BUG-8（low，OPEN）relay `/pkg` PUT 无 body 上限 + token=None 零鉴权

- `rhop/relay.mbt` L315 内嵌 JS relay：pkgs 为内存 Map，PUT 无大小上限；`tok` 为空时
  跳过鉴权分支。默认 host 127.0.0.1 回环 + 参考实现 vools 同语义（MVP 设计）。
- 风险面：配置将监听地址设为回环外且 token=None 时，任意客户端可无限写入内存 Map
  （DoS）+ 任意读写 pkg。本轮不修（需产品决策是否拒收/限流）。

### BUG-9（low，OPEN）watch_server 系 CLI flag 末参越界

- `cmd/watch_server/main.mbt` L23/26/29/32/35 与 `cmd/watch_file_server/main.mbt`
  L36/39/42/45/48/51：flag 为最后一个参数时 `args[i+1]` 下标越界 → runtime error
  （index out of range）进程退出。健壮性问题（友好报错优于崩溃），非安全洞。

### 观察项（不立项）

- **O-1 工具链**：moon 0.1.20261104 生成的 native 测试二进制**无参直接执行**时，
  驱动 `moonbit_test_driver_internal_native_parse_args` 读 `cli_args[1]` 越界立即
  PanicError（生成代码特性；`moon test` 恒以 `file:start-end/...` 传参，不受影响）。
  直接执行上下文验证须带参（`task_exec_test.mbt:0-4`）。
- **O-2 远端配置**：`git remote` 的 origin URL 明文内嵌 oauth2 token
  （`https://oauth2:<token>@atomgit.com/...`）。违反本仓「禁止硬编码 token」安全底线，
  且该 token 已随远端配置扩散 → 建议 owner 轮换 token 并把远端 URL 改为无凭据形式
  （push 时经环境变量 token）。本轮 push 已改用环境变量 token，未复用内嵌 token。

## 四、回归用例

| 用例 | 位置 | 覆盖 |
|---|---|---|
| `fs_list_rhop: 340 个长名文件不溢出` | `rhop/rhop_native_wbtest.mbt`（追加） | BUG-6① |
| `fs_list_rhop: 特殊字符文件名回环` | 同上（追加；POSIX 专属部分 Windows 跳过） | BUG-6②③ |
| `cmd_run ① argv 含空格单参数` | `test-suit/rhop_task/task_exec_native_test.mbt`（新建） | BUG-7② |
| `cmd_run ② 200KB 大输出不死锁` | 同上 | BUG-7③ |
| `cmd_run ③ 5000 字符长参数不溢出` | 同上 | BUG-7① |

新增 5 用例全部加 native 目标门控（`test-suit/rhop_task/moon.pkg` 一行；
wbtest 2 例沿用 `rhop/moon.pkg` 既有 native 门控）。

## 五、门禁验证读数（前后对照）

| 轮次 | check | wasm | js | native | 备注 |
|---|---|---|---|---|---|
| P2 轮（修前基线，2026-11-26） | PASS 0 errors | 638/638 | 893/893 | 675/675 | 旧 C stub |
| 本轮第 1 次 | PASS | 638/638 | 893/893 | **FAIL**（append_arg 首版丢字符 bug，7.3s 快速失败） | 当轮修复 |
| 本轮第 2 次 | PASS | 638/638 | 893/893 | **FAIL**（native 步 600s 超时，`rhop_task.blackbox_test.exe` exit 143） | 定位 `grow_char_buf` cap=0 死循环 |
| 本轮第 3 次（最终，2026-11-27） | **PASS 0 errors** | **638/638** | **893/893** | **680/680**（675+5 新回归） | **全绿，failed 0** |

### 第 2 次门禁挂死调试记录（审计轨迹）

1. 症状：native 步 600s 超时，挂死点 `rhop_task.blackbox_test.exe`（根包 blackbox 测试，
   内 4 用例中 2 例真实 spawn `echo` 产生输出）。
2. 取证链：直接执行该二进制（1.5s 无测试输出 panic，exit 127，user time 0.03s 排除 CPU
   忙环）→ 带门禁 PATH 复跑（同 panic，排除 PATH）→ 二进制字符串扫描（确认含哪 4 用例）
   → C 探针（链接生产 stub + moon 运行时，三路测量）→ 运行时源码核对
   （`moonbit_make_bytes(0)` 合法对象，0 字节路径安全）→ 读生成驱动源码
   （锁定无参 panic = `cli_args[1]` 越界，O-1；挂死点 = `grow_char_buf` 首字节增长）。
3. 根因：`grow_char_buf` 倍增 `ncap*=2` 从 0 起步恒 0 → 子进程一产生输出即死循环，
   C 函数永不返回 → 测试进程存活至 600s 被杀。
4. 修复：倍增从非零基数（64）起步；monitor 侧同型 `jbuf_reserve` 同补防御（其调用方
   初值 cap=4096，非触发点，纯防御）。
5. 验证：第 3 次门禁四步全绿；带参直接执行 `task_exec_test.mbt:0-4` 4 用例全绿。

## 六、发布记录

- CHANGELOG：`[0.4.8]` 段追加 T0r166 审计轮 Fixed / Verification / Security 条目。
- 台账：`memory/bugs.md` 追加 BUG-6/BUG-7 FIXED 条目（含小记）、BUG-5 复核小记、
  BUG-8/BUG-9 OPEN 条目。
- 提交：`bfb7e94 feat: v0.4.8 —— native SQLite 真实现（P2）+ T0r166 源码审计轮修复（台账 BUG-6/7）`
  （68 files，全树发布：含 P2 轮未提交的 native SQLite 工作 + 本轮审计修复）。
- tag：`v0.4.8`（注解 tag）。
- push：atomgit origin，main + v0.4.8，Git Hooks PASSED（环境变量 token）。

## 七、缺口与风险

1. **BUG-5（high）未修**：breaking API 需 owner 决策 0.5.0 方案；当前业务路径不触发。
2. **POSIX 分支本机未编译**：两个 C stub 的 POSIX 侧正确性靠读码 + 同型防御保证
   （本机 Windows + MSVC 只编译 Windows 分支）；WSL lane 可作后续验证面。
3. **vendor 导入库路线 WSL 不可链接**：已知边界（`sqlite/moon.pkg` 头注已标注）。
4. **O-2 远端 token**：origin URL 内嵌 token 待 owner 轮换；仓库历史/配置中的扩散面
   需 owner 评估。
5. **BUG-8/9（low）OPEN**：MVP 语义 / CLI 健壮性，见台账。
6. 本轮门禁为 Windows 单机读数；js 轨 893 含 relay 真实起停（os.tmpdir 存在性断言，
   第 1 次门禁已验证无并行竞态误红）。
