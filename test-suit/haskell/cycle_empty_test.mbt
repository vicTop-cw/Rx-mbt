// 回归锁：Observable::cycle 空数组
//
// 语义对照：Itor::cycle([]) 立即结束（见 ops_itor_haskell.mbt / itor_haskell_test）。
// Observable 轨旧实现把"无限循环 + 逐元素发射"写成
// `while !stopped && !finished { for v in values { ... } }`：values 为空时
// 循环体一次都不执行，既不发射也不置 finished，take 的 interrupt 永远拿不到值
// 因而不会被调用 ⇒ 订阅直接 100% CPU 死循环（进程挂死，无任何输出）。

///|
test "haskell: cycle 空数组必须立即完成（不得空转）" {
  let values : Ref[Array[Int32]] = Ref::Ref(Array(capacity=0))
  let completes : Ref[Int32] = Ref::Ref(0)
  let obs : @rx.Observable[Int32, Unit] = @rx.Observable::cycle([]).take(3)
  let _ = obs.subscribe(
    @rx.Observer::new(
      fn(v : Int32) { values.val.push(v) },
      fn(_e : Unit) {  },
      fn() { completes.val = completes.val + 1 },
    ),
  )
  assert_eq(values.val, [])
  assert_eq(completes.val, 1)
}
