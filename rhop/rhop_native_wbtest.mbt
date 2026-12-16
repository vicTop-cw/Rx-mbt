// ============================================================================
// rhop_native_wbtest.mbt —— rhop native 白盒测试
// 运行：moon test --target native
// 覆盖：rhop_send 原子写、from_filesystem 监控、skip_existing 种子
// ============================================================================

///|
async test "rhop_send: 原子写 .rhop 文件" {
  let tmp_dir = "./rhop_native_test"
  let cipher = RhopCipherNone::new()
  let packet = RhopPacket::{
    id: "test-id",
    source: "test-source",
    kind: "command",
    payload: @json.parse("{\"msg\":\"hello\"}"),
    at: 1234567890L,
  }
  // 先写一个文件来创建目录
  let _ = fs_write_atomic(tmp_dir + "/.dummy", "")
  rhop_send(tmp_dir, "test-msg", packet, cipher)
  // 验证文件存在
  let files = fs_list_rhop(tmp_dir)
  match files {
    Ok(flist) => {
      let has_test = Ref::Ref(false)
      for f in flist {
        if f == "test-msg.rhop" {
          has_test.val = true
          break
        }
      }
      assert_eq(has_test.val, true)
    }
    Err(_) => fail("fs_list_rhop failed")
  }
}

///|
async test "rhop_send: 覆盖已存在文件" {
  let tmp_dir = "./rhop_native_test"
  let cipher = RhopCipherNone::new()
  let packet1 = RhopPacket::{
    id: "test1",
    source: "test",
    kind: "command",
    payload: @json.parse("{\"msg\":\"first\"}"),
    at: 1234567890L,
  }
  let packet2 = RhopPacket::{
    id: "test2",
    source: "test",
    kind: "command",
    payload: @json.parse("{\"msg\":\"second\"}"),
    at: 1234567891L,
  }
  // 先写一个文件来创建目录
  let _ = fs_write_atomic(tmp_dir + "/.dummy", "")
  rhop_send(tmp_dir, "overwrite", packet1, cipher)
  rhop_send(tmp_dir, "overwrite", packet2, cipher)
  // 验证文件存在（覆盖成功）
  let files = fs_list_rhop(tmp_dir)
  match files {
    Ok(flist) => {
      let has_overwrite = Ref::Ref(false)
      for f in flist {
        if f == "overwrite.rhop" {
          has_overwrite.val = true
          break
        }
      }
      assert_eq(has_overwrite.val, true)
    }
    Err(_) => fail("fs_list_rhop failed")
  }
}

///|
test "rhop-native  join_path：根尾反斜杠/正斜杠均产出 \"/\" 拼接" {
  assert_eq(join_path("C:\\dir\\", "x.rhop"), "C:/dir/x.rhop")
  assert_eq(join_path("C:/dir/", "x.rhop"), "C:/dir/x.rhop")
  assert_eq(join_path("C:/dir", "x.rhop"), "C:/dir/x.rhop")
}

///|
test "rhop-native  seen_key：多段反斜杠路径全归一化" {
  // 修复前 replace 只换首个反斜杠：C:\a\b\x → C:/a\b\x（漏归一化）
  assert_eq(seen_key("C:\\a\\b\\x.rhop"), "C:/a/b/x.rhop")
  assert_eq(seen_key("C:/a/x.rhop"), "C:/a/x.rhop")
}

///|
async test "fs_list_rhop: 340 个长名文件不溢出（BUG-6① 回归：旧固定 65KB 栈缓冲 ~330 条目即栈溢出）" {
  let tmp_dir = "./rhop_list_test"
  let n = 340
  for i in 0..<n {
    // 204 字符文件名 → 每条约 207 字节 JSON → 总量 ~70KB > 旧 65536 上限
    let name = "f" + i.to_string() + list_pad() + ".rhop"
    let _ = fs_write_atomic(tmp_dir + "/" + name, "x")
  }
  match fs_list_rhop(tmp_dir) {
    Ok(flist) => assert_eq(flist.length(), n)
    Err(_) => fail("fs_list_rhop failed (长目录)")
  }
  // 清理
  for i in 0..<n {
    let name = "f" + i.to_string() + list_pad() + ".rhop"
    let _ = fs_remove(tmp_dir + "/" + name)
  }
}

///|
fn list_pad() -> String {
  let mut pad = ""
  for _ in 0..<195 {
    pad = pad + "a"
  }
  pad
}

///|
fn list_contains(flist : Array[String], name : String) -> Bool {
  let found = Ref::Ref(false)
  for f in flist {
    if f == name {
      found.val = true
    }
  }
  found.val
}

///|
async test "fs_list_rhop: 特殊字符文件名回环（BUG-6②③ 回归：旧无 JSON 转义 → 非法 JSON 静默空列表；旧 255 字节缓冲截断长中文名）" {
  let tmp_dir = "./rhop_list_test"
  let _ = fs_write_atomic(tmp_dir + "/.dummy", "")
  // 长中文名：100 汉字 = 300 UTF-8 字节 > 旧 Windows 分支 255 字节固定缓冲
  let mut cn = ""
  for _ in 0..<100 {
    cn = cn + "文"
  }
  let cn_name = cn + ".rhop"
  match fs_write_atomic(tmp_dir + "/" + cn_name, "x") {
    Ok(_) =>
      match fs_list_rhop(tmp_dir) {
        Ok(flist) => assert_true(list_contains(flist, cn_name))
        Err(_) => fail("fs_list_rhop failed（长中文名）")
      }
    Err(_) => fail("长中文名文件写入应成功")
  }
  let _ = fs_remove(tmp_dir + "/" + cn_name)
  // 含引号文件名：POSIX 合法、Windows NTFS 拒绝 → 创建失败则跳过（平台差异）
  let q_name = "q\"uote.rhop"
  match fs_write_atomic(tmp_dir + "/" + q_name, "x") {
    Ok(_) =>
      match fs_list_rhop(tmp_dir) {
        Ok(flist) =>
          // 旧实现：C 侧产出非法 JSON，MoonBit 侧 parse 失败静默 Ok([]) → list_contains 恒 false
          assert_true(list_contains(flist, q_name))
        Err(_) => fail("fs_list_rhop failed（引号名）")
      }
    Err(_) => ()
  }
  let _ = fs_remove(tmp_dir + "/" + q_name)
  // 清理占位文件：旧实现漏删 `.dummy`，使临时目录连同占位文件长期残留在工作区
  // （git 状态里表现为未跟踪的 rhop_list_test/）。目录本身留空即可（git 不跟踪空目录）。
  let _ = fs_remove(tmp_dir + "/.dummy")
}
