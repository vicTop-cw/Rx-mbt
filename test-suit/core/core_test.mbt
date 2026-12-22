// Blackbox tests run against the package's public API. Use `@RX-MBT` to import.
// Prefer high-level behaviors over implementation details.
// Run `moon test` to execute and `moon test --update` to refresh snapshots.

///|
test "run 立即消费并原样返回" {
  let values = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1, 2, 3]).tap(fn(
      v,
    ) {
      values.val.push(v)
    },
  )
  let _ = obs.run()
  assert_eq(values.val, [1, 2, 3])
}

///|
test "debug 透传所有值" {
  let values = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1, 2, 3]).debug(
    Some("Test"),
  )
  let _ = obs.subscribe_on_next(fn(v) { values.val.push(v) })
  assert_eq(values.val, [1, 2, 3])
}

///|
test "all 全满足发 true" {
  let values = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Bool, Unit] = @rx.Observable::from_iter([2, 4, 6]).all(fn(
      v,
    ) {
      v % 2 == 0
    },
  )
  let _ = obs.subscribe_on_next(fn(v) { values.val.push(v) })
  assert_eq(values.val, [true])
}

///|
test "ReplaySubject with_buffer_size 只重放最近 N 个" {
  let subject : @rx.ReplaySubject[Int32, Unit] = @rx.ReplaySubject::with_buffer_size(
    2,
  )
  subject.on_next(1)
  subject.on_next(2)
  subject.on_next(3)
  let values = Ref::Ref(Array(capacity=0))
  let _ = subject.subscribe(
    @rx.Observer::on_next_only(fn(v) { values.val.push(v) }),
  )
  assert_eq(values.val, [2, 3])
}

///|
test "PublishSubject 完成后新订阅者立即收到完成信号" {
  // 回归：修复前已完成主题的新订阅者永远不会收到终止信号且残留泄漏
  let subject : @rx.PublishSubject[Int32, Unit] = @rx.PublishSubject::new()
  subject.on_next(1)
  subject.on_completed()
  let values = Ref::Ref(Array(capacity=0))
  let completed = Ref::Ref(false)
  let _ = subject.subscribe(
    @rx.Observer::new(fn(v : Int32) { values.val.push(v) }, fn(_ : Unit) {  }, fn() {
      completed.val = true
    }),
  )
  assert_eq(values.val, [])
  assert_true(completed.val)
}

///|
test "BehaviorSubject 出错后新订阅者立即收到错误且不重放当前值" {
  // 回归：修复前已终止的 BehaviorSubject 会错误地重放 current 值
  let subject : @rx.BehaviorSubject[Int32, String] = @rx.BehaviorSubject::with_value(
    42,
  )
  subject.on_error("boom")
  let values = Ref::Ref(Array(capacity=0))
  let errs = Ref::Ref(Array(capacity=0))
  let _ = subject.subscribe(
    @rx.Observer::new(
      fn(v : Int32) { values.val.push(v) },
      fn(e : String) { errs.val.push(e) },
      fn() {  },
    ),
  )
  assert_eq(values.val, [])
  assert_eq(errs.val, ["boom"])
}

///|
test "ReplaySubject 完成后新订阅者不重放历史、仅收到完成信号（回归）" {
  // 与 BehaviorSubject 一致：终止后不得再发 next
  let subject : @rx.ReplaySubject[Int32, Unit] = @rx.ReplaySubject::new()
  subject.on_next(1)
  subject.on_next(2)
  subject.on_completed()
  let values = Ref::Ref(Array(capacity=0))
  let completed = Ref::Ref(false)
  let _ = subject.subscribe(
    @rx.Observer::new(fn(v : Int32) { values.val.push(v) }, fn(_ : Unit) {  }, fn() {
      completed.val = true
    }),
  )
  assert_eq(values.val, [])
  assert_true(completed.val)
}

///|
test "ReplaySubject 出错后新订阅者不重放历史、仅收到错误（回归）" {
  let subject : @rx.ReplaySubject[Int32, String] = @rx.ReplaySubject::new()
  subject.on_next(1)
  subject.on_error("boom")
  let values = Ref::Ref(Array(capacity=0))
  let errs = Ref::Ref(Array(capacity=0))
  let _ = subject.subscribe(
    @rx.Observer::new(
      fn(v : Int32) { values.val.push(v) },
      fn(e : String) { errs.val.push(e) },
      fn() {  },
    ),
  )
  assert_eq(values.val, [])
  assert_eq(errs.val, ["boom"])
}

///|
test "CurrentThreadScheduler 同步执行任务" {
  let scheduler = @rx.CurrentThreadScheduler::new()
  let ran = Ref::Ref(false)
  scheduler.schedule(fn() { ran.val = true })
  assert_true(ran.val)
  assert_true(scheduler.now() >= 0L)
}

///|
test "cum_sum 累积求和逐值发出" {
  let values = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1, 2, 3, 4]).cum_sum()
  let _ = obs.subscribe_on_next(fn(v) { values.val.push(v) })
  assert_eq(values.val, [1, 3, 6, 10])
}

///|
test "cum_min 累积最小值逐值发出" {
  let values = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([5, 2, 8, 1]).cum_min()
  let _ = obs.subscribe_on_next(fn(v) { values.val.push(v) })
  assert_eq(values.val, [5, 2, 2, 1])
}

///|
test "cum_max 累积最大值逐值发出" {
  let values = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([3, 1, 9, 4]).cum_max()
  let _ = obs.subscribe_on_next(fn(v) { values.val.push(v) })
  assert_eq(values.val, [3, 3, 9, 9])
}

///|
test "abs 逐元素取绝对值" {
  let values = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Double, Unit] = @rx.Observable::from_iter([
    -1.5, 2.0, -3.5,
  ]).abs()
  let _ = obs.subscribe_on_next(fn(v) { values.val.push(v) })
  assert_eq(values.val, [1.5, 2.0, 3.5])
}

///|
test "curry_map 返回可组合函数并应用" {
  let values = Ref::Ref(Array(capacity=0))
  let mapper : (@rx.Observable[Int32, Unit]) -> @rx.Observable[Int32, Unit] = @rx.curry_map(
    fn(v : Int32, k : Int32) { v * k },
    10,
  )
  let obs = mapper(@rx.Observable::from_iter([1, 2, 3]))
  let _ = obs.subscribe_on_next(fn(v) { values.val.push(v) })
  assert_eq(values.val, [10, 20, 30])
}

///|
test "ReplaySubject 终止后 on_next 不再缓冲（回归：内存泄漏修复）" {
  let s : @rx.ReplaySubject[Int32, Unit] = @rx.ReplaySubject::new()
  s.on_next(1)
  s.on_completed()
  s.on_next(2) // 已终止：应被忽略，不进入缓冲
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let _ = s
    .as_observable()
    .subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  // 终止后不得再发 next：迟到订阅者不重放历史，仅收到完成信号
  assert_eq(values.val, [])
}

///|
test "delay_on 源完成时挂起延迟值不丢失（回归：complete 也延迟）" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let done : Ref[Bool] = Ref::Ref(false)
  let clock = @rx.Clock::new()
  let src : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1, 2, 3])
  let _ = src
    .delay_on(clock, 10L)
    .subscribe(
      @rx.Observer::new(
        fn(v : Int32) { values.val.push(v) },
        fn(_ : Unit) {  },
        fn() { done.val = true },
      ),
    )
  // 源已同步完成，但延迟值尚未发射，complete 也不应已触发
  assert_eq(values.val, [])
  assert_true(!done.val)
  clock.advance(10L)
  assert_eq(values.val, [1, 2, 3])
  assert_true(done.val)
}

///|
test "timeout_on 源完成后挂起 timer 不误触发错误（回归）" {
  let got_err : Ref[Bool] = Ref::Ref(false)
  let clock = @rx.Clock::new()
  let src : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1])
  let _ = src
    .timeout_on(clock, 50L)
    .subscribe(
      @rx.Observer::new(
        fn(_ : Int32) {  },
        fn(_ : Unit) { got_err.val = true },
        fn() {  },
      ),
    )
  // 源已完成，推进时钟越过超时点：不应触发错误
  clock.advance(100L)
  assert_true(!got_err.val)
}

///|
test "timer_on 延迟触发一次并完成" {
  let values : Ref[Array[Int64]] = Ref::Ref(Array(capacity=0))
  let done : Ref[Bool] = Ref::Ref(false)
  let clock = @rx.Clock::new()
  let _ = @rx.timer_on(clock, 10L).subscribe(
    @rx.Observer::new(fn(v : Int64) { values.val.push(v) }, fn(_ : Unit) {  }, fn() {
      done.val = true
    }),
  )
  // 时间未到：不发射不完成
  assert_eq(values.val, [])
  assert_true(!done.val)
  clock.advance(9L)
  assert_eq(values.val, [])
  clock.advance(1L)
  assert_eq(values.val, [0L])
  assert_true(done.val)
}

///|
test "interval_on 按周期发射递增计数" {
  let values : Ref[Array[Int64]] = Ref::Ref(Array(capacity=0))
  let clock = @rx.Clock::new()
  let sub = @rx.interval_on(clock, 10L).subscribe_on_next(fn(v : Int64) {
    values.val.push(v)
  })
  clock.advance(10L)
  assert_eq(values.val, [0L])
  clock.advance(10L)
  assert_eq(values.val, [0L, 1L])
  clock.advance(10L)
  assert_eq(values.val, [0L, 1L, 2L])
  sub.dispose()
  // dispose 后不再发射
  clock.advance(10L)
  assert_eq(values.val, [0L, 1L, 2L])
}

///|
test "BehaviorSubject 终止后 on_next 不再改写当前值（回归）" {
  let s : @rx.BehaviorSubject[Int32, Unit] = @rx.BehaviorSubject::with_value(1)
  s.on_completed()
  s.on_next(2) // 已终止：应整体忽略，不得悄悄改写 value()
  match s.value() {
    Some(v) => assert_eq(v, 1)
    None => fail("终止后 value() 不应变 None")
  }
}

///|
test "delay_on 源报错后丢弃挂起延迟值（回归：error 未终止流）" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let errors : Ref[Int32] = Ref::Ref(0)
  let clock = @rx.Clock::new()
  let src : @rx.Observable[Int32, String] = @rx.Observable::new(fn(
    obs : @rx.Observer[Int32, String],
  ) -> @rx.Subscription {
    obs.on_next(1)
    obs.on_error("boom")
    obs.on_next(2)
    @rx.Subscription::empty()
  })
  let _ = src
    .delay_on(clock, 10L)
    .subscribe(
      @rx.Observer::new(
        fn(v : Int32) { values.val.push(v) },
        fn(_e : String) { errors.val = errors.val + 1 },
        fn() {  },
      ),
    )
  clock.advance(10L)
  assert_eq(errors.val, 1)
  assert_eq(values.val, [])
}

///|
test "debounce_on 源报错后不 flush 挂起值（回归：终止后迟到 next）" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let errors : Ref[Int32] = Ref::Ref(0)
  let clock = @rx.Clock::new()
  let src : @rx.Observable[Int32, String] = @rx.Observable::new(fn(
    obs : @rx.Observer[Int32, String],
  ) -> @rx.Subscription {
    obs.on_next(1)
    obs.on_error("boom")
    @rx.Subscription::empty()
  })
  let _ = src
    .debounce_on(clock, 10L)
    .subscribe(
      @rx.Observer::new(
        fn(v : Int32) { values.val.push(v) },
        fn(_e : String) { errors.val = errors.val + 1 },
        fn() {  },
      ),
    )
  clock.advance(10L)
  assert_eq(errors.val, 1)
  assert_eq(values.val, [])
}

///|
test "timeout_on 源报错后不再发第二次终止错误（回归）" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let errors : Ref[Int32] = Ref::Ref(0)
  let clock = @rx.Clock::new()
  let src : @rx.Observable[Int32, Int32] = @rx.Observable::new(fn(
    obs : @rx.Observer[Int32, Int32],
  ) -> @rx.Subscription {
    obs.on_error(7)
    @rx.Subscription::empty()
  })
  let _ = src
    .timeout_on(clock, 50L)
    .subscribe(
      @rx.Observer::new(
        fn(v : Int32) { values.val.push(v) },
        fn(_e : Int32) { errors.val = errors.val + 1 },
        fn() {  },
      ),
    )
  // 源已报错终止；推进时钟越过超时点不应再发默认错误
  clock.advance(100L)
  assert_eq(errors.val, 1)
  assert_eq(values.val, [])
}

///|
test "sample_on 源报错后停止采样（回归：终止后仍吐值）" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let errors : Ref[Int32] = Ref::Ref(0)
  let clock = @rx.Clock::new()
  let src : @rx.Observable[Int32, String] = @rx.Observable::new(fn(
    obs : @rx.Observer[Int32, String],
  ) -> @rx.Subscription {
    obs.on_next(7)
    obs.on_error("boom")
    @rx.Subscription::empty()
  })
  let _ = src
    .sample_on(clock, 10L)
    .subscribe(
      @rx.Observer::new(
        fn(v : Int32) { values.val.push(v) },
        fn(_e : String) { errors.val = errors.val + 1 },
        fn() {  },
      ),
    )
  clock.advance(10L)
  clock.advance(10L)
  assert_eq(errors.val, 1)
  assert_eq(values.val, [])
}

///|
test "buffer_time_on: source error stops the tick timer (regression)" {
  let chunks : Ref[Array[Array[Int32]]] = Ref::Ref(Array(capacity=0))
  let errors : Ref[Int32] = Ref::Ref(0)
  let clock = @rx.Clock::new()
  let src : @rx.Observable[Int32, String] = @rx.Observable::new(fn(
    obs : @rx.Observer[Int32, String],
  ) -> @rx.Subscription {
    obs.on_next(1)
    obs.on_error("boom")
    @rx.Subscription::empty()
  })
  let _ = src
    .buffer_time_on(clock, 10L)
    .subscribe(
      @rx.Observer::new(
        fn(chunk : Array[Int32]) { chunks.val.push(chunk) },
        fn(_e : String) { errors.val = errors.val + 1 },
        fn() {  },
      ),
    )
  clock.advance(10L)
  clock.advance(20L)
  assert_eq(errors.val, 1)
  // error 后不得再吐批次（否则等于「终止之后还有值」）
  assert_eq(chunks.val.length(), 0)
}

///|
test "window_on: source error stops the tick timer (regression)" {
  let windows : Ref[Int32] = Ref::Ref(0)
  let errors : Ref[Int32] = Ref::Ref(0)
  let clock = @rx.Clock::new()
  let src : @rx.Observable[Int32, String] = @rx.Observable::new(fn(
    obs : @rx.Observer[Int32, String],
  ) -> @rx.Subscription {
    obs.on_next(1)
    obs.on_error("boom")
    @rx.Subscription::empty()
  })
  let _ = src
    .window_on(clock, 10L)
    .subscribe(
      @rx.Observer::new(
        fn(_w : @rx.Observable[Int32, String]) { windows.val = windows.val + 1 },
        fn(_e : String) { errors.val = errors.val + 1 },
        fn() {  },
      ),
    )
  clock.advance(10L)
  clock.advance(20L)
  assert_eq(errors.val, 1)
  assert_eq(windows.val, 0)
}

///|
test "retry_with_backoff: 退避延迟不得因位移溢出回绕成负数（重试风暴）" {
  let clock = @rx.Clock::new()
  let attempts : Ref[Int32] = Ref::Ref(0)
  let src : @rx.Observable[Int32, String] = @rx.Observable::new(fn(
    obs : @rx.Observer[Int32, String],
  ) -> @rx.Subscription {
    attempts.val = attempts.val + 1
    obs.on_error("boom")
    @rx.Subscription::empty()
  })
  let _ = src
    .retry_with_backoff_on(clock, 1L)
    .subscribe(
      @rx.Observer::new(fn(_v : Int32) {  }, fn(_e : String) {  }, fn() {  }),
    )
  // 订阅即第 1 次尝试并排出 delay=1；按 1,2,4,...,2^30 推时钟，
  // 共 31 拍 ⇒ 第 32 次尝试（其退避延迟是 2^31 这一档）。
  assert_eq(attempts.val, 1)
  let mut delay = 1L
  for _ in 0..<31 {
    clock.advance(delay)
    delay = delay * 2L
  }
  assert_eq(attempts.val, 32)
  // 第 32 次尝试的延迟若按 Int32 位移算出 1 << 31 = -2147483648，
  // 定时器到期时刻会落在此前（负数延迟）⇒ advance(1) 立刻再触发一次重试。
  // 正确实现必须让这一档延迟保持为正（饱和/封顶），advance(1) 不得触发新尝试。
  clock.advance(1L)
  assert_eq(attempts.val, 32)
}
