// ============================================================================
// watcher_js_wbtest.mbt —— monitor js 白盒测试（与 watcher_js.mbt 同目标门控）
// 覆盖：join_path 根尾反斜杠分支 + normalize_root 口径（BUG-1 同族根治）
// 运行：moon test --target js
// ============================================================================

///|
test "monitor-js  join_path：根尾反斜杠/正斜杠均产出 \"/\" 拼接" {
  assert_eq(join_path("C:\\dir\\", "x.rhop"), "C:/dir/x.rhop")
  assert_eq(join_path("C:/dir/", "x.rhop"), "C:/dir/x.rhop")
  assert_eq(join_path("C:/dir", "x.rhop"), "C:/dir/x.rhop")
  assert_eq(join_path("C:\\dir", "x.rhop"), "C:/dir/x.rhop")
  assert_eq(join_path("/", "x.rhop"), "/x.rhop")
  // 盘符根：归一化去尾斜杠后由拼接补回 "/"
  assert_eq(join_path("C:/", "x.rhop"), "C:/x.rhop")
}

///|
test "monitor-js  normalize_root：反斜杠/重复分隔符/尾分隔符归一" {
  assert_eq(normalize_root("C:\\a\\b\\"), "C:/a/b")
  assert_eq(normalize_root("C:/a//b/"), "C:/a/b")
  assert_eq(normalize_root("/"), "/")
  // 盘符根原样保留：削成 "C:" 在 Windows 上等于「C 盘当前目录」，语义完全不同
  assert_eq(normalize_root("C:/"), "C:/")
  assert_eq(normalize_root("E:\\"), "E:/")
}

///|
test "monitor-js  normalize_root：UNC 前缀 // 不被折叠（回归）" {
  assert_eq(normalize_root("\\\\server\\share\\dir\\"), "//server/share/dir")
  assert_eq(normalize_root("\\\\server\\share"), "//server/share")
  assert_eq(normalize_root("//server//share"), "//server/share")
  assert_eq(join_path("\\\\server\\share", "x.rhop"), "//server/share/x.rhop")
}

///|
test "monitor-js  event_path_for：单文件 watch 不得把文件名再拼到文件名后（回归）" {
  // node fs.watch 监控**文件**时，回调的 filename 就是该文件的 basename
  // （Windows/Linux 均如此）。若照目录口径 join，会得到
  // "C:/dir/a.rhop/a.rhop" 这种并不存在的路径，下游按此路径读文件必然失败。
  assert_eq(event_path_for(true, "C:/dir/a.rhop", "a.rhop"), "C:/dir/a.rhop")
  assert_eq(
    event_path_for(true, "C:\\\\dir\\\\a.rhop", "a.rhop"),
    "C:/dir/a.rhop",
  )
  // 后端给不出文件名时，两种形态都回落到监控根
  assert_eq(event_path_for(true, "C:/dir/a.rhop", ""), "C:/dir/a.rhop")
  assert_eq(event_path_for(false, "C:/dir", ""), "C:/dir")
  // 目录 watch 仍走 join（子文件/子目录相对名）
  assert_eq(event_path_for(false, "C:/dir", "a.rhop"), "C:/dir/a.rhop")
}
