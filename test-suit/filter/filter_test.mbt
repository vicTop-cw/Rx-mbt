// 分类测试：过滤类（Filter）
// filter / take / skip / first / last / take_while / skip_while / skip_last /
// take_last / element_at / distinct / distinct_by / distinct_until_changed /
// distinct_until_changed_by / skip_until / take_until / contains / includes

///|
test "filter: 只放行满足谓词的值" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1, 2, 3, 4]).filter(fn(
      v : Int32,
    ) {
      v % 2 == 0
    },
  )
  let _ = obs.subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  assert_eq(values.val, [2, 4])
}

///|
test "filter: take 取前 n 个后完成" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let done : Ref[Bool] = Ref::Ref(false)
  let _ = @rx.Observable::from_iter([1, 2, 3, 4, 5])
    .take(3)
    .subscribe(
      @rx.Observer::new(
        fn(v : Int32) { values.val.push(v) },
        fn(_ : Unit) {  },
        fn() { done.val = true },
      ),
    )
  assert_eq(values.val, [1, 2, 3])
  assert_true(done.val)
}

///|
test "filter: skip 跳过前 n 个" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1, 2, 3, 4]).skip(
    2,
  )
  let _ = obs.subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  assert_eq(values.val, [3, 4])
}

///|
test "filter: first 取第一个值" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([5, 6, 7]).first()
  let _ = obs.subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  assert_eq(values.val, [5])
}

///|
test "filter: last 取最后一个值" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([5, 6, 7]).last()
  let _ = obs.subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  assert_eq(values.val, [7])
}

///|
test "filter: take_while 谓词为假即停" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1, 2, 3, 1]).take_while(fn(
      v : Int32,
    ) {
      v < 3
    },
  )
  let _ = obs.subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  assert_eq(values.val, [1, 2])
}

///|
test "filter: skip_while 跳过满足谓词的前缀" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1, 2, 3, 1]).skip_while(fn(
      v : Int32,
    ) {
      v < 3
    },
  )
  let _ = obs.subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  assert_eq(values.val, [3, 1])
}

///|
test "filter: skip_last 跳过最后 n 个" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([
    1, 2, 3, 4, 5,
  ]).skip_last(2)
  let _ = obs.subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  assert_eq(values.val, [1, 2, 3])
}

///|
test "filter: take_last 只取最后 n 个" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([
    1, 2, 3, 4, 5,
  ]).take_last(2)
  let _ = obs.subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  assert_eq(values.val, [4, 5])
}

///|
test "filter: element_at 取第 index 个" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([10, 20, 30]).element_at(
    1,
  )
  let _ = obs.subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  assert_eq(values.val, [20])
}

///|
test "filter: distinct 全局去重" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([
    1, 2, 1, 3, 2,
  ]).distinct()
  let _ = obs.subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  assert_eq(values.val, [1, 2, 3])
}

///|
test "filter: distinct_by 按键去重" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([2, 4, 3, 5]).distinct_by(fn(
      v : Int32,
    ) {
      v % 2
    },
  )
  let _ = obs.subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  assert_eq(values.val, [2, 3])
}

///|
test "filter: distinct_until_changed 去连续重复" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([
    1, 1, 2, 2, 1,
  ]).distinct_until_changed()
  let _ = obs.subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  assert_eq(values.val, [1, 2, 1])
}

///|
test "filter: distinct_until_changed_by 按键去连续重复" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1, 3, 2, 4]).distinct_until_changed_by(fn(
      v : Int32,
    ) {
      v % 2
    },
  )
  let _ = obs.subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  assert_eq(values.val, [1, 2])
}

///|
test "filter: skip_until 触发前不放行" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let trigger : @rx.Observable[Unit, Unit] = @rx.Observable::of(())
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1, 2, 3]).skip_until(
    trigger,
  )
  let _ = obs.subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  assert_eq(values.val, [1, 2, 3])
}

///|
test "filter: take_until 触发后即停" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let trigger : @rx.Observable[Unit, Unit] = @rx.Observable::of(())
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1, 2, 3]).take_until(
    trigger,
  )
  let _ = obs.subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  assert_eq(values.val, [])
}

///|
test "filter: contains 命中返回 true" {
  let values : Ref[Array[Bool]] = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Bool, Unit] = @rx.Observable::from_iter([1, 2, 3]).contains(
    2,
  )
  let _ = obs.subscribe_on_next(fn(v : Bool) { values.val.push(v) })
  assert_eq(values.val, [true])
}

///|
test "filter: contains 未命中返回 false" {
  let values : Ref[Array[Bool]] = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Bool, Unit] = @rx.Observable::from_iter([1, 2, 3]).contains(
    9,
  )
  let _ = obs.subscribe_on_next(fn(v : Bool) { values.val.push(v) })
  assert_eq(values.val, [false])
}

///|
test "filter: includes 命中返回 true" {
  let values : Ref[Array[Bool]] = Ref::Ref(Array(capacity=0))
  let obs : @rx.Observable[Bool, Unit] = @rx.Observable::from_iter([1, 2, 3]).includes(
    3,
  )
  let _ = obs.subscribe_on_next(fn(v : Bool) { values.val.push(v) })
  assert_eq(values.val, [true])
}

///|
test "filter: element_at 命中后不发错误（回归）" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let got_err : Ref[Bool] = Ref::Ref(false)
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([10, 20, 30]).element_at(
    1,
  )
  let _ = obs.subscribe(
    @rx.Observer::new(
      fn(v : Int32) { values.val.push(v) },
      fn(_ : Unit) { got_err.val = true },
      fn() {  },
    ),
  )
  assert_eq(values.val, [20])
  assert_true(!got_err.val)
}

///|
test "filter: element_at 越界发错误" {
  let got_err : Ref[Bool] = Ref::Ref(false)
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([10, 20, 30]).element_at(
    9,
  )
  let _ = obs.subscribe(
    @rx.Observer::new(fn(_ : Int32) {  }, fn(_ : Unit) { got_err.val = true }, fn() {

    }),
  )
  assert_true(got_err.val)
}

///|
test "filter: take 取够后上游被取消，热流后续值不转发（回归）" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let s : @rx.PublishSubject[Int32, Unit] = @rx.PublishSubject::new()
  let _ = s
    .as_observable()
    .take(2)
    .subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  s.on_next(1)
  s.on_next(2)
  s.on_next(3) // 已取够：应被忽略
  assert_eq(values.val, [1, 2])
}

///|
test "filter: contains 命中后上游被取消，后续值不转发（回归）" {
  let values : Ref[Array[Bool]] = Ref::Ref(Array(capacity=0))
  let s : @rx.PublishSubject[Int32, Unit] = @rx.PublishSubject::new()
  let _ = s
    .as_observable()
    .contains(2)
    .subscribe_on_next(fn(v : Bool) { values.val.push(v) })
  s.on_next(1) // 未命中：不发射
  s.on_next(2) // 命中：发 true 并取消上游
  s.on_next(3) // 已终止：应被忽略
  assert_eq(values.val, [true])
}

///|
test "filter: element_at 命中后上游被取消，后续值不转发（回归）" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let s : @rx.PublishSubject[Int32, Unit] = @rx.PublishSubject::new()
  let _ = s
    .as_observable()
    .element_at(1)
    .subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  s.on_next(10)
  s.on_next(20)
  s.on_next(30) // 已命中：应被忽略
  assert_eq(values.val, [20])
}

///|
test "filter: skip_until 触发后 trigger 订阅被取消（回归）" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let src : @rx.PublishSubject[Int32, Unit] = @rx.PublishSubject::new()
  let trigger : @rx.PublishSubject[Unit, Unit] = @rx.PublishSubject::new()
  let _ = src
    .as_observable()
    .skip_until(trigger.as_observable())
    .subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  src.on_next(1) // 未触发：跳过
  trigger.on_next(()) // 触发：此后放行
  src.on_next(2)
  trigger.on_next(()) // trigger 已取消：不再产生副作用（不崩溃即可）
  src.on_next(3)
  assert_eq(values.val, [2, 3])
}

///|
test "filter: take_until 触发后源流被取消（回归）" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let src : @rx.PublishSubject[Int32, Unit] = @rx.PublishSubject::new()
  let trigger : @rx.PublishSubject[Unit, Unit] = @rx.PublishSubject::new()
  let _ = src
    .as_observable()
    .take_until(trigger.as_observable())
    .subscribe_on_next(fn(v : Int32) { values.val.push(v) })
  src.on_next(1)
  trigger.on_next(()) // 瑙﹀彂锛氱粓姝㈠苟鍙栨秷婧愭祦
  src.on_next(2) // 宸插彇娑堬細搴旇蹇界暐
  assert_eq(values.val, [1])
}

///|
test "filter: skip_until propagates trigger error (regression)" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let errors : Ref[Array[String]] = Ref::Ref(Array(capacity=0))
  let trigger : @rx.Observable[Unit, String] = @rx.Observable::error(
    "trigger-boom",
  )
  let src : @rx.Observable[Int32, String] = @rx.Observable::from_iter([1, 2, 3])
  let _ = src
    .skip_until(trigger)
    .subscribe(
      @rx.Observer::new(
        fn(v : Int32) { values.val.push(v) },
        fn(e : String) { errors.val.push(e) },
        fn() {  },
      ),
    )
  // trigger 报错必须下发给下游并终止：不得静默吞掉后继续丢值
  assert_eq(errors.val.length(), 1)
  assert_eq(values.val.length(), 0)
}

///|
test "filter: take_until propagates trigger error (regression)" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let errors : Ref[Array[String]] = Ref::Ref(Array(capacity=0))
  let trigger : @rx.Observable[Unit, String] = @rx.Observable::error(
    "trigger-boom",
  )
  let src : @rx.Observable[Int32, String] = @rx.Observable::from_iter([1, 2, 3])
  let _ = src
    .take_until(trigger)
    .subscribe(
      @rx.Observer::new(
        fn(v : Int32) { values.val.push(v) },
        fn(e : String) { errors.val.push(e) },
        fn() {  },
      ),
    )
  assert_eq(errors.val.length(), 1)
  assert_eq(values.val.length(), 0)
}
