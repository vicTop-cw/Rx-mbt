// ============================================================================
// monitor · js 后端 —— 事件驱动实现（node fs.watch）
// 底层：Windows ReadDirectoryChangesW / Linux inotify / macOS FSEvents。
// 每个订阅独立启动一个 watcher；dispose 时关闭句柄。
// ============================================================================

///|
/// 监控单个文件（事件驱动）。
/// 注意：node fs.watch 对单文件监控需要绑定其父目录句柄 + filename 过滤，
/// 这里直接 watch 目标路径本身（fs.watch 支持直接 watch 文件路径）。
pub fn watch_file(path : String) -> @rx.Observable[WatchEvent, WatchError] {
  watch_path(path, true)
}

///|
/// 监控整个文件夹（事件驱动），该目录下的任何文件/子目录变更都会触发。
pub fn watch_folder(path : String) -> @rx.Observable[WatchEvent, WatchError] {
  watch_path(path, false)
}

///|
fn watch_path(
  path : String,
  is_file : Bool,
) -> @rx.Observable[WatchEvent, WatchError] {
  @rx.Observable::new(fn(
    observer : @rx.Observer[WatchEvent, WatchError],
  ) -> @rx.Subscription {
    let id = ffi_watch_start(path, fn(id, kind_tag, ts, raw, fname) {
      // 事件路径由 event_path_for 统一裁决（单文件 / 目录两种 watch 形态）。
      let full = event_path_for(is_file, path, fname)
      let kind = match kind_tag {
        0 => WatchKind::Created
        1 => WatchKind::Modified
        2 => WatchKind::Removed
        _ => WatchKind::Other
      }
      observer.on_next({ path: full, kind, timestamp: ts, raw, })
    })
    if id < 0L {
      let err = ffi_watch_last_error()
      observer.on_error(WatchError::NotFound(err))
      return @rx.Subscription::empty()
    }
    @rx.Subscription::new(fn() { ffi_watch_stop(id) })
  })
}

///|
/// 路径归一化为 "/" 分隔：反斜杠转正斜杠、折叠重复分隔符、去尾分隔符。
/// monitor 不依赖 rhop 包，与 rhop transport_local 的 normalize_path 同口径本地实现。
///
/// UNC 前缀 `//`（源自 `\\\\server\\share`）必须保留：折叠成单斜杠会把
/// 网络共享路径变成当前盘根下的相对路径，事件路径随之与真实文件错位。
fn normalize_root(p : String) -> String {
  let s = p.replace_all(old="\\", new="/")
  let sb = StringBuilder()
  let unc = s.length() >= 2 &&
    s.get_char(0).unwrap_or(' ') == '/' &&
    s.get_char(1).unwrap_or(' ') == '/'
  let mut start = 0
  if unc {
    sb.write_string("//")
    start = 2
  }
  let mut prev_slash = unc
  for i in start..<s.length() {
    let ch = s.get_char(i).unwrap_or('/')
    if ch == '/' {
      if !prev_slash {
        sb.write_char(ch)
      }
      prev_slash = true
    } else {
      sb.write_char(ch)
      prev_slash = false
    }
  }
  let collapsed = sb.to_string()
  // 与 rhop transport_local 的 normalize_path 同口径：盘符根（"C:/"）与 UNC 前缀
  // （"//"）都不能削——`C:` 在 Windows 上是「C 盘当前目录」，会静默改指向。
  let is_drive_root = collapsed.length() == 3 &&
    collapsed.get_char(1).unwrap_or(' ') == ':'
  if collapsed.length() > 1 &&
    collapsed.has_suffix("/") &&
    !is_drive_root &&
    collapsed != "//" {
    collapsed[:collapsed.length() - 1].to_owned()
  } else {
    collapsed
  }
}

///|
/// 计算事件路径：单文件 watch 的事件必然指向被监控的那个文件本身
/// （node fs.watch 对文件回调的 `filename` 就是该文件 basename，再 join 一次会
/// 得到 `<file>/<file>` 这种不存在的路径）；目录 watch 才需要把相对名拼到根上。
/// `fname` 为空（后端给不出文件名）时，两种形态都回落到监控根。
fn event_path_for(is_file : Bool, root : String, fname : String) -> String {
  if is_file || fname == "" {
    normalize_root(root)
  } else {
    join_path(root, fname)
  }
}

///|
/// 拼接监控根路径与 fs.watch 回调给出的相对文件名。
/// 统一使用 "/" 分隔：node fs 在 Windows 下同样接受 "/"，可跨平台。
/// 根先归一化：根尾为 "\" 时原实现会原样拼出反斜杠路径，喂给下游 seen
/// 键比对即失配（skip_existing 重放，BUG-1 同族）。
fn join_path(root : String, fname : String) -> String {
  let r = normalize_root(root)
  if r.has_suffix("/") {
    r + fname
  } else {
    r + "/" + fname
  }
}

// ---------------------------------------------------------------------------
// FFI：node fs.watch 封装
// 约定：
//   - globalThis.__rxmbt_watch_reg : Map[Int64, FSWatcher]  句柄注册表
//   - globalThis.__rxmbt_watch_seq : 单调递增 id
//   - globalThis.__rxmbt_watch_err : 最近一次启动失败的错误信息
// 回调签名：(watcherId, kindTag, timestampMs, rawEventType, filename)
//   kindTag: 0=Created 1=Modified 2=Removed 3=Other（与 WatchKind 顺序一致）
// ---------------------------------------------------------------------------

///|
extern "js" fn ffi_watch_start(
  path : String,
  cb : (Int64, Int64, Int64, String, String) -> Unit,
) -> Int64 =
  #| (path, cb) => { const G = globalThis; if (G.__rxmbt_watch_err === undefined) { G.__rxmbt_watch_err = ""; } if (G.__rxmbt_watch_reg === undefined) { G.__rxmbt_watch_reg = new Map(); G.__rxmbt_watch_seq = 0; } try { const id = G.__rxmbt_watch_seq++; const fs = process.getBuiltinModule("node:fs"); const pathMod = process.getBuiltinModule("node:path"); const sep = pathMod.sep; const watcher = fs.watch(path, { persistent: true }, (et, fn) => { let target = path; if (fn !== null) { target = (path.endsWith("/") || path.endsWith("\\")) ? (path + fn) : (path + sep + fn); } let kind = 3; if (et === "change") { kind = 1; } else if (fs.existsSync(target)) { kind = 0; } else { kind = 2; } cb(BigInt(id), BigInt(kind), BigInt(Date.now()), et, fn === null ? "" : fn); }); G.__rxmbt_watch_reg.set(id, watcher); return BigInt(id); } catch (e) { G.__rxmbt_watch_err = String(e && e.message || e); return BigInt(-1); } }

///|
/// 停止并释放某个 watcher 句柄。
///
/// **键类型必须与 start 侧一致**：`__rxmbt_watch_reg` 的 key 是 `ffi_watch_start` 里
/// `G.__rxmbt_watch_seq++` 产生的 **JS number**，而这里的形参 `id : Int64` 进到 JS 是
/// **BigInt**。若直接 `reg.get(id)` 会因 `BigInt(0) !== 0` 恒得 undefined，
/// `close()` 永远不执行 —— 表现是 fs.watch 句柄泄漏 + node 进程无法自然退出
/// （rhop watch/relay js 测试曾因此挂住且不打印汇总行）。故统一 `Number(id)` 归一。
extern "js" fn ffi_watch_stop(id : Int64) -> Unit =
  #| (id) => { const G = globalThis; if (G.__rxmbt_watch_reg === undefined) { return; } const key = Number(id); const w = G.__rxmbt_watch_reg.get(key); if (w !== undefined) { try { w.close(); } catch (_e) {} G.__rxmbt_watch_reg.delete(key); } }

///|
extern "js" fn ffi_watch_last_error() -> String =
  #| () => { const G = globalThis; return (G.__rxmbt_watch_err === undefined) ? "" : G.__rxmbt_watch_err; }
