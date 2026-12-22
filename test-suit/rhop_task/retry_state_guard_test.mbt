// TaskQueue::retry_failed 的状态门禁回归锁。
//
// 契约（源码文档与 vools 一致）：失败重试是 **FAILED → RETRY_PENDING**。
// 旧实现只判 `retry_count < max_retries`，随后用 `force=true` 调 set_state，
// 于是**终态任务也能被复活**：
//   - COMPLETED 的任务被 retry_failed 悄悄改成 RETRY_PENDING ⇒ 已交付的结果
//     会被重新领取、重复执行；
//   - CANCELLED 的任务被复活 ⇒ 「取消」被一次重试调用整体推翻。
// 修复后：非 FAILED 状态一律可诊断 Err，且库里状态/重试计数不被改动。

///|
test "queue · retry_failed 不得复活已完成任务" {
  let (q, dir) = open_queue(false, 65536)
  let now = @rt.utcnow_iso()
  assert_eq(@rt.TaskQueue::submit(q, [@rt.TaskRecord::new("rd1")], now), Ok(1))
  let _ = @rt.TaskQueue::claim(q, "w1", now)
  let _ = @rt.TaskQueue::mark_running(q, "rd1", now)
  assert_eq(@rt.TaskQueue::mark_done(q, "rd1", Json::null(), now), Ok(true))
  match @rt.TaskQueue::retry_failed(q, "rd1", now) {
    Err(e) => assert_true(e.contains("状态") || e.contains("FAILED"))
    Ok(_) => fail("已完成任务不得重试（应 Err）")
  }
  // 库里必须仍是 COMPLETED，且重试计数未被悄悄 +1
  match @rt.TaskQueue::store_of(q).get_task("rd1") {
    Ok(Some(r)) => {
      assert_eq(r.state, @rt.TaskState::Completed)
      assert_eq(r.retry_count, 0)
    }
    _ => fail("rd1 丢失")
  }
  @rt.TaskQueue::close(q)
  ffi_qt_rmrf(dir)
}

///|
test "queue · retry_failed 不得复活已取消任务" {
  let (q, dir) = open_queue(false, 65536)
  let now = @rt.utcnow_iso()
  assert_eq(@rt.TaskQueue::submit(q, [@rt.TaskRecord::new("rc1")], now), Ok(1))
  assert_eq(@rt.TaskQueue::cancel(q, "rc1", now), Ok(true))
  match @rt.TaskQueue::retry_failed(q, "rc1", now) {
    Err(e) => assert_true(e.contains("状态") || e.contains("FAILED"))
    Ok(_) => fail("已取消任务不得重试（应 Err）")
  }
  match @rt.TaskQueue::store_of(q).get_task("rc1") {
    Ok(Some(r)) => assert_eq(r.state, @rt.TaskState::Cancelled)
    _ => fail("rc1 丢失")
  }
  // 复活后再领取会把「取消」整体推翻：这里顺带锁住「取消后领不到活」
  match @rt.TaskQueue::claim(q, "w1", now) {
    Ok(None) => ()
    Ok(Some(r)) => fail("已取消任务不应可领取: \{r.task_name}")
    Err(_) => ()
  }
  @rt.TaskQueue::close(q)
  ffi_qt_rmrf(dir)
}
