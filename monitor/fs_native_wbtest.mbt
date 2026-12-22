///|
test "stub" {
  // fs_read_text is defined in fs_native.mbt (same package, gated to native)
  let result = fs_read_text("/tmp/test.txt")
  match result {
    Err(_) => ()
    Ok(_) => fail("expected error")
  }
}

///|
/// BUG-12 回归锁：多级父目录不存在时必须自动递归创建。
///
/// 契约来源：js 轨 `fs_write_atomic` 用 `fs.mkdirSync(dirname, {recursive:true})`，
/// 多级父目录可写；旧 native C stub 只 `CreateDirectoryW` / `mkdir` **单层**，
/// 父目录缺多级时直接 FS_ERR_IO —— 同一 API 两轨行为分叉（BUG-10 的反向缺口）。
test "fs_write_atomic(native): 多级父目录缺失时自动递归创建" {
  let base = "./monitor_fs_test"
  let nested = base + "/l1/l2/x.rhop"
  let written = fs_write_atomic(nested, "hello")
  let _ = fs_remove(nested)
  match written {
    Ok(_) => ()
    Err(_) =>
      fail(
        "多级父目录应自动递归创建（对齐 js 轨 mkdirSync recursive）",
      )
  }
}

///|
/// BUG-13 回归锁：原子写 rename 失败时必须清掉 `<path>.tmp`。
///
/// 旧 Windows 分支在 rename 失败时直接 `FS_ERR_IO` 返回，把 `.tmp` 留在原地；
/// POSIX 分支则 unlink 清理 —— 同一次失败两平台残留行为不一致（.tmp 越积越多，
/// 且 `*.tmp` 会以未跟踪文件形式污染工作区）。
test "fs_write_atomic(native): rename 失败不留 .tmp 残留" {
  let base = "./monitor_fs_test"
  let blocked = base + "/blocked.rhop"
  // 先让 blocked.rhop 变成一个「目录」：rename(file → 已存在目录) 必然失败。
  match fs_write_atomic(blocked + "/inner", "x") {
    Ok(_) => ()
    Err(_) => fail("前置: 应能写 blocked.rhop/inner")
  }
  let write_result = fs_write_atomic(blocked, "y")
  let leftover = fs_read_text(blocked + ".tmp")
  let _ = fs_remove(blocked + "/inner")
  let _ = fs_remove(blocked + ".tmp")
  match write_result {
    Err(_) => ()
    Ok(_) => fail("目标被目录占用时原子写应失败")
  }
  match leftover {
    Err(_) => ()
    Ok(_) => fail("rename 失败后 .tmp 残留未清理")
  }
}

///|
/// BUG-19 回归锁：`fs_stat` 对**目录**必须成功（与 POSIX 轨同口径）。
///
/// 旧 Windows 分支 `CreateFileW` 缺 `FILE_FLAG_BACKUP_SEMANTICS`：该标志缺失时
/// 打开目录恒失败（ERROR_ACCESS_DENIED）→ 返回 `FS_ERR_NOTFOUND`。结果是同一个
/// 「存在的目录」在 POSIX 下 `Ok(stat)`、在 Windows 下 `Err(NotFound)` ——
/// 两平台分叉，上层无法用 fs_stat 判目录是否存在。
test "fs_stat(native): 目录存在时返回 Ok（跨平台一致）" {
  let base = "./monitor_fs_test"
  match fs_write_atomic(base + "/statdir/inner.rhop", "x") {
    Ok(_) => ()
    Err(_) => fail("前置: 应能创建目录 statdir")
  }
  let r = fs_stat(base + "/statdir")
  let _ = fs_remove(base + "/statdir/inner.rhop")
  match r {
    Ok(_) => ()
    Err(_) =>
      fail(
        "目录存在时 fs_stat 应返回 Ok（Windows 需 FILE_FLAG_BACKUP_SEMANTICS）",
      )
  }
}

///|
/// BUG-20 回归锁：读取目录必须报错，绝不能静默返回 `Ok("")`。
///
/// 旧 native 实现把「C 侧 read 返回 0 字节」一律当成空文件：目录（Windows 打开
/// 失败 / POSIX 可 open 但读不出）、权限不足、短读全部落到 `Ok("")`。
/// 上层据此会把不可读路径当成「空配置」，随后可能整份覆盖写回 —— 静默数据丢失。
test "fs_read_text(native): 目录读取返回 Err 而非 Ok(\"\")" {
  let base = "./monitor_fs_test"
  match fs_write_atomic(base + "/readdir/inner.rhop", "x") {
    Ok(_) => ()
    Err(_) => fail("前置: 应能创建目录 readdir")
  }
  let r = fs_read_text(base + "/readdir")
  let _ = fs_remove(base + "/readdir/inner.rhop")
  match r {
    Err(_) => ()
    Ok(text) =>
      fail(
        "读取目录应返回 Err，实际 Ok(\{text.length()} 字符) —— 读失败被当成空文件",
      )
  }
}

///|
/// BUG-21 回归锁：`fs_list_rhop` 传**文件**路径必须报错（对齐 js 轨 readdirSync）。
///
/// 旧 native 实现：C 侧 `FindFirstFileW("<file>\\*.rhop")` 失败 → 返回空字节，
/// MoonBit 侧再 stat 一次该路径（文件存在）→ 判成「空目录」返回 `Ok([])`。
/// js 轨 `readdirSync(file)` 则抛 ENOTDIR → `Err`。两轨分叉且静默吞掉调用错误。
test "fs_list_rhop(native): 传文件路径返回 Err" {
  let base = "./monitor_fs_test"
  let file = base + "/notadir.rhop"
  match fs_write_atomic(file, "x") {
    Ok(_) => ()
    Err(_) => fail("前置: 应能创建文件 notadir.rhop")
  }
  let r = fs_list_rhop(file)
  let _ = fs_remove(file)
  match r {
    Err(_) => ()
    Ok(names) =>
      fail(
        "对文件路径 list 应返回 Err，实际 Ok(长度 \{names.length()})",
      )
  }
}

///|
/// BUG-21 回归锁（native 侧）：目录**不存在**时 `fs_list_rhop` 返回 `NotFound`。
///
/// C 侧对缺失目录也走「FindFirstFileW 失败 → 闭合数组 "[]"」路径，旧实现据此
/// 判成空目录返回 `Ok([])`；js 轨则报 `Err(NotFound)`。错误类别必须同口径。
test "fs_list_rhop(native): 目录不存在返回 NotFound（对齐 js）" {
  let missing = "./monitor_fs_test/no_such_dir"
  let _ = fs_remove(missing + "/inner.rhop")
  match fs_list_rhop(missing) {
    Err(FsError::NotFound) => ()
    Err(_) => fail("目录不存在应返回 NotFound")
    Ok(_) => fail("目录不存在不应返回 Ok([])")
  }
}

///|
/// BUG-21 反向守卫：真正存在的**空目录**必须仍返回 `Ok([])`（不能修过头）。
test "fs_list_rhop(native): 存在但空目录返回 Ok([])" {
  let base = "./monitor_fs_test"
  match fs_write_atomic(base + "/emptydir/inner.rhop", "x") {
    Ok(_) => ()
    Err(_) => fail("前置: 应能创建 emptydir")
  }
  let _ = fs_remove(base + "/emptydir/inner.rhop")
  match fs_list_rhop(base + "/emptydir") {
    Ok(names) => assert_eq(names.length(), 0)
    Err(_) => fail("存在但空的目录应返回 Ok([])")
  }
}

///|
/// BUG-22 回归锁：`stop` 必须真正回收后台监视线程。
///
/// 旧实现：后台线程阻塞在**同步** `ReadDirectoryChangesW`，`moonbit_watch_stop`
/// 只 `SetEvent` 无法解除阻塞 → 等满 2s 超时后仍 `CloseHandle(g_thread)`，线程
/// 永久存活、并且后续还会去读已被关闭的 `g_stop_event`（use-after-close）。
/// 这里用活跃线程计数断言「stop 之后归零」。
test "watch(native): stop 后后台监视线程零残留" {
  let dir = "./monitor_fs_test/watch_a"
  match fs_write_atomic(dir + "/seed.rhop", "x") {
    Ok(_) => ()
    Err(_) => fail("前置: 应能创建监控目录 watch_a")
  }
  start_watch_folder(dir)
  let active = moonbit_watch_active_threads()
  moonbit_watch_stop()
  let after = moonbit_watch_active_threads()
  let _ = fs_remove(dir + "/seed.rhop")
  assert_true(active >= 1)
  assert_eq(after, 0)
}

///|
/// BUG-22 回归锁：换目录重启必须先回收旧线程，不能越跑越多。
///
/// 旧实现再次 start 直接覆盖 g_thread/g_stop_event，旧线程既不退出、还会在
/// 退出时关掉**新** watcher 的目录句柄（句柄原存全局）。这里断言重启后
/// 恰好只有 1 个活跃线程。
test "watch(native): 换目录重启不泄漏旧线程" {
  let d1 = "./monitor_fs_test/watch_b1"
  let d2 = "./monitor_fs_test/watch_b2"
  match fs_write_atomic(d1 + "/seed.rhop", "x") {
    Ok(_) => ()
    Err(_) => fail("前置: 应能创建 watch_b1")
  }
  match fs_write_atomic(d2 + "/seed.rhop", "x") {
    Ok(_) => ()
    Err(_) => fail("前置: 应能创建 watch_b2")
  }
  start_watch_folder(d1)
  start_watch_folder(d2)
  let active = moonbit_watch_active_threads()
  moonbit_watch_stop()
  // stop 内部的等待是**有界**的（WaitForSingleObject 2s）：并行跑全量测试时，
  // 后台线程可能恰好在 stop 返回之后才走完收尾（InterlockedDecrement 在线程函数
  // 末尾）。旧写法 stop 一返回就立刻取值，会把「正在退出」误判成「线程泄漏」
  // （实测全量 native 跑出现过 after=1 的偶发红）。这里改成「有限等待后必须归零」：
  // 真泄漏时线程永不归零，下面的 deadline 照样打红，判据没有放松。
  let mut after = moonbit_watch_active_threads()
  let mut waited = 0
  while after != 0 && waited < 3000 {
    moonbit_sleep_ms(20)
    waited = waited + 20
    after = moonbit_watch_active_threads()
  }
  let _ = fs_remove(d1 + "/seed.rhop")
  let _ = fs_remove(d2 + "/seed.rhop")
  assert_eq(active, 1)
  assert_eq(after, 0)
}

///|
/// BUG-18 回归锁：目录名以 `.rhop` 结尾时**不应**被当作文件列出。
///
/// 契约来源：js 轨 `fs_list_rhop` 过滤 `d.isFile() && name.endsWith(".rhop")`；
/// 旧 native C stub（FindFirstFileW / readdir）只按后缀匹配，不判类型 ——
/// 一个恰好在投递目录里创建的同名目录（如解包失败留下的半成品目录）会被
/// 当成待消费信封列出来，消费者读它必然失败。
test "fs_list_rhop(native): 跳过以 .rhop 结尾的目录" {
  let base = "./monitor_fs_test"
  let dir_as_file = base + "/dircase.rhop"
  match fs_write_atomic(dir_as_file + "/inner", "x") {
    Ok(_) => ()
    Err(_) => fail("前置: 应能创建目录 dircase.rhop")
  }
  let listed = fs_list_rhop(base)
  let _ = fs_remove(dir_as_file + "/inner")
  match listed {
    Ok(names) => {
      let mut hit = false
      for name in names {
        if name == "dircase.rhop" {
          hit = true
        }
      }
      if hit {
        fail("目录 dircase.rhop 不应出现在 fs_list_rhop 结果里")
      }
    }
    Err(_) => fail("fs_list_rhop 应成功")
  }
}
