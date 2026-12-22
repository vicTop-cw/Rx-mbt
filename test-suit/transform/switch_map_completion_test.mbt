// ============================================================================
// transform · switch_map 完成时序回归
//
// 与 switch / flat_map 同口径：外流完成不等于整链完成，当前内层跑完才 complete。
// 旧实现在外流 complete 时立即 dispose 内层并 complete()，内层随后的值被丢弃。
//
// 运行：moon test --target js
// ============================================================================

///|
test "transform: switch_map 外流完成后等当前内层完成（不提前 complete / 不丢值）" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let errors = Ref::Ref(0)
  let completes = Ref::Ref(0)
  let inner : @rx.PublishSubject[Int32, String] = @rx.PublishSubject::new()
  let source : @rx.Observable[Int32, String] = @rx.Observable::from_iter([1])
  let obs : @rx.Observable[Int32, String] = source.switch_map(fn(
    _x : Int32,
  ) -> @rx.Observable[Int32, String] {
    inner.as_observable()
  })
  let _ = obs.subscribe(
    @rx.Observer::new(
      fn(v : Int32) { values.val.push(v) },
      fn(_e : String) { errors.val = errors.val + 1 },
      fn() { completes.val = completes.val + 1 },
    ),
  )
  assert_eq(errors.val, 0)
  assert_eq(completes.val, 0)
  inner.on_next(9)
  assert_eq(values.val, [9])
  assert_eq(completes.val, 0)
  inner.on_completed()
  assert_eq(completes.val, 1)
}
