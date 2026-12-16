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
