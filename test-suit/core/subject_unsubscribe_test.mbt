// 回归锁：Subject 派发期间退订必须立即生效
//
// SubjectState::on_next / on_error / on_completed 用 `observers.val.copy()` 当
// 派发快照：先订阅的观察者在 on_next 里退订后面的观察者时，后者仍会收到本次值
// （退订返回了 Subscription 却"再多收一条"）。这与 Rx 语义不符，且让
// 「回调里先退订再断言」这类用法静默失效。

///|
test "subject: on_next 跳过在派发过程中被退订的观察者" {
  let subject : @rx.PublishSubject[Int32, String] = @rx.PublishSubject::new()
  let b_sub : Ref[@rx.Subscription?] = Ref::Ref(None)
  let b_hits : Ref[Int32] = Ref::Ref(0)
  let a_hits : Ref[Int32] = Ref::Ref(0)
  let a_sub = subject.subscribe(
    @rx.Observer::new(
      fn(_v : Int32) {
        a_hits.val = a_hits.val + 1
        match b_sub.val {
          Some(s) => s.dispose()
          None => ()
        }
      },
      fn(_e : String) {  },
      fn() {  },
    ),
  )
  let b = subject.subscribe(
    @rx.Observer::new(
      fn(_v : Int32) { b_hits.val = b_hits.val + 1 },
      fn(_e : String) {  },
      fn() {  },
    ),
  )
  b_sub.val = Some(b)
  subject.on_next(1)
  assert_eq(a_hits.val, 1)
  // B 在同一次派发中被 A 退订：本次值不得再投递给 B
  assert_eq(b_hits.val, 0)
  // 后续派发同样不得再命中 B
  subject.on_next(2)
  assert_eq(b_hits.val, 0)
  let _ = a_sub
}
