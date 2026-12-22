// ============================================================================
// composite · switch（切到最新内层流）终止语义回归
//
// 覆盖：内层 on_error 必须终止整条链（只下发一次 error、不再订阅/转发后续内层），
// 与 flat_map / switch_map 的收口语义一致。
// 运行：moon test --target js
// ============================================================================

///|
test "composite: switch 内层报错终止整链（回归）" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let errors = Ref::Ref(0)
  let completes = Ref::Ref(0)
  let inner_err : @rx.Observable[Int32, String] = @rx.Observable::error("boom")
  let inner_ok : @rx.Observable[Int32, String] = @rx.Observable::of(2)
  let outer : @rx.Observable[@rx.Observable[Int32, String], String] = @rx.Observable::from_iter([
      inner_err, inner_ok,
    ],
  )
  let _ = @rx.switch(outer).subscribe(
    @rx.Observer::new(
      fn(v : Int32) { values.val.push(v) },
      fn(_e : String) { errors.val = errors.val + 1 },
      fn() { completes.val = completes.val + 1 },
    ),
  )
  assert_eq(values.val, [])
  assert_eq(errors.val, 1)
  assert_eq(completes.val, 0)
}
