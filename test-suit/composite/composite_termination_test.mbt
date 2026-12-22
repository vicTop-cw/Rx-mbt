// 回归锁：组合操作符的「终止收口」契约 —— 结果一旦收口（完成 / 报错 / 胜负已定），
// 不得再订阅第二个同步源、也不得让已在跑的同步源继续消费。
//
// 背景（BUG-56）：zip / amb / combine_latest / with_latest_from / sequence_equal
// 旧实现先订阅 a、再无条件订阅 b；且终止时只 dispose 句柄（同步源在 subscribe_fn
// 返回前根本没有句柄，dispose 是空操作），也不唤醒 interrupt 通道。于是：
//   - a 同步完成 / 报错后，b 仍被订阅并被完整消费（有限源上白跑整条流）；
//   - b 是同步无限源（repeat_infinite / iterate / cycle / unfoldr）时，
//     循环在「结果已收口」的保护下空转到死，订阅永不返回（与 BUG-43/53 同族）。
//
// 判据用「计数的同步源」而不是 repeat_infinite：计数源能在不挂死的前提下把
// 「被多消费了多少个值」精确量出来，回归时给的是数字而不是超时。

///|
/// 计数同步源：最多发 n 个值，并把实际发射个数累加进 emitted。
/// 尊重 interrupt 通道（订阅时把停止函数写进 observer.interrupt），
/// 与 repeat_infinite / iterate 等真实同步源同口径。
fn[E] counting_sync_source(
  n : Int32,
  emitted : Ref[Int32],
) -> @rx.Observable[Int32, E] {
  @rx.Observable::new(fn(observer : @rx.Observer[Int32, E]) {
    let stopped = Ref::Ref(false)
    observer.interrupt.val = Some(fn() { stopped.val = true })
    let mut i = 0
    while i < n && !stopped.val {
      emitted.val = emitted.val + 1
      observer.on_next(i)
      i = i + 1
    }
    if !stopped.val {
      observer.on_completed()
    }
    @rx.Subscription::new(fn() { stopped.val = true })
  })
}

///|
test "composite termination: zip 空 a 完成后不得再消费 b" {
  let consumed : Ref[Int32] = Ref::Ref(0)
  let a : @rx.Observable[Int32, Unit] = @rx.Observable::empty()
  let b : @rx.Observable[Int32, Unit] = counting_sync_source(50, consumed)
  let done : Ref[Bool] = Ref::Ref(false)
  let _ = @rx.zip(a, b).subscribe(
    @rx.Observer::new(fn(_p : (Int32, Int32)) {  }, fn(_ : Unit) {  }, fn() {
      done.val = true
    }),
  )
  assert_eq(consumed.val, 0)
  assert_true(done.val)
}

///|
test "composite termination: zip 配对耗尽后必须中断同步 b" {
  let consumed : Ref[Int32] = Ref::Ref(0)
  let values : Ref[Array[(Int32, Int32)]] = Ref::Ref(Array(capacity=0))
  let a : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1, 2])
  let b : @rx.Observable[Int32, Unit] = counting_sync_source(50, consumed)
  let _ = @rx.zip(a, b).subscribe_on_next(fn(p : (Int32, Int32)) {
    values.val.push(p)
  })
  assert_eq(values.val, [(1, 0), (2, 1)])
  assert_eq(consumed.val, 2)
}

///|
test "composite termination: zip 同步无限 b 在配对耗尽后必须返回" {
  let values : Ref[Array[(Int32, Int32)]] = Ref::Ref(Array(capacity=0))
  let done : Ref[Bool] = Ref::Ref(false)
  let a : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1, 2])
  let b : @rx.Observable[Int32, Unit] = @rx.Observable::repeat_infinite(9)
  let _ = @rx.zip(a, b).subscribe(
    @rx.Observer::new(
      fn(p : (Int32, Int32)) { values.val.push(p) },
      fn(_ : Unit) {  },
      fn() { done.val = true },
    ),
  )
  assert_eq(values.val, [(1, 9), (2, 9)])
  assert_true(done.val)
}

///|
test "composite termination: amb 一方完成后不得再订阅 b" {
  let consumed : Ref[Int32] = Ref::Ref(0)
  let a : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1])
  let b : @rx.Observable[Int32, Unit] = counting_sync_source(50, consumed)
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let _ = @rx.amb(a, b).subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  assert_eq(values.val, [1])
  assert_eq(consumed.val, 0)
}

///|
test "composite termination: amb 同步无限 b 在一方胜出后必须返回" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let done : Ref[Bool] = Ref::Ref(false)
  let a : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1])
  let b : @rx.Observable[Int32, Unit] = @rx.Observable::repeat_infinite(9)
  let _ = @rx.amb(a, b).subscribe(
    @rx.Observer::new(fn(v : Int32) { values.val.push(v) }, fn(_ : Unit) {  }, fn() {
      done.val = true
    }),
  )
  assert_eq(values.val, [1])
  assert_true(done.val)
}

///|
test "composite termination: combine_latest 空源完成即终止，不得再订阅 b" {
  let consumed : Ref[Int32] = Ref::Ref(0)
  let done : Ref[Bool] = Ref::Ref(false)
  let a : @rx.Observable[Int32, Unit] = @rx.Observable::empty()
  let b : @rx.Observable[Int32, Unit] = counting_sync_source(50, consumed)
  let _ = @rx.combine_latest(a, b).subscribe(
    @rx.Observer::new(fn(_p : (Int32, Int32)) {  }, fn(_ : Unit) {  }, fn() {
      done.val = true
    }),
  )
  assert_eq(consumed.val, 0)
  assert_true(done.val)
}

///|
test "composite termination: with_latest_from 的 b 从未发值即完成则立即终止" {
  let consumed : Ref[Int32] = Ref::Ref(0)
  let done : Ref[Bool] = Ref::Ref(false)
  let a : @rx.Observable[Int32, Unit] = counting_sync_source(50, consumed)
  let b : @rx.Observable[Int32, Unit] = @rx.Observable::empty()
  let _ = @rx.with_latest_from(a, b).subscribe(
    @rx.Observer::new(fn(_p : (Int32, Int32)) {  }, fn(_ : Unit) {  }, fn() {
      done.val = true
    }),
  )
  // b 空：任何 a 值都无法配对 ⇒ 立即完成，且 a 不得被消费
  assert_true(done.val)
  assert_eq(consumed.val, 0)
}

///|
test "composite termination: sequence_equal a 同步报错后不得再订阅 b" {
  let consumed : Ref[Int32] = Ref::Ref(0)
  let a : @rx.Observable[Int32, String] = @rx.Observable::error("boom")
  let b : @rx.Observable[Int32, String] = counting_sync_source(50, consumed)
  let _ = @rx.sequence_equal(a, b).subscribe_on_next(fn(_v : Bool) {  })
  assert_eq(consumed.val, 0)
}
