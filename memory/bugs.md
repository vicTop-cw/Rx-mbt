## 记账规则（沿用 FIST-Mbt 口径：抬头状态位 + 叙述面只追加）

- **抬头文法**：`## BUG-n [ISO 时间] [critical|high|medium|low] 状态 [→BUG-m]`；
  状态闭集 = `OPEN` / `FIXED` / `DUPLICATE` / `FALSE_POSITIVE`。
- **FIXED 必须有小记点名**：`### FIXED(<日期 轮次> / BUG-a, BUG-b …)` 写清改了哪个真源、哪条锁钉住。
- **叙述面只追加**：条目正文 / 小记 / 报告一律只追加，不改历史。
- **判据不许自证**：状态只从抬头反解，不数小记条数。

---

## BUG-1 [2026-10-30T04:30:00Z] [high] FIXED
- summary: rhop js · `from_filesystem_with(skip_existing=true)` 在 Windows 上不生效 —— `seen` 集合的路径键分隔符口径不一致，订阅前已存在的 `.rhop` 会被重放
- detail:

  **现象**：`skip_existing=true` 时，订阅前目录里已存在的 `.rhop` 信封仍被投递（重放历史信号）。

  **定位**：`rhop/rhop_js.mbt` 里 `seen` 集合的两个来源用了不同分隔符口径：

  - 订阅时种子：`ffi_list_files`（L176）用 node `path.resolve(dir, n)`，Windows 下产出**反斜杠**绝对路径；
  - 运行期事件：`@monitor.watch_folder` → `monitor/watcher_js.mbt:48 join_path` 产出**正斜杠**路径
    （本例为 `C:\...\dir/old-1.rhop` 这种混合形态，因为传入的 `dir` 是 `mkdtemp` 的原始 Windows 路径）。

  两者直接 `contains` 比对必然不等 ⇒ 已存在项被当成新项重放。

  **最小复现**（纯 node，不依赖 MoonBit）：
  ```
  dir = mkdtemp(os.tmpdir())                                  # Windows: C:\Users\...\Temp\rhop-entry-skip-XXXX
  ffi_list_files   = path.resolve(dir, 'old-1.rhop')         # "C:\...\rhop-entry-skip-XXXX\old-1.rhop"   反斜杠
  watch ev.path    = join_path(dir, 'old-1.rhop')            # "C:\...\rhop-entry-skip-XXXX/old-1.rhop"  正斜杠
  seen.contains(ev.path) = false  ⇒ 重放
  ```

  **为什么是 Windows-only**：Linux/WSL 下 `resolve` 与 `join_path` 都产出 `/`，键能对上 ⇒ 测试会绿。
  ⇒ **「WSL 绿不能代表 Windows 绿」的又一实例**（与 BUG-9 / C2 报告 Q1 同族）。

  **影响面**：fist-mbt 的 `src/ops/ops_commissar.mbt:215` 正走这个入口且传 `skip_existing=true`
  ⇒ Windows 上政委 watch 会重放历史信号。

  **反证（证明病灶在 `ffi_list_files` 而非测试）**：`RhopWatcher::skip_existing`（`rhop/watch.mbt:313-323`）
  用 `join_shared(dir, name)`（`transport_local.mbt:106`，内部已 `normalize_path`）预填 `seen`，
  所以它自己的 skip_existing 用例是绿的 —— 只有 `from_filesystem_with` 这一支不一致。

- evidence:
  - 回归锚：`test-suit/rhop/rhop_entry_points_test.mbt:191`（`rhop-entry · from_filesystem_with(skip_existing=true) 不重放已存在项`）。
    修前 `Total tests: 172, passed: 171, failed: 1`，唯一红就是这格；修后 `172 / 172 / 0`；全仓 `860 / 860 / 0`。
  - 反变异：把 `seen_key` 退化为 identity（回到原始比较口径）⇒ 同一格**必须重红**（实测 `171 / 1`）；还原后复绿。
  - 平台对照：Linux 下不触发（分隔符口径天然一致）。
- reported_by: lead（FIST-Mbt T0r4 · rx-mbt 仓）

### FIXED(2026-10-30T04:30:00Z / BUG-1)

**修法**：不在两个生产端各改一套，而在 `seen` 集合的**比较边界**统一归一化 ——
新增私有 `fn seen_key(path) = normalize_path(path)`（复用同包既有工具 `transport_local.mbt:76 normalize_path`，
把 `\`→`/`、折叠重复斜杠、去尾斜杠），在三处过一遍：事件处理的 `contains` / `add`、
`seed_seen_from_listing` 的 `add`。这样无论 `shared_path` 本身是 `/` 还是 `\` 形态、无论哪个来源产的路径，
落进 `seen` 的键都同口径。

**改动面**：仅 `rhop/rhop_js.mbt`（+16 / −3），未碰 `moon.mod`、`rhop/moon.pkg`、其它包；
`seen_key` 是 private，`.mbti` 对外接口零变化。

**与既有实现对齐**：`RhopWatcher::skip_existing` 的种子侧已用 `join_shared`（内部 `normalize_path`），
本次把 `from_filesystem_with` 的种子侧与事件侧也统一到同一条 `normalize_path` 口径，两条实现路径从此一致。

**未修的同族隐患（另立单）**：`rhop/watch.mbt` 的 `handle_event` 把未归一化的 `ev.path` 直接喂
`process_file` / `seen` 比对，而种子侧用 `join_shared` 产 `/` 键；现有 skip_existing 用例只走
`process_file(join_shared(...))` 的同步路径，没触发事件分支，故未暴露。根治建议：`handle_event` 前做
`normalize_path`（或让 `RhopWatcher::new` 归一化 `path`）。
另：`join_path` 对「根以 `\` 结尾」的分支仍返回反斜杠（其注释声称统一 `/`），属既有缺陷，本次以边界归一化规避、未触碰。

## BUG-2 [2026-11-21T01:00:00Z] [high] FIXED
- summary: rhop watch  RhopWatcher 事件侧 seen 键口径失配 —— `handle_event` 喂未归一化 `ev.path`，Windows 混合分隔符路径下 skip_existing=true 重放订阅前已存在项（BUG-1 同族，BUG-1 小记 :64-67 点名的「另立单」项）
- detail:

  **现象**：BUG-1 只根治了 `from_filesystem_with`（rhop_js.mbt）那条实现路径；
  `RhopWatcher`（watch.mbt）这条路径的事件侧仍在裸比较——`process_file` 的
  `seen.contains(path)` / `seen.add(path)` 用原始路径，而种子侧 `seed_seen` 用
  `join_shared`（内部 normalize_path）产 `/` 键。Windows 下监控根以反斜杠传入时
  （mkdtemp / 常见 Win32 目录句柄均为反斜杠形态），事件路径为 `C:\dir/old-1.rhop`
  混合形态，种子键为 `C:/dir/old-1.rhop` —— 比对必然失配 ⇒ skip_existing=true
  时订阅前已存在的 `.rhop` 被重放。

  **未暴露原因**：现有 skip_existing 用例只走 `process_file(join_shared(...))`
  的同步路径，未触发事件分支。

- evidence:
  - 回归锚：`rhop/rhop_js_wbtest.mbt`「RhopWatcher 事件侧：混合分隔符路径不重放已存在项」（种子 1 键 → 事件（混合形态）→ seen 仍 1、bad=0；正向对照新文件入账 seen=2）。
  - 全仓 js 门 893/893/0（2026-11-21；修复前该用例必红）。
  - Linux 不触发（分隔符天然一致），Windows 必触发。

- reported_by: 助手（BUG-1 小记点名 + 「bug 优先」盘点）

### FIXED(2026-11-21 / BUG-2)

**修法（边界归一化，不动构造侧）**：`handle_event` 在喂 `process_file` 前先
`normalize_path(ev.path)`（复用同包 `transport_local.mbt` pub 工具），与种子侧
`join_shared` 的 `/` 键同口径；`process_file` 本体不动（同步入口语义保持「按调用方
给的路径处理」）。刻意不选 `RhopWatcher::new` 构造侧归一化：构造侧只管根、管不住
上游拼接的事件路径，边界归一化一处覆盖所有事件来源。

**种子键真源连带根治**：`join_shared`（transport_local.mbt）此前只归一化 filename、
root 原样拼接——根以 `\` 结尾时种子键本身产出 `C:\dir\/x` 的 `\/` 混合形态（即使
事件侧归一化也对不上）。现 root 先过 `normalize_path`，任何根形态都产 `/` 拼接结果。

**改动面**：`rhop/watch.mbt`（handle_event 边界）、`rhop/transport_local.mbt`
（join_shared root）；未碰 moon.mod / moon.pkg / `.mbti` 对外接口。

## BUG-3 [2026-11-21T01:00:00Z] [medium] FIXED
- summary: 路径拼接  join_path 根尾反斜杠分支原样产出反斜杠路径（三处实现：rhop_js / rhop_native / monitor watcher_js）＋ rhop_native seen_key 的 `replace(old="\\",new="/")` 只换首个反斜杠，多段 Windows 路径漏归一化
- detail:

  **现象**：三处 `join_path` 注释均声称「统一 `/` 分隔」，但「根以 `\` 结尾」分支
  `root + fname` 原样拼出反斜杠路径（`C:\dir\` + `x.rhop` → `C:\dir\x.rhop`），
  与下游 seen 键比对口径相悖（BUG-1 修复时以 seen 边界归一化规避、未触碰本缺陷，
  BUG-1 小记 :68 有载）。

  **连带**：rhop_native 的 `seen_key` 用 `path.replace(old="\\", new="/")` ——
  replace 只换**首个**反斜杠，多段 Windows 路径（`C:\a\b\x.rhop`）漏归一化为
  `C:/a\b\x.rhop`，与 js 侧 seen_key（normalize_path）口径不一致。

- evidence:
  - 回归锚：`monitor/watcher_js_wbtest.mbt`（join_path 六形态 + normalize_root）、
    `rhop/rhop_js_wbtest.mbt`（join_path + join_shared 根尾反斜杠）、
    `rhop/rhop_native_wbtest.mbt`（native join_path + seen_key 多段反斜杠）。
  - js 门 893/893/0、native 门见 BUG-4 小记读数（2026-11-21）。

- reported_by: 助手（BUG-1 小记点名 + 盘点）

### FIXED(2026-11-21 / BUG-3)

**修法**：三处 `join_path` 统一改「根先归一化再拼接」（normalize_path(root) → 尾
`/` 判定 → 拼 `/` + fname），任何根形态（`C:\dir\` / `C:/dir/` / `C:/dir` /
`C:\dir` / `/`）都产出 `/` 拼接结果。monitor 不依赖 rhop 包，新增本地
`normalize_root`（与 transport_local normalize_path 同口径本地实现）；fname 为空时
事件路径 = 监控根本身，同样归一化（watcher_js 事件下发点兜底）。
rhop_native `seen_key` 弃 replace 改 `normalize_path`，与 js 侧同口径。

**改动面**：`rhop/rhop_js.mbt`、`rhop/rhop_native.mbt`（join_path + seen_key）、
`monitor/watcher_js.mbt`（normalize_root + join_path + 事件路径兜底）；
`monitor/moon.pkg`、`rhop/moon.pkg` 各挂一条 wbtest 目标门控。

## BUG-4 [2026-11-21T01:00:00Z] [low] FIXED
- summary: test-suit/_q3only k4「gcm_tag 分步中间量」诊断残留恒红 —— 测试侧带病：fa 构造 1:1 拷贝了旧 gcm_tag 的 32 位 Int 移位 mod 32 回绕缺陷 + 末尾 fail() 自述「诊断完删除」未删；native GHASH 实现无罪
- detail:

  **现象**：native 全量门 666/667，唯一红点 k4：step4 断言 ghash 中间量
  `b79be1f1... != c83f1287...`。

  **诊断（node 独立 GHASH 参考实现对拍，temp/ghash_ref.js）**：
  ① 正确布局（ct16 ‖ len 块 0^15‖0x80）ghash = c83f1287（= 测试常量 = k3 直调锚点）；
  ② k4 实际喂入的坏布局（`bits >> (8*(7-k))` 移位回绕使 fa[27] 误写 0x80，len 块双
  0x80）ghash = b79be1f1 —— **与 native 输出逐位一致**。
  ⇒ native @rp.ghash 对坏输入算出了正确答案，实现无罪，测试带病。

  **病理**：k4 是 2026-11-19 GCM 修复轮（d2198d8）的诊断测试，1:1 拷贝当时 gcm_tag
  内部逻辑——连同当时尚未修的移位回绕缺陷一并拷入；同轮 gcm_tag 已修（改移位链推
  长度块，见 cipher_gcm.mbt :407 注释），k4 未同步且末尾 fail()（自述「诊断完删除」）
  残留。k3 已用正确布局覆盖 ghash 直调多块回归锚。

- evidence:
  - node 参考对拍：正确布局 c83f1287 / 坏布局 b79be1f1，坏布局 == native 实际输出。
  - 数学闭环：authoritative tag(38626429…) ⊕ E(J0)(f05d76ae…) = c83f1287，坏布局
    中间量若为真则 k2/k3 终值锚不可能绿。
  - 修后 q3only 6/6、全量 native 门 667/667/0、js 门 893/893/0（2026-11-21）。

- reported_by: 助手（「bug 优先」盘点，native 全量门红点）

### FIXED(2026-11-21 / BUG-4)

**修法（测试侧三处，实现零改动）**：① fa 构造弃 `bits >> (8*(7-k))` 移位循环，
改 `fa[cp+15] = 0x80` 直写（与 k3 直调布局同形，根除回绕坑）；② 末尾诊断
`fail()` 按其自述转为 `assert_eq(bytes_hex(tag_direct), bytes_hex(tag_manual))`
常驻断言（gcm_tag 直调 == 手工链，补 k3 之外的直调锚）；③ 注释转正说明病理。
实现面（cipher_gcm.mbt）零改动。

**回归锚终态**：k1（kat_v1 GHASH 链）/ k2 / k3（ghash 直调多块）/ k4
（gcm_tag 直调==手工链）四锚全绿；_q3only 保持 native-only 门控。
**注**：`test-suit/_q3only/` 被 .gitignore:71 刻意排除（本地诊断区，git ls-files 为空），
k4 修复仅存本地工作树、不入库；远端克隆不含该目录，native 全量门以本地跑数为准。

## BUG-5 [2026-11-25T00:00:00Z] [high] FIXED
- summary: `rhop/cipher_gcm.mbt` 的 native FFI 路径在短 key / 短 iv 输入下越界 panic（内存安全 + 可用性）
- detail:

  **现象**：native 目标下用长度短于规范要求的 AES key（<16B）或 GCM IV（<12B）调
  `gcm_tag` / seal-open 路径时，FFI 侧按固定长度读写字节，越界访问 ⇒ runtime panic；
  js 目标无此形态（js 走纯 MoonBit/JS 实现，无裸指针越界）。

  **影响面**：调用方传入异常长度参数时不是拿到确定性错误码，而是进程级崩溃 ——
  对 MCP server 这类长驻进程即 DoS 面；同族形状（「外部输入长度未校验就交给定长 FFI」）
  是本仓 BUG-133「把 C 侧裸指针当 MoonBit 对象回传」的同源家族（一个是回传方向、
  一个是入参方向），值得在同一条修复轮里一并复查 rhop 全部定长 FFI 边界。

  **建议修法**：在 native 分支入口加长度闸（key 必须 ∈ {16,24,32}、IV 必须 ≥12B 且
  符合所选模式），不满足时返回确定性 `Err`/false 而非进 FFI；补 native 白盒锁
  （短 key、短 iv 各一格断言「返回错误而非 panic」），并加变异对照（删长度闸必红）。

- evidence:
  - 来源：FIST-Mbt BugHunter 自驱狩猎 2026-11-24 第 7 条（唯一非本仓发现，归属兄弟仓
    rx-mbt）；通过 triage-validation 7-Q 门。原始报告：
    `E:/IDEProjects/AI/FIST-Mbt/reports/2026-11-24-bughunter-selfhunt-findings-report.md`
  - ⚠️ **证据等级**：本轮入账人（freebuff）**未直读 rx-mbt 源码逐行复核**，上表形态描述
    转述自该报告；修单开工前须由执行者重跑最小复现核实「panic 发生在哪一层、
    native/js 是否真分叉」，再定修法（与本仓 BUG-652~657 均已逐行直读不同，
    此条按报告口径入账）。
  - 归属：rx-mbt（远程 https://github.com/vicTop-cw/RX-MBT ），本仓 `moon.mod` 依赖
    `@rx.*`（见 AGENTS.md「同族一源库（rx-mbt）」节）。

- reported_by: freebuff（入账）；原始发现者：BugHunter 自驱狩猎子代理

### 复核(2026-11-26 / T0r166 rx-mbt 源码轨，逐行直读)

**结论：本条成立，根因确认并细化 —— 业务路径安全，不安全面是 pub 低阶 API。**
- 确认：`cipher_gcm.mbt` 的 `gcm_seal` / `gcm_tag` / `aes256_key_expand` /
  `aes256_encrypt_block`（均 pub）对 key/iv/block 直接下标取值，key<32B / iv<12B /
  block<16B 时 MoonBit 容器下标越界 → runtime error（panic）；`gcm_open` 有 iv/tag
  长度闸但**无 key 闸**（短 key 同样 panic）。
- 细化：业务路径（`RhopCipherAesGcmNative::encrypt/decrypt`）走 `derived_key32()`
  （PBKDF2 恒 32B）+ `random_iv()`（恒 12B），天然安全；不安全面是对外暴露的
  pub 原语被直接传参时。
- **未当场修原因**：正解需把 pub 签名 Result 化（或加安全包装 + 废弃旧签名）→
  semver breaking，影响下游 mcp-watcher（0.4.8 明示「公共签名与 js 轨同形零变更」）
  → 需 owner 决策 0.5.0 方案。维持 OPEN。

## BUG-6 [2026-11-26T00:00:00Z] [high] FIXED
- summary: monitor native `moonbit_fs_list_rhop`（C stub）四病症：①固定 65KB 栈缓冲无长度检查（约 5000 短名 / 330 长名条目即栈溢出）②文件名未 JSON 转义（POSIX 特殊字符名 → 非法 JSON → MoonBit 侧静默 Ok([])，watcher 丢整目录）③Windows 分支 255 字节固定缓冲截断长中文文件名 ④POSIX 分支 `st_mtv_sec` 笔误字段（从未在 POSIX 编译过）
- detail:

  **位置**：`monitor/fs_native_stubs.c` `moonbit_fs_list_rhop`（原 L231-341）；
  消费链 `rhop/rhop_native.mbt` `from_filesystem` 轮询循环 + `monitor/fs_native.mbt`
  `fs_list_rhop_impl`（JSON parse 在 :106-108）。

  ① `char json[65536]` 无长度检查累加 → 栈溢出（内存破坏；MSVC /GS 下 abort，
  理论可被利用）。可达面：共享目录的 .rhop 文件由 watcher 每轮枚举——能写共享
  目录的对端/攻击者可让 watcher 进程崩溃（DoS）。
  ② 文件名直接拼 JSON 数组无转义：POSIX（WSL/Linux）下含 `"` `\` 控制字符的文件名
  合法 → 产出非法 JSON → `@json.parse` 失败**静默返回 Ok([])**（比报错更隐蔽：
  watcher 丢该目录全部文件、无日志）。Windows NTFS 非法字符集下不可现形，但
  WSL 轨是本仓支持面（test_all.sh 有 WSL lane）。
  ③ Windows 分支 `WideCharToMultiByte(..., utf8_name, 255, ...)` 固定 255 字节：
  255 宽字符 ≈ 765 UTF-8 字节（CJK）→ 长中文名截断 → 下游按错路径读失败。
  ④（加固，非独立发现）`fs_stat` / `fs_exists` / `fs_remove` 以 `-1` 长度调
  `MultiByteToWideChar`，假设 FFI 入参 NUL 终止（潜在越界读）→ 改显式真实长度
  + 手工补 NUL；④ 顺带修 `fs_stat` POSIX 分支 `st.st_mtv_sec` 笔误
  （不存在字段，POSIX 分支从未编译 → 改 `st.st_mtim.tv_sec`）。

- evidence:
  - 回归锚：`rhop/rhop_native_wbtest.mbt`「fs_list_rhop: 340 个长名文件不溢出」
    （340 × 204 字符名 → JSON 总量约 70KB > 旧 65536；修前栈溢出崩溃测试进程，
    修后 340/340 全量返回）+「fs_list_rhop: 特殊字符文件名回环」（100 汉字
    长名回环 + `q"uote.rhop` 回环；后者仅 POSIX 可创建，Windows 创建失败跳过）。
  - 全量门读数：见 CHANGELOG [0.4.8] T0r166 审计轮条目。
- reported_by: workbuddy（FIST-Mbt T0r166 源码审计轨）

### FIXED(2026-11-26 / T0r166)

**修法**（`moonbit_fs_list_rhop` 双平台分支重写）：① 动态增长缓冲（realloc 倍增，
固定栈缓冲退役）；② RFC 8259 最小集转义（`"`→`\"`、`\`→`\\`、控制字符→`\u00XX`）；
③ 宽字符→UTF-8 按真实长度动态 sizing；语义不变（目录不存在 → 空字节 → MoonBit 侧
经 fs_stat 判「不存在」；目录存在但空 → `[]` → Ok([])）。④ stat/exists/remove
三处显式长度 + fs_stat POSIX 笔误修正。
**改动面**：仅 `monitor/fs_native_stubs.c`（C stub；`.mbti` 接口与 MoonBit 侧
协议零变化）。

**小记（2026-11-27）**：本轮修复的动态缓冲倍增 `jbuf_reserve` 补了 `cap=0`
防御（与 BUG-7 在途缺陷同型；本处调用方初值 cap=4096，非触发点，纯防御）。

## BUG-7 [2026-11-26T00:00:00Z] [high] FIXED
- summary: rhop native `moonbit_cmd_run`（C stub）三病症：①Windows cmdline 固定 char[4096] 栈缓冲无边界检查（prog+args ≥ 4096 栈溢出）②argv 拼接无引号，含空格参数被 CreateProcessW 解析拆分（子进程收到错误 argv）③两平台输出只在进程退出后读取 → 子进程输出超管道容量（Windows 默认 4KB / POSIX 64KB）死锁到超时，误报 "timeout"（默认 3600s 策略表现为挂一小时后报错）
- detail:

  **位置**：`rhop/rhop_fs_native_stubs.c` `moonbit_cmd_run`（原 L38-359）；
  消费链 `rhop_task/task_exec.mbt` `run_cli`（native 分支，协议 v2 解码 L400-463）
  → mcp-watcher command action / watch 任务命令执行。

  ① Windows 分支把 prog+args 无长度检查累进 `char cmdline[4096]` → 栈溢出
  （内存破坏；argv 经任务载荷可控——能提交任务者可在 mcp-watcher 进程内越界写）。
  ② 拼接无引号：`console.log('A && B; C')` 单参数被 CreateProcessW 解析拆成
  多参数（不经 shell，非注入，但命令语义被破坏——含空格的路径静默变错参数）。
  js 目标同形用例已绿（spawnSync 传 argv 数组）⇒ 佐证 native 分支为缺陷所在。
  ③ 旧实现两平台都在进程退出后才单次 read 输出；子进程输出超管道容量时子进程
  阻塞在 write、父进程阻塞在等进程 → 死锁 → 策略超时误报 "timeout"。
  功能性缺陷：任何输出 > 64KB（POSIX）/ > 4KB（Windows）的 watch 命令任务
  恒误报 timeout，且无报错可诊断。
  ④（加固）POSIX 分支 `status` 在 waitpid 返回 -1 路径未初始化即被
  WIFEXITED 使用（UB）→ 先初始化、仅成功回收时采用。

- evidence:
  - 回归锚：`test-suit/rhop_task/task_exec_native_test.mbt` 三格——
    ① `node -e "console.log('A && B; C')"` 断言 ok + 输出精确 `A && B; C`
    （修前参数被拆 → 语法错误 ok=false）；
    ② `node -e "process.stdout.write('A'.repeat(200000))"` 断言 ok + 输出 ≥ 200000
    （修前 30-60s 超时误报 "timeout"）；
    ③ 5000 字符单参数断言 ok（修前栈溢出崩溃）。
  - 全量门读数：见 CHANGELOG [0.4.8] T0r166 审计轮条目。
- reported_by: workbuddy（FIST-Mbt T0r166 源码审计轨）

### FIXED(2026-11-26 / T0r166)

**修法**（`moonbit_cmd_run` 重写，双平台分支）：① cmdline 改动态缓冲；
② 按 CommandLineToArgvW 兼容规则逐参数加引号（程序名同规则处理：空参数/含
空格、tab、\r、\n 加引号，内嵌引号转义，结尾反斜杠翻倍）；③ 等待期间并发抽干
管道（Windows：PeekNamedPipe+ReadFile 精确读；POSIX：O_NONBLOCK + read 至
EAGAIN/EOF）+ 输出 64MB 单流上限（超限只抽干不存：防子进程阻塞、防不可控
命令无界内存）；④ status 初始化。协议 v2 与 "timeout" 哨兵不变，
MoonBit 侧解码零变更。
**改动面**：`rhop/rhop_fs_native_stubs.c`（C stub 重写）+ 新
`test-suit/rhop_task/task_exec_native_test.mbt`（native 门控）+
`test-suit/rhop_task/moon.pkg` 加一行门控。

**第 2 次门禁小记（2026-11-27）**：本轮修复首版引入在途缺陷——`grow_char_buf`
倍增从 `cap=0` 起步（0×2 恒 0）→ 子进程一产生输出，首次缓冲增长即死循环；
第 2 次门禁 native 步 600s 超时被杀（`rhop_task.blackbox_test.exe` exit 143，
该二进制内 4 用例中 2 例真实 spawn `echo` 并产生输出）。定位路径：直接执行
挂死二进制（1.5s panic 无测试输出，先误判为 C 层问题）→ 带门禁 PATH 复跑
（同 panic，排除 PATH）→ C 探针（链接生产 stub + moon 运行时）+ 运行时源码
核对（`moonbit_make_bytes(0)` 为合法对象，0 字节路径安全）→ 读生成驱动
源码锁定真实挂死点为 `grow_char_buf`（门禁上下文）与「无参直接执行 panic」
（`cli_args[1]` 越界，moon 0.1.20261104 生成驱动特性，非本仓缺陷——`moon test`
恒以 `file:start-end/...` 传参；带参直接执行 `task_exec_test.mbt:0-4` 4 用例
全绿）。修法：倍增从非零基数（64）起步；`monitor/fs_native_stubs.c` 同型
`jbuf_reserve` 同补防御。第 3 次门禁四步全绿（native 680/680）。

## BUG-8 [2026-11-26T00:00:00Z] [low] FIXED
- summary: `rhop/relay.mbt` /pkg PUT 无 body 上限 + token=None 时零鉴权（MVP 设计；默认 host 127.0.0.1 回环，参考实现 vools 同语义）
- detail:
  配置将监听地址设为回环外且 token=None 时，任意客户端可无限写入内存 Map
  （无界内存增长 = DoS）。默认配置（回环 + token）不受影响。
  修法方向：PUT 处强制 max body bytes（超限拒收）；host 非回环时强制
  token 非 None 或文档化该约束。本轮不修（MVP 语义 + 需产品决策是否拒收）。
- reported_by: workbuddy（FIST-Mbt T0r166 源码审计轨）

## BUG-9 [2026-11-26T00:00:00Z] [low] FIXED
- summary: `cmd/watch_server/main.mbt` / `cmd/watch_file_server/main.mbt` flag 为末参时 `args[i+1]` 越界 → runtime error（index out of range）
- detail:
  CLI flag 缺值（flag 为最后一个参数）时 `args[i+1]` 下标越界 → 进程以
  runtime error 退出而非 usage 报错。两者均为测试 harness CLI，无 HTTP 面，
  影响低。修法方向：越界检查 + usage 报错。本轮不修（测试工具，门禁流程内
  无回归锚）。
- reported_by: workbuddy（FIST-Mbt T0r166 源码审计轨）

---

## 修复记录（2026-11-27 · T0r171 后置清欠 · owner 指令「bug 问题和隐患你去修复」）

- **BUG-5 FIXED**：`gcm_seal` 改 `Result[(Bytes,Bytes),String]`（key32=32B/iv12=12B 入参校验，短参返回 Err 不再越界 panic）；`gcm_open` 补 key32=32B 校验（短 key → None）。semver breaking（0.5.0），4 处测试调用方已适配。
- **BUG-8 FIXED**：relay PUT 加 8MB body 上限（超限 413 + 断连）；token 为空时强制回环 127.0.0.1 监听（零鉴权面不得出回环）。
- **BUG-9 FIXED**：watch_server / watch_file_server 参数解析补缺值友好报错（「参数错误：<flag> 缺少值」），不再 runtime 崩溃。
- **O-2 处置**：origin URL 已重写为无凭据形态（https://atomgit.com/VictorTop_atomcode-apps/rxmbt.git）；旧 token 吊销需在 AtomGit 侧完成。
## BUG-10 [2026-12-16T07:53:56Z] [high] FIXED
- summary: monitor js 轨 fs_write_atomic 不建父目录、fs_list_rhop 递归且不过滤 —— 与 native 契约分叉（原子写/列目录）
- detail: 位置：monitor/fs_native.mbt 的 extern "js" js_fs_op 分支（write / list）。
现象：① fs_write_atomic 文档契约（docs/native-fs-primitives-technical-documentation.md 1.1.2「自动创建不存在的父目录」，native C stub 确实 mkdir -p）在 js 轨缺失 —— 同一段 MoonBit 代码 native 成功、js 返回 FsError::Io；② fs_list_rhop 契约（1.1.3「列出目录下所有 .rhop 文件，排除临时文件」）在 js 轨用 readdirSync(recursive:true) 且零过滤，返回子目录文件 + 非 .rhop + .rhop.tmp，上层 from_filesystem_with 会把非消息文件当同层消息解析（native 只看本层且只留 *.rhop）。
影响面：rhop_native.mbt 的 from_filesystem / from_filesystem_with 在 js 目标行为与 native 不一致（消息/垃圾文件混入、写共享目录直接失败）。
验证：monitor/fs_js_wbtest.mbt 新增回归（列目录长度为 1 且只含 a.rhop；写不存在的父目录成功）。变异对照：把 list 改回 recursive 无过滤 → 3 != 1 红；删 mkdirSync → 「准备目录失败」红；还原后 3/3 绿。
- reported_by: deveco（T0r2 DevEco 巡检）
## BUG-11 [2026-12-16T07:54:43Z] [low] FIXED
- summary: rhop_list_test/.dummy 与 server.log 未清未忽略 —— 测试残留与运行日志污染 git status
- detail: 位置：rhop/rhop_native_wbtest.mbt（两处 fs_list_rhop 白盒用例）+ .gitignore。
现象：第二条用例用 `.dummy` 占位文件建目录，测试结束只删长名/引号名文件，漏删 `.dummy` ⇒ 工作区永久残留未跟踪目录 `rhop_list_test/`（git status 噪音）；`server.log`（MCP server 运行日志）同样未进 .gitignore，每次会话都表现为未跟踪文件。
对照：同族的 `rhop_native_test/` 早已由 .gitignore 挡住（注释「测试内创建，测试后残留」），`rhop_list_test/` 与 `server.log` 是同类漏网。
验证：修后连续跑 js/native/wasm 三目标全量，`git status --porcelain` 只剩真实改动，无 rhop_list_test / server.log 条目。
- reported_by: deveco（T0r2 DevEco 巡检）


### FIXED(2026-12-16T07:55:12Z / BUG-10, BUG-11)
- evidence: BUG-10：真源 monitor/fs_native.mbt js 分支 —— write 增加 node:path dirname + fs.mkdirSync(recursive:true)，list 改为 readdirSync(withFileTypes) 过滤 isFile() 且只留 .rhop、排除 .rhop.tmp（non-recursive）。回归锁 monitor/fs_js_wbtest.mbt「fs_list_rhop(js): 只返回本层 .rhop、排除 .rhop.tmp 与非 rhop 文件」（断言 length==1 且 flist[0]=="a.rhop"，同时覆盖写不存在的父目录）；变异双对照实测：list 回退 recursive 无过滤 → `3 != 1` 红，删 mkdirSync → 「准备目录失败」红，还原 3/3 绿。BUG-11：真源 .gitignore 增 `/rhop_list_test/` 与 `/server.log`，rhop/rhop_native_wbtest.mbt 末尾补 `fs_remove(tmp_dir + "/.dummy")`；回归锁=三目标全量重跑后 `git status --porcelain` 不再出现 rhop_list_test/ 与 server.log（js 901 / native 687 / wasm 645，failed 0）。
## BUG-12 [2026-12-17T12:20:29Z] [high] FIXED
- summary: monitor native fs_write_atomic 只建一层父目录 —— 多级父目录缺失时直接 FS_ERR_IO，与 js 轨 mkdirSync recursive 契约分叉
- detail: 位置：monitor/fs_native_stubs.c moonbit_fs_write_atomic。旧实现取最后一个分隔符得 parent_dir 后单次 CreateDirectoryW / mkdir：父目录缺两级以上必然失败返回 FS_ERR_IO；js 轨（monitor/fs_native.mbt js_fs_op "write"）用 mkdirSync(dirname, {recursive:true})，多级可写。实测（新增 native 白盒用例）写 ./monitor_fs_test/l1/l2/x.rhop 返回 Err。修复：新增 mkdir_p_wide / mkdir_p_posix 逐层建目录，「已存在」按 GetFileAttributesW/stat 确认是目录后放行（覆盖盘符根 C:/、UNC、连续分隔符）。
- reported_by: deveco（T0r3 DevEco 巡检）
## BUG-13 [2026-12-17T12:20:55Z] [high] FIXED
- summary: monitor native fs_write_atomic：Windows 分支 free 后 _wremove 的 use-after-free + rename 失败残留 .tmp（与 POSIX 不一致）
- detail: 位置：monitor/fs_native_stubs.c moonbit_fs_write_atomic 的 Windows 分支。① `FILE *f = _wfopen(wide_tmp, L"wb"); free(wide_tmp);` 之后，写失败分支又调用 `_wremove(wide_tmp)` —— 对已释放内存解引用（use-after-free，内存安全缺陷）。② rename（MoveFileExW）失败时直接 `return FS_ERR_IO`，把 `<path>.tmp` 留在原地；POSIX 分支同路径会 unlink(tmp_buf)，两平台残留行为分叉（.tmp 越积越多，且会以未跟踪文件污染工作区）。③ 同一函数为 rename 又重复构造了一份 wide_tmp2（纯冗余）。修复：宽字符 tmp 路径全程复用到函数出口再释放，写失败/rename 失败两分支都 _wremove，删除 wide_tmp2。
- reported_by: deveco（T0r3 DevEco 巡检）
## BUG-14 [2026-12-17T12:21:13Z] [low] FIXED
- summary: monitor native fs_stat Windows 分支存在 GetFileTime(NULL,...) 无效占位调用与重复的存在性预检（死代码）
- detail: 位置：monitor/fs_native_stubs.c moonbit_fs_stat Windows 分支。`GetFileTime(NULL, &creation, &access, &modification)` 以 NULL handle 调用恒失败，返回值与三个 FILETIME 全被 (void) 丢弃（死代码）；其上方的 GetFileAttributesExW 预检与随后的 CreateFileW 也是重复的存在性判断（两者失败都返回 FS_ERR_NOTFOUND）。注释本身也写着「WIN32_FILE_ATTRIBUTE_DATA 没有 FILETIME」——即作者已知这条链无用。修复：删除 GetFileTime 占位调用与 GetFileAttributesExW 预检，时间/大小统一取 BY_HANDLE_FILE_INFORMATION（行为不变：CreateFileW 失败仍 NotFound）。
- reported_by: deveco（T0r3 DevEco 巡检）
## BUG-15 [2026-12-17T12:21:30Z] [high] FIXED
- summary: monitor native watcher：长中文路径 UTF-8 转换缓冲不足时派发 path="" 的假事件（固定 1024 字节缓冲兼作宽字符上限）
- detail: 位置：monitor/watch_native_stubs.c watch_thread 的宽字符→UTF-8 转换。旧实现用固定 `char full[WATCH_PATH_MAX]`（1024 字节）承接 UTF-8 结果，而 WATCH_PATH_MAX 同时被当作「宽字符个数上限」用：一个非 ASCII 字符转 UTF-8 要 3–4 字节，400 字的中文路径就需 1200+ 字节 ⇒ WideCharToMultiByte 返回 0 → fname_len 被置 0 → 仍然 buf_push(kind, full, 0) + SetEvent，于是调用方收到一条 **path="" 的事件**（静默给出错误路径，比丢事件更难排查）。同类问题：buf_push 内 `len >= WATCH_PATH_MAX` 时静默截断到 1023 字节，产出「半个路径」。修复：按真实所需字节数动态 malloc，转不出来就跳过该条事件（不派发假事件）；WATCH_PATH_MAX 抬到 4096，宽字符数组与 UTF-8 槽两条边界各自留余量。
- reported_by: deveco（T0r3 DevEco 巡检）
## BUG-16 [2026-12-17T12:21:43Z] [medium] FIXED
- summary: monitor native FFI 所有权注解与实现相反：#owned 声明了 decref 义务但 C stub 从不释放 ⇒ 每次调用泄漏 Bytes
- detail: 位置：monitor/fs_native.mbt 的五个 native C 绑定（fs_read_text_raw / fs_write_atomic_raw / fs_list_rhop_raw / fs_stat_raw / fs_remove_raw）与 monitor/watcher_native.mbt 的 moonbit_watch_start，入参全部标 `#owned(...)`。`#owned` 语义是「所有权转移给 callee，由 C 负责 moonbit_decref」，而 monitor/fs_native_stubs.c 与 watch_native_stubs.c 的对应函数只读/只拷入参、从不 decref ⇒ 契约与实现相反，每次调用泄漏一个 Bytes 对象（watcher 每轮读文件/列目录/stat 都在漏，长跑进程内存单调上涨）。反证：同仓 rhop/rhop_fs_native.mbt 声明**同一批 C 符号**时标的是 `#borrow(...)`，两处口径自相矛盾；docs/native-fs-primitives-technical-documentation.md §6.1 还把 `#owned(content) # C 必须 decref` 写成了「规范」。修复：全部改为 `#borrow(...)`，并同步更正文档口径。
- reported_by: deveco（T0r3 DevEco 巡检）
## BUG-17 [2026-12-17T12:21:57Z] [medium] FIXED
- summary: monitor native watcher 解析事件字节流缺边界自守 —— 残缺记录会拿残留字节当长度/路径派发乱码事件
- detail: 位置：monitor/watcher_native.mbt watch_folder_native 的拉取循环。解析 C 侧字节流（kind(1)+path_len(4 大端)+path）时直接 `poll_buf[off]` / `[off+1..3]` 取头与长度，随后按长度推进，全程没有「头 5 字节 + 载荷都落在本次返回的 n 字节内」的检查。生产方 moonbit_watch_poll 虽保证整条记录写入，但契约只靠一方自觉：一旦最后一条记录被 out_cap 截断、或长度字段被读坏（plen 高位为 1 时旧代码把负数当 0 处理），解析器就会拿缓冲里的残留字节当路径派发**乱码事件**。修复：off+5 > n 直接停止本轮；plen < 0 || off+plen > n 也停止（宁可丢一条残缺记录，不递假事件）。
- reported_by: deveco（T0r3 DevEco 巡检）
## BUG-18 [2026-12-17T12:22:15Z] [medium] FIXED
- summary: monitor native fs_list_rhop 只按后缀匹配不判类型 —— 以 .rhop 结尾的目录会被当成待消费信封列出（js 轨 d.isFile() 会排除）
- detail: 位置：monitor/fs_native_stubs.c moonbit_fs_list_rhop。Windows 分支用 FindFirstFileW(dir\*.rhop) 通配、POSIX 分支用 readdir 后缀比较，两者都只按 `.rhop` 后缀匹配、不判类型 ⇒ 一个恰好以 `.rhop` 结尾的**目录**（解包失败留下的半成品目录、或用户手工建的目录）会被当作待消费信封列出，消费者 fs_read_text 它必然失败，整个投递目录的处理会被一条假条目卡住。js 轨（fs_native.mbt js_fs_op "list"）过滤 `d.isFile() && ...`，同仓 rhop_fs_list_dir 也跳过符号链接 —— native 与 js 契约分叉。实测：新增 native 白盒用例先建目录 monitor_fs_test/dircase.rhop，修复前 fs_list_rhop 结果里含 "dircase.rhop"（红），修复后不含（绿）。修复：Windows 跳过 FILE_ATTRIBUTE_DIRECTORY；POSIX 跳过 DT_DIR/DT_LNK，DT_UNKNOWN 时 stat 判 S_ISREG。
- reported_by: deveco（T0r3 DevEco 巡检）


### FIXED(2026-12-17T12:22:34Z / BUG-12, BUG-13, BUG-14, BUG-15, BUG-16, BUG-17, BUG-18)
- evidence: 真源=monitor/fs_native_stubs.c（mkdir_p_wide/mkdir_p_posix 递归建目录、宽字符 tmp 路径复用并在两处失败分支 _wremove、删 GetFileTime(NULL) 死代码、list 跳过目录）＋monitor/watch_native_stubs.c（UTF-8 路径按需动态分配、WATCH_PATH_MAX 抬到 4096、fname_len==0 不派发）＋monitor/fs_native.mbt 与 watcher_native.mbt（#owned→#borrow、事件流解析加 off+5<=n 与 off+plen<=n 边界自守）。回归锁=monitor/fs_native_wbtest.mbt 三个 native 用例：「多级父目录缺失时自动递归创建」(BUG-12)、「rename 失败不留 .tmp 残留」(BUG-13)、「跳过以 .rhop 结尾的目录」(BUG-18) —— 前两条与第三条在修复前实测 RED（moon test -p monitor --target native: failed 2、failed 1），修复后 4/4 全绿。全量门：js 901 例/0 failed、native 690 例/0 failed、wasm 645 例/0 failed，moon fmt --check 与 moon check 均绿。文档/账本：CHANGELOG Unreleased + docs/native-fs-primitives-technical-documentation.md §1.1.2/§1.1.3/§6.1/§6.3/§7.1 已同步现状。
## BUG-19 [2026-12-17T16:57:41Z] [medium] FIXED
- summary: [BUG-19] rx delay_on 源 on_error 后未终止，挂起延迟值仍会发射（终止后 next）
- detail: rx/ops_time.mbt delay_on：error 回调直接透传 downstream.error，未置 stopped、未取消 timers；timer 到期后 `if !stopped.val { next(v) }` 仍成立，下游在收到 error 之后又收到值。修复：error 时置 stopped、dispose 全部挂起 timer 后转发错误。回归锁 test-suit/core/core_test.mbt「delay_on 源报错后丢弃挂起延迟值」实测修复前 `[1, 2] != []` 红，修复后绿。
## BUG-20 [2026-12-17T16:57:53Z] [medium] FIXED
- summary: [BUG-20] rx debounce_on 源报错后仍 flush 挂起值（终止后迟到 next）
- detail: rx/ops_time.mbt debounce_on：error 分支不 dispose timer、不清理 last_val；窗口到期 flush 会把终止前最后值补发，违反「终止后不得再 next」。修复：error 时 stopped=true、last_val=None、dispose timer 再转发错误。回归锁 test-suit/core/core_test.mbt「debounce_on 源报错后不 flush 挂起值」修复前 `[1] != []` 红，修复后绿。
## BUG-21 [2026-12-17T16:58:03Z] [high] FIXED
- summary: [BUG-21] rx timeout_on 源报错后超时 timer 仍会发第二次终止错误（重复 error）
- detail: rx/ops_time.mbt timeout_on：源 error 透传后未置 stopped、未取消超时 timer；时钟越过 due 时 timer 回调 `if clock.now() >= due` 成立，再次 error(E::default())，下游收到两次终止错误。修复：error 时 stopped=true + dispose timer 后转发。回归锁 test-suit/core/core_test.mbt「timeout_on 源报错后不再发第二次终止错误」修复前 `2 != 1` 红，修复后绿。
## BUG-22 [2026-12-17T16:58:13Z] [medium] FIXED
- summary: [BUG-22] rx sample_on 源报错后仍吐值且采样定时器永久空转
- detail: rx/ops_time.mbt sample_on：error 透传但 stopped 未置、采样 timer 未取消；到期仍 `next(latest)`，且 tick 每轮重新 set_timer ⇒ 终止后永久空转（虚拟时钟队列持续增长）。修复：error 时 stopped=true + dispose timer 后转发。回归锁 test-suit/core/core_test.mbt「sample_on 源报错后停止采样」修复前 `[7] != []` 红，修复后绿。
## BUG-23 [2026-12-17T16:58:24Z] [low] FIXED
- summary: [BUG-23] rx BehaviorSubject 终止后 on_next 仍改写当前值（value() 读到终止后的值）
- detail: rx/subject.mbt BehaviorSubject::on_next：未检查 stopped，终止（completed/error）后迟到 on_next 仍写 current.val；随后 value() 返回「终止后从未发生过的值」。ReplaySubject 已有 stopped 守卫，BehaviorSubject 缺。修复：stopped 时直接 return。回归锁 test-suit/core/core_test.mbt「BehaviorSubject 终止后 on_next 不再改写当前值」修复前 `2 != 1` 红，修复后绿。
## BUG-24 [2026-12-17T16:58:35Z] [medium] FIXED
- summary: [BUG-24] rhop normalize_path 折叠 UNC 前缀 //，Windows 网络共享路径变成盘根相对路径
- detail: rhop/transport_local.mbt normalize_path：先把反斜杠转 "/"，再折叠连续斜杠，导致 Windows UNC `\\server\share\dir` → `//server/share/dir` → `/server/share/dir`（当前盘根相对路径），LocalSharedPath / join_shared 的读写与 exists 全部指向错误位置。修复：识别并原样保留首两个 "/"。回归锁 test-suit/rhop_js/transport_test.mbt「路径工具」新增 UNC 断言，修复前 `/server/share/dir != //server/share/dir` 红，修复后绿。
## BUG-25 [2026-12-17T16:58:45Z] [medium] FIXED
- summary: [BUG-25] monitor normalize_root 折叠 UNC 前缀 //，watch 事件路径与真实文件错位
- detail: monitor/watcher_js.mbt normalize_root 与 rhop normalize_path 同源缺陷：UNC `\\server\share` 归一化后变成 `/server/share`；join_path 拼出的事件路径与真实文件错位，下游 seen 键比对失配（skip_existing 重放）。修复：保留 UNC 前缀 `//`。回归锁 monitor/watcher_js_wbtest.mbt「UNC 前缀 // 不被折叠」，修复前红、修复后绿。


### FIXED(2026-12-17T17:02:53Z / BUG-19, BUG-20, BUG-21, BUG-22, BUG-23, BUG-24, BUG-25)
- evidence: rx/ops_time.mbt：delay_on/debounce_on/timeout_on/sample_on 的 error 分支统一「置 stopped + 取消挂起 timer（debounce 另清 last_val）+ 转发错误」；rx/subject.mbt：BehaviorSubject::on_next 增加 stopped 守卫；rhop/transport_local.mbt 与 monitor/watcher_js.mbt：路径归一化保留 UNC 前缀 //。回归锁：test-suit/core/core_test.mbt 新增 5 例（delay/debounce/timeout/sample 报错终止 + BehaviorSubject 终止后不改值），在 stash 掉源修复后实测 5/5 红（[1,2]!=[], [1]!=[], 2!=1, [7]!=[], 2!=1），恢复修复后绿；test-suit/rhop_js/transport_test.mbt 与 monitor/watcher_js_wbtest.mbt 新增 UNC 断言，修复前实测 /server/share/dir!=//server/share/dir 红，修复后绿。全量 js 909/7/0、native 702/7/0、wasm 650/7/0，fmt --check 0。
## BUG-26 [2026-12-17T19:00:41Z] [medium] FIXED
- summary: rx buffer_time_on 源 on_error 后未停 tick 定时器：终止后仍吐批次且定时器永久空转
- detail: 位置：rx/ops_utility.mbt buffer_time_on。error 回调直接透传 downstream.error，未置 stopped、未 dispose timer_handle；tick 到期仍 `next(chunk)`（把终止前缓冲的残余值吐给下游，违反「终止后不得再 next」），且 tick 尾部每轮 clock.set_timer 自我重排 ⇒ 虚拟时钟队列里留下永久空转的定时器。同族 BUG-19~22（delay_on/debounce_on/timeout_on/sample_on）上一轮已修，本函数漏网。修复：error 分支置 stopped=true、dispose timer_handle、清空 buf 后再转发错误；complete 分支同样 dispose timer；next 加 stopped 守卫。回归锁 test-suit/core/core_test.mbt「buffer_time_on: source error stops the tick timer」，修复前实测 `1 != 0`（error 后仍吐 1 个批次）红，修复后绿。
- reported_by: deveco（T0r5 DevEco 巡检）
## BUG-27 [2026-12-17T19:00:53Z] [medium] FIXED
- summary: rx window_on 源 on_error 后未停 tick 定时器：终止后仍下发窗口子流且定时器空转
- detail: 位置：rx/ops_utility.mbt window_on。与 BUG-26 同源：error 透传但 stopped 未置、timer 未取消，tick 到期仍 `next(Observable::from_iter(chunk))` —— 下游在收到 error 之后还会拿到一个「窗口」子流（终止后仍有值），且 tick 自我重排使定时器永久空转。修复：error 分支置 stopped、dispose timer、清空 buf 后转发；complete 分支同样 dispose；next 加 stopped 守卫。回归锁 test-suit/core/core_test.mbt「window_on: source error stops the tick timer」，修复前实测 `1 != 0` 红，修复后绿。
- reported_by: deveco（T0r5 DevEco 巡检）
## BUG-28 [2026-12-17T19:01:06Z] [medium] FIXED
- summary: rx flat_map 内层报错不终止整条链：error 后继续订阅内层并向已终止下游发值（与 switch_map 契约分叉）
- detail: 位置：rx/ops_transform.mbt flat_map。内层 Observable 的 on_error 直接绑到 downstream.error，既不置 stopped、也不取消外流与已订阅内层：error 之后外流继续 next ⇒ 继续 mapper 并订阅新内层、继续把值发给「已终止」的下游（一个错误后还能收到 2、3…，甚至收到第二次 error）。同文件 switch_map 已正确收口（error 置 stopped + dispose_current），两实现契约分叉。修复：统一 fail 闭包 —— 首次 error 时置 stopped、dispose 外流订阅源与全部内层订阅，再转发一次错误；外层 next 加 stopped 守卫；同步源在订阅期间就报错时补一次释放。回归锁 test-suit/transform/transform_test.mbt「flat_map inner error terminates the chain」，修复前实测 `2 != 0`（错误后仍吐 2 个值）红，修复后绿。
- reported_by: deveco（T0r5 DevEco 巡检）
## BUG-29 [2026-12-17T19:01:18Z] [medium] FIXED
- summary: rx skip_until 静默吞掉 trigger 的 on_error：下游永不终止且值被永久丢弃
- detail: 位置：rx/ops_filter.mbt skip_until。trigger 的 error 回调写成 `fn(_ : E) { }` —— 静默吞掉。trigger 报错后下游永远收不到终止信号，源流继续被消费（值被 triggered=false 永久丢弃），等于「无声失效」；Rx 语义要求 notifier 的错误直接终止结果流。修复：trigger error 统一 fail 闭包（置 stopped、dispose trigger 与源订阅、转发错误一次）；源 error/complete 分支同步收口并顺带 dispose trigger（原实现源完成后 trigger 订阅泄漏）；trigger 在订阅期间即报错时不再订阅源。回归锁 test-suit/filter/filter_test.mbt「skip_until propagates trigger error」，修复前实测 `0 != 1`（错误被吞）红，修复后绿。
- reported_by: deveco（T0r5 DevEco 巡检）
## BUG-30 [2026-12-17T19:01:29Z] [medium] FIXED
- summary: rx take_until 静默吞掉 trigger 的 on_error：触发即停永不生效且下游不终止
- detail: 位置：rx/ops_filter.mbt take_until。与 BUG-29 同源：trigger 的 error 回调 `fn(_ : E) { }` 静默吞掉 ⇒ trigger 报错后 stopped 不置、源不被取消，「触发即停」永远等不到，下游也收不到任何终止信号。修复：trigger error 走统一 fail 闭包（置 stopped、dispose trigger/源、转发错误一次）；源 error/complete 分支收口并 dispose trigger；trigger 订阅期间即报错则不再订阅源。回归锁 test-suit/filter/filter_test.mbt「take_until propagates trigger error」，修复前实测 `0 != 1` 红，修复后绿。
- reported_by: deveco（T0r5 DevEco 巡检）
## BUG-31 [2026-12-17T19:01:43Z] [high] FIXED
- summary: rhop RelayServer::start 端口文件轮询在坏内容上死循环：catch 里 continue 跳过 sleep 与计数，5s 超时永不生效
- detail: 位置：rhop/relay.mbt RelayServer::start 的端口文件轮询（现抽为 relay_wait_port）。循环体里 `let parsed = @json.parse(text) catch { _ => continue }` —— continue 直接跳回 while 顶部，**跳过循环尾部的 sleep_ms(50) 与 waited 自增**，于是 `while waited < 100` 条件永远为真：一旦端口文件内容是非空非法 JSON（半截写入 / 9p 网络盘抖动 / 外部进程改写 —— 正是注释里点名要容忍的竞态 ①），start() 进入 100% CPU 死循环，5 秒超时永不触发，进程挂死（不可诊断、不可恢复）。修复：解析失败一律回落 Json::null()（= 尚未就绪），走完「睡眠 + 计数」；错误文案带上实际尝试次数。回归锁 rhop/rhop_js_wbtest.mbt「relay_wait_port：坏端口文件不无限自旋」，修复前实测 moon test -p rhop 直接挂住（45s 工具超时仍未返回，即死循环本尊），修复后 3 次尝试约 150ms 内返回 Err 且 elapsed < 3s 绿。
- reported_by: deveco（T0r5 DevEco 巡检）


### FIXED(2026-12-17T19:01:58Z / BUG-26, BUG-27, BUG-28, BUG-29, BUG-30, BUG-31)
- evidence: 真源：rx/ops_utility.mbt（buffer_time_on / window_on 的 error 分支置 stopped + dispose timer + 清 buf 再转发，complete 分支同样 dispose，next 加 stopped 守卫）；rx/ops_transform.mbt（flat_map 抽统一 fail 闭包：置 stopped、dispose 外流与全部内层订阅、只转发一次 error；外层 next 加守卫，同步源订阅期报错补释放）；rx/ops_filter.mbt（skip_until / take_until 的 trigger error 由静默吞掉改为 fail 闭包：置 stopped、dispose trigger 与源、转发一次；源 error/complete 分支收口并顺带 dispose trigger，消除 trigger 订阅泄漏）；rhop/relay.mbt（端口文件轮询抽为 relay_wait_port，catch 分支由 continue 改为 Json::null() 回落，保证每次尝试都走完 sleep + 计数，错误文案带尝试次数）。回归锁（全部先红后绿）：test-suit/core/core_test.mbt 新增 2 例（buffer_time_on / window_on 源报错后停 tick，修复前实测 1 != 0 红）；test-suit/transform/transform_test.mbt 新增 1 例（flat_map 内层报错终止整链，修复前 2 != 0 红）；test-suit/filter/filter_test.mbt 新增 2 例（skip_until / take_until trigger 报错下发，修复前 0 != 1 红）；rhop/rhop_js_wbtest.mbt 新增 1 例（relay_wait_port 坏端口文件不无限自旋，修复前 moon test -p rhop 直接挂死超时，修复后 150ms 内 Err 且 elapsed < 3s 绿）。全量门：js 915/908/7/0、native 707/700/7/0、wasm 655/648/7/0（各 7 skip、0 failed），moon fmt --check 0，moon check 0 error，moon build --target js 绿。
## BUG-32 [2026-12-17T22:59:52Z] [medium] FIXED
- summary: rx switch_map 内层 on_error 不终止整链：error 之后外流继续订阅新内层并向已终止下游发值
- detail: 位置：rx/ops_transform.mbt switch_map。内层 Observable 的 error 直接绑 downstream.error（`error,`），不置 stopped、不 dispose 当前内层与外流。同步源下：第 1 个内层立刻报错后，外流继续 next(2) → mapper → 订阅第二个内层 → 继续 next，下游在收到终止错误之后仍收到值（实测 [20]）。这与上一轮 BUG-28 给 flat_map 收口的契约分叉（注释里还写着「与 switch_map 同口径」）。修复：抽 fail 闭包（置 stopped、dispose_current、dispose 外流、只转发一次 error），外流 next 守卫，同步源订阅期报错补一次释放。回归锁 test-suit/transform/transform_test.mbt「switch_map 内层报错终止整链」，修复前 `[20] != []` 红，修复后绿。
- reported_by: deveco（T0r6 DevEco 巡检）
## BUG-33 [2026-12-17T22:59:57Z] [medium] FIXED
- summary: rx switch（ops_utility）内层 on_error 不终止整链：error 后仍订阅/转发后续内层
- detail: 位置：rx/ops_utility.mbt switch。与 BUG-32 同源缺陷（该实现此前无任何测试覆盖）：内层订阅的 error 直传下游，stopped 不置、current/外流不释放；外层继续接收新内层并转发其值，下游在终止错误之后还收到值（实测 [2]）。修复：抽 fail 闭包统一收口（stopped + dispose_current + dispose 外流 + 单次 error），外层 next 守卫，同步期报错补释放。回归锁 test-suit/composite/switch_inner_error_test.mbt「switch 内层报错终止整链」，修复前 `[2] != []` 红，修复后绿。
- reported_by: deveco（T0r6 DevEco 巡检）
## BUG-34 [2026-12-17T23:00:09Z] [medium] FIXED
- summary: monitor js watch_file 事件路径重复拼接文件名：单文件 watch 产出 &lt;file&gt;/&lt;file&gt; 这种不存在的路径
- detail: 位置：monitor/watcher_js.mbt watch_file/watch_path。node fs.watch 监控**文件**时回调的 filename 就是该文件 basename；旧实现所有形态都走 join_path(path, fname)，于是 watch_file("C:/dir/a.rhop") 的事件路径变成 "C:/dir/a.rhop/a.rhop"（实测），下游按该路径读文件必然 NotFound —— 而 rhop 包 RhopWatcher 的公开契约里 watch_file 正是「按名处理单文件」的入口。修复：抽 event_path_for(is_file, root, fname)，单文件形态与 fname 为空时一律回落 normalize_root(root)，目录形态才 join；watch_file/watch_folder 分别传 is_file。回归锁 monitor/watcher_js_wbtest.mbt「单文件 watch 不得把文件名再拼到文件名后」，修复前 `"C:/dir/a.rhop/a.rhop" != "C:/dir/a.rhop"` 红，修复后绿。
- reported_by: deveco（T0r6 DevEco 巡检）
## BUG-35 [2026-12-17T23:00:16Z] [medium] FIXED
- summary: rhop Requester::submit 先写 inbox 后写库：被拒的重复提交仍改写/留下投递信封（Err 与磁盘状态矛盾）
- detail: 位置：rhop/requester.mbt Requester::submit。旧顺序是「先写 inbox 文件、后写镜像库」：重复 task_id 时镜像库乐观锁返回 stale_version Err，但 inbox 文件此刻已被改写成新载荷的 Pending v1 —— 调用方拿到 Err，投递通道里却躺着一条从未提交成功的消息（daemon 照常投递，对端可能执行）；DB 层其它写失败同理留下孤儿信封。实测：先 submit(payload=echo first) 成功，再 submit 同 id(payload=echo second) 被拒，inbox 文件内容已变成 echo second（红）。修复：写文件前先 try_get_task 查重（可诊断文案含「已存在/拒绝重复」），并在 upsert 失败分支回滚刚写的 inbox 文件，使「被拒的 submit」对磁盘零副作用。回归锁 test-suit/rhop_business/requester_test.mbt「重复 submit 被拒时不得改写已投递的 inbox 信封」，修复前 before/after 内容不等（红），修复后相等（绿）。
- reported_by: deveco（T0r6 DevEco 巡检）


### FIXED(2026-12-17T23:00:28Z / BUG-32, BUG-33, BUG-34, BUG-35)
- evidence: 四处均已先红后绿并留回归锁：① switch_map 内层报错终止整链 —— 锁 test-suit/transform/transform_test.mbt「switch_map 内层报错终止整链」（修复前 `[20] != []`）；② switch 同源 —— 锁 test-suit/composite/switch_inner_error_test.mbt（修复前 `[2] != []`）；③ watch_file 事件路径去重拼接 —— 锁 monitor/watcher_js_wbtest.mbt「event_path_for：单文件 watch…」（修复前 `"C:/dir/a.rhop/a.rhop" != "C:/dir/a.rhop"`）；④ Requester::submit 写前查重 + upsert 失败回滚 inbox —— 锁 test-suit/rhop_business/requester_test.mbt「重复 submit 被拒时不得改写已投递的 inbox 信封」（修复前 before/after 内容不等）。修复后全量：js 919/912/7/0、native 709/702/7/0、wasm 657/650/7/0，moon fmt --check = 0，moon check 0 errors。
## BUG-36 [2026-12-18T02:21:40Z] [high] FIXED
- summary: rhop_task clean_stale_locks 回收过期锁不消耗重试预算：retry_count 恒 0，max_retries 永不达成，任务无限重领
- detail: 位置：rhop_task/task_store.mbt SqliteTaskStore::clean_stale_locks。回收 LOCKED/RUNNING 过期锁时按 `retry_count < max_retries` 选 RETRY_PENDING / FAILED，但 extra 里只清 worker/lock/expire 与写 last_err，**不动 retry_count** ⇒ 下一次回收时条件仍成立，FAILED 分支只能靠 max_retries==0 触发。后果：worker 反复猝死（锁持续过期）时任务被无限重领、永不落终态，重试预算形同虚设。修复：回收即消耗一次预算（extra 写 retry_count+1），与状态同一笔落库。回归锁：test-suit/rhop_task/task_store_test.mbt「失效锁回收」补 retry_count==1 断言 + 新增「失效锁反复回收必须耗尽重试预算」，修复前实测 0 != 1 与第二轮仍可领（红）。
- reported_by: deveco（T0r7 DevEco 巡检）
## BUG-37 [2026-12-18T02:21:54Z] [high] FIXED
- summary: rhop_task encode_result 先加密后截断：超限时切坏 Fernet 信封，结果解不开且截断标记全丢
- detail: 位置：rhop_task/task_queue.mbt TaskQueue::encode_result。旧实现先按 encrypt_result 封包（Fernet 信封），再拿**密文**长度判 result_max_bytes 并 get_view 截断 ⇒ back_info 是半截信封，decrypt_verify 一律 BAD_TOKEN；截断摘要（truncated/truncate_hint/result_head）全丢，调用方既拿不到结果也看不出被截断（静默丢结果）。修复：顺序固定为「明文 → 判超限 → 截断或包成摘要 JSON → 再按 encrypt_result 封包」，截断摘要始终可解密可读。回归锁：test-suit/rhop_task/task_queue_test.mbt「加密结果超限：截断必须发生在明文侧」，修复前实测 decrypt_verify.ok == false（红）。
- reported_by: deveco（T0r7 DevEco 巡检）
## BUG-38 [2026-12-18T02:22:10Z] [medium] FIXED
- summary: rhop_task TaskQueue::cancel 对终态任务谎报取消成功：只打 cancel_requested 就返回 Ok(true)
- detail: 位置：rhop_task/task_queue.mbt TaskQueue::cancel。状态分支原来只有 Pending|RetryPending → 置 Cancelled、其余一律 set_cancel_requested；于是 COMPLETED/FAILED/CANCELLED 也被落到兜底分支，只打一个无意义的 cancel_requested 就返回 Ok(true)。调用方（CLI/上层编排）据此认为「已取消」，实际任务状态毫无变化，且库里多出一个误导性的取消标记。修复：终态单独分支返回可诊断 Err（"已处于终态 ... 不可取消"），与 rhop/requester.mbt Requester::cancel 的判据一致；LOCKED/RUNNING 仍只打标记（worker 在安全点自停）。回归锁：test-suit/rhop_task/task_queue_test.mbt「终态任务取消必须报错」，修复前实测返回 Ok（红）。
- reported_by: deveco（T0r7 DevEco 巡检）


### FIXED(2026-12-18T02:22:26Z / BUG-36, BUG-37, BUG-38)
- evidence: 真源：rhop_task/task_store.mbt（clean_stale_locks 的 extra 增加 retry_count+1，回收即消耗一次重试预算，max_retries 后落 FAILED）；rhop_task/task_queue.mbt（encode_result 改为「明文判超限→截断/包摘要→再按需封包」，截断摘要始终可解密；cancel 的终态分支改为返回可诊断 Err，LOCKED/RUNNING 仍只打标记）。回归锁（全部先红后绿）：test-suit/rhop_task/task_store_test.mbt 既有失效锁用例补 retry_count==1 断言 + 新增「store · 失效锁反复回收必须耗尽重试预算（无限重领 = 缺陷）」（修复前实测 `0 != 1` 且第二轮仍可领）；test-suit/rhop_task/task_queue_test.mbt 新增「queue · 加密结果超限：截断必须发生在明文侧（密文截断 = 解不开）」（修复前实测 decrypt_verify.ok == false）与「queue · 终态任务取消必须报错（不能谎报已取消）」（修复前实测返回 Ok）。全量门：js 922/915/7/0、native 709/702/7/0、wasm 657/650/7/0，moon fmt --check 0，moon check 0 errors，moon build --target js 绿。
## BUG-39 [2026-12-18T07:22:43Z] [high] FIXED
- summary: rx Observable::cycle 空数组触发 100% CPU 死循环（订阅永不返回）
- detail: rx/ops_haskell.mbt Observable::cycle：`while !stopped.val && !finished.val { for v in values { ... } }`。values 为空时循环体一次都不执行，既不发射也不置 finished；take/take_while 的 interrupt 只能由 next 触发，永远拿不到 ⇒ 订阅直接空转挂死。Itor::cycle([]) 的行为是立即结束，两轨契约分叉。实测：`moon test -p test-suit/haskell` 在新增用例「cycle 空数组必须立即完成」上 45s 超时不返回（RED）。修复：values.is_empty() 时 observer.on_completed() 并返回空订阅。
- reported_by: deveco
## BUG-40 [2026-12-18T07:23:05Z] [high] FIXED
- summary: rx flat_map 外流先完成即发 complete：内层值在终止后仍下发且内层订阅泄漏
- detail: rx/ops_transform.mbt Observable::flat_map：外流 complete 时立刻 stopped=true + complete()，但内层订阅仍在跑：① 内层 next 是原样的下游 next（无 stopped 守卫），挂在虚拟时钟上的 timer 到期后仍被转发 ⇒ on_next 出现在 on_completed 之后；② 内层句柄留在 inner_subs 中永不 dispose（除非下游手动 dispose）。与 switch_map/flat_map 的"内层报错收口"契约不对称。实测（新增 test-suit/transform/flat_map_completion_test.mbt）：`from_iter([1]).flat_map(_ => timer(10))` 订阅后 completes 立刻为 1，期望 0（RED: `1 != 0`）。修复：引入 outer_done + active 计数，仅当外流完成且全部内层完成才 complete；内层 next 加 stopped 守卫。
- reported_by: deveco
## BUG-41 [2026-12-18T07:23:21Z] [medium] FIXED
- summary: rx Subject 派发快照忽略"派发中途退订"，退订后仍收到本次值/终止信号
- detail: rx/subject.mbt SubjectState::on_next / on_error / on_completed 用 observers.val.copy() 作派发快照并按快照直投：先订阅的观察者在 on_next 回调里 dispose 后一个观察者时，后者仍会收到本次值（退订返回了 Subscription 却"再多收一条"），on_error/on_completed 同理。实测（新增 test-suit/core/subject_unsubscribe_test.mbt）：A 在 on_next 中 dispose B，B 仍收到 1（RED: `1 != 0`）。修复：新增 is_live(id) 复核，每次投递前确认仍在活体列表；终止路径的列表清空挪到派发之后（清空在前会让 is_live 恒假、终止信号丢失）。
- reported_by: deveco
## BUG-42 [2026-12-18T07:23:38Z] [medium] FIXED
- summary: rhop file_url_to_path 把 authority 当相对路径：file://server/share 丢失 UNC 语义
- detail: rhop/transport_endpoint.mbt file_url_to_path：函数文档明写三种形态（file:///abs、file://C:/x、file://server/share → //server/share），实现只处理前两种；authority 段为主机名时被 normalize_path 当相对路径返回（`file://server/share/x.rhop` → `server/share/x.rhop`），语义从网络共享变成进程 cwd 下的相对目录 —— 与 BUG-24/25 的 UNC 保留口径分叉，读写整体落到错误位置；file://localhost/... 也未按 RFC 8089 折成本机路径。修复：新增 is_drive_prefixed 判别盘符 authority，其余非 "/" 开头形态按主机处理（localhost 折掉 authority，其它前缀 "//"）。变异对照：临时把 is_drive_prefixed 改成恒 true ⇒ 实测 `Ok("server/share/x.rhop") != Ok("//server/share/x.rhop")`（红），还原后绿。
- reported_by: deveco


### FIXED(2026-12-18T07:24:17Z / BUG-39, BUG-40, BUG-41, BUG-42)
- evidence: 真源：rx/ops_haskell.mbt（cycle：values.is_empty() 时立即 on_completed + 返回空订阅）；rx/ops_transform.mbt（flat_map：outer_done + active 计数，仅外流与全部内层都完成才 complete，内层 next 加 stopped 守卫）；rx/subject.mbt（SubjectState::is_live 复核活体订阅，on_next/on_error/on_completed 逐条复核，终止路径清空挪到派发后）；rhop/transport_endpoint.mbt（file_url_to_path 增加 authority 分支 + is_drive_prefixed，localhost 折本机、其余前缀 "//"）。回归锁（先红后绿，均为实测）：① test-suit/haskell/cycle_empty_test.mbt「cycle 空数组必须立即完成」——修复前 moon test -p test-suit/haskell 45s 超时不返回（空转挂死）；② test-suit/transform/flat_map_completion_test.mbt——修复前 `1 != 0`（外流已完成）；③ test-suit/core/subject_unsubscribe_test.mbt——修复前 `1 != 0`（退订后仍收 1）；④ test-suit/rhop_js/transport_test.mbt 新增 UNC/localhost 断言——变异对照（is_drive_prefixed 恒 true）实测 `Ok("server/share/x.rhop") != Ok("//server/share/x.rhop")` 红，还原后绿。全量门：js 925/918/7/0、native 712/705/7/0、wasm 660/653/7/0；moon fmt --check=0；moon check 0 errors；moon info 无 .mbti 变更。
## BUG-43 [2026-12-19T03:34:47Z] [high] FIXED
- summary: [BUG-43] rx 早停类操作符未接 interrupt 通道：对同步无限源（iterate/repeat_infinite/cycle/unfoldr）永不停止，订阅 100% CPU 空转挂死
- detail: 位置：rx/ops_filter.mbt（first(predicate) / element_at / contains）、rx/ops_utility.mbt（sample_first / take_until_data）、rx/ops_conditions.mbt（every / some / find / find_index），以及全部 rx/ops_*.mbt 里向上游订阅时传的 interrupt: Ref::Ref(None)。
现象：rx 的同步无限源只能通过 Observer.interrupt 通道跳出 while 循环（唯一写 interrupt.val 的是 iterate / repeat_infinite / cycle / unfoldr），而此前只有 take / take_while 接了这个通道。上述 9 个早停操作符一律传 Ref::Ref(None)，于是 iterate(f, 0).find(x > 2) / .some(p) / .contains(x) / .sample_first() / .take_until_data(p) 这类文档推荐的用法订阅后 100% CPU 空转，moon test 永不返回（实测 moon test -p test-suit/filter 100s 超时不返回）。同时中间层操作符（map/filter/tap/scan 等）也都丢弃了 downstream.interrupt，即使下游接好通道也到不了同步源。
修复：① 9 个早停操作符自建中断通道（let interrupt = Ref::Ref(None)），作为 observer.interrupt 传给上游，早停时优先调用该函数、无通道（异步源）才退回 dispose；② 全部 rx/ops_*.mbt 里向上游转发的中断引用由 Ref::Ref(None) 改为 downstream.interrupt，使通道穿过中间层；③ 同步 RX-MBT.mbt 中 Observer.interrupt 的文档说明（谁产出、谁消费、丢弃即挂死）。
验证：新增 test-suit/filter/interrupt_stop_test.mbt 共 10 例（9 个操作符 + 一条经 map 的链路），修复前整包挂死（100s 超时），修复后 38/38 绿。
- reported_by: deveco（T0r9 DevEco 巡检）
## BUG-44 [2026-12-19T03:38:08Z] [high] FIXED
- summary: [BUG-44] rhop_task TaskQueue::retry_failed 无状态门禁：force=true 绕过流转校验，COMPLETED/CANCELLED 任务被复活成 RETRY_PENDING
- detail: 位置：rhop_task/task_queue.mbt TaskQueue::retry_failed。
现象：函数文档与 vools 契约都是「FAILED → RETRY_PENDING」，实现却只判 retry_count < max_retries，随后用 force=true 调 store.set_state 绕过流转校验（TaskState::can_transition 里 Completed|Failed|Cancelled 一律 false 正是被 force 越过）。后果：① COMPLETED 的任务被 retry_failed 改成 RETRY_PENDING ⇒ 已交付的结果会被重新 claim、重复执行；② CANCELLED 的任务被复活 ⇒ 一次重试调用把「取消」整体推翻（实测取消后能被 claim 拿到）。
修复：先判 rec.state != TaskState::Failed 一律返回可诊断 Err（文案含当前状态与「只有 FAILED 才可重试」），且不改库、不 +1 retry_count；进入 FAILED 分支后才做重试预算判断。
验证：新增 test-suit/rhop_task/retry_state_guard_test.mbt 两例（已完成 / 已取消 都不许复活，并断言库里状态与 retry_count 未变、取消后领不到活），修复前实测 2 例红（「已完成任务不得重试（应 Err）」「已取消任务不得重试（应 Err）」），修复后 109/109 绿。
- reported_by: deveco（T0r9 DevEco 巡检）
## BUG-45 [2026-12-19T03:39:18Z] [medium] FIXED
- summary: [BUG-45] rhop_task TaskSync 待同步查询从不读 _sync_log.version：已同步任务更新后永不重发，A/B 库无法按版本收敛
- detail: 位置：rhop_task/task_sync.mbt TaskSync::pending_count / pending_tasks。
现象：模块文件头契约是「A/B 各持一份库，通过加密任务包按 version 收敛成同样的库」，_sync_log 表也确实有 version INTEGER NOT NULL 列（mark_synced 写入的正是发送时刻的版本，即「版本水位」）。但两个待同步查询只做 task_name NOT IN (SELECT task_name FROM _sync_log WHERE peer = ?)，从不读 version ⇒ 一条任务只要同步过一次，本端之后无论更新多少次（version 自增）都永远不再进入待同步包，对端库停在旧版本，收敛失效；水位列写进库却从未被读。
修复：判据改为「sync_log.version == 当前 version 才算已同步」，两个查询统一用别名 + 相关子查询：... WHERE t.task_name NOT IN (SELECT sl.task_name FROM <t>_sync_log sl WHERE sl.peer = ? AND sl.version = t.version)。更新过的任务重新入包，mark_synced 推进水位后再次归零（幂等语义不变）。
验证：新增 test-suit/rhop_task/sync_watermark_test.mbt（首轮同步 → 归零 → 本端 update_fields 使 version 自增 → pending_count 必须为 1 且导出包 count=1 → mark_synced 后再归零），修复前实测 Ok(0) != Ok(1) 红，修复后 109/109 绿；既有 task_sync_test.mbt 的幂等/收敛/加密包用例全绿。
- reported_by: deveco（T0r9 DevEco 巡检）


### FIXED(2026-12-19T03:39:38Z / BUG-43, BUG-44, BUG-45)
- evidence: 真源与回归锁（全部先红后绿、均为实测）：① BUG-43 rx/ops_filter.mbt + rx/ops_utility.mbt + rx/ops_conditions.mbt（first(predicate)/element_at/contains/sample_first/take_until_data/every/some/find/find_index 自建 interrupt 通道，早停时优先调用、无通道退回 dispose）+ rx/ops_*.mbt 共 10 文件的 upstream interrupt 由 Ref::Ref(None) 改为 downstream.interrupt（通道穿过 map/filter/tap/scan 等中间层）+ rx/RX-MBT.mbt 文档同步；回归锁 test-suit/filter/interrupt_stop_test.mbt 10 例（9 操作符 + 1 条经 map 的链路），修复前 moon test -p test-suit/filter 100s 超时不返回（空转挂死），修复后 38/38 绿。② BUG-44 rhop_task/task_queue.mbt（retry_failed 增加 state != Failed → 可诊断 Err，不改库不 +1 retry_count）；回归锁 test-suit/rhop_task/retry_state_guard_test.mbt 2 例，修复前 2 红（已完成/已取消 均被复活），修复后绿。③ BUG-45 rhop_task/task_sync.mbt（pending_count / pending_tasks 改为 sync_log.version == 当前 version 才算已同步）；回归锁 test-suit/rhop_task/sync_watermark_test.mbt 1 例，修复前 Ok(0) != Ok(1) 红，修复后绿。全量门：js 935/928/7/0、native 722/715/7/0（前置 sqlite/vendor 进 PATH）、wasm 670/663/7/0，moon fmt --check = 0，moon check 0 errors，moon build --target js 绿，moon info 无 .mbti 变更（公开 API 零漂移）。
## BUG-46 [2026-12-19T10:20:07Z] [medium] FIXED
- summary: rhop clipboard rstrip_crlf 实际不剥尾部 CR/LF（返回整串）
- detail: rhop/clipboard.mbt rstrip_crlf：循环算出 end 后，剥离分支返回 `text[:].to_owned()`（完整字符串）而不是 0..end 切片，等于什么都没剥。PowerShell `Get-Clipboard -Raw` 读出的尾部换行因此保留，与文档/vools `rstrip("\r\n")` 契约不符；CommandClipboardBackend 在 strip_trailing_crlf=true 时输出比真实剪贴板多一个换行。修法：改为 text.get_view(end=end) 切片。回归锁：rhop/clipboard_wbtest.mbt。
- reported_by: deveco
## BUG-47 [2026-12-19T10:20:11Z] [high] FIXED
- summary: rx switch / switch_map 外流完成后提前 complete 并丢弃活跃内层的值
- detail: rx/ops_utility.mbt switch 与 rx/ops_transform.mbt switch_map：外流 complete 回调直接 stopped=true、dispose 当前内层并 complete()。但 Rx 语义是外流完成只代表不会再有新内层，当前内层必须跑完才完成整链（与已收口的 flat_map 分叉）。实测：outer=from_iter([subject]) 同步完成、subject 仍活跃时，下游立即收到 complete，随后 subject.on_next(7) 的值被丢弃。修法：outer_done + 代际计数，内层完成才检查 outer_done 收口；同步内层完成/报错期间不登记过期订阅。回归锁：test-suit/composite/switch_outer_complete_test.mbt、test-suit/transform/switch_map_completion_test.mbt。
- reported_by: deveco
## BUG-48 [2026-12-19T10:20:16Z] [medium] FIXED
- summary: SqliteTaskStore::apply_task 未把版本收敛到对端 version（同包重放再次 updated）
- detail: rhop_task/task_store.mbt apply_task：判 rec.version > cur.version 后走 set_state，而 set_state 只做 version = version + 1。当对端版本跳跃（如 1 → 3）时本地停在 2，违背文档「按 version 收敛（新者胜）」；同一同步包重放仍判 updated，重复覆盖直到逐次 +1 追上，幂等被破坏。修法：set_state 成功后在同一路径把 version 单调抬到 rec.version（UPDATE ... WHERE version < rec.version，只升不降）。回归锁：test-suit/rhop_task/task_store_test.mbt 的 apply_task 用例（断言 version==3 且重放 ignored）。
- reported_by: deveco


### FIXED(2026-12-19T10:20:34Z / BUG-46, BUG-47, BUG-48)
- evidence: 修复与回归锁：① BUG-46 rhop/clipboard.mbt rstrip_crlf 改 text.get_view(end=end)，新增 rhop/clipboard_wbtest.mbt（7 断言）；变异对照（仓内 temp/ 备份→改回 text[:]→跑→还原→删）实测红 `"hello\r\n" != "hello"`，还原后 5/5 绿。② BUG-47 rx/ops_utility.mbt switch + rx/ops_transform.mbt switch_map 改为 outer_done+代际计数收口，新增 test-suit/composite/switch_outer_complete_test.mbt 与 test-suit/transform/switch_map_completion_test.mbt；修复前均实测 `1 != 0`（complete 提前），修复后绿。③ BUG-48 rhop_task/task_store.mbt apply_task 收敛版本到 rec.version（WHERE version < ?），扩展 test-suit/rhop_task/task_store_test.mbt（断言 version==3 + 重放 ignored）；修复前实测 `2 != 3`。最终门禁：moon fmt --check=0、moon check 0 errors、build js 绿、全量 js 941/934/7/0、native 725/718/7/0、wasm 673/666/7/0。
## BUG-49 [2026-12-19T13:46:21Z] [high] FIXED
- summary: [BUG-49] rhop_task TaskQueue::unseal 把解不开的密文信封当明文载荷返回（无密钥 / 篡改均静默降级）
- detail: 位置：rhop_task/task_queue.mbt TaskQueue::unseal。当 payload_enc 形如 fernet 信封（{v,alg:"fernet",ct}）但解不开时：① crypto=None（无主密钥）直接跳过解密；② crypto 存在但 decrypt_verify 返回 BAD_TOKEN（密文被篡改/密钥不符）时，旧代码只对 MALFORMED 注释了 fallthrough、实际却对**所有 reason** 继续走明文 JSON 解析 —— 而 fernet 信封本身是合法 JSON，于是 decrypt_payload 返回 Ok(信封对象)，把「解不开的密文」静默降级成明文对象（完整性契约失守；native 目标无 node:crypto 恒 BAD_TOKEN，问题必现）。修复：仅 MALFORMED（不是 fernet 信封，普通 JSON 恰好带 alg 键）回落明文；BAD_TOKEN/NOT_JSON 一律 Err；crypto=None 时仅当具备强信封特征（alg=fernet 且 ct）才 Err，避免误伤带 alg 键的普通明文。回归锁：test-suit/rhop_task/task_queue_test.mbt「不可解密的密文信封必须 Err」——修复前实测 Ok({\"v\":1,\"alg\":\"fernet\",\"ct\":\"AAAA\"})（红），修复后 Err（绿）。
- reported_by: deveco（T0r11 DevEco 巡检）
## BUG-50 [2026-12-19T13:46:29Z] [medium] FIXED
- summary: [BUG-50] rx concat/merge 源 on_error 后不终止整链：源随后 on_completed 会继续订阅 other 并在终止错误后发射值
- detail: 位置：rx/ops_composite.mbt Observable::concat（merge 直接复用它）。旧实现把源 error 原样透传给 downstream，既不置 stopped/done，也不释放源订阅；源若在 on_error 之后（违约地）on_completed，complete 回调的 `!done && !stopped` 仍成立 ⇒ concat 继续订阅 other 并转发其值，下游在收到终止错误后仍会收到 next。与 BUG-28/32/33 给 flat_map/switch_map/switch 收口的「error 即终止整链」契约分叉。修复：统一 fail 闭包（首次 error 置 done/stopped、dispose 源与 other、只转发一次），源与 other 的 next/complete 加 stopped 守卫，同步订阅期报错后补释放刚拿到的句柄。回归锁：test-suit/composite/composite_test.mbt「concat 源报错后不得再订阅 other 发射」——源 next(1)→error("boom")→complete()，后接 from_iter([99])；修复前实测 values=[1,99]（红），修复后 [1] 且 error 恰好一次、complete 0 次（绿）。
- reported_by: deveco（T0r11 DevEco 巡检）
## BUG-51 [2026-12-19T13:46:37Z] [low] FIXED
- summary: [BUG-51] rhop clipboard 命令后端读失败时从不写 last_read_reason：诊断契约「失败原因由 last_read_reason 承载」形同虚设
- detail: 位置：rhop/clipboard.mbt CommandClipboardBackend::read 与 read_clipboard。trait ClipboardBackend 文档明写「read 永不抛错——读不到返回 ""，失败原因由 last_read_reason() 承载」，但实现里：① CommandClipboardBackend::read 失败分支 `.ignore(err)` 后直接返回 ""；② read_clipboard 在调用 read **之后**无条件 set_last_read_reason("")，即使后端写下原因也会被抹掉。结果调用方永远只能看到空串，无法区分「剪贴板为空」与「子进程/后端读取失败」。修复：CommandClipboardBackend::read 失败时把 err（或退出码）写入 last_read_reason；read_clipboard 改为**读前**清空，保留后端在失败时写入的原因（成功路径行为不变）。回归锁：test-suit/rhop_clipboard/clipboard_test.mbt「命令后端读失败时 last_read_reason 必须可诊断」——用不存在的命令构造后端，修复前 last_read_reason()==""（红），修复后非空（绿）。
- reported_by: deveco（T0r11 DevEco 巡检）


### FIXED(2026-12-19T13:57:26Z / BUG-49, BUG-50, BUG-51)
- evidence: 三处均先写回归锁实测红、再改源码转绿：① BUG-49 回归锁 test-suit/rhop_task/task_queue_test.mbt「不可解密的密文信封必须 Err」（修复前 Ok(信封) 红）；② BUG-50 回归锁 test-suit/composite/composite_test.mbt「concat 源报错后不得再订阅 other 发射」（修复前 [1,99] 红）；③ BUG-51 回归锁 test-suit/rhop_clipboard/clipboard_test.mbt「命令后端读失败时 last_read_reason 必须可诊断」（修复前空串红）。源码真源：rhop_task/task_queue.mbt（unseal 仅 MALFORMED 回落明文，BAD_TOKEN/NOT_JSON/无密钥强信封特征一律 Err）、rx/ops_composite.mbt（concat fail 闭包 + stopped/done 守卫）、rhop/clipboard.mbt（CommandClipboardBackend::read 失败写 last_read_reason；read_clipboard 读前清空）。最终全量 js 944 / native 726 / wasm 674 全 0 failed，fmt 门绿。
## BUG-52 [2026-12-19T17:52:31Z] [medium] FIXED
- summary: rx debounce 窗口不随新值重置：退化成「固定窗口尾值节流」，值被提前 (ms − 末值间隔) 发射
- detail: 位置：rx/ops_time.mbt Observable::debounce_on。旧实现用 `running` 标志，只在「当前没有在跑的定时器」时起表；新值到达时只覆盖 `last_val`、不重排定时器 ⇒ 窗口不被延长。实测（ms=10，值在 t=0/t=5）：真防抖应在 t=15 吐 [2]，旧实现 t=10 就吐 [2]（提前 5ms，且此后再无值）；ms=100、t=0/90/180 三个值同样在 t=100 就吐。这与「值停止发射 ms 毫秒后发出最后一个值」的函数文档直接矛盾。修复：每来一个值就递增代号 gen、dispose 旧定时器并重排一颗；回调里只有 `gen == my_gen` 才 flush——代号兜住「旧定时器已在 Clock::advance 的到期快照里，dispose 拦不住」的窗口。
- reported_by: deveco（T0r12 DevEco 巡检）
## BUG-53 [2026-12-19T17:52:40Z] [medium] FIXED
- summary: rx element_at(负下标) 永不命中却一路消费源：同步无限源上永久空转，有限源上白跑完整条流才发 error
- detail: 位置：rx/ops_filter.mbt Observable::element_at。命中判据只有 `pos == index`，index < 0 时永不成立：① 有限源（from_iter）会把整条流消费完（实测 tap 计数 3/3）再在 complete 时发 E::default()；② 同步无限源（iterate / repeat_infinite / cycle / unfoldr）上没有早停触发点，也没有 interrupt 调用 ⇒ 订阅永不返回（与 BUG-43 同族的空转形态）。修复：index < 0 时订阅即发 E::default() 并返回空订阅，一个源值都不取（与 `take(n<=0)` 的即时完成口径一致）。
- reported_by: deveco（T0r12 DevEco 巡检）
## BUG-54 [2026-12-19T17:52:48Z] [medium] FIXED
- summary: rhop_task parse_iso 只校验 dd<=31：2026-02-30 / 2026-04-31 / 非闰年 02-29 被接受并静默滚动成下个月
- detail: 位置：rhop_task/task_models.mbt parse_iso。日期合法性只判 `mo in 1..12 && dd in 1..31`，随后交给 days_from_civil —— 后者对越界日期是按公历连续推进的，于是 `2026-02-30` → 3 月 2 日（1772409600）、`2026-04-31` → 5 月 1 日、`2026-02-29` → 3 月 1 日，调用方拿到一个「合法 ISO 文本解析出的、却与输入不同的日期」而无任何提示。受影响的正是 lock 过期时间 / scheduled_at 这类由 iso_add_seconds + parse_iso 往返生成的字段。修复：新增 is_leap_year + days_in_month，按当月真实天数校验（闰年 2 月 29 日仍放行）。
- reported_by: deveco（T0r12 DevEco 巡检）
## BUG-55 [2026-12-19T17:52:56Z] [high] FIXED
- summary: monitor native watcher stop 单发 CancelSynchronousIo 有窗口：线程落在「解析事件」段时打不断，stop 超时后线程泄漏且后续 start 永久放弃
- detail: 位置：monitor/watch_native_stubs.c moonbit_watch_stop + watch_thread。① stop 只调一次 CancelSynchronousIo 再 WaitForSingleObject(2s)；线程若恰好处于「解析/派发事件」阶段（此刻没有在途 I/O），Cancel 没有可取消目标，线程随后重新进入 ReadDirectoryChangesW 阻塞 ⇒ 本次 stop 等满 2s 超时，g_active_threads 停在 1。② 因 stop 失败时 g_thread 保持非 NULL，moonbit_watch_start 的「宁可不启动」分支会让**本次进程内所有后续 start 直接放弃**（watcher 永久失效），而泄漏线程还持有旧目录句柄。③ 线程循环里进入阻塞读之前没有停止检查，即使 stop 已置位也会再次阻塞。实测：moon test --target native 全量 2 次中出现 1 次红（`monitor/fs_native_wbtest.mbt:207` `1 != 0`）。修复：a) 线程循环每轮进 I/O 前先 `WaitForSingleObject(g_stop_event, 0)`，stop 落在处理窗口时自觉退出；b) stop 改为「有限轮 Cancel + 短等」（40×50ms ≈ 2s 总预算，与旧超时同量级），只要线程一进 I/O 就被打断，把窗口覆盖掉；c) 回归锁的断言改为「有限等待后必须归零」（真泄漏仍会打红，判据不放松）。
- reported_by: deveco（T0r12 DevEco 巡检）


### FIXED(2026-12-19T17:59:02Z / BUG-52, BUG-53, BUG-54, BUG-55)
- evidence: 四处均改动真源并配回归锁；三处做了仓内 temp/ 变异对照（备份→改回旧实现→跑→还原→删备份），一处（native 线程竞态）为时序窗口、变异不可确定性复现，按「代码证据 + 多轮稳定复跑」立据：① BUG-52 真源 rx/ops_time.mbt（debounce_on 改为「每值重排 + gen 代号」，删掉 running 标志）；锁 test-suit/core/debounce_window_test.mbt 3 例（窗口重置 / 连续值只吐末值且窗口后移 / 完成时立即吐挂起值）；变异对照（删 dispose + gen 守卫，复现旧实现）实测 `[2] != []` 两例红，还原后 30/30 绿。② BUG-53 真源 rx/ops_filter.mbt（element_at index<0 立即 Err + 空订阅）；锁 test-suit/filter/element_at_negative_test.mbt 3 例（负下标不消费源 / 正下标行为不变 / 越界仍 Err）；变异对照（`if false && index < 0`）实测 `3 != 0` 红，还原后 41/41 绿。③ BUG-54 真源 rhop_task/task_models.mbt（新增 is_leap_year/days_in_month，parse_iso 按当月天数校验）；锁 test-suit/rhop_task/parse_iso_calendar_test.mbt 2 例（拒绝 02-30/04-31/06-31/非闰年 02-29/13 月；放行 2024-02-29、2000-02-29、01-31、12-31）；变异对照（days_in_month 恒 31）实测 `Some(1772409600) != None` 红，还原后 112/112 绿。④ BUG-55 真源 monitor/watch_native_stubs.c（进 I/O 前检查 stop_event；stop 改有限轮 Cancel+短等）；锁 monitor/fs_native_wbtest.mbt 既有两例（stop 零残留 / 换目录重启不泄漏）改为「有限等待后必须归零」；修复前 native 全量 2 跑 1 红，修复后 monitor 包连跑 8 次全绿、native 全量 2 次全绿。最终门禁：moon fmt --check = 0、moon check 0 errors、moon build --target js 绿、全量 js 952/945/7/0、native 734/727/7/0、wasm 682/675/7/0，moon info 无 .mbti 变更（公开 API 零漂移）。
## BUG-56 [2026-12-19T20:36:12Z] [high] FIXED
- summary: [BUG-56] rx 组合操作符终止后仍订阅/不中断第二个同步源：zip/amb/combine_latest/with_latest_from/sequence_equal 在结果收口后空转或过量消费
- detail: 位置：rx/ops_composite.mbt（zip / amb / combine_latest / with_latest_from / sequence_equal）。
旧实现均「先订阅 a、再无 koşullu订阅 b」，终止时只 dispose 句柄：
① a 在订阅期就完成/报错（空源、同步 error）后 b 仍被订阅并被完整消费（有限源白跑整条流）；
② 同步源在 subscribe_fn 返回前没有句柄可 dispose，终止时也不唤醒 interrupt 通道 ⇒ repeat_infinite / iterate / cycle / unfoldr 在「结果已收口」的保护下空转到死，订阅永不返回（与 BUG-43/53 同族）。
③ combine_latest / with_latest_from 缺「某源从未发值即完成 ⇒ 结果立即完成」的 Rx 语义。
修复：新增 stop_subscription（先唤醒 interrupt 再 dispose），终止路径统一走它；a 已收口/胜负已定后不再订阅 b；补齐静默源完成的即时收口。
实测（计数同步源）：zip(empty,50) 消费 50→期望 0；zip([1,2],50) 消费 50→期望 2；amb([1],50) 消费 50→期望 0；combine_latest(empty,50) 消费 50→期望 0；sequence_equal(error,50) 消费 50→期望 0。另 zip([1,2], repeat_infinite(9)) 与 amb([1], repeat_infinite(9)) 修复前挂死，修复后正常返回。
回归锁：test-suit/composite/composite_termination_test.mbt（8 例）；变异对照 6 项（关 interrupt 唤醒 / 各订阅守卫）逐项红，还原后绿。
- reported_by: deveco（DevEco 巡检批 11）
## BUG-57 [2026-12-19T20:36:31Z] [medium] FIXED
- summary: [BUG-57] rhop_task 结果截断把 UTF-16 码元当字节：CJK 预算放宽 3 倍、代理对边界回落整段原文
- detail: 位置：rhop_task/task_queue.mbt 的 TaskQueue::encode_result。
旧实现用 String::length()（UTF-16 码元数）对比字段 result_max_bytes，再用 plain.get_view(start=0,end=result_max_bytes) 切片：
① CJK 文本 1 码元 = 3 字节 ⇒ 「2000 字节」预算实际放宽到最多 6000 字节，库行/链路预算形同虚设；
② 切点落在代理对（emoji，2 码元）中间时 get_view 返回 None，旧实现回落成**整段原文**塞进「截断摘要」，超限保护彻底失效（也是「截断摘要里藏着全量负载」的静默放大）。
修复：新增 truncate_utf8_head —— 先 @rp.bytes_of_utf8 编码，再按字节判/按字节裁，回退到字符边界（续字节 10xxxxxx）后 utf8_text 解码；摘要新增 result_bytes（UTF-8 字节数），result_chars 仍为码元数。
实测（result_max_bytes=10，CJK 24 字）：修复前 result_head 28 字节（>10），修复后 ≤10；result_max_bytes=5 + 「😀」×6：修复前 result_head 回落整段原文（24 字节），修复后 4 字节且可无损往返。
回归锁：test-suit/rhop_task/task_queue_test.mbt 两例「结果截断按 UTF-8 字节预算（CJK 不得 3 倍超限）」「结果截断不得在代理对中间切断（也不得回落整段原文）」；变异对照（还原旧 get_view 码元切片）实测两例红，还原后绿。
- reported_by: deveco（DevEco 巡检批 11）


### FIXED(2026-12-19T20:36:45Z / BUG-56, BUG-57)
- evidence: 真源：rx/ops_composite.mbt（新增 stop_subscription + 各终止路径统一收口 + 订阅守卫 + combine_latest/with_latest_from 静默源即时完成）；rhop_task/task_queue.mbt（新增 truncate_utf8_head，encode_result 按 UTF-8 字节判/裁，摘要加 result_bytes）。
回归锁：test-suit/composite/composite_termination_test.mbt（8 例）、test-suit/rhop_task/task_queue_test.mbt（新增 2 例）。
变异对照：composite 侧 6 项（关 interrupt 唤醒 / zip、amb、combine_latest、with_latest_from、sequence_equal 的订阅守卫）逐项实测红（50 != 0 / 50 != 2），还原后绿；queue 侧还原旧 get_view 码元切片，两例红，还原后绿。全部临时备份落仓内 temp/，跑完即删。
## BUG-58 [2026-12-20T01:29:03Z] [high] FIXED
- summary: rx is_empty 无早停：同步无限源上订阅永不返回（100% CPU 空转），且不消费 interrupt 通道
- detail: 位置：rx/ops_conditions.mbt Observable::is_empty。

现象：结论在**首个值**到达时就已确定（非空 ⇒ false），但旧实现只翻转 empty 标志位、既不置 stopped 也不调用 interrupt，一路把源读到底。对同步无限源（iterate / repeat_infinite / cycle / unfoldr）就是 while 循环永不退出：实测 moon test -p test-suit/filter -f "*is_empty*" 120s 超时挂死（RED）。同时它把 downstream.interrupt 原样转发给上游、自己却从不使用，属于 BUG-43 早停家族里唯一漏网的一个（every / some / find / find_index 都已收口）。

修复：按同族口径自建 interrupt 通道（let interrupt = Ref::Ref(None)），首值到达时 stopped=true → next(false) → 优先 interrupt_fn()、无通道退回 dispose，再 complete；error/complete 一并加 stopped 守卫。

回归锁：test-suit/filter/interrupt_stop_test.mbt 新增「interrupt: is_empty stops a synchronous infinite source」。
- reported_by: deveco（T0r14 DevEco 巡检）
## BUG-59 [2026-12-20T01:29:20Z] [medium] FIXED
- summary: rhop_task clean_stale_locks 忽略 cancel_requested：已请求取消的任务被回收成永远领不到的 RETRY_PENDING 僵尸
- detail: 位置：rhop_task/task_store.mbt SqliteTaskStore::clean_stale_locks。

现象：cancel() 对 LOCKED/RUNNING 的任务只置 cancel_requested 标记，指望 worker 在安全点自行终止。若 worker 先死（锁过期被回收），旧实现一律按「未超重试 → RETRY_PENDING」处理，而 claim_next 的候选 SQL 过滤 `cancel_requested = 0` ⇒ 这条任务既永远领不到、也永远不落终态，成为僵尸（重试预算还被白白消耗一次）。

修复：回收时先看 cancel_requested —— 为真则直接落 CANCELLED（清 worker/lock/expire，写 end_time，不消耗 retry_count，因为取消不是失败）；为假才走原有 RETRY_PENDING / FAILED 分支。

回归锁：test-suit/rhop_task/task_store_test.mbt 新增「store · 已请求取消的任务在锁过期回收时必须落 CANCELLED（不得留僵尸）」，修复前实测 `RetryPending != Cancelled`。
- reported_by: deveco（T0r14 DevEco 巡检）
## BUG-60 [2026-12-20T01:29:28Z] [medium] FIXED
- summary: normalize_path 把盘符根 "C:/" 削成 "C:"（与自身注释契约相反，Windows 语义被静默改指向）
- detail: 位置：rhop/transport_local.mbt normalize_path（与 monitor/watcher_js.mbt normalize_root 同口径双份实现）。

现象：函数注释明确写「去尾斜杠，但保留 "/"、"C:/" 这类根形态」，实际 `collapsed.length() > 1 && has_suffix("/")` 会把 "C:/" 削成 "C:"。Windows 上 "C:" 是「C 盘当前目录」而非驱动器根，归一化静默改了指向；monitor 侧同款实现还把单文件事件路径退化成 "C:"。既有白盒测试 watcher_js_wbtest 甚至把错误期望（normalize_root("C:/") == "C:"）写进了锁里。

修复：判 is_drive_root（len==3 且第 2 字符为 ':'）时不削；同时保留裸 UNC 前缀 "//" 不被削成 "/"。

回归锁：test-suit/rhop_js/transport_test.mbt 新增 C:/、E:\、C: 三条断言（修复前实测 `"C:" != "C:/"`）；monitor/watcher_js_wbtest.mbt 把盘符根期望改为 "C:/" 并补 E:\。
- reported_by: deveco（T0r14 DevEco 巡检）
## BUG-61 [2026-12-20T01:29:45Z] [low] FIXED
- summary: rhop_task mask_value 负数 keep 原样泄露明文（take_prefix/get_view 边界回落整串）
- detail: 位置：rhop_task/task_secrets.mbt mask_value。

现象：keep < 0 时 `value.length() <= keep * 2` 恒假，进而 take_prefix 的 `n >= s.length()` 守卫也失效（n 为负），get_view(start=0, end=负数) 返回 None → 回落成整串 ⇒ 「打码」函数把明文完整吐出来（实测 mask_value("secret-token", -3) == "secret-token***"）。打码函数在任何入参下都不该泄露原文；这是安全相关的边界缺陷，虽然现有内部调用都固定传 2，但函数是 pub API。

修复：负数 keep 一律按 0 处理；k == 0 时直接返回全量打码形态（明文 "***"、密文 "***CIPHER***"），不进切片分支。

回归锁：test-suit/rhop_task/task_secrets_test.mbt 新增「secrets · mask_value 负 keep 不得原样泄露（打码边界）」，修复前实测 `"secret-token***" != "***"`。
- reported_by: deveco（T0r14 DevEco 巡检）


### FIXED(2026-12-20T01:41:50Z / BUG-58, BUG-59, BUG-60, BUG-61)
- evidence: 四处均改真源并配回归锁（先写锁实测红 → 改源码 → 转绿），另做三处仓内 temp/ 变异对照（备份→改坏→跑红→还原→删备份）：

① BUG-58 真源 rx/ops_conditions.mbt（is_empty 自建 interrupt 通道，首值即 stopped/next(false)/中断上游/complete，error 与 complete 加守卫）。回归锁 test-suit/filter/interrupt_stop_test.mbt「interrupt: is_empty stops a synchronous infinite source」——修复前 moon test -p test-suit/filter -f "*is_empty*" 120s 超时挂死（RED），修复后绿。
② BUG-59 真源 rhop_task/task_store.mbt（clean_stale_locks 先判 cancel_requested → CANCELLED，不耗 retry_count）。回归锁 test-suit/rhop_task/task_store_test.mbt「store · 已请求取消的任务在锁过期回收时必须落 CANCELLED（不得留僵尸）」——修复前 `RetryPending != Cancelled`；变异对照（把分支改成 false && rec.cancel_requested）实测同一条红，还原后 116/116 绿。
③ BUG-60 真源 rhop/transport_local.mbt + monitor/watcher_js.mbt（is_drive_root 不削 "C:/"、保留裸 "//"）。回归锁 test-suit/rhop_js/transport_test.mbt 新增 C:/、E:\、C: 三条断言——修复前 `"C:" != "C:/"`；变异对照（is_drive_root 恒 false）实测同一红，还原后 60/60 绿；monitor/watcher_js_wbtest.mbt 更正错误期望并补 E:\，7/7 绿。
④ BUG-61 真源 rhop_task/task_secrets.mbt（mask_value 负数 keep 钳到 0，k==0 直接全量打码）。回归锁 test-suit/rhop_task/task_secrets_test.mbt「secrets · mask_value 负 keep 不得原样泄露（打码边界）」——修复前 `"secret-token***" != "***"`；变异对照（k = keep 不钳制）实测同一红，还原后 116/116 绿。

最终门禁（全量复跑）：moon fmt --check = 0；moon check 0 errors（237 存量警告）；moon build --target js 成功；moon test js 965/958/7/0、native 744/737/7/0（前置 sqlite/vendor 进 PATH）、wasm 692/685/7/0；moon info 无 .mbti 变更（公开 API 零漂移）。
## BUG-62 [2026-12-20T07:02:36Z] [high] FIXED
- summary: [BUG-62] rhop_task mask_value 超大 keep 因 Int32 乘法溢出原样泄露明文
- detail: 位置：rhop_task/task_secrets.mbt mask_value。判据 `value.length() <= k * 2` 在 k 极大时 Int32 回绕成负数（k=2_000_000_000 ⇒ 2*k=-294967296），判据恒假；take_prefix 的 `n >= len` 守卫因 n 远超长度直接返回整串，drop_prefix 负下标返回 ""，结果 `"secret-token***"`（明文原样）。BUG-61 只钳了负 keep，没防乘法溢出。修：k 先收敛到 len，再用减法判短值（k >= ceil(len/2)）。回归锁：test-suit/rhop_task/task_secrets_test.mbt「mask_value 超大 keep 不得原样泄露明文」（修复前 `"secret-token***" != "***"`）。
- reported_by: deveco（T0r15 DevEco 巡检）
## BUG-63 [2026-12-20T07:02:53Z] [medium] FIXED
- summary: [BUG-63] rx retry_with_backoff 位移溢出使退避延迟变负，指数退避退化成重试风暴
- detail: 位置：rx/ops_error.mbt retry_with_backoff_on。`let shift = 1 << attempts.val` 为 Int32 位移，attempts=31 时 `1 << 31 = -2147483648` ⇒ delay = initial_ms * 负数 ⇒ set_timer 到期时刻落在过去，下一次 advance 立刻重试（指数退避退化为重试风暴，每 32 次重演一次）；initial_ms 很大时乘法本身也溢出。修：指数封顶 30、倍数改用 Int64 位移并饱和乘法（上限 1e12 ms）、负/零初始值按 0。回归锁：test-suit/core/core_test.mbt「retry_with_backoff 退避延迟不得因位移溢出回绕成负数」（修复前第 33 次尝试被立刻触发，33 != 32）。
- reported_by: deveco（T0r15 DevEco 巡检）
## BUG-64 [2026-12-20T07:03:09Z] [medium] FIXED
- summary: [BUG-64] rhop_task parse_iso 溢出 epoch 静默饱和到 Int64 上限（锁/心跳永不失效）
- detail: 位置：rhop_task/task_models.mbt parse_iso 的 epoch 分支。直接 `v.to_int64()`，超出 Int64 可表达域的数字文本被静默饱和到 9223372036854775807（实测 parse_iso("99999999999999999999") == Some(Int64 上限)）⇒ 伪造的巨大时间戳变成「很久以后」，锁到期/心跳存活比较永远为假（锁永不回收、死节点被判活着）。与 envelope optional_int「绝不静默截断/改值」口径分叉。修：按公历可表示域（-62135596800 ~ 253402300799，公元 1 年 ~ 9999-12-31）显式拒绝。回归锁：test-suit/rhop_task/task_models_test.mbt「parse_iso 拒绝溢出 epoch」（修复前 `Some(9223372036854775807) != None`）。
- reported_by: deveco（T0r15 DevEco 巡检）
## BUG-65 [2026-12-20T07:03:25Z] [medium] FIXED
- summary: [BUG-65] rhop_task TaskRecord::validate 全仓零调用，submit 不校验导致非法 timeout/Inf 记录落库
- detail: 位置：rhop_task/task_queue.mbt TaskQueue::submit + task_models.mbt TaskRecord::validate。validate 文档写「写入前调用」，实际全仓零调用（死代码）；submit 直接封包落库 ⇒ timeout_min=0 / Infinity、retry_count>max_retries 之类非法记录照单全收。claim_next 用 timeout_min*60 算租约：Inf 让 iso_add_seconds 产出 Int64 上限 expire_time（clean_stale_locks 永判不到过期，任务被永久占住）；0 让租约瞬间过期（反复回收重派）。另 validate 的 `<= 0.0` / `< 0.0` 对 NaN 恒假、Inf 也放行。修：submit 先 validate()；validate 显式拒绝 NaN/Inf。回归锁：test-suit/rhop_task/task_queue_test.mbt「submit 必须校验记录：非法 timeout/重试参数不得落库」（修复前 timeout_min=0 返回 Ok）。
- reported_by: deveco（T0r15 DevEco 巡检）


### FIXED(2026-12-20T07:03:50Z / BUG-62, BUG-63, BUG-64, BUG-65)
- evidence: 真源：rhop_task/task_secrets.mbt（k 收敛到 len + 减法判短值）、rx/ops_error.mbt（指数封顶 30 + Int64 位移 + 饱和乘法 max_delay_ms=1e12）、rhop_task/task_models.mbt（epoch 区间 [-62135596800, 253402300799] 显式拒绝；validate 拒绝 NaN/Inf）、rhop_task/task_queue.mbt（submit 先 validate）。回归锁：test-suit/rhop_task/task_secrets_test.mbt「mask_value 超大 keep 不得原样泄露明文」、test-suit/core/core_test.mbt「retry_with_backoff 退避延迟不得因位移溢出回绕成负数」、test-suit/rhop_task/task_models_test.mbt「parse_iso 拒绝溢出 epoch」、test-suit/rhop_task/task_queue_test.mbt「submit 必须校验记录」，四条修复前分别实测红（"secret-token***" != "***" / 33 != 32 / Some(9223372036854775807) != None / timeout_min=0 返回 Ok）。变异对照 4 项（仓内 temp/ 备份→改坏→跑红→还原→删备份）：去掉 k 钳制并还原乘法判据→红；还原 Int32 位移退避→红；关掉 epoch 区间守卫→红；关掉 submit 校验→红；各自还原后转绿。门禁：js 969/962/7/0、native 747/740/7/0、wasm 695/688/7/0，fmt 门绿。
## BUG-66 [2026-12-29T03:26:19Z] [medium] FIXED
- summary: [BUG-66] rx Itor zip 家族先耗一方却仍提前消费其余各方（tuple 求值非短路）
- detail: 位置：rx/ops_itor_haskell.mbt Itor::zip_with / zip3 / zip_with3 / zip4~zip7 / zip_with4~zip7。实现用 `match (src_a.next(), src_b.next(), ...)` 一次性按元组求值，即使 src_a 已耗尽仍会把 src_b..src_g 各消费一个元素（实测 zip([1], [10,20,30]) 后 b 剩余 [30]，应保留 [20,30]）；Haskell zip 语义要求惰性、短的一侧耗尽即止，不得多消耗任何一方。
- 修复：所有 zip/zip_with 家族改为逐个 match 取数、任一方 None 立即 return None，不再提前消费后续迭代器。
- 回归锁：test-suit/itor/itor_haskell_test.mbt 新增「haskell-itor2: zip 短路不再多消费耗尽侧之外的一侧」「haskell-itor2: zip3/zip7 短路不越界消费」（修复前实测 b 剩余 [30] != [20,30]）。
- reported_by: deveco（T0r4 DevEco 巡检）

### FIXED(2026-12-29T03:26:19Z / BUG-66)
- evidence: 真源 rx/ops_itor_haskell.mbt（zip_with/zip3/zip_with3/zip4~zip7/zip_with4~zip_with7 共 10 个函数改为顺序 match 短路）。回归锁 test-suit/itor/itor_haskell_test.mbt 两条新增用例（修复前 zip 多消费、b 剩余 [30] != [20,30]）。门禁：js 971/964/7/0（基线 969 + 2）、fmt 门绿、moon check 0 errors。
