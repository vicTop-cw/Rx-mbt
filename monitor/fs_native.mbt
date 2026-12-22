// ============================================================================
// fs_native.mbt —— monitor 包 native 文件系统 FFI 包装
// 目标：native 后端（由 moon.pkg targets 门控）
// 提供：读文本、原子写、列目录、stat 四原语
// ============================================================================

///|
/// 文件系统错误码。
pub(all) enum FsError {
  NotFound
  Io
  OutOfMemory
}

///|
/// 文件状态快照。
pub(all) struct FileStat {
  mtime_ns : Int64
  size : Int64
}

// ---------------------------------------------------------------------------
// 公共 API
// ---------------------------------------------------------------------------

///|
pub fn fs_read_text(path : String) -> Result[String, FsError] {
  fs_read_text_impl(path)
}

///|
pub fn fs_write_atomic(
  path : String,
  content : String,
) -> Result[Unit, FsError] {
  fs_write_atomic_impl(path, content)
}

///|
pub fn fs_list_rhop(dir : String) -> Result[Array[String], FsError] {
  fs_list_rhop_impl(dir)
}

///|
pub fn fs_stat(path : String) -> Result[FileStat, FsError] {
  fs_stat_impl(path)
}

///|
pub fn fs_remove(path : String) -> Result[Unit, FsError] {
  fs_remove_impl(path)
}

// ---------------------------------------------------------------------------
// Native 实现（使用 C FFI）
// ---------------------------------------------------------------------------

///|
#cfg(target="native")
fn fs_read_text_impl(path : String) -> Result[String, FsError] {
  let path_bytes = @utf8.encode(path)
  // BUG-20：目录不是可读文本。C 侧 fopen 对目录的结果依平台而异（Windows 打开
  // 失败、POSIX 能 open 但读不出内容），旧实现两种都落到「0 字节」→ 被当成
  // 空文件返回 Ok("")。显式判类型，目录一律 Err(Io)。
  if fs_is_dir_raw(path_bytes) == 1 {
    return Err(FsError::Io)
  }
  let mtime_ns_ref = Ref::Ref(0L)
  let size_ref = Ref::Ref(0L)
  let code = fs_stat_raw(path_bytes, mtime_ns_ref, size_ref)
  if code != 0 {
    return Err(error_from_code(code))
  }
  let result_bytes = fs_read_text_raw(path_bytes)
  let len = result_bytes.length()
  if len == 0 {
    // 空读但 stat 报非空 ⇒ 读失败（权限不足 / 被独占 / 短读），绝不能当作
    // 空文件：上层会把 Ok("") 当成「空配置」，随后整份覆盖写回 → 静默丢数据。
    if size_ref.val > 0L {
      return Err(FsError::Io)
    }
    return Ok("")
  }
  Ok(@utf8.decode_lossy(result_bytes))
}

///|
#cfg(target="native")
fn fs_write_atomic_impl(
  path : String,
  content : String,
) -> Result[Unit, FsError] {
  let path_bytes = @utf8.encode(path)
  let content_bytes = @utf8.encode(content)
  let code = fs_write_atomic_raw(path_bytes, content_bytes)
  if code != 0 {
    return Err(error_from_code(code))
  }
  Ok(())
}

///|
#cfg(target="native")
fn fs_list_rhop_impl(dir : String) -> Result[Array[String], FsError] {
  let dir_bytes = @utf8.encode(dir)
  // BUG-21：C 侧对「不是目录」与「目录不存在」都会正常闭合数组返回 "[]"
  // （FindFirstFileW/opendir 失败时不会提前返回空字节），旧实现因此把两种
  // 失败都当成空目录 ⇒ 传文件路径或缺失目录一律静默 Ok([])，而 js 轨
  // （readdirSync 抛 ENOTDIR/ENOENT）报 Err —— 两轨分叉并吞掉调用错误。
  // 这里先按类型/存在性分档，再交给 C 枚举真正存在的目录。
  if fs_is_dir_raw(dir_bytes) != 1 {
    if fs_exists_raw(dir_bytes) != 0 {
      return Err(FsError::Io)
    }
    return Err(FsError::NotFound)
  }
  let result_bytes = fs_list_rhop_raw(dir_bytes)
  let len = result_bytes.length()
  if len == 0 {
    // 目录确实存在、但 C 因路径过长等前置校验提前返回空字节：按空目录处理。
    return Ok([])
  }
  let result_arr = @json.parse(@utf8.decode_lossy(result_bytes)) catch {
    _ => return Ok([])
  }
  let out : Array[String] = []
  match result_arr {
    @json.Array(items) =>
      for item in items {
        match item {
          @json.String(name) => out.push(name)
          _ => ()
        }
      }
    _ => ()
  }
  Ok(out)
}

///|
#cfg(target="native")
fn fs_stat_impl(path : String) -> Result[FileStat, FsError] {
  let path_bytes = @utf8.encode(path)
  let mtime_ns_ref = Ref::Ref(0L)
  let size_ref = Ref::Ref(0L)
  let code = fs_stat_raw(path_bytes, mtime_ns_ref, size_ref)
  if code != 0 {
    return Err(error_from_code(code))
  }
  Ok(FileStat::{ mtime_ns: mtime_ns_ref.val, size: size_ref.val, })
}

///|
#cfg(target="native")
fn fs_remove_impl(path : String) -> Result[Unit, FsError] {
  let path_bytes = @utf8.encode(path)
  let code = fs_remove_raw(path_bytes)
  if code != 0 {
    return Err(error_from_code(code))
  }
  Ok(())
}

// ---------------------------------------------------------------------------
// js 实现（node:fs 绑定；extern "js"；错误经 __rxmbt_fs_err 全局透出）。
// 为什么不是独立 fs_js.mbt：五个 *_impl 在本文件以 #cfg 分发，js 版与 native
// 版互斥并存，避免同名定义跨文件冲突。
// ---------------------------------------------------------------------------

///|
#cfg(target="js")
extern "js" fn js_fs_op(op : String, path : String, content : String) -> Bool =
  #| (op, path, content) => { try { const fs = process.getBuiltinModule("node:fs"); if (op === "exists") { return fs.existsSync(path); } if (op === "read") { globalThis.__rxmbt_fs_out = fs.readFileSync(path, "utf8"); return true; } if (op === "write") { const tmp = path + ".fswrite.tmp"; const nodePath = process.getBuiltinModule("node:path"); fs.mkdirSync(nodePath.dirname(tmp), { recursive: true }); try { fs.writeFileSync(tmp, content); fs.renameSync(tmp, path); } catch (e2) { try { fs.unlinkSync(tmp); } catch (_e3) {} throw e2; } return true; } if (op === "list") { globalThis.__rxmbt_fs_out = JSON.stringify(fs.readdirSync(path, { withFileTypes: true }).filter((d) => d.isFile() && d.name.endsWith(".rhop") && !d.name.endsWith(".rhop.tmp")).map((d) => d.name)); return true; } if (op === "remove") { fs.rmSync(path, { recursive: true }); return true; } return false; } catch (e) { globalThis.__rxmbt_fs_err = String(e && e.message || e); globalThis.__rxmbt_fs_code = String((e && e.code) || ""); return false; } }

///|
/// 取并清空上一次失败的系统错误码（如 "ENOENT"）。
///
/// 存在的意义：node 的 `fs` 把「路径不存在」与「真 I/O 故障」都抛成异常，
/// 只有 `err.code` 能区分。native 轨的 C 层是**直接**用错误码分类的，两条轨
/// 必须给出同一档 `FsError`（BUG-21：旧 js 实现一律 Io，与 native 的 NotFound
/// 分叉），因此这里把 code 透出来，由 MoonBit 侧统一映射。
#cfg(target="js")
extern "js" fn js_fs_err_code() -> String =
  #| () => { const G = globalThis; const c = G.__rxmbt_fs_code; G.__rxmbt_fs_code = ""; return (c === undefined || c === null) ? "" : String(c); }

///|
/// 把最近一次 js 失败映射为 `FsError`（ENOENT ⇒ NotFound，其余 Io）。
#cfg(target="js")
fn js_error_from_code() -> FsError {
  match js_fs_err_code() {
    "ENOENT" => FsError::NotFound
    "ENOTDIR" => FsError::NotFound
    _ => FsError::Io
  }
}

///|
#cfg(target="js")
extern "js" fn js_fs_out() -> String =
  #| () => { const v = globalThis.__rxmbt_fs_out; globalThis.__rxmbt_fs_out = undefined; return (v === undefined) ? "" : v; }

///|
#cfg(target="js")
extern "js" fn js_fs_mtime_ns(path : String) -> Int64 =
  #| (path) => { try { return process.getBuiltinModule("node:fs").statSync(path, { bigint: true }).mtimeNs; } catch { return BigInt(-1); } }

///|
#cfg(target="js")
extern "js" fn js_fs_size(path : String) -> Int64 =
  #| (path) => { try { return process.getBuiltinModule("node:fs").statSync(path, { bigint: true }).size; } catch { return BigInt(-1); } }

///|
#cfg(target="js")
fn fs_read_text_impl(path : String) -> Result[String, FsError] {
  if !js_fs_op("exists", path, "") {
    return Err(FsError::NotFound)
  }
  if !js_fs_op("read", path, "") {
    return Err(js_error_from_code())
  }
  Ok(js_fs_out())
}

///|
#cfg(target="js")
fn fs_write_atomic_impl(
  path : String,
  content : String,
) -> Result[Unit, FsError] {
  if !js_fs_op("write", path, content) {
    return Err(FsError::Io)
  }
  Ok(())
}

///|
#cfg(target="js")
fn fs_list_rhop_impl(dir : String) -> Result[Array[String], FsError] {
  if !js_fs_op("list", dir, "") {
    return Err(js_error_from_code())
  }
  let parsed = @json.parse(js_fs_out()) catch { _ => return Err(FsError::Io) }
  let out : Array[String] = []
  match parsed {
    @json.Array(items) =>
      for item in items {
        match item {
          @json.String(name) => out.push(name)
          _ => ()
        }
      }
    _ => ()
  }
  Ok(out)
}

///|
#cfg(target="js")
fn fs_stat_impl(path : String) -> Result[FileStat, FsError] {
  let mtime_ns = js_fs_mtime_ns(path)
  let size = js_fs_size(path)
  if mtime_ns < 0L || size < 0L {
    return Err(FsError::NotFound)
  }
  Ok(FileStat::{ mtime_ns, size, })
}

///|
#cfg(target="js")
fn fs_remove_impl(path : String) -> Result[Unit, FsError] {
  if !js_fs_op("remove", path, "") {
    return Err(js_error_from_code())
  }
  Ok(())
}

// ---------------------------------------------------------------------------
// FFI 声明（native 后端）
// 使用 Bytes 类型，由运行时自动处理
//
// BUG-16（所有权契约）：这里原先一律标 `#owned(...)`，含义是「所有权转移给
// callee，由 C 侧负责 decref」。但 fs_native_stubs.c 的对应函数全程只读入参、
// 从不 moonbit_decref —— 契约与实现相反，结果是每次调用泄漏一个 Bytes 对象
// （watcher 每轮读文件/列目录/stat 都在漏）。同仓 rhop/rhop_fs_native.mbt 调
// 的是**同一批 C 符号**，那边标的是 `#borrow(...)`，两处口径自相矛盾。
// 现统一改为 `#borrow(...)`：C 只借用、不持有、不释放。
// ---------------------------------------------------------------------------

///|
#cfg(target="native")
#borrow(path)
extern "c" fn fs_read_text_raw(path : Bytes) -> Bytes = "moonbit_fs_read_text"

///|
#cfg(target="native")
#borrow(path)
#borrow(content)
extern "c" fn fs_write_atomic_raw(path : Bytes, content : Bytes) -> Int32 = "moonbit_fs_write_atomic"

///|
#cfg(target="native")
#borrow(dir)
extern "c" fn fs_list_rhop_raw(dir : Bytes) -> Bytes = "moonbit_fs_list_rhop"

///|
#cfg(target="native")
#borrow(path)
#borrow(mtime_ns)
#borrow(size)
extern "c" fn fs_stat_raw(
  path : Bytes,
  mtime_ns : Ref[Int64],
  size : Ref[Int64],
) -> Int32 = "moonbit_fs_stat"

///|
#cfg(target="native")
#borrow(path)
extern "c" fn fs_remove_raw(path : Bytes) -> Int32 = "moonbit_fs_remove"

///|
/// 是否为目录：1 是，0 否（含路径不存在 / 无法访问）。
/// 返回 Int32 而非 Bool：C 侧签名是 `int32_t`，直接用 Bool 依赖平台 bool ABI 宽度。
#cfg(target="native")
#borrow(path)
extern "c" fn fs_is_dir_raw(path : Bytes) -> Int32 = "moonbit_fs_is_dir"

///|
/// 路径是否存在：非 0 存在，0 不存在。
#cfg(target="native")
#borrow(path)
extern "c" fn fs_exists_raw(path : Bytes) -> Int32 = "moonbit_fs_exists"

// ---------------------------------------------------------------------------
// 错误码映射
// ---------------------------------------------------------------------------

///|
fn error_from_code(code : Int32) -> FsError {
  match code {
    1 => FsError::NotFound
    2 => FsError::Io
    3 => FsError::OutOfMemory
    _ => FsError::Io
  }
}
