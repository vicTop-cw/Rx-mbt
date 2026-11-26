// ============================================================================
// P2（PLAN-2026-11-23）native 轨 SQLite 回归（mirror + task_store 主路径）
//
// 覆盖：建库 / 建表 / upsert / 查询 / 事务 / 关闭
//   - 内存库 `:memory:`（纯 SQL 路径）
//   - 真实文件库（验证 vendor sqlite3.dll 链接 + 关闭/重开持久化；
//     路径为测试进程 cwd 直下的一段相对路径，不依赖具体 cwd，测后删文件）
// 目标：native（门禁脚本把 sqlite/vendor 前置进 PATH，测试进程据此定位 sqlite3.dll）
// ============================================================================

///|
/// 造一个最小信封（与 biz_helpers_test 的 mk_env 同形）。
fn mk_env(
  task_id : String,
  status : @rp.TaskStatus,
  side : @rp.Side,
  version : Int32,
) -> @rp.Envelope {
  let payload = @json.parse("{\"cmd\":\"echo hi\"}") catch { _ => Json::null() }
  @rp.Envelope::new_full(
    task_id,
    status,
    payload,
    side,
    version~,
    created_at="2026-11-26T00:00:00Z",
    updated_at="2026-11-26T00:00:00Z",
  )
}

///|
test "mirror native: 建库 → upsert → get_task 往返（内存库）" {
  let db = match @rp.MirrorDB::open(":memory:") {
    Ok(db) => db
    Err(e) => abort("open :memory: 失败: " + e)
  }
  let env = mk_env("njob-001", @rp.TaskStatus::Pending, @rp.Side::Requester, 1)
  match db.upsert_task(env) {
    Ok(_) => ()
    Err(e) => abort("upsert_task 失败: " + e)
  }
  let got = match db.get_task("njob-001") {
    Some(v) => v
    None => abort("get_task 应读回 njob-001")
  }
  assert_eq(got.task_id, "njob-001")
  assert_eq(got.status, @rp.TaskStatus::Pending)
  assert_eq(got.version, 1)
  // 读回的信封应自证完整性（envelope 列已含 checksum 校验）
  assert_eq(got.checksum, got.compute_checksum())
  // 不存在的任务 → None（不是 Err）
  assert_true(db.get_task("njob-missing") is None)
  // upsert 追加一条事件流水
  assert_eq(db.pending_count(), 1)
  // 空路径是语言级校验，各目标一致（nonjs_test 的 wasm 侧同名断言）
  match @rp.MirrorDB::open("") {
    Err(e) => assert_true(e.contains("非空"))
    _ => abort("空路径应被拒绝")
  }
  db.close()
  assert_true(!db.is_open())
  // 关闭后的操作必须可诊断 Err（不崩溃）
  match db.upsert_task(env) {
    Err(_) => ()
    Ok(_) => abort("已关闭库的 upsert 应 Err")
  }
}

///|
test "mirror native: 真实文件库 → 关闭重开持久化" {
  let path = "sqlite_native_mirror_t.db"
  let db1 = match @rp.MirrorDB::open(path) {
    Ok(db) => db
    Err(e) => abort("open 真实文件失败: " + e)
  }
  let env = mk_env("njob-file", @rp.TaskStatus::Pending, @rp.Side::Requester, 1)
  match db1.upsert_task(env) {
    Ok(_) => ()
    Err(e) => abort("upsert_task 失败: " + e)
  }
  db1.close()
  let db2 = match @rp.MirrorDB::open(path) {
    Ok(db) => db
    Err(e) => abort("重开库失败: " + e)
  }
  let got = match db2.get_task("njob-file") {
    Some(v) => v
    None => abort("重开库后应读到 njob-file（持久化失效）")
  }
  assert_eq(got.version, 1)
  db2.close()
  // 清理真实文件（尽力而为；失败不中断测试，留痕即可）
  ignore(@mon.fs_remove(path))
}

///|
test "mirror native: 事务 ROLLBACK → 回滚后行保持事务前状态" {
  let db = match @rp.MirrorDB::open(":memory:") {
    Ok(db) => db
    Err(e) => abort("open 失败: " + e)
  }
  let env = mk_env("ntxn", @rp.TaskStatus::Pending, @rp.Side::Requester, 1)
  match db.upsert_task(env) {
    Ok(_) => ()
    Err(e) => abort("upsert_task 失败: " + e)
  }
  // 低层逃生口：显式事务（BEGIN IMMEDIATE / UPDATE / ROLLBACK）
  match db.raw_run("BEGIN IMMEDIATE", Json::array([])) {
    Ok(_) => ()
    Err(e) => abort("BEGIN 失败: " + e)
  }
  match
    db.raw_run(
      "UPDATE tasks SET status = 'RUNNING' WHERE task_id = 'ntxn'",
      Json::array([]),
    ) {
    Ok(_) => ()
    Err(e) => abort("事务内 UPDATE 失败: " + e)
  }
  match db.raw_run("ROLLBACK", Json::array([])) {
    Ok(_) => ()
    Err(e) => abort("ROLLBACK 失败: " + e)
  }
  // 回滚后状态列仍是 PENDING
  let got = match db.get_task("ntxn") {
    Some(v) => v
    None => abort("ntxn 应可读")
  }
  assert_eq(got.status, @rp.TaskStatus::Pending)
  db.close()
}

///|
test "store native: 建库建表 → 写入 → 领取 → 流转 → 计数（内存库）" {
  let spec = match @rt.TaskStoreSpec::for_kind("sqlite-local", ":memory:") {
    Ok(v) => v
    Err(e) => abort("spec 构造失败: " + e)
  }
  let store = match @rt.SqliteTaskStore::open(spec) {
    Ok(v) => v
    Err(e) => abort("open 失败: " + e)
  }
  assert_false(store.is_closed())
  let now = @rt.utcnow_iso()
  let r1 = @rt.TaskRecord::new("nt1").with_priority(5)
  let r2 = @rt.TaskRecord::new("nt2")
  match @rt.SqliteTaskStore::insert_tasks(store, [r1, r2]) {
    Ok(2) => ()
    Ok(n) => abort("insert_tasks 应插入 2 条，实际 " + n.to_string())
    Err(e) => abort("insert_tasks 失败: " + e)
  }
  // 同名再插：幂等（INSERT OR IGNORE → 0 条）
  match @rt.SqliteTaskStore::insert_tasks(store, [r1]) {
    Ok(0) => ()
    Ok(n) => abort("同名再插应幂等（0 条），实际 " + n.to_string())
    Err(e) => abort("幂等再插失败: " + e)
  }
  // 查询
  match @rt.SqliteTaskStore::get_task(store, "nt1") {
    Ok(Some(rec)) => {
      assert_eq(rec.task_name, "nt1")
      assert_eq(rec.priority, 5)
      assert_eq(rec.state, @rt.TaskState::Pending)
    }
    Ok(None) => abort("get_task 应读到 nt1")
    Err(e) => abort("get_task 失败: " + e)
  }
  // 领取（高优先先领）
  match @rt.SqliteTaskStore::claim_next(store, "worker-n", now, None) {
    Ok(Some(claimed)) => {
      assert_eq(claimed.task_name, "nt1")
      assert_eq(claimed.state, @rt.TaskState::Locked)
    }
    Ok(None) => abort("claim_next 应领到 nt1")
    Err(e) => abort("claim_next 失败: " + e)
  }
  // 状态流转：LOCKED → RUNNING → COMPLETED（各步内含 BEGIN IMMEDIATE 事务）
  match
    @rt.SqliteTaskStore::set_state(
      store,
      "nt1",
      @rt.TaskState::Running,
      None,
      false,
      Json::object(Map([], capacity=0)),
      now,
    ) {
    Ok(true) => ()
    Ok(false) => abort("LOCKED→RUNNING 应命中 1 行")
    Err(e) => abort("LOCKED→RUNNING 失败: " + e)
  }
  match
    @rt.SqliteTaskStore::set_state(
      store,
      "nt1",
      @rt.TaskState::Completed,
      None,
      false,
      Json::object(Map([], capacity=0)),
      now,
    ) {
    Ok(true) => ()
    Ok(false) => abort("RUNNING→COMPLETED 应命中 1 行")
    Err(e) => abort("RUNNING→COMPLETED 失败: " + e)
  }
  // 状态计数
  match @rt.SqliteTaskStore::count_by_state(store) {
    Ok(m) => {
      match m.get("COMPLETED") {
        Some(n) => assert_eq(n, 1)
        None => abort("count_by_state 应有 COMPLETED=1")
      }
      match m.get("PENDING") {
        Some(n) => assert_eq(n, 1)
        None => abort("count_by_state 应有 PENDING=1")
      }
    }
    Err(e) => abort("count_by_state 失败: " + e)
  }
  @rt.SqliteTaskStore::close(store)
  assert_true(store.is_closed())
  // 关闭后的操作必须可诊断 Err（不崩溃）
  match @rt.SqliteTaskStore::get_task(store, "nt1") {
    Err(_) => ()
    Ok(_) => abort("已关闭 store 的 get_task 应 Err")
  }
}

///|
test "store native: 真实文件库 → 关闭重开持久化" {
  let path = "sqlite_native_store_t.db"
  let spec = match @rt.TaskStoreSpec::for_kind("sqlite-shared", path) {
    Ok(v) => v
    Err(e) => abort("spec 构造失败: " + e)
  }
  let store1 = match @rt.SqliteTaskStore::open(spec) {
    Ok(v) => v
    Err(e) => abort("open 失败: " + e)
  }
  let r1 = @rt.TaskRecord::new("nf1").with_priority(1)
  match @rt.SqliteTaskStore::insert_tasks(store1, [r1]) {
    Ok(1) => ()
    Ok(n) => abort("insert_tasks 应插入 1 条，实际 " + n.to_string())
    Err(e) => abort("insert_tasks 失败: " + e)
  }
  @rt.SqliteTaskStore::close(store1)
  let store2 = match @rt.SqliteTaskStore::open(spec) {
    Ok(v) => v
    Err(e) => abort("重开库失败: " + e)
  }
  match @rt.SqliteTaskStore::get_task(store2, "nf1") {
    Ok(Some(rec)) => assert_eq(rec.task_name, "nf1")
    Ok(None) => abort("重开库后应读到 nf1（持久化失效）")
    Err(e) => abort("get_task 失败: " + e)
  }
  @rt.SqliteTaskStore::close(store2)
  // 清理真实文件（shared 拓扑为 DELETE 日志，无 -wal 残留）
  ignore(@mon.fs_remove(path))
}
