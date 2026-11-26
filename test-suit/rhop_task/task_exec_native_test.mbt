// ============================================================================
// task_exec_native_test.mbt —— native 命令执行回归测试（T0r166 台账 BUG-7）
// 运行：moon test --target native
//
// 覆盖 moonbit_cmd_run C FFI 的三处缺陷（POSIX 分支同形修复一并锁住）：
//   ① argv 含空格被 CreateProcessW 解析拆分（旧裸空格拼接无引号）
//   ② stdout 超过管道容量被误报 "timeout"（旧实现退出后才读输出 → 死锁）
//   ③ cmdline ≥ 4096 栈溢出（旧固定 char[4096] 缓冲无边界检查）
// ============================================================================

///|
test "cmd_run ① argv 含空格保持单一参数（旧实现被拆成多个参数）" {
  // 同形在 js 目标已绿（task_exec_test.mbt "A && B; C" 格）；
  // native 旧实现："console.log('A && B; C')" 被空格拆成多参数 →
  // node -e 收到残缺脚本 → 语法错误、退出码非 0 → ok=false
  let policy = @rt.ExecPolicy::new(["cli:node"], false, 30.0)
  let payload = @json.parse(
    "{\"kind\":\"cli\",\"argv\":[\"node\",\"-e\",\"console.log('A && B; C')\"]}",
  ) catch {
    _ => fail("payload 解析失败")
  }
  let r = @rt.run_payload(policy, payload)
  assert_true(r.ok)
  assert_eq(r.output.trim().to_owned(), "A && B; C")
}

///|
test "cmd_run ② stdout > 64KB 完整收集（旧实现死锁误报 timeout）" {
  // 旧实现：子进程输出写满管道（Windows 匿名管道默认 4KB / POSIX 64KB）后
  // 阻塞在 write，父进程阻塞在等进程退出 → 死锁 → 策略超时后误报 "timeout"
  let policy = @rt.ExecPolicy::new(["cli:node"], false, 60.0)
  let payload = @json.parse(
    "{\"kind\":\"cli\",\"argv\":[\"node\",\"-e\",\"process.stdout.write('A'.repeat(200000))\"]}",
  ) catch {
    _ => fail("payload 解析失败")
  }
  let r = @rt.run_payload(policy, payload)
  assert_true(r.ok)
  assert_true(r.output.length() >= 200000)
}

///|
test "cmd_run ③ cmdline ≥ 4096 不崩溃（旧固定 4096 栈缓冲溢出）" {
  // 单个 5000 字符参数（无空格，与 ① 正交）→ 旧实现栈缓冲溢出（内存破坏）
  let mut long = ""
  for _ in 0..<5000 {
    long = long + "A"
  }
  let policy = @rt.ExecPolicy::new(["cli:node"], false, 30.0)
  let payload = Json::object({
    "kind": Json::string("cli"),
    "argv": Json::array([
      Json::string("node"),
      Json::string("-e"),
      Json::string("process.stdout.write('x')"),
      Json::string(long),
    ]),
  })
  let r = @rt.run_payload(policy, payload)
  assert_true(r.ok)
  assert_eq(r.output.trim().to_owned(), "x")
}
