// ============================================================================
// 时间类操作符：虚拟时钟 Clock + interval / timer / delay / debounce /
// throttle / throttle_first / timeout / sample / rate_limit
//
// 说明：MoonBit 稳定版标准库无线程/定时器，时间类操作符基于虚拟时钟
// （Clock）实现：调用 `advance_time(ms)` 或 `Clock::advance` 推进时间，
// 到期的定时器会按注册顺序触发，行为完全确定、可测试。
// ============================================================================

///|
/// 虚拟时钟：毫秒计数 + 定时器队列，通过 advance 手动推进
pub struct Clock {
  ms : Ref[Int64]
  timers : Ref[Array[(Int64, Int32, () -> Unit)]]
  next_timer_id : Ref[Int32]
}

///|
/// 创建虚拟时钟（时间从 0 开始）
pub fn Clock::new() -> Clock {
  {
    ms: Ref::Ref(0L),
    timers: Ref::Ref(Array(capacity=0)),
    next_timer_id: Ref::Ref(0),
  }
}

///|
/// 当前虚拟时间（毫秒）
pub fn Clock::now(self : Clock) -> Int64 {
  self.ms.val
}

///|
/// 推进时钟 ms 毫秒，触发所有到期的定时器
pub fn Clock::advance(self : Clock, ms : Int64) -> Unit {
  self.ms.val = self.ms.val + ms
  let target = self.ms.val
  let remaining = Array(capacity=0)
  let due = Array(capacity=0)
  for t in self.timers.val {
    if t.0 <= target {
      due.push(t)
    } else {
      remaining.push(t)
    }
  }
  self.timers.val = remaining
  for t in due {
    (t.2)()
  }
}

///|
/// 注册定时器：delay_ms 毫秒后触发 fire（内部使用），返回可取消的订阅句柄
fn Clock::set_timer(
  self : Clock,
  delay_ms : Int64,
  fire : () -> Unit,
) -> Subscription {
  let id = self.next_timer_id.val
  self.next_timer_id.val = self.next_timer_id.val + 1
  self.timers.val.push((self.ms.val + delay_ms, id, fire))
  Subscription::new(fn() {
    let keep = Array(capacity=0)
    for t in self.timers.val {
      if t.1 != id {
        keep.push(t)
      }
    }
    self.timers.val = keep
  })
}

///|
/// 默认虚拟时钟（全局共享）
let default_clock : Clock = Clock::new()

///|
/// 推进默认虚拟时钟（测试/使用时间操作符时调用）
pub fn advance_time(ms : Int64) -> Unit {
  default_clock.advance(ms)
}

// ----------------------------------------------------------------------------
// interval / timer —— 创建类时间操作符
// ----------------------------------------------------------------------------

///|
/// interval：每隔 ms 毫秒发射自增整数（0, 1, 2, ...），依赖默认虚拟时钟
pub fn interval(ms : Int64) -> Observable[Int64, Unit] {
  interval_on(default_clock, ms)
}

///|
/// interval_on：指定虚拟时钟的 interval
pub fn interval_on(clock : Clock, ms : Int64) -> Observable[Int64, Unit] {
  Observable::new(fn(downstream : Observer[Int64, Unit]) -> Subscription {
    let next = downstream.next
    let counter = Ref::Ref(0L)
    let stopped = Ref::Ref(false)
    // 当前 timer 的取消句柄：dispose 时一并取消，避免残留定时器泄漏
    let timer_handle = Ref::Ref(Subscription::empty())
    let timer_ref = Ref::Ref(fn() {  })
    let tick : () -> Unit = fn() {
      if !stopped.val {
        let v = counter.val
        counter.val = counter.val + 1L
        next(v)
        timer_handle.val = clock.set_timer(ms, timer_ref.val)
      }
    }
    timer_ref.val = tick
    timer_handle.val = clock.set_timer(ms, tick)
    Subscription::new(fn() {
      stopped.val = true
      timer_handle.val.dispose()
    })
  })
}

///|
/// timer：延迟 ms 毫秒后发射 0 并完成
pub fn timer(ms : Int64) -> Observable[Int64, Unit] {
  timer_on(default_clock, ms)
}

///|
/// timer_on：指定虚拟时钟的 timer
pub fn timer_on(clock : Clock, ms : Int64) -> Observable[Int64, Unit] {
  Observable::new(fn(downstream : Observer[Int64, Unit]) -> Subscription {
    let next = downstream.next
    let complete = downstream.complete
    let stopped = Ref::Ref(false)
    let handle = clock.set_timer(ms, fn() {
      if !stopped.val {
        next(0L)
        complete()
      }
    })
    Subscription::new(fn() {
      stopped.val = true
      handle.dispose()
    })
  })
}

// ----------------------------------------------------------------------------
// 时间转换/过滤操作符
// ----------------------------------------------------------------------------

///|
/// delay：每个值延迟 ms 毫秒后发射（依赖默认虚拟时钟）
pub fn[T, E] Observable::delay(
  self : Observable[T, E],
  ms : Int64,
) -> Observable[T, E] {
  self.delay_on(default_clock, ms)
}

///|
/// delay_on：指定虚拟时钟的 delay
pub fn[T, E] Observable::delay_on(
  self : Observable[T, E],
  clock : Clock,
  ms : Int64,
) -> Observable[T, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[T, E]) -> Subscription = fn(
    downstream : Observer[T, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    let stopped = Ref::Ref(false)
    // 收集所有待触发的 timer，dispose 时统一取消，避免残留
    let timers = Ref::Ref(Array(capacity=0))
    let source_sub = source_fn({
      next: fn(v : T) {
        if !stopped.val {
          let handle = clock.set_timer(ms, fn() { if !stopped.val { next(v) } })
          timers.val.push(handle)
        }
      },
      error: fn(e : E) {
        // Rx 语义：error 立即下发且**终止流**——挂起的延迟值全部丢弃，
        // 否则 timer 到期后仍会 next，出现「终止之后还有值」。
        if !stopped.val {
          stopped.val = true
          for t in timers.val {
            t.dispose()
          }
          error(e)
        }
      },
      complete: fn() {
        if !stopped.val {
          // Rx 语义：complete 也要延迟到所有挂起值发射之后，
          // 避免 stopped 提前拦截尚未触发的延迟值
          let handle = clock.set_timer(ms, fn() {
            if !stopped.val {
              stopped.val = true
              complete()
            }
          })
          timers.val.push(handle)
        }
      },
      interrupt: downstream.interrupt,
    })
    Subscription::new(fn() {
      stopped.val = true
      source_sub.dispose()
      for t in timers.val {
        t.dispose()
      }
    })
  }
  Observable::new(subscribe_fn)
}

///|
/// debounce：防抖，值停止发射 ms 毫秒后发出最后一个值（依赖默认虚拟时钟）
pub fn[T, E] Observable::debounce(
  self : Observable[T, E],
  ms : Int64,
) -> Observable[T, E] {
  self.debounce_on(default_clock, ms)
}

///|
/// debounce_on：指定虚拟时钟的 debounce
pub fn[T, E] Observable::debounce_on(
  self : Observable[T, E],
  clock : Clock,
  ms : Int64,
) -> Observable[T, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[T, E]) -> Subscription = fn(
    downstream : Observer[T, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    let init : T? = None
    let last_val = Ref::Ref(init)
    let stopped = Ref::Ref(false)
    let timer_handle = Ref::Ref(Subscription::empty())
    // 防抖窗口必须由**最新一次来值**重新计时（Rx 语义）：每来一个值就换掉上一颗
    // 定时器。旧实现只在「没有在跑的定时器」时起表，窗口不会被新值延长 —— 退化成
    // 「固定窗口尾值节流」：值在窗口中途到达时，会在首值 + ms 处就被提前发射
    // （例：ms=10，值在 t=0/t=5，真防抖应在 t=15 发射，旧实现 t=10 就发了）。
    // `gen` 代号兜住「旧定时器已在 Clock::advance 的到期快照里，dispose 拦不住」：
    // 只有最新一代的定时器回调才允许 flush。
    let gen = Ref::Ref(0)
    let flush : () -> Unit = fn() {
      match last_val.val {
        Some(x) => {
          last_val.val = None
          next(x)
        }
        None => ()
      }
    }
    let source_sub = source_fn({
      next: fn(v : T) {
        if !stopped.val {
          last_val.val = Some(v)
          gen.val = gen.val + 1
          let my_gen = gen.val
          timer_handle.val.dispose()
          timer_handle.val = clock.set_timer(ms, fn() {
            if !stopped.val && gen.val == my_gen {
              flush()
            }
          })
        }
      },
      error: fn(e : E) {
        // Rx 语义：error 立即终止流——挂起值不 flush，定时器一并取消，
        // 否则终止后 debounce timer 到期仍会吐出迟到值。
        if !stopped.val {
          stopped.val = true
          last_val.val = None
          timer_handle.val.dispose()
          error(e)
        }
      },
      complete: fn() {
        if !stopped.val {
          stopped.val = true
          // 取消挂起的 debounce timer，避免时钟队列残留空转定时器
          timer_handle.val.dispose()
          // Rx 语义：完成时立即发出最后一个未发射的值（不等 debounce 窗口）
          flush()
          complete()
        }
      },
      interrupt: downstream.interrupt,
    })
    Subscription::new(fn() {
      stopped.val = true
      source_sub.dispose()
      timer_handle.val.dispose()
    })
  }
  Observable::new(subscribe_fn)
}

///|
/// throttle：节流，每 ms 毫秒最多放行一个值（依赖默认虚拟时钟）
pub fn[T, E] Observable::throttle(
  self : Observable[T, E],
  ms : Int64,
) -> Observable[T, E] {
  self.throttle_on(default_clock, ms)
}

///|
/// throttle_on：指定虚拟时钟的 throttle
pub fn[T, E] Observable::throttle_on(
  self : Observable[T, E],
  clock : Clock,
  ms : Int64,
) -> Observable[T, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[T, E]) -> Subscription = fn(
    downstream : Observer[T, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    let last_fired = Ref::Ref(0L)
    source_fn({
      next: fn(v : T) {
        let now = clock.now()
        if now >= last_fired.val {
          last_fired.val = now + ms
          next(v)
        }
      },
      error,
      complete,
      interrupt: downstream.interrupt,
    })
  }
  Observable::new(subscribe_fn)
}

///|
/// throttle_first：throttle 的别名（每个窗口的第一个值放行）
pub fn[T, E] Observable::throttle_first(
  self : Observable[T, E],
  ms : Int64,
) -> Observable[T, E] {
  self.throttle(ms)
}

///|
/// rate_limit：限流，每 ms 毫秒最多一个值（与 throttle 同语义）
pub fn[T, E] Observable::rate_limit(
  self : Observable[T, E],
  ms : Int64,
) -> Observable[T, E] {
  self.rate_limit_on(default_clock, ms)
}

///|
/// rate_limit_on：指定虚拟时钟的 rate_limit
pub fn[T, E] Observable::rate_limit_on(
  self : Observable[T, E],
  clock : Clock,
  ms : Int64,
) -> Observable[T, E] {
  self.throttle_on(clock, ms)
}

///|
/// timeout：超过 ms 毫秒没有值则发错误（需要 E : Default）
pub fn[T, E : Default] Observable::timeout(
  self : Observable[T, E],
  ms : Int64,
) -> Observable[T, E] {
  self.timeout_on(default_clock, ms)
}

///|
/// timeout_on：指定虚拟时钟的 timeout
pub fn[T, E : Default] Observable::timeout_on(
  self : Observable[T, E],
  clock : Clock,
  ms : Int64,
) -> Observable[T, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[T, E]) -> Subscription = fn(
    downstream : Observer[T, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    let stopped = Ref::Ref(false)
    let due = Ref::Ref(clock.now() + ms)
    let armed = Ref::Ref(false)
    let timer_handle = Ref::Ref(Subscription::empty())
    let arm_ref = Ref::Ref(fn() {  })
    let arm : () -> Unit = fn() {
      if stopped.val {
        return
      }
      if !armed.val {
        armed.val = true
        timer_handle.val = clock.set_timer(ms, fn() {
          armed.val = false
          if !stopped.val {
            if clock.now() >= due.val {
              stopped.val = true
              error(E::default())
            } else {
              (arm_ref.val)()
            }
          }
        })
      }
    }
    arm_ref.val = arm
    arm()
    let source_sub = source_fn({
      next: fn(v : T) {
        if !stopped.val {
          next(v)
          due.val = clock.now() + ms
          arm()
        }
      },
      error: fn(e : E) {
        // Rx 语义：error 终止流——必须取消超时 timer，否则它到期后会再发
        // 一次 E::default()，下游收到两次终止信号。
        if !stopped.val {
          stopped.val = true
          timer_handle.val.dispose()
          error(e)
        }
      },
      complete: fn() {
        stopped.val = true
        // 取消挂起的超时 timer，避免时钟队列残留空转定时器
        timer_handle.val.dispose()
        complete()
      },
      interrupt: downstream.interrupt,
    })
    Subscription::new(fn() {
      stopped.val = true
      source_sub.dispose()
      timer_handle.val.dispose()
    })
  }
  Observable::new(subscribe_fn)
}

///|
/// sample：每 ms 毫秒采样一次最近的值（依赖默认虚拟时钟）
pub fn[T, E] Observable::sample(
  self : Observable[T, E],
  ms : Int64,
) -> Observable[T, E] {
  self.sample_on(default_clock, ms)
}

///|
/// sample_on：指定虚拟时钟的 sample
pub fn[T, E] Observable::sample_on(
  self : Observable[T, E],
  clock : Clock,
  ms : Int64,
) -> Observable[T, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[T, E]) -> Subscription = fn(
    downstream : Observer[T, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    let init : T? = None
    let latest = Ref::Ref(init)
    let stopped = Ref::Ref(false)
    let timer_handle = Ref::Ref(Subscription::empty())
    let timer_ref = Ref::Ref(fn() {  })
    let tick : () -> Unit = fn() {
      if !stopped.val {
        let v = latest.val
        latest.val = None
        match v {
          Some(x) => next(x)
          None => ()
        }
        timer_handle.val = clock.set_timer(ms, timer_ref.val)
      }
    }
    timer_ref.val = tick
    timer_handle.val = clock.set_timer(ms, tick)
    let source_sub = source_fn({
      next: fn(v : T) { latest.val = Some(v) },
      error: fn(e : E) {
        // Rx 语义：error 终止流——停采样 timer，否则它到期仍会吐 latest，
        // 且每轮自我重排造成终止后定时器空转。
        if !stopped.val {
          stopped.val = true
          timer_handle.val.dispose()
          error(e)
        }
      },
      complete: fn() {
        stopped.val = true
        // 取消采样 timer，避免时钟队列残留空转定时器
        timer_handle.val.dispose()
        complete()
      },
      interrupt: downstream.interrupt,
    })
    Subscription::new(fn() {
      stopped.val = true
      source_sub.dispose()
      timer_handle.val.dispose()
    })
  }
  Observable::new(subscribe_fn)
}
