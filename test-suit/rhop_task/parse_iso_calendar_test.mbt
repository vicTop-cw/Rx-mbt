// DevEco 巡检（T0r12）回归锁：parse_iso 必须拒绝不存在的日历日期。
//
// 旧实现只判 `dd <= 31`，于是 2026-02-30 / 2026-04-31 / 非闰年的 2026-02-29
// 都被接受，再经 days_from_civil 静默滚动成 3 月 2 日 / 5 月 1 日 / 3 月 1 日；
// 锁过期时间、计划执行时间这类由 iso_add_seconds 生成的字段会凭空偏移。

///|
test "parse_iso 拒绝不存在的日期（按月份天数校验）" {
  assert_eq(@rt.parse_iso("2026-02-30T00:00:00Z"), None)
  assert_eq(@rt.parse_iso("2026-04-31T00:00:00Z"), None)
  assert_eq(@rt.parse_iso("2026-02-29T00:00:00Z"), None)
  assert_eq(@rt.parse_iso("2026-06-31T00:00:00Z"), None)
  assert_eq(@rt.parse_iso("2026-13-01T00:00:00Z"), None)
}

///|
test "parse_iso 接受合法日期与闰年 2 月 29" {
  assert_eq(@rt.parse_iso("2024-02-29T00:00:00Z"), Some(1709164800L))
  assert_eq(@rt.parse_iso("2000-02-29T00:00:00Z"), Some(951782400L))
  assert_eq(@rt.parse_iso("2026-01-31T00:00:00Z"), Some(1769817600L))
  assert_eq(@rt.parse_iso("2026-12-31T23:59:59Z"), Some(1798761599L))
}
