// ============================================================================
// rhop_task · 队列层测试（js 目标）
//
// 覆盖：提交（载荷加密/明文两种）、claim→running→done 全链路、结果加密与截断、
//       失败与重试（含超限）、取消（未开跑 vs 运行中）、状态计数、载荷完整性。
// ============================================================================

///|
extern "js" fn ffi_qt_mkdtemp(prefix : String) -> String =
  #| (prefix) => { try { const G = globalThis; if (!G.__rxmbt_tmp_reg) { G.__rxmbt_tmp_reg = new Set(); } if (!G.__rxmbt_tmp_hook) { G.__rxmbt_tmp_hook = true; process.on("exit", () => { try { const fsm = process.getBuiltinModule("node:fs"); for (const d of G.__rxmbt_tmp_reg) { try { fsm.rmSync(d, { recursive: true, force: true }); } catch (_e) {} } G.__rxmbt_tmp_reg.clear(); } catch (_e2) {} }); } const fs = process.getBuiltinModule("node:fs"); const os = process.getBuiltinModule("node:os"); const path = process.getBuiltinModule("node:path"); const d = fs.mkdtempSync(path.join(os.tmpdir(), String(prefix) + "-")); G.__rxmbt_tmp_reg.add(d); return d; } catch (_e) { return ""; } }

///|
extern "js" fn ffi_qt_join(dir : String, name : String) -> String =
  #| (dir, name) => { try { return process.getBuiltinModule("node:path").join(String(dir), String(name)); } catch (_e) { return String(dir) + "/" + String(name); } }

///|
extern "js" fn ffi_qt_rmrf(p : String) -> Unit =
  #| (p) => { try { process.getBuiltinModule("node:fs").rmSync(String(p), { recursive: true, force: true }); } catch (_e) {} }

///|
/// 开一个队列（可带密钥）。
fn open_queue(
  with_key : Bool,
  max_result_bytes : Int32,
) -> (@rt.TaskQueue, String) raise {
  let dir = ffi_qt_mkdtemp("rhop-queue")
  let db = ffi_qt_join(dir, "q.db")
  let spec = match @rt.TaskStoreSpec::for_kind("sqlite-local", db) {
    Ok(v) => v
    Err(e) => fail("spec: \{e}")
  }
  let store = match @rt.SqliteTaskStore::open(spec) {
    Ok(v) => v
    Err(e) => fail("open: \{e}")
  }
  let crypto = if with_key {
    Some(@rp.RhopCrypto::from_key("queue-test-key"))
  } else {
    None
  }
  (@rt.TaskQueue::new(store, crypto, 900.0, with_key, max_result_bytes), dir)
}

///|
test "queue · 提交时加密载荷 + 解密还原 + sha 完整性" {
  let (q, dir) = open_queue(true, 65536)
  assert_true(@rt.TaskQueue::crypto_enabled(q))
  let now = @rt.utcnow_iso()
  let payload = @json.parse("{\"cmd\": \"jump.probe\", \"n\": 7}") catch {
    _ => fail("x")
  }
  let rec = @rt.TaskRecord::new("p1").with_value(payload)
  assert_eq(@rt.TaskQueue::submit(q, [rec], now), Ok(1))
  let got = match @rt.TaskQueue::store_of(q).get_task("p1") {
    Ok(Some(v)) => v
    _ => fail("p1 未写入")
  }
  // 载荷被加密成 rhop 信封（含 alg=fernet），且 sha 已记
  match got.payload_enc {
    Some(enc) => {
      assert_true(enc.contains("\"alg\""))
      assert_true(enc.contains("\"fernet\""))
    }
    None => fail("payload_enc 应为密文")
  }
  assert_true(got.payload_sha is Some(_))
  assert_true(@rt.TaskQueue::verify_payload_sha(q, got))
  // 解密还原
  match @rt.TaskQueue::decrypt_payload(q, got) {
    Ok(j) => assert_eq(Json::stringify(j), Json::stringify(payload))
    Err(e) => fail("解密失败: \{e}")
  }
  // 篡改密文后 sha 校验失败
  let tampered = {
    ..got,
    payload_enc: Some("{\"v\": 1, \"alg\": \"fernet\", \"ct\": \"AAAA\"}"),
  }
  assert_false(@rt.TaskQueue::verify_payload_sha(q, tampered))
  @rt.TaskQueue::close(q)
  ffi_qt_rmrf(dir)
}

///|
/// 完整性/可诊断回归（BUG-49）：payload_enc 是 fernet 信封但解不开时
/// （无密钥 / 密文被篡改）必须返回 Err，绝不能把信封本身当明文载荷返回。
test "queue · 不可解密的密文信封必须 Err（不得按明文返回）" {
  let env_text = "{\"v\": 1, \"alg\": \"fernet\", \"ct\": \"AAAA\"}"
  // ① 无密钥：无法解密 ⇒ Err
  let (q_no_key, dir1) = open_queue(false, 65536)
  let rec1 = @rt.TaskRecord::new("no-key").with_payload(env_text, "")
  match @rt.TaskQueue::decrypt_payload(q_no_key, rec1) {
    Err(_) => ()
    Ok(j) =>
      fail("无密钥时不得把信封当明文：\{Json::stringify(j)}")
  }
  @rt.TaskQueue::close(q_no_key)
  ffi_qt_rmrf(dir1)
  // ② 有密钥但密文被篡改（BAD_TOKEN）⇒ Err
  let (q, dir2) = open_queue(true, 65536)
  let rec2 = @rt.TaskRecord::new("tampered").with_payload(env_text, "")
  match @rt.TaskQueue::decrypt_payload(q, rec2) {
    Err(_) => ()
    Ok(j) =>
      fail("密文损坏时不得把信封当明文：\{Json::stringify(j)}")
  }
  @rt.TaskQueue::close(q)
  ffi_qt_rmrf(dir2)
}

///|
test "queue · 无密钥时载荷以明文存（不假装加密）" {
  let (q, dir) = open_queue(false, 65536)
  assert_false(@rt.TaskQueue::crypto_enabled(q))
  let now = @rt.utcnow_iso()
  let payload = @json.parse("{\"a\": 1}") catch { _ => fail("x") }
  assert_eq(
    @rt.TaskQueue::submit(
      q,
      [@rt.TaskRecord::new("p2").with_value(payload)],
      now,
    ),
    Ok(1),
  )
  let got = match @rt.TaskQueue::store_of(q).get_task("p2") {
    Ok(Some(v)) => v
    _ => fail("p2 未写入")
  }
  match got.payload_enc {
    Some(enc) => {
      // 明文 JSON（可被直接解析），不是信封
      assert_true(enc.contains("\"a\""))
      assert_false(enc.contains("fernet"))
      let back = @json.parse(enc) catch {
        _ => fail("明文载荷应可解析")
      }
      assert_eq(Json::stringify(back), Json::stringify(payload))
    }
    None => fail("payload_enc 应有明文")
  }
  @rt.TaskQueue::close(q)
  ffi_qt_rmrf(dir)
}

///|
test "queue · claim → running → done 全链路（结果加密）" {
  let (q, dir) = open_queue(true, 65536)
  let now = @rt.utcnow_iso()
  assert_eq(
    @rt.TaskQueue::submit(
      q,
      [@rt.TaskRecord::new("run1").with_value(Json::string("x"))],
      now,
    ),
    Ok(1),
  )
  // claim
  let claimed = match @rt.TaskQueue::claim(q, "w1", now) {
    Ok(Some(v)) => v
    Ok(None) => fail("应领到 run1")
    Err(e) => fail("claim: \{e}")
  }
  assert_eq(claimed.task_name, "run1")
  assert_eq(claimed.state, @rt.TaskState::Locked)
  // running
  assert_eq(@rt.TaskQueue::mark_running(q, "run1", now), Ok(true))
  // done（结果加密）
  let result = @json.parse("{\"ok\": true, \"out\": \"你好\"}") catch {
    _ => fail("x")
  }
  assert_eq(@rt.TaskQueue::mark_done(q, "run1", result, now), Ok(true))
  let done = match @rt.TaskQueue::store_of(q).get_task("run1") {
    Ok(Some(v)) => v
    _ => fail("run1 丢失")
  }
  assert_eq(done.state, @rt.TaskState::Completed)
  assert_true(done.start_time is Some(_))
  assert_true(done.end_time is Some(_))
  // 结果是密文，可用同一 crypto 解回
  match done.back_info {
    Some(back) => {
      assert_true(back.contains("fernet"))
      let crypto = @rp.RhopCrypto::from_key("queue-test-key")
      let r = crypto.decrypt_verify(back)
      assert_true(r.ok)
      match r.payload {
        Some(p) => assert_eq(Json::stringify(p), Json::stringify(result))
        None => fail("结果解密无内容")
      }
    }
    None => fail("back_info 应有结果")
  }
  @rt.TaskQueue::close(q)
  ffi_qt_rmrf(dir)
}

///|
test "queue · 结果超限截断（带 __truncated__ 标记）" {
  let (q, dir) = open_queue(false, 40)
  let now = @rt.utcnow_iso()
  assert_eq(@rt.TaskQueue::submit(q, [@rt.TaskRecord::new("big")], now), Ok(1))
  let _ = @rt.TaskQueue::claim(q, "w1", now)
  let _ = @rt.TaskQueue::mark_running(q, "big", now)
  let long = Json::string("x".repeat(500))
  assert_eq(@rt.TaskQueue::mark_done(q, "big", long, now), Ok(true))
  let rec = match @rt.TaskQueue::store_of(q).get_task("big") {
    Ok(Some(v)) => v
    _ => fail("big 丢失")
  }
  match rec.back_info {
    Some(back) => {
      assert_true(back.contains("\"truncated\":true"))
      assert_true(back.contains("truncate_hint"))
      // 截断后的整体长度受控
      assert_true(back.length() < 400)
    }
    None => fail("back_info 应有截断结果")
  }
  @rt.TaskQueue::close(q)
  ffi_qt_rmrf(dir)
}

///|
test "queue · 加密结果超限：截断必须发生在明文侧（密文截断 = 解不开）" {
  let (q, dir) = open_queue(true, 40)
  let now = @rt.utcnow_iso()
  assert_eq(
    @rt.TaskQueue::submit(q, [@rt.TaskRecord::new("sealed-big")], now),
    Ok(1),
  )
  let _ = @rt.TaskQueue::claim(q, "w1", now)
  let _ = @rt.TaskQueue::mark_running(q, "sealed-big", now)
  let long = Json::string("y".repeat(500))
  assert_eq(@rt.TaskQueue::mark_done(q, "sealed-big", long, now), Ok(true))
  let rec = match @rt.TaskQueue::store_of(q).get_task("sealed-big") {
    Ok(Some(v)) => v
    _ => fail("sealed-big 丢失")
  }
  match rec.back_info {
    Some(back) => {
      // 结果开了 encrypt_result ⇒ back_info 必须是**完整信封**
      let crypto = @rp.RhopCrypto::from_key("queue-test-key")
      let r = crypto.decrypt_verify(back)
      assert_true(r.ok)
      match r.payload {
        Some(p) => {
          let text = Json::stringify(p)
          // 截断标记必须能读到（旧实现截的是密文 ⇒ 解不开、标记全丢）
          assert_true(text.contains("\"truncated\":true"))
          assert_true(text.contains("truncate_hint"))
          assert_true(text.contains("result_head"))
        }
        None => fail("截断结果应可解密出 JSON")
      }
    }
    None => fail("back_info 应有截断结果")
  }
  @rt.TaskQueue::close(q)
  ffi_qt_rmrf(dir)
}

///|
test "queue · 失败与重试（含超限返回 false）" {
  let (q, dir) = open_queue(false, 65536)
  let now = @rt.utcnow_iso()
  let rec = @rt.TaskRecord::new("f1").with_max_retries(1)
  assert_eq(@rt.TaskQueue::submit(q, [rec], now), Ok(1))
  let _ = @rt.TaskQueue::claim(q, "w1", now)
  let _ = @rt.TaskQueue::mark_running(q, "f1", now)
  assert_eq(@rt.TaskQueue::mark_failed(q, "f1", "模拟失败", now), Ok(true))
  match @rt.TaskQueue::store_of(q).get_task("f1") {
    Ok(Some(r)) => {
      assert_eq(r.state, @rt.TaskState::Failed)
      assert_eq(r.last_err, Some("模拟失败"))
    }
    _ => fail("f1 丢失")
  }
  // 第一次重试：允许（retry_count 0 → 1）
  assert_eq(@rt.TaskQueue::retry_failed(q, "f1", now), Ok(true))
  match @rt.TaskQueue::store_of(q).get_task("f1") {
    Ok(Some(r)) => {
      assert_eq(r.state, @rt.TaskState::RetryPending)
      assert_eq(r.retry_count, 1)
    }
    _ => fail("f1 丢失")
  }
  // 再失败 → 已达上限（max_retries=1）→ retry_failed 返回 false
  let _ = @rt.TaskQueue::claim(q, "w1", now)
  let _ = @rt.TaskQueue::mark_running(q, "f1", now)
  let _ = @rt.TaskQueue::mark_failed(q, "f1", "再失败", now)
  assert_eq(@rt.TaskQueue::retry_failed(q, "f1", now), Ok(false))
  @rt.TaskQueue::close(q)
  ffi_qt_rmrf(dir)
}

///|
test "queue · 取消：未开跑直接 CANCELLED；运行中只打标记" {
  let (q, dir) = open_queue(false, 65536)
  let now = @rt.utcnow_iso()
  assert_eq(
    @rt.TaskQueue::submit(
      q,
      [@rt.TaskRecord::new("c1"), @rt.TaskRecord::new("c2")],
      now,
    ),
    Ok(2),
  )
  // c1 还没被领：直接取消
  assert_eq(@rt.TaskQueue::cancel(q, "c1", now), Ok(true))
  match @rt.TaskQueue::store_of(q).get_task("c1") {
    Ok(Some(r)) => assert_eq(r.state, @rt.TaskState::Cancelled)
    _ => fail("c1 丢失")
  }
  // c2 领走后取消：只打标记，状态不变
  let _ = @rt.TaskQueue::claim(q, "w1", now)
  assert_eq(@rt.TaskQueue::cancel(q, "c2", now), Ok(true))
  match @rt.TaskQueue::store_of(q).get_task("c2") {
    Ok(Some(r)) => {
      assert_eq(r.state, @rt.TaskState::Locked)
      assert_true(r.cancel_requested)
    }
    _ => fail("c2 丢失")
  }
  // 不存在
  match @rt.TaskQueue::cancel(q, "ghost", now) {
    Err(e) => assert_true(e.contains("任务不存在"))
    Ok(_) => fail("不存在应当 Err")
  }
  @rt.TaskQueue::close(q)
  ffi_qt_rmrf(dir)
}

///|
test "queue · 终态任务取消必须报错（不能谎报已取消）" {
  let (q, dir) = open_queue(false, 65536)
  let now = @rt.utcnow_iso()
  assert_eq(
    @rt.TaskQueue::submit(q, [@rt.TaskRecord::new("done1")], now),
    Ok(1),
  )
  let _ = @rt.TaskQueue::claim(q, "w1", now)
  let _ = @rt.TaskQueue::mark_running(q, "done1", now)
  assert_eq(@rt.TaskQueue::mark_done(q, "done1", Json::null(), now), Ok(true))
  // 已完成的任务「取消成功」是假承诺：状态不会变，cancel_requested 也无意义
  match @rt.TaskQueue::cancel(q, "done1", now) {
    Err(e) => assert_true(e.contains("终态") || e.contains("不可取消"))
    Ok(_) => fail("对已完成任务取消应当 Err")
  }
  // 库里状态与取消标记都不该被动过
  match @rt.TaskQueue::store_of(q).get_task("done1") {
    Ok(Some(r)) => {
      assert_eq(r.state, @rt.TaskState::Completed)
      assert_false(r.cancel_requested)
    }
    _ => fail("done1 丢失")
  }
  @rt.TaskQueue::close(q)
  ffi_qt_rmrf(dir)
}

///|
test "queue · 状态计数与列表" {
  let (q, dir) = open_queue(false, 65536)
  let now = @rt.utcnow_iso()
  assert_eq(
    @rt.TaskQueue::submit(
      q,
      [
        @rt.TaskRecord::new("a"),
        @rt.TaskRecord::new("b"),
        @rt.TaskRecord::new("c"),
      ],
      now,
    ),
    Ok(3),
  )
  let _ = @rt.TaskQueue::claim(q, "w1", now)
  let counts = match @rt.TaskQueue::status_counts(q) {
    Ok(v) => v
    Err(e) => fail("counts: \{e}")
  }
  assert_eq(counts.get_or_default("PENDING", 0), 2)
  assert_eq(counts.get_or_default("LOCKED", 0), 1)
  let locked = match
    @rt.TaskQueue::list_tasks(q, Some(@rt.TaskState::Locked), 10) {
    Ok(v) => v
    Err(e) => fail("list: \{e}")
  }
  assert_eq(locked.length(), 1)
  @rt.TaskQueue::close(q)
  ffi_qt_rmrf(dir)
}

///|
/// 读 back_info 的截断摘要字段（result_head / result_bytes）。
fn qt_parse_back(back : String) -> Json raise {
  @json.parse(back) catch {
    _ => fail("back_info 不是合法 JSON: \{back}")
  }
}

///|
test "queue · 结果截断按 UTF-8 字节预算（CJK 不得 3 倍超限）" {
  // 预算 10 字节；CJK 每字符 3 字节 ⇒ 旧实现按「字符数」判，10 个字符（30 字节）
  // 会被原样当 head，把「10 字节」预算放宽 3 倍。
  let (q, dir) = open_queue(false, 10)
  let now = @rt.utcnow_iso()
  assert_eq(@rt.TaskQueue::submit(q, [@rt.TaskRecord::new("cjk")], now), Ok(1))
  let _ = @rt.TaskQueue::claim(q, "w1", now)
  let _ = @rt.TaskQueue::mark_running(q, "cjk", now)
  let _ = @rt.TaskQueue::mark_done(
    q,
    "cjk",
    Json::string("中文中文中文中文中文中文"),
    now,
  )
  let done = match @rt.TaskQueue::store_of(q).get_task("cjk") {
    Ok(Some(v)) => v
    _ => fail("任务丢失")
  }
  let back = match done.back_info {
    Some(v) => v
    None => fail("back_info 应有截断摘要")
  }
  let parsed = qt_parse_back(back)
  match parsed {
    { "truncated": True, "result_head": String(head), .. } => {
      let head_bytes = @rp.bytes_of_utf8(head).length()
      // 头部必须是合法 UTF-8 且不超过字节预算；且不得是整段原文（旧实现回落整段）
      assert_true(head_bytes <= 10)
      assert_true(head != "中文中文中文中文中文中文")
    }
    _ => fail("截断摘要缺少 truncated/result_head")
  }
  @rt.TaskQueue::close(q)
  ffi_qt_rmrf(dir)
}

///|
test "queue · 结果截断不得在代理对中间切断（也不得回落整段原文）" {
  // 预算 5 字节；"😀" 4 字节且占 2 个 UTF-16 码元。旧实现在码元 5 处切片
  // （代理对中间）→ get_view 返回 None → result_head 回落成**整段原文**。
  let (q, dir) = open_queue(false, 5)
  let now = @rt.utcnow_iso()
  assert_eq(
    @rt.TaskQueue::submit(q, [@rt.TaskRecord::new("emoji")], now),
    Ok(1),
  )
  let _ = @rt.TaskQueue::claim(q, "w1", now)
  let _ = @rt.TaskQueue::mark_running(q, "emoji", now)
  let _ = @rt.TaskQueue::mark_done(
    q,
    "emoji",
    Json::string("😀😀😀😀😀😀"),
    now,
  )
  let done = match @rt.TaskQueue::store_of(q).get_task("emoji") {
    Ok(Some(v)) => v
    _ => fail("任务丢失")
  }
  let back = match done.back_info {
    Some(v) => v
    None => fail("back_info 应有截断摘要")
  }
  match qt_parse_back(back) {
    { "truncated": True, "result_head": String(head), .. } => {
      let head_bytes = @rp.bytes_of_utf8(head).length()
      assert_true(head_bytes <= 5)
      assert_true(head != "😀😀😀😀😀😀")
      // 头部本身可无损往返（没有半个代理对残留）
      let roundtrip = @rp.utf8_text(@rp.bytes_of_utf8(head))
      assert_eq(roundtrip, head)
    }
    _ => fail("截断摘要缺少 truncated/result_head")
  }
  @rt.TaskQueue::close(q)
  ffi_qt_rmrf(dir)
}

///|
test "queue · submit 必须校验记录：非法 timeout/重试参数不得落库" {
  let (q, dir) = open_queue(false, 65536)
  let now = @rt.utcnow_iso()
  // ① timeout_min=0：claim_next 会算出租约 0 秒（立刻过期、被反复回收）
  match
    @rt.TaskQueue::submit(
      q,
      [@rt.TaskRecord::new("bad_timeout").with_timeout_min(0.0)],
      now,
    ) {
    Err(e) => assert_true(e.contains("timeout_min"))
    Ok(_) => fail("timeout_min=0 的提交应当被拒")
  }
  // ② timeout_min=Infinity：租约 = Inf*60 → 锁到期时间饱和到 Int64 上限，
  //    clean_stale_locks 永远判不到过期（任务被永久占住）。
  let inf : Double = 1.0 / 0.0
  match
    @rt.TaskQueue::submit(
      q,
      [@rt.TaskRecord::new("bad_inf").with_timeout_min(inf)],
      now,
    ) {
    Err(e) => assert_true(e.contains("timeout_min"))
    Ok(_) => fail("timeout_min=Inf 的提交应当被拒")
  }
  // ③ retry_count 超过 max_retries：状态机从第一天起就是越界的
  let bad_retry = {
    ..@rt.TaskRecord::new("bad_retry"),
    retry_count: 5,
    max_retries: 3,
  }
  match @rt.TaskQueue::submit(q, [bad_retry], now) {
    Err(e) => assert_true(e.contains("max_retries"))
    Ok(_) => fail("retry_count 越界的提交应当被拒")
  }
  // 合法记录不受影响
  assert_eq(@rt.TaskQueue::submit(q, [@rt.TaskRecord::new("good")], now), Ok(1))
  @rt.TaskQueue::close(q)
  ffi_qt_rmrf(dir)
}
