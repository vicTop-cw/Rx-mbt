// ============================================================================
// 转换类操作符：map / filter_map / flat_map / flat_map_latest / scan /
// concat_map / switch_map / group_by
// ============================================================================

///|
/// 转换：对每个值应用 mapper，发出映射结果
pub fn[T, E, U] Observable::map(
  self : Observable[T, E],
  mapper : (T) -> U,
) -> Observable[U, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[U, E]) -> Subscription = fn(
    downstream : Observer[U, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    source_fn({
      next: fn(v : T) { next(mapper(v)) },
      error,
      complete,
      interrupt: downstream.interrupt,
    })
  }
  Observable::new(subscribe_fn)
}

///|
/// 过滤 + 转换：f 返回 Some(u) 则发射 u，None 则丢弃
pub fn[T, E, U] Observable::filter_map(
  self : Observable[T, E],
  f : (T) -> U?,
) -> Observable[U, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[U, E]) -> Subscription = fn(
    downstream : Observer[U, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    source_fn({
      next: fn(v : T) {
        match f(v) {
          Some(u) => next(u)
          None => ()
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
/// 平铺：mapper 返回内部 Observable，订阅并将内部值转发到下游
pub fn[T, E, U] Observable::flat_map(
  self : Observable[T, E],
  mapper : (T) -> Observable[U, E],
) -> Observable[U, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[U, E]) -> Subscription = fn(
    downstream : Observer[U, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    // 收集所有内层订阅，dispose 时统一释放，避免资源泄漏
    let inner_subs : Ref[Array[Subscription]] = Ref::Ref(Array(capacity=0))
    let stopped = Ref::Ref(false)
    // Rx 语义：外流完成只代表「不会再有新的内层」，已有的内层要跑完才向下游完成。
    // 旧实现在外流 complete 时立刻 complete()：内层（挂在虚拟时钟上的 timer 等）
    // 随后到期的值仍被原样转给下游 ⇒ on_next 出现在 on_completed 之后，
    // 且内层句柄留在 inner_subs 里永不 dispose。
    let outer_done = Ref::Ref(false)
    let active = Ref::Ref(0)
    let finish_ref : Ref[() -> Unit] = Ref::Ref(fn() {  })
    let maybe_complete : () -> Unit = fn() {
      if !stopped.val && outer_done.val && active.val == 0 {
        stopped.val = true
        complete()
      }
    }
    finish_ref.val = maybe_complete
    let source_sub = Ref::Ref(Subscription::empty())
    // 内层报错必须终止整条链（与 switch_map 同口径）：只下发一次 error，
    // 取消外流并释放全部内层订阅；否则 error 之后仍会继续订阅/发射。
    let fail : (E) -> Unit = fn(e : E) {
      if !stopped.val {
        stopped.val = true
        source_sub.val.dispose()
        for sub in inner_subs.val {
          sub.dispose()
        }
        error(e)
      }
    }
    source_sub.val = source_fn({
      next: fn(v : T) {
        if !stopped.val {
          let inner = mapper(v)
          active.val = active.val + 1
          let sub = inner.subscribe({
            next: fn(u : U) { if !stopped.val { next(u) } },
            error: fail,
            complete: fn() {
              active.val = active.val - 1
              (finish_ref.val)()
            },
            interrupt: downstream.interrupt,
          })
          inner_subs.val.push(sub)
        }
      },
      error: fail,
      complete: fn() {
        if !stopped.val {
          outer_done.val = true
          (finish_ref.val)()
        }
      },
      interrupt: downstream.interrupt,
    })
    if stopped.val {
      // 同步源在订阅期间即报错：补一次释放，避免句柄悬挂
      source_sub.val.dispose()
    }
    Subscription::new(fn() {
      stopped.val = true
      source_sub.val.dispose()
      for sub in inner_subs.val {
        sub.dispose()
      }
    })
  }
  Observable::new(subscribe_fn)
}

///|
/// 累积：从 seed 开始，每来一个值用 scanner 累积并发出中间结果
pub fn[T, E, Acc] Observable::scan(
  self : Observable[T, E],
  seed : Acc,
  scanner : (Acc, T) -> Acc,
) -> Observable[Acc, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[Acc, E]) -> Subscription = fn(
    downstream : Observer[Acc, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    // 累加器必须在每次订阅时重新创建：scan 是冷流，多次订阅互不影响
    let acc = Ref::Ref(seed)
    source_fn({
      next: fn(v : T) {
        let cur = acc.val
        let nxt = scanner(cur, v)
        acc.val = nxt
        next(nxt)
      },
      error,
      complete,
      interrupt: downstream.interrupt,
    })
  }
  Observable::new(subscribe_fn)
}

///|
/// 串行平铺：映射并依次订阅内部 Observable（同步流下与 flat_map 等价）
pub fn[T, E, U] Observable::concat_map(
  self : Observable[T, E],
  mapper : (T) -> Observable[U, E],
) -> Observable[U, E] {
  self.flat_map(mapper)
}

///|
/// 切换平铺：新的内部 Observable 到来时取消前一个订阅（同步流下与 flat_map 等价）
pub fn[T, E, U] Observable::switch_map(
  self : Observable[T, E],
  mapper : (T) -> Observable[U, E],
) -> Observable[U, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[U, E]) -> Subscription = fn(
    downstream : Observer[U, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    let init_sub : Subscription? = None
    let current = Ref::Ref(init_sub)
    let stopped = Ref::Ref(false)
    let source_sub = Ref::Ref(Subscription::empty())
    // Rx 语义：外流 complete 只代表「不会再有新的内层」，当前内层仍在跑时必须
    // 等它完成再向下游 complete。旧实现在外流 complete 时立即 dispose 当前内层
    // 并 complete() ⇒ 内层随后的值被丢弃、下游提前收到完成（与 flat_map 收口分叉）。
    let outer_done = Ref::Ref(false)
    let gen = Ref::Ref(0)
    let completed_gen = Ref::Ref(-1)
    let finish_ref : Ref[() -> Unit] = Ref::Ref(fn() {  })
    let maybe_complete : () -> Unit = fn() {
      if !stopped.val && outer_done.val {
        match current.val {
          None => {
            stopped.val = true
            complete()
          }
          Some(_) => ()
        }
      }
    }
    finish_ref.val = maybe_complete
    let dispose_current : () -> Unit = fn() {
      match current.val {
        Some(sub) => sub.dispose()
        None => ()
      }
      current.val = None
      // 切换后旧内层的完成回调不得再影响新内层
      gen.val = gen.val + 1
    }
    // 内层报错必须终止整条链（与 flat_map 同口径）：只下发一次 error，取消外流
    // 并释放当前内层；否则 error 之后外流仍会继续订阅新内层并 next。
    let fail : (E) -> Unit = fn(e : E) {
      if !stopped.val {
        stopped.val = true
        dispose_current()
        source_sub.val.dispose()
        error(e)
      }
    }
    source_sub.val = source_fn({
      next: fn(v : T) {
        if !stopped.val {
          dispose_current()
          let inner = mapper(v)
          let my_gen = gen.val
          let inner_sub = inner.subscribe({
            next,
            error: fail,
            complete: fn() {
              if !stopped.val && gen.val == my_gen {
                completed_gen.val = my_gen
                current.val = None
                (finish_ref.val)()
              }
            },
            interrupt: downstream.interrupt,
          })
          if !stopped.val && gen.val == my_gen && completed_gen.val != my_gen {
            current.val = Some(inner_sub)
          } else {
            inner_sub.dispose()
          }
        }
      },
      error: fail,
      complete: fn() {
        if !stopped.val {
          outer_done.val = true
          (finish_ref.val)()
        }
      },
      interrupt: downstream.interrupt,
    })
    if stopped.val {
      // 同步源在订阅期间即报错：补一次释放，避免句柄悬挂
      source_sub.val.dispose()
    }
    Subscription::new(fn() {
      stopped.val = true
      dispose_current()
      source_sub.val.dispose()
    })
  }
  Observable::new(subscribe_fn)
}

///|
/// flat_map_latest 别名（与 switch_map 语义一致）
pub fn[T, E, U] Observable::flat_map_latest(
  self : Observable[T, E],
  mapper : (T) -> Observable[U, E],
) -> Observable[U, E] {
  self.switch_map(mapper)
}

///|
/// 按键分组：收集所有值，流结束时每组发出 (key, Observable[T,E])
pub fn[T, E, K : Hash + Eq] Observable::group_by(
  self : Observable[T, E],
  key_fn : (T) -> K,
  _make_observable : () -> Observable[T, E],
) -> Observable[(K, Observable[T, E]), E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[(K, Observable[T, E]), E]) -> Subscription = fn(
    downstream : Observer[(K, Observable[T, E]), E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    let groups : @hashmap.HashMap[K, Array[T]] = @hashmap.from_array([])
    source_fn({
      next: fn(v : T) {
        let k = key_fn(v)
        match groups.get(k) {
          Some(arr) => arr.push(v)
          None => groups.set(k, [v])
        }
      },
      error,
      complete: fn() {
        groups.each(fn(k : K, arr : Array[T]) {
          next((k, Observable::from_iter(arr)))
        })
        complete()
      },
      interrupt: downstream.interrupt,
    })
  }
  Observable::new(subscribe_fn)
}

///|
/// curry_map：把 `func(value, arg)` 部分应用到源流上，返回一个函数，
/// 该函数接收 Observable 并返回应用后的 Observable（函数式组合用）
pub fn[T, E, R, A] curry_map(
  func : (T, A) -> R,
  arg : A,
) -> (Observable[T, E]) -> Observable[R, E] {
  fn(source : Observable[T, E]) -> Observable[R, E] {
    source.map(fn(v : T) { func(v, arg) })
  }
}
