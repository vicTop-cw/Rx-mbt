// TaskSync 版本水位回归锁。
//
// 契约（task_sync.mbt 文件头）：A/B 各持一份库，通过加密任务包「按 version
// 收敛成同样的库」；`mark_synced` 把「任务名 + 当时的 version」写进
// `_sync_log(peer, task_name, version, synced_at)`，version 这一列正是水位。
//
// 旧实现的两个待同步查询只做 `task_name NOT IN (SELECT task_name FROM _sync_log
// WHERE peer = ?)` —— **从不读 version**：一条任务只要同步过一次，之后本端再怎么
// 更新（version 自增）也永远不再进入待同步包，对端库从此停在旧版本，与「按
// version 收敛」的模块契约相反（同步水位那一列被写进库却从未被读）。
// 修复后：同步过但版本已变化的记录重新进入待同步，导出后水位推进、再次归零。

///|
test "sync · 已同步任务被更新后必须重新进入待同步（版本水位生效）" {
  let (sa, da) = open_local("A6")
  let now = @rt.utcnow_iso()
  let sync = @rt.TaskSync::new(sa, None, "peer-X")
  assert_eq(
    @rt.SqliteTaskStore::insert_tasks(sa, [@rt.TaskRecord::new("u1")]),
    Ok(1),
  )
  let before = match @rt.SqliteTaskStore::get_task(sa, "u1") {
    Ok(Some(r)) => r
    _ => fail("u1 丢失")
  }
  // 首轮同步：水位写到当前版本，pending 归零
  match @rt.TaskSync::export_and_mark(sync, 10, now) {
    Err(e) => fail("导出失败: \{e}")
    Ok(pair) => assert_eq(pair.1, 1)
  }
  assert_eq(@rt.TaskSync::pending_count(sync), Ok(0))
  // 本端更新任务（version 自增）
  match
    @rt.SqliteTaskStore::update_fields(
      sa,
      "u1",
      Json::object({ "priority": Json::number(9.0) }),
      now,
    ) {
    Err(e) => fail("更新失败: \{e}")
    Ok(ok) => assert_true(ok)
  }
  let after = match @rt.SqliteTaskStore::get_task(sa, "u1") {
    Ok(Some(r)) => r
    _ => fail("u1 丢失")
  }
  assert_true(after.version > before.version)
  // 版本已变 ⇒ 必须重新进入待同步
  assert_eq(@rt.TaskSync::pending_count(sync), Ok(1))
  let pack = match @rt.TaskSync::export_pending(sync, 10, now) {
    Err(e) => fail("导出失败: \{e}")
    Ok(v) => v
  }
  match pack {
    { "count": Number(c, ..), .. } => assert_eq(c, 1.0)
    _ => fail("导出包结构异常")
  }
  // 再推进一次水位：归零
  match @rt.TaskSync::mark_synced(sync, ["u1"], now) {
    Err(e) => fail("标记失败: \{e}")
    Ok(_) => ()
  }
  assert_eq(@rt.TaskSync::pending_count(sync), Ok(0))
  @rt.SqliteTaskStore::close(sa)
  ffi_sy_rmrf(da)
}
