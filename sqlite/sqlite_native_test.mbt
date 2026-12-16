// native 轨 SQLite 绑定回归测试：建库 / 建表 / upsert / 查询 / 事务 / 关闭。
// 全部使用 :memory: 库，不落盘；链接依赖 vendor（Windows）或系统 libsqlite3（Linux）。
//
// 惯例注（moon 0.1.20261104 实测）：
// - `fail` 是「带 error 类型的函数」，只能在 test 块内直接使用，不能放进 `-> Unit` 辅助函数；
// - `?` 运算符在 `-> Unit` 上下文不可用 ⇒ Option 一律 `is None` + `unwrap()`；
// - Bytes → String 走 `@utf8.decode_lossy`（包 moon.pkg 已 import utf8）；
// - SqlValue 构造子 Text/Blob 收 Bytes（不是 String / 整型数组）。

///|
test "sqlite native: 建库/关闭" {
  let db = @sqlite.Database::open(":memory:")
  if db is None {
    fail("open :memory: 失败")
  }
  let d = db.unwrap()
  d.close()
}

///|
test "sqlite native: 建表/插入/查询" {
  let db = @sqlite.Database::open(":memory:")
  if db is None {
    fail("open 失败")
  }
  let d = db.unwrap()
  if !d.exec("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT, score REAL)") {
    fail("建表失败: " + @utf8.decode_lossy(d.errmsg()))
  }
  // 直接 SQL 插入
  if !d.exec("INSERT INTO t (id, name, score) VALUES (1, 'a', 3.5)") {
    fail("插入失败: " + @utf8.decode_lossy(d.errmsg()))
  }
  // 查询并校验
  let stmt = d.prepare("SELECT id, name, score FROM t WHERE id = 1")
  if stmt is None {
    fail("prepare 失败: " + @utf8.decode_lossy(d.errmsg()))
  }
  let s = stmt.unwrap()
  if !s.step() {
    fail("step 失败")
  }
  if s.column_int(0) != 1 {
    fail("id 列错误")
  }
  if @utf8.decode_lossy(s.column_text(1)) != "a" {
    fail("name 列错误")
  }
  if s.column(2) != Double(3.5) {
    fail("score 列错误")
  }
  s.finalize()
  d.close()
}

///|
test "sqlite native: upsert 冲突覆盖" {
  let db = @sqlite.Database::open(":memory:")
  if db is None {
    fail("open 失败")
  }
  let d = db.unwrap()
  if !d.exec("CREATE TABLE kv (k TEXT PRIMARY KEY, v TEXT)") {
    fail("建表失败: " + @utf8.decode_lossy(d.errmsg()))
  }
  let stmt = d.prepare(
    "INSERT INTO kv (k, v) VALUES (?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v",
  )
  if stmt is None {
    fail("prepare 失败: " + @utf8.decode_lossy(d.errmsg()))
  }
  let s = stmt.unwrap()
  // 首次插入
  if !s.bind_all([Text(@utf8.encode("key1")), Text(@utf8.encode("val1"))]) {
    fail("bind 失败")
  }
  if !s.execute() {
    fail("upsert 执行失败: " + @utf8.decode_lossy(d.errmsg()))
  }
  s.reset()
  // 再次 upsert（触发 UPDATE）
  if !s.bind_all([Text(@utf8.encode("key1")), Text(@utf8.encode("val2"))]) {
    fail("bind2 失败")
  }
  if !s.execute() {
    fail("upsert2 执行失败: " + @utf8.decode_lossy(d.errmsg()))
  }
  s.finalize()
  // 校验最终值
  let q = d.prepare("SELECT v FROM kv WHERE k = 'key1'")
  if q is None {
    fail("查询 prepare 失败")
  }
  let qr = q.unwrap()
  if !qr.step() {
    fail("查询失败")
  }
  if @utf8.decode_lossy(qr.column_text(0)) != "val2" {
    fail("upsert 未覆盖旧值")
  }
  qr.finalize()
  d.close()
}

///|
test "sqlite native: 事务回滚" {
  let db = @sqlite.Database::open(":memory:")
  if db is None {
    fail("open 失败")
  }
  let d = db.unwrap()
  if !d.exec("CREATE TABLE tx (id INTEGER PRIMARY KEY, v TEXT)") {
    fail("建表失败: " + @utf8.decode_lossy(d.errmsg()))
  }
  if !d.begin() {
    fail("begin 失败: " + @utf8.decode_lossy(d.errmsg()))
  }
  if !d.exec("INSERT INTO tx (id, v) VALUES (1, 'x')") {
    fail("insert 失败: " + @utf8.decode_lossy(d.errmsg()))
  }
  if !d.rollback() {
    fail("rollback 失败: " + @utf8.decode_lossy(d.errmsg()))
  }
  let q = d.prepare("SELECT count(*) FROM tx")
  if q is None {
    fail("count prepare 失败")
  }
  let qr = q.unwrap()
  if !qr.step() {
    fail("count 查询失败")
  }
  if qr.column_int(0) != 0 {
    fail("rollback 后应无记录")
  }
  qr.finalize()
  d.close()
}

///|
test "sqlite native: 参数绑定五型往返" {
  let db = @sqlite.Database::open(":memory:")
  if db is None {
    fail("open 失败")
  }
  let d = db.unwrap()
  if !d.exec("CREATE TABLE vals (a INTEGER, b INTEGER, c REAL, d TEXT, e BLOB)") {
    fail("建表失败: " + @utf8.decode_lossy(d.errmsg()))
  }
  let stmt = d.prepare(
    "INSERT INTO vals (a, b, c, d, e) VALUES (?, ?, ?, ?, ?)",
  )
  if stmt is None {
    fail("prepare 失败: " + @utf8.decode_lossy(d.errmsg()))
  }
  let s = stmt.unwrap()
  if !s.bind_all([
      Int(7),
      Int64(9007199254740993),
      Double(2.25),
      Text(@utf8.encode("中文")),
      Blob(Bytes::from_array([0, 1, 255])),
    ]) {
    fail("bind_all 失败: " + @utf8.decode_lossy(d.errmsg()))
  }
  if !s.execute() {
    fail("insert 失败: " + @utf8.decode_lossy(d.errmsg()))
  }
  s.finalize()
  // 回读校验（含 UTF-8 文本与 Blob 往返）
  let q = d.prepare("SELECT a, b, c, d, e FROM vals")
  if q is None {
    fail("select prepare 失败")
  }
  let qr = q.unwrap()
  if !qr.step() {
    fail("select 失败")
  }
  if qr.column(0) != Int64(7) {
    fail("Int 列应读回 Int64(7)")
  }
  if qr.column(1) != Int64(9007199254740993) {
    fail("Int64 列读回错误")
  }
  if qr.column(2) != Double(2.25) {
    fail("Double 列读回错误")
  }
  if qr.column(3) != Text(@utf8.encode("中文")) {
    fail("Text 列读回错误")
  }
  let blob = qr.column_blob(4)
  if blob.length() != 3 || blob[0] != 0 || blob[1] != 1 || blob[2] != 255 {
    fail("Blob 列读回错误")
  }
  qr.finalize()
  d.close()
}
