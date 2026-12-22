// 早停类操作符必须能中断**同步无限源**（iterate / repeat_infinite / cycle / unfoldr）。
//
// 背景：rx 的同步源通过 Observer.interrupt 通道向下游暴露「停止函数」，
// 下游取够值后调用它中断同步 for/while 循环（见 rx/ops_haskell.mbt 的
// iterate / repeat_infinite / cycle / unfoldr）。此前只有 take / take_while
// 接入了该通道，first(pred) / contains / element_at / sample_first /
// take_until_data / every / some / find / find_index 一律传
// `interrupt: Ref::Ref(None)` ⇒ 对同步无限源永不停止，订阅 100% CPU 空转挂死。
//
// 以下用例在修复前全部**永不返回**（moon test 挂住），修复后秒级返回。

///|
test "interrupt: first(predicate) stops a synchronous infinite source" {
  let got : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let src : @rx.Observable[Int32, Unit] = @rx.Observable::iterate(
    fn(x : Int32) { x + 1 },
    0,
  )
  let _ = @rx.first(src, fn(x : Int32) { x >= 3 }).subscribe_on_next(fn(
    v : Int32,
  ) {
    got.val.push(v)
  })
  assert_eq(got.val, [3])
}

///|
test "interrupt: contains stops a synchronous infinite source" {
  let got : Ref[Array[Bool]] = Ref::Ref(Array(capacity=0))
  let src : @rx.Observable[Int32, Unit] = @rx.Observable::iterate(
    fn(x : Int32) { x + 1 },
    0,
  )
  let _ = src.contains(5).subscribe_on_next(fn(v : Bool) { got.val.push(v) })
  assert_eq(got.val, [true])
}

///|
test "interrupt: element_at stops a synchronous infinite source" {
  let got : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let src : @rx.Observable[Int32, Unit] = @rx.Observable::iterate(
    fn(x : Int32) { x + 1 },
    0,
  )
  let _ = src.element_at(2).subscribe_on_next(fn(v : Int32) { got.val.push(v) })
  assert_eq(got.val, [2])
}

///|
test "interrupt: sample_first stops a synchronous infinite source" {
  let got : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let src : @rx.Observable[Int32, Unit] = @rx.Observable::iterate(
    fn(x : Int32) { x + 1 },
    0,
  )
  let _ = @rx.sample_first(src).subscribe_on_next(fn(v : Int32) {
    got.val.push(v)
  })
  assert_eq(got.val, [0])
}

///|
test "interrupt: take_until_data stops a synchronous infinite source" {
  let got : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let src : @rx.Observable[Int32, Unit] = @rx.Observable::iterate(
    fn(x : Int32) { x + 1 },
    0,
  )
  let _ = src
    .take_until_data(fn(x : Int32) { x >= 2 })
    .subscribe_on_next(fn(v : Int32) { got.val.push(v) })
  assert_eq(got.val, [0, 1, 2])
}

///|
test "interrupt: some stops a synchronous infinite source" {
  let got : Ref[Array[Bool]] = Ref::Ref(Array(capacity=0))
  let src : @rx.Observable[Int32, Unit] = @rx.Observable::iterate(
    fn(x : Int32) { x + 1 },
    0,
  )
  let _ = src
    .some(fn(x : Int32) { x == 3 })
    .subscribe_on_next(fn(v : Bool) { got.val.push(v) })
  assert_eq(got.val, [true])
}

///|
test "interrupt: every stops a synchronous infinite source" {
  let got : Ref[Array[Bool]] = Ref::Ref(Array(capacity=0))
  let src : @rx.Observable[Int32, Unit] = @rx.Observable::repeat_infinite(1)
  let _ = src
    .every(fn(x : Int32) { x > 10 })
    .subscribe_on_next(fn(v : Bool) { got.val.push(v) })
  assert_eq(got.val, [false])
}

///|
test "interrupt: is_empty stops a synchronous infinite source" {
  let got : Ref[Array[Bool]] = Ref::Ref(Array(capacity=0))
  let src : @rx.Observable[Int32, Unit] = @rx.Observable::iterate(
    fn(x : Int32) { x + 1 },
    0,
  )
  let _ = src.is_empty().subscribe_on_next(fn(v : Bool) { got.val.push(v) })
  assert_eq(got.val, [false])
}

///|
test "interrupt: find stops a synchronous infinite source" {
  let got : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let src : @rx.Observable[Int32, Unit] = @rx.Observable::iterate(
    fn(x : Int32) { x + 1 },
    0,
  )
  let _ = src
    .find(fn(x : Int32) { x > 2 })
    .subscribe_on_next(fn(v : Int32) { got.val.push(v) })
  assert_eq(got.val, [3])
}

///|
test "interrupt: find_index stops a synchronous infinite source" {
  let got : Ref[Array[Int64]] = Ref::Ref(Array(capacity=0))
  let src : @rx.Observable[Int32, Unit] = @rx.Observable::iterate(
    fn(x : Int32) { x + 1 },
    0,
  )
  let _ = src
    .find_index(fn(x : Int32) { x > 2 })
    .subscribe_on_next(fn(v : Int64) { got.val.push(v) })
  assert_eq(got.val, [3L])
}

///|
test "interrupt: chain through map keeps the interrupt channel" {
  let got : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let src : @rx.Observable[Int32, Unit] = @rx.Observable::iterate(
    fn(x : Int32) { x + 1 },
    0,
  )
  let _ = @rx.first(src.map(fn(x : Int32) { x * 10 }), fn(x : Int32) { x > 20 }).subscribe_on_next(fn(
      v : Int32,
    ) {
      got.val.push(v)
    },
  )
  assert_eq(got.val, [30])
}
