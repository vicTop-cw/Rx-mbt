// sqlite 包 native 绑定的最小探针（P2 参考实现「入口包显式构建」的验证入口）。
// 用法：moon run --target native probe_sqlite_run
// 预期输出末行：PROBE OK

///|
fn main {
  let db = @sql.Database::open(":memory:")
  if db is None {
    println("OPEN FAIL")
    return
  }
  let d = db.unwrap()
  if !d.exec("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT)") {
    println("CREATE FAIL: " + @utf8.decode_lossy(d.errmsg()))
    return
  }
  if !d.exec("INSERT INTO t (id, name) VALUES (1, 'hello')") {
    println("INSERT FAIL: " + @utf8.decode_lossy(d.errmsg()))
    return
  }
  let stmt = d.prepare("SELECT id, name FROM t WHERE id = 1")
  if stmt is None {
    println("PREPARE FAIL: " + @utf8.decode_lossy(d.errmsg()))
    return
  }
  let s = stmt.unwrap()
  if !s.step() {
    println("STEP FAIL")
    return
  }
  println(
    "ID=" +
    s.column_int(0).to_string() +
    " NAME=" +
    @utf8.decode_lossy(s.column_text(1)),
  )
  s.finalize()
  d.close()
  println("PROBE OK")
}
