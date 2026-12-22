// ============================================================================
// 错误处理与背压类操作符：retry / retry_indefinitely / retry_when /
// retry_with_backoff / catch_error / on_error_return / on_error_resume_next /
// backpressure_buffer / backpressure_drop / backpressure_error /
// backpressure_latest / circuit_breaker
// ============================================================================

///|
/// retry：出错时重新订阅源流，最多重试 times 次
pub fn[T, E] Observable::retry(
  self : Observable[T, E],
  times : Int32,
) -> Observable[T, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[T, E]) -> Subscription = fn(
    downstream : Observer[T, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    let attempts = Ref::Ref(0)
    let done = Ref::Ref(false)
    // 保存当前源订阅句柄，dispose 时取消，避免重试中的源流泄漏
    let current_sub = Ref::Ref(Subscription::empty())
    let try_ref = Ref::Ref(fn() {  })
    let try_subscribe : () -> Unit = fn() {
      if done.val {
        return
      }
      current_sub.val = source_fn({
        next,
        error: fn(e : E) {
          if attempts.val < times {
            attempts.val = attempts.val + 1
            (try_ref.val)()
          } else {
            done.val = true
            error(e)
          }
        },
        complete: fn() {
          if !done.val {
            done.val = true
            complete()
          }
        },
        interrupt: downstream.interrupt,
      })
    }
    try_ref.val = try_subscribe
    try_subscribe()
    Subscription::new(fn() {
      done.val = true
      current_sub.val.dispose()
    })
  }
  Observable::new(subscribe_fn)
}

///|
/// retry_indefinitely：出错时无限重试
pub fn[T, E] Observable::retry_indefinitely(
  self : Observable[T, E],
) -> Observable[T, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[T, E]) -> Subscription = fn(
    downstream : Observer[T, E],
  ) {
    let next = downstream.next
    let _error = downstream.error
    let complete = downstream.complete
    let done = Ref::Ref(false)
    // 保存当前源订阅句柄，dispose 时取消，避免重试中的源流泄漏
    let current_sub = Ref::Ref(Subscription::empty())
    let try_ref = Ref::Ref(fn() {  })
    let try_subscribe : () -> Unit = fn() {
      if done.val {
        return
      }
      current_sub.val = source_fn({
        next,
        error: fn(_e : E) { if !done.val { (try_ref.val)() } },
        complete: fn() {
          if !done.val {
            done.val = true
            complete()
          }
        },
        interrupt: downstream.interrupt,
      })
    }
    try_ref.val = try_subscribe
    try_subscribe()
    Subscription::new(fn() {
      done.val = true
      current_sub.val.dispose()
    })
  }
  Observable::new(subscribe_fn)
}

///|
/// retry_when：出错时按条件决定是否重试
pub fn[T, E] Observable::retry_when(
  self : Observable[T, E],
  should_retry : (E) -> Bool,
) -> Observable[T, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[T, E]) -> Subscription = fn(
    downstream : Observer[T, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    let done = Ref::Ref(false)
    // 保存当前源订阅句柄，dispose 时取消，避免重试中的源流泄漏
    let current_sub = Ref::Ref(Subscription::empty())
    let try_ref = Ref::Ref(fn() {  })
    let try_subscribe : () -> Unit = fn() {
      if done.val {
        return
      }
      current_sub.val = source_fn({
        next,
        error: fn(e : E) {
          if !done.val {
            if should_retry(e) {
              (try_ref.val)()
            } else {
              done.val = true
              error(e)
            }
          }
        },
        complete: fn() {
          if !done.val {
            done.val = true
            complete()
          }
        },
        interrupt: downstream.interrupt,
      })
    }
    try_ref.val = try_subscribe
    try_subscribe()
    Subscription::new(fn() {
      done.val = true
      current_sub.val.dispose()
    })
  }
  Observable::new(subscribe_fn)
}

///|
/// retry_with_backoff：出错后按指数退避延迟重试（依赖默认虚拟时钟）
pub fn[T, E] Observable::retry_with_backoff(
  self : Observable[T, E],
  initial_ms : Int64,
) -> Observable[T, E] {
  self.retry_with_backoff_on(default_clock, initial_ms)
}

///|
/// retry_with_backoff_on：指定虚拟时钟的指数退避重试
pub fn[T, E] Observable::retry_with_backoff_on(
  self : Observable[T, E],
  clock : Clock,
  initial_ms : Int64,
) -> Observable[T, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[T, E]) -> Subscription = fn(
    downstream : Observer[T, E],
  ) {
    let next = downstream.next
    let _error = downstream.error
    let complete = downstream.complete
    let done = Ref::Ref(false)
    let attempts = Ref::Ref(0)
    let try_ref = Ref::Ref(fn() {  })
    // 收集退避 timer，dispose 时统一取消，避免残留定时器继续触发重试
    let timers = Ref::Ref(Array(capacity=0))
    // 保存当前源订阅句柄，dispose 时取消，避免重试中的源流泄漏
    let current_sub = Ref::Ref(Subscription::empty())
    // 退避延迟上限（毫秒）。既兜住「now + delay」的 Int64 溢出，也避免
    // 指数增长到无意义的天文数字。
    let max_delay_ms : Int64 = 1000000000000L
    let try_subscribe : () -> Unit = fn() {
      if done.val {
        return
      }
      current_sub.val = source_fn({
        next,
        error: fn(_e : E) {
          // 指数退避：2^n 倍初始值。两个边界必须夹住：
          // ① 指数封顶 30 —— 旧实现直接用 `1 << attempts`，Int32 位移在
          //    attempts=31 时回绕成 -2147483648（`1 << 31`），延迟变**负数**，
          //    定时器到期时刻落在过去 ⇒ 下一次 advance 立刻再重试，退避退化
          //    成重试风暴（CPU 空转），且此后每 32 次循环一次；
          // ② 乘法饱和 —— initial_ms 很大时 `initial * 2^n` 会回绕/溢出。
          let shift = if attempts.val > 30 { 30 } else { attempts.val }
          let mult : Int64 = 1L << shift
          let delay = if initial_ms <= 0L {
            0L
          } else if initial_ms > max_delay_ms / mult {
            max_delay_ms
          } else {
            initial_ms * mult
          }
          attempts.val = attempts.val + 1
          let handle = clock.set_timer(delay, fn() { (try_ref.val)() })
          timers.val.push(handle)
        },
        complete: fn() {
          if !done.val {
            done.val = true
            complete()
          }
        },
        interrupt: downstream.interrupt,
      })
    }
    try_ref.val = try_subscribe
    try_subscribe()
    Subscription::new(fn() {
      done.val = true
      current_sub.val.dispose()
      for t in timers.val {
        t.dispose()
      }
    })
  }
  Observable::new(subscribe_fn)
}

///|
/// catch_error：出错时切换到 handler 返回的备用流
pub fn[T, E] Observable::catch_error(
  self : Observable[T, E],
  handler : (E) -> Observable[T, E],
) -> Observable[T, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[T, E]) -> Subscription = fn(
    downstream : Observer[T, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    let done = Ref::Ref(false)
    let fallback_sub = Ref::Ref(Subscription::empty())
    let source_sub = source_fn({
      next,
      error: fn(e : E) {
        if !done.val {
          done.val = true
          let sub = handler(e).subscribe({
            next,
            error,
            complete,
            interrupt: downstream.interrupt,
          })
          fallback_sub.val = sub
        }
      },
      complete: fn() {
        if !done.val {
          done.val = true
          complete()
        }
      },
      interrupt: downstream.interrupt,
    })
    Subscription::new(fn() {
      done.val = true
      source_sub.dispose()
      fallback_sub.val.dispose()
    })
  }
  Observable::new(subscribe_fn)
}

///|
/// on_error_return：出错时发射给定值并完成
pub fn[T, E] Observable::on_error_return(
  self : Observable[T, E],
  value : T,
) -> Observable[T, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[T, E]) -> Subscription = fn(
    downstream : Observer[T, E],
  ) {
    let next = downstream.next
    let complete = downstream.complete
    let done = Ref::Ref(false)
    let source_sub = source_fn({
      next,
      error: fn(_e : E) {
        if !done.val {
          done.val = true
          next(value)
          complete()
        }
      },
      complete: fn() {
        if !done.val {
          done.val = true
          complete()
        }
      },
      interrupt: downstream.interrupt,
    })
    Subscription::new(fn() {
      done.val = true
      source_sub.dispose()
    })
  }
  Observable::new(subscribe_fn)
}

///|
/// on_error_resume_next：出错时接续发射 other 流
pub fn[T, E] Observable::on_error_resume_next(
  self : Observable[T, E],
  other : Observable[T, E],
) -> Observable[T, E] {
  let source_fn = self.subscribe_fn
  let other_fn = other.subscribe_fn
  let subscribe_fn : (Observer[T, E]) -> Subscription = fn(
    downstream : Observer[T, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    let done = Ref::Ref(false)
    let resume_sub = Ref::Ref(Subscription::empty())
    let source_sub = source_fn({
      next,
      error: fn(_e : E) {
        if !done.val {
          done.val = true
          let sub = other_fn({
            next,
            error,
            complete,
            interrupt: downstream.interrupt,
          })
          resume_sub.val = sub
        }
      },
      complete: fn() {
        if !done.val {
          done.val = true
          complete()
        }
      },
      interrupt: downstream.interrupt,
    })
    Subscription::new(fn() {
      done.val = true
      source_sub.dispose()
      resume_sub.val.dispose()
    })
  }
  Observable::new(subscribe_fn)
}

// ----------------------------------------------------------------------------
// 背压类：同步模型下没有慢消费者，以下实现为透传并保留 Rx-Rust 签名
// ----------------------------------------------------------------------------

///|
/// backpressure_buffer：保留签名（同步模型下透传）
pub fn[T, E] Observable::backpressure_buffer(
  self : Observable[T, E],
  _buffer_size : Int32,
) -> Observable[T, E] {
  self
}

///|
/// backpressure_drop：保留签名（同步模型下透传）
pub fn[T, E] Observable::backpressure_drop(
  self : Observable[T, E],
) -> Observable[T, E] {
  self
}

///|
/// backpressure_error：缓冲区满（max_size）时发出错误（同步模型下透传）
pub fn[T, E] Observable::backpressure_error(
  self : Observable[T, E],
  _max_size : Int32,
) -> Observable[T, E] {
  self
}

///|
/// backpressure_latest：保留签名（同步模型下透传）
pub fn[T, E] Observable::backpressure_latest(
  self : Observable[T, E],
) -> Observable[T, E] {
  self
}

///|
/// circuit_breaker：熔断器。连续失败 max_failures 次后熔断，
/// 熔断期间错误被吞掉，reset_ms 毫秒后自动恢复（依赖默认虚拟时钟）
pub fn[T, E] Observable::circuit_breaker(
  self : Observable[T, E],
  max_failures : Int32,
  reset_ms : Int64,
) -> Observable[T, E] {
  self.circuit_breaker_on(default_clock, max_failures, reset_ms)
}

///|
/// circuit_breaker_on：指定虚拟时钟的熔断器
pub fn[T, E] Observable::circuit_breaker_on(
  self : Observable[T, E],
  clock : Clock,
  max_failures : Int32,
  reset_ms : Int64,
) -> Observable[T, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[T, E]) -> Subscription = fn(
    downstream : Observer[T, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    // 防御：max_failures < 1 退化为 1（首个错误即熔断）
    let threshold = if max_failures < 1 { 1 } else { max_failures }
    let failures = Ref::Ref(0)
    let open_at = Ref::Ref(-1L)
    source_fn({
      next: fn(v : T) {
        failures.val = 0
        next(v)
      },
      error: fn(e : E) {
        if open_at.val >= 0L {
          if clock.now() - open_at.val >= reset_ms {
            open_at.val = -1L
            failures.val = 0
            error(e)
          }
        } else {
          failures.val = failures.val + 1
          if failures.val >= threshold {
            open_at.val = clock.now()
          } else {
            error(e)
          }
        }
      },
      complete,
      interrupt: downstream.interrupt,
    })
  }
  Observable::new(subscribe_fn)
}
