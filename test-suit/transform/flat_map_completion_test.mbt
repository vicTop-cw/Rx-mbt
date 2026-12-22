// 回归锁：flat_map 外流先完成、内层仍在途
//
// Rx 语义：flat_map 只有"外流完成且所有内层都完成"才向下游发 on_completed。
// 旧实现外流 complete 时立刻 stoped=true + complete()，于是
//   ① 内层（如挂在虚拟时钟上的 timer）随后到期仍被原样 forward ⇒ on_next 出现在
//      on_completed 之后（下游状态机被破坏）；
//   ② 内层订阅句柄留在 inner_subs 里永不 dispose ⇒ 资源泄漏。

///|
test "transform: flat_map 外流完成先于内层，不得先 complete 再吐值" {
  let values : Ref[Array[Int64]] = Ref::Ref(Array(capacity=0))
  let completes : Ref[Int32] = Ref::Ref(0)
  let obs : @rx.Observable[Int64, Unit] = @rx.Observable::from_iter([1L]).flat_map(fn(
      _v : Int64,
    ) -> @rx.Observable[Int64, Unit] {
      @rx.timer(10L)
    },
  )
  let _ = obs.subscribe(
    @rx.Observer::new(
      fn(v : Int64) { values.val.push(v) },
      fn(_e : Unit) {  },
      fn() { completes.val = completes.val + 1 },
    ),
  )
  // 内层尚未发射：此刻不得完成，也不得有值
  assert_eq(values.val, [])
  assert_eq(completes.val, 0)
  @rx.advance_time(50L)
  // 内层发完才完成：值恰好一个，完成信号恰好一次
  assert_eq(values.val, [0L])
  assert_eq(completes.val, 1)
  // 完成之后再推进时钟，不得再吐任何值
  @rx.advance_time(100L)
  assert_eq(values.val, [0L])
  assert_eq(completes.val, 1)
}
