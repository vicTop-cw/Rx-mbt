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
