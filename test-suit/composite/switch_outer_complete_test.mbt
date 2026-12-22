// ============================================================================
// composite · switch 完成时序回归
//
// Rx 语义：外流 complete 只代表「不会再有新的内层」，当前内层仍在跑时必须
// 等它完成再向下游 complete。旧实现在外流 complete 时立刻 dispose 当前内层并
// complete() —— 内层之后发的值被丢弃，下游提前收到完成。
//
// 运行：moon test --target js
// ============================================================================

///|
test "composite: switch 外流完成后等当前内层完成（不提前 complete / 不丢值）" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let errors = Ref::Ref(0)
  let completes = Ref::Ref(0)
  let inner : @rx.PublishSubject[Int32, String] = @rx.PublishSubject::new()
  let outer : @rx.Observable[@rx.Observable[Int32, String], String] = @rx.Observable::from_iter([
      inner.as_observable(),
    ],
  )
  let _ = @rx.switch(outer).subscribe(
    @rx.Observer::new(
      fn(v : Int32) { values.val.push(v) },
      fn(_e : String) { errors.val = errors.val + 1 },
      fn() { completes.val = completes.val + 1 },
    ),
  )
  // 外流已同步完成，但内层还活着：此时不得 complete、值必须能到达下游
  assert_eq(errors.val, 0)
  assert_eq(completes.val, 0)
  inner.on_next(7)
  assert_eq(values.val, [7])
  assert_eq(completes.val, 0)
  inner.on_completed()
  assert_eq(completes.val, 1)
}
