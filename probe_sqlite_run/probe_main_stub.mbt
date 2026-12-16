// 非 native 目标占位 main：真探针逻辑在 main.mbt（仅 native，@sqlite 的
// Database 只在 native 目标存在）。pkgtype(executable) 要求每个目标都有 main。

///|
fn main {
  println(
    "probe_sqlite_run 为 native-only 探针，请用: moon run --target native probe_sqlite_run",
  )
}
