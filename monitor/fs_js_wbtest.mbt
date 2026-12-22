///|
/// js 轨 `fs_list_rhop` 契约回归（与 native C stub 对齐，见
/// `docs/native-fs-primitives-technical-documentation.md` 1.1.3：
/// 「列出目录下所有 .rhop 文件，排除临时文件」）。
///
/// 旧 js 实现是 `readdirSync(dir, { recursive: true })` 且不做任何过滤：
/// 非 `.rhop` 文件与 `.rhop.tmp` 临时文件一并返回、子目录内容也被递归带出
/// ⇒ 同一 API 两目标语义分叉，上层 `from_filesystem_with` 会把非消息文件
/// 当成同层消息去解析。
test "fs_list_rhop(js): 只返回本层 .rhop、排除 .rhop.tmp 与非 rhop 文件" {
  let tmp_dir = "./rhop_js_list_test"
  let _ = fs_remove(tmp_dir)
  match fs_write_atomic(tmp_dir + "/a.rhop", "x") {
    Ok(_) => ()
    Err(_) => fail("准备目录失败")
  }
  let _ = fs_write_atomic(tmp_dir + "/b.txt", "x")
  let _ = fs_write_atomic(tmp_dir + "/c.rhop.tmp", "x")
  match fs_list_rhop(tmp_dir) {
    Ok(flist) => {
      assert_eq(flist.length(), 1)
      assert_eq(flist[0], "a.rhop")
    }
    Err(_) => fail("fs_list_rhop failed")
  }
  let _ = fs_remove(tmp_dir)
}

///|
/// BUG-21 回归锁（js 侧）：目录**不存在**时 `fs_list_rhop` 必须报 `NotFound`。
///
/// 旧 js 实现把 `readdirSync` 抛出的任何错误都映射成 `FsError::Io`，而 native
/// 轨在同一情形返回 `NotFound`。错误类别是调用方可编程判据（NotFound 可重试/
/// 等目录创建，Io 则视为真故障），两轨必须同口径。
test "fs_list_rhop(js): 目录不存在返回 NotFound（对齐 native）" {
  let missing = "./rhop_js_list_test_missing"
  let _ = fs_remove(missing)
  match fs_list_rhop(missing) {
    Err(FsError::NotFound) => ()
    Err(_) => fail("目录不存在应返回 NotFound，实际其它 FsError")
    Ok(_) => fail("目录不存在不应返回 Ok")
  }
}

///|
/// BUG-21 回归锁（js 侧）：删除**不存在**的文件必须报 `NotFound`。
///
/// 旧 js 实现 `rmSync` 抛 ENOENT 后一律映射为 `FsError::Io`；native 轨
/// （DeleteFileW/unlink 的 ENOENT 分支）返回 `NotFound`。
test "fs_remove(js): 目标不存在返回 NotFound（对齐 native）" {
  let missing = "./rhop_js_remove_test_missing.rhop"
  let _ = fs_remove(missing)
  match fs_remove(missing) {
    Err(FsError::NotFound) => ()
    Err(_) =>
      fail("删除不存在文件应返回 NotFound，实际其它 FsError")
    Ok(_) => fail("删除不存在文件不应返回 Ok")
  }
}
