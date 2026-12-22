// DevEco 巡检（T0r12）回归锁：element_at(负下标) 必须订阅即报错、不消费任何值。
//
// 旧实现把「pos == index」当唯一命中条件：负下标永不命中，于是一路消费源——
// 有限源上白白跑完整条流再发 error，同步无限源（repeat_infinite 等）上则是
// 永久空转（下游既收不到值也收不到终止信号）。

///|
test "element_at(-1) 不消费源且立即发默认错误" {
  let consumed = Ref::Ref(0)
  let errors = Ref::Ref(0)
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1, 2, 3])
    .tap(fn(_v) { consumed.val = consumed.val + 1 })
    .element_at(-1)
  let _ = obs.subscribe(
    @rx.Observer::new(
      fn(_v : Int32) {  },
      fn(_e : Unit) { errors.val = errors.val + 1 },
      fn() {  },
    ),
  )
  assert_eq(consumed.val, 0)
  assert_eq(errors.val, 1)
}

///|
test "element_at 正下标行为不变（命中即完成、只转发命中的值）" {
  let values = Ref::Ref(Array(capacity=0))
  let done = Ref::Ref(false)
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1, 2, 3]).element_at(
    1,
  )
  let _ = obs.subscribe(
    @rx.Observer::new(fn(v) { values.val.push(v) }, fn(_e : Unit) {  }, fn() {
      done.val = true
    }),
  )
  assert_eq(values.val, [2])
  assert_true(done.val)
}

///|
test "element_at 越界仍发默认错误" {
  let errors = Ref::Ref(0)
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::from_iter([1, 2]).element_at(
    9,
  )
  let _ = obs.subscribe(
    @rx.Observer::new(
      fn(_v : Int32) {  },
      fn(_e : Unit) { errors.val = errors.val + 1 },
      fn() {  },
    ),
  )
  assert_eq(errors.val, 1)
}
