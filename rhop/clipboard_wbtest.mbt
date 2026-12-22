// ============================================================================
// clipboard · 白盒回归：rstrip_crlf 必须真正剥掉尾部连续的 CR/LF
//
// 背景：PowerShell `Get-Clipboard -Raw` 会在末尾带换行；strip_trailing_crlf
// 打开时由 rstrip_crlf 归一化（只剥尾部、保留文本内换行）。旧实现算出了 end
// 却返回 `text[:]`（整串），等于什么都没剥 —— 剪贴板内容尾巴多一个换行，
// 与 vools `rstrip("\r\n")` 契约不符。
//
// 运行：moon test（纯逻辑，三目标通用）
// ============================================================================

///|
test "clipboard: rstrip_crlf 剥掉尾部 CR/LF（保留文本内换行）" {
  assert_eq(rstrip_crlf("hello\r\n"), "hello")
  assert_eq(rstrip_crlf("hello\n\n"), "hello")
  assert_eq(rstrip_crlf("hello\r"), "hello")
  assert_eq(rstrip_crlf("a\r\nb\r\n"), "a\r\nb")
  assert_eq(rstrip_crlf("\r\n"), "")
  assert_eq(rstrip_crlf("no-newline"), "no-newline")
  assert_eq(rstrip_crlf(""), "")
}
