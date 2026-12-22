// ============================================================================
// 数学/容器类操作符：sort / top_k / bottom_k / drop_none / fill_none / clamp
// ============================================================================

///|
/// sort：收集所有值，排序后一次性发出
pub fn[T : Compare, E] Observable::sort(
  self : Observable[T, E],
) -> Observable[Array[T], E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[Array[T], E]) -> Subscription = fn(
    downstream : Observer[Array[T], E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    let buf = Ref::Ref(Array(capacity=0))
    source_fn({
      next: fn(v : T) { buf.val.push(v) },
      error,
      complete: fn() {
        let arr = buf.val
        arr.sort()
        next(arr)
        complete()
      },
      interrupt: downstream.interrupt,
    })
  }
  Observable::new(subscribe_fn)
}

///|
/// top_k：收集所有值，发出最大的 k 个（降序）
pub fn[T : Compare, E] Observable::top_k(
  self : Observable[T, E],
  k : Int32,
) -> Observable[Array[T], E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[Array[T], E]) -> Subscription = fn(
    downstream : Observer[Array[T], E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    let buf = Ref::Ref(Array(capacity=0))
    source_fn({
      next: fn(v : T) { buf.val.push(v) },
      error,
      complete: fn() {
        let arr = buf.val
        arr.sort()
        arr.rev_in_place()
        // k <= 0 无意义，防御：发出空数组（避免 truncate 负数越界）
        if k > 0 && arr.length() > k {
          arr.truncate(k)
        } else if k <= 0 {
          arr.clear()
        }
        next(arr)
        complete()
      },
      interrupt: downstream.interrupt,
    })
  }
  Observable::new(subscribe_fn)
}

///|
/// bottom_k：收集所有值，发出最小的 k 个（升序）
pub fn[T : Compare, E] Observable::bottom_k(
  self : Observable[T, E],
  k : Int32,
) -> Observable[Array[T], E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[Array[T], E]) -> Subscription = fn(
    downstream : Observer[Array[T], E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    let buf = Ref::Ref(Array(capacity=0))
    source_fn({
      next: fn(v : T) { buf.val.push(v) },
      error,
      complete: fn() {
        let arr = buf.val
        arr.sort()
        // k <= 0 无意义，防御：发出空数组（避免 truncate 负数越界）
        if k > 0 && arr.length() > k {
          arr.truncate(k)
        } else if k <= 0 {
          arr.clear()
        }
        next(arr)
        complete()
      },
      interrupt: downstream.interrupt,
    })
  }
  Observable::new(subscribe_fn)
}

///|
/// drop_none：丢弃 Option 流中的 None，只放行 Some 的值
pub fn[T, E] Observable::drop_none(
  self : Observable[T?, E],
) -> Observable[T, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[T, E]) -> Subscription = fn(
    downstream : Observer[T, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    source_fn({
      next: fn(v : T?) {
        match v {
          Some(x) => next(x)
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
/// fill_none：把 Option 流中的 None 替换为给定值
pub fn[T, E] Observable::fill_none(
  self : Observable[T?, E],
  fill : T,
) -> Observable[T, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[T, E]) -> Subscription = fn(
    downstream : Observer[T, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    source_fn({
      next: fn(v : T?) {
        match v {
          Some(x) => next(x)
          None => next(fill)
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
/// clamp：把值夹在 [min, max] 之间
pub fn[T : Compare, E] Observable::clamp(
  self : Observable[T, E],
  min : T,
  max : T,
) -> Observable[T, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[T, E]) -> Subscription = fn(
    downstream : Observer[T, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    source_fn({
      next: fn(v : T) {
        if v.compare(min) < 0 {
          next(min)
        } else if v.compare(max) > 0 {
          next(max)
        } else {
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
/// abs：对 Double 流逐元素取绝对值
pub fn[E] Observable::abs(
  self : Observable[Double, E],
) -> Observable[Double, E] {
  let source_fn = self.subscribe_fn
  let subscribe_fn : (Observer[Double, E]) -> Subscription = fn(
    downstream : Observer[Double, E],
  ) {
    let next = downstream.next
    let error = downstream.error
    let complete = downstream.complete
    source_fn({
      next: fn(v : Double) { if v < 0.0 { next(-v) } else { next(v) } },
      error,
      complete,
      interrupt: downstream.interrupt,
    })
  }
  Observable::new(subscribe_fn)
}
