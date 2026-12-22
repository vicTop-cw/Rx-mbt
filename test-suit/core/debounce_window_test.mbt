// DevEco 巡检（T0r12）回归锁：debounce 窗口必须由最新值重新计时。
//
// 旧实现对「定时器已在跑」就不再起表：窗口不会被新值延长，值在窗口中途到达时
// 会在「首值 + ms」处被提前发射（ms=10、值在 t=0/t=5 时旧实现 t=10 就吐值，
// 真防抖应等最后一次值之后满 10ms，即 t=15 才吐）。

///|
test "debounce 窗口由最新值重置（不是固定窗口尾值节流）" {
  let clock = @rx.Clock::new()
  let subject : @rx.PublishSubject[Int32, Unit] = @rx.PublishSubject::new()
  let values = Ref::Ref(Array(capacity=0))
  let _ = subject
    .as_observable()
    .debounce_on(clock, 10L)
    .subscribe_on_next(fn(v) { values.val.push(v) })
  subject.on_next(1)
  clock.advance(5L)
  subject.on_next(2)
  // t=10：距最后一个值（t=5）只有 5ms，不得发射
  clock.advance(5L)
  assert_eq(values.val, [])
  // t=15：距最后一个值满 10ms，发射最后一个值且只发一次
  clock.advance(5L)
  assert_eq(values.val, [2])
}

///|
test "debounce 连续值只吐最后一个，且窗口持续后移" {
  let clock = @rx.Clock::new()
  let subject : @rx.PublishSubject[Int32, Unit] = @rx.PublishSubject::new()
  let values = Ref::Ref(Array(capacity=0))
  let _ = subject
    .as_observable()
    .debounce_on(clock, 100L)
    .subscribe_on_next(fn(v) { values.val.push(v) })
  subject.on_next(1)
  clock.advance(90L)
  subject.on_next(2)
  clock.advance(90L)
  subject.on_next(3)
  assert_eq(values.val, [])
  clock.advance(100L)
  assert_eq(values.val, [3])
  // 窗口过后再来一个值：独立起新窗口
  subject.on_next(4)
  clock.advance(100L)
  assert_eq(values.val, [3, 4])
}

///|
test "debounce 完成时立即吐出挂起值" {
  let clock = @rx.Clock::new()
  let subject : @rx.PublishSubject[Int32, Unit] = @rx.PublishSubject::new()
  let values = Ref::Ref(Array(capacity=0))
  let done = Ref::Ref(false)
  let _ = subject
    .as_observable()
    .debounce_on(clock, 10L)
    .subscribe(
      @rx.Observer::new(fn(v) { values.val.push(v) }, fn(_e : Unit) {  }, fn() {
        done.val = true
      }),
    )
  subject.on_next(1)
  subject.on_completed()
  assert_eq(values.val, [1])
  assert_true(done.val)
}
