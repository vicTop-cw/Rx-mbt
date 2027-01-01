// ============================================================================
// watch_native_stubs.c —— monitor 包 native 事件驱动文件监控 FFI 实现
// 平台：Windows（ReadDirectoryChangesW）
// 编译：由 MoonBit 工具链通过 native-stub 自动编译
//
// 架构：C 侧后台线程跑 ReadDirectoryChangesW（内核事件驱动，非轮询全量扫描），
//       事件写入固定容量环形缓冲；MoonBit 侧低频（如 50ms）拉取缓冲并
//       on_next 派发。内核事件真实、CPU 占用极低（仅拉取循环的低频 sleep）。
//
// 事件编码格式（MoonBit 侧解析）：
//   每条 = kind(1 字节) + path_len(4 字节大端) + path 字节
//   kind: 1=created 2=modified 3=deleted 4=renamed(旧名→新名，两条事件)
// ============================================================================

#include <moonbit.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>

#ifdef _WIN32
#include <windows.h>

// ---------------------------------------------------------------------------
// 环形缓冲
// ---------------------------------------------------------------------------
#define WATCH_BUF_CAP 256
// 单个路径的上限（**宽字符**个数，同时也是环形缓冲里 UTF-8 路径槽的字节上限）。
// 旧值 1024 同时充当「宽字符上限」和「UTF-8 字节上限」两个角色 —— 中文路径
// UTF-8 字节数是宽字符数的 3 倍，1000 宽字符的中文路径根本无法放进 1024 字节
// （BUG-15）。这里统一抬到 4096：UTF-8 槽按 4096 字节算，宽字符拼接数组按
// 4096 宽字符算，两条边界各自留足余量。
#define WATCH_PATH_MAX 4096

typedef struct {
  uint8_t kind;          // 1=created 2=modified 3=deleted 4=renamed
  uint32_t path_len;
  char path[WATCH_PATH_MAX];
} watch_event_t;

static watch_event_t g_buf[WATCH_BUF_CAP];
static volatile int g_head = 0;   // 写位置（后台线程）
static volatile int g_tail = 0;   // 读位置（MoonBit 侧）

static CRITICAL_SECTION g_cs;
static int g_cs_ready = 0;              // CS 只初始化一次（reload 复用，避免二次 Init/Delete 崩溃）
static HANDLE g_data_event = NULL;      // 有新事件时置位：供 MoonBit 侧阻塞等待，免空转轮询
static HANDLE g_stop_event = NULL;
static HANDLE g_started_event = NULL;   // 线程完成目录句柄打开后置位
static HANDLE g_thread = NULL;
// BUG-22：目录句柄改为**线程局部**（旧实现放全局 g_dir_handle）。放全局时，
// 「停止 → 换目录重启」会让旧线程退出时 CloseHandle(g_dir_handle)，关掉的却是
// **新** watcher 刚打开的目录句柄 → 新订阅直接失效。
static char g_watch_path[WATCH_PATH_MAX];
static int g_recursive = 1;
// 活跃后台线程计数（观测/回归锁用）：0 表示没有残留线程。
static volatile LONG g_active_threads = 0;

// 前向声明：start 会先调 stop 回收上一轮线程（BUG-22）。
MOONBIT_FFI_EXPORT
void moonbit_watch_stop(void);

// ---------------------------------------------------------------------------
// 环形缓冲写入（满则丢弃最旧）
// ---------------------------------------------------------------------------
static void buf_push(uint8_t kind, const char *path, uint32_t path_len) {
  EnterCriticalSection(&g_cs);
  int next = (g_head + 1) % WATCH_BUF_CAP;
  if (next == g_tail) {
    // 满：丢弃最旧（tail 前进）
    g_tail = (g_tail + 1) % WATCH_BUF_CAP;
  }
  g_buf[g_head].kind = kind;
  // 修复（路径粘连）：使用调用方传入的显式长度，不再依赖 strlen。
  // 栈上的 full[] 由 WideCharToMultiByte 用显式长度填充，不保证有 '\0' 终止符，
  // strlen 会读到栈残留，导致相邻事件路径粘连（如 keep.md → keep.md.tmp）。
  uint32_t len = path_len;
  if (len >= WATCH_PATH_MAX) len = WATCH_PATH_MAX - 1;
  g_buf[g_head].path_len = len;
  memcpy(g_buf[g_head].path, path, len);
  g_buf[g_head].path[len] = '\0';
  g_head = next;
  LeaveCriticalSection(&g_cs);
  // 唤醒阻塞在 moonbit_watch_wait 的拉取方（auto-reset，多事件合并为一次唤醒）
  if (g_data_event) SetEvent(g_data_event);
}

// ---------------------------------------------------------------------------
// 宽字符 → UTF-8（用于拼接完整路径后转回 char）
// ---------------------------------------------------------------------------
static int wtoa(const wchar_t *w, char *out, int out_cap) {
  int len = WideCharToMultiByte(CP_UTF8, 0, w, -1, NULL, 0, NULL, NULL);
  if (len <= 0 || len > out_cap) return -1;
  WideCharToMultiByte(CP_UTF8, 0, w, -1, out, len, NULL, NULL);
  return len;
}

// ---------------------------------------------------------------------------
// 后台线程：ReadDirectoryChangesW 阻塞循环
// ---------------------------------------------------------------------------
static DWORD WINAPI watch_thread(LPVOID arg) {
  InterlockedIncrement(&g_active_threads);
  // 打开目录句柄（FILE_FLAG_BACKUP_SEMANTICS 才能监听目录）
  int wide_len = MultiByteToWideChar(CP_UTF8, 0, g_watch_path, -1, NULL, 0);
  wchar_t *wide_path = (wchar_t *)malloc(wide_len * sizeof(wchar_t));
  if (!wide_path) {
    InterlockedDecrement(&g_active_threads);
    return 1;
  }
  MultiByteToWideChar(CP_UTF8, 0, g_watch_path, -1, wide_path, wide_len);

  HANDLE hDir = CreateFileW(
      wide_path,
      GENERIC_READ,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
      NULL, OPEN_EXISTING,
      FILE_FLAG_BACKUP_SEMANTICS,
      NULL);
  free(wide_path);
  if (hDir == INVALID_HANDLE_VALUE) {
    // 失败也要置位就绪事件：否则调用方永久等待（可诊断的启动失败）
    if (g_started_event) SetEvent(g_started_event);
    InterlockedDecrement(&g_active_threads);
    return 2;
  }

  // 启动就绪握手：目录句柄打开成功后才置位。
  // 修复竞态：此前 moonbit_watch_start 只 CreateThread 即返回，C 线程尚未
  // 完成 CreateFileW 时调用方的首个 create/modify 就已被触发，内核通知
  // 落在监听建立之前而永久丢失（实测 harness 首事件漂移缺失）。
  if (g_started_event) SetEvent(g_started_event);

  // 同步阻塞读循环（后台线程内阻塞安全）
  char raw[65536];
  while (TRUE) {
    // BUG-22b：进入阻塞读**之前**先看停止标志。stop 若落在「解析/派发事件」
    // 这一段（此时没有在途 I/O，CancelSynchronousIo 打不断），线程必须在这里
    // 自觉退出，否则会重新阻塞进 ReadDirectoryChangesW 并永久存活。
    if (g_stop_event &&
        WaitForSingleObject(g_stop_event, 0) == WAIT_OBJECT_0) break;
    DWORD bytes = 0;
    DWORD ok = ReadDirectoryChangesW(
        hDir, raw, sizeof(raw),
        g_recursive ? TRUE : FALSE,
        FILE_NOTIFY_CHANGE_FILE_NAME |
        FILE_NOTIFY_CHANGE_DIR_NAME |
        FILE_NOTIFY_CHANGE_LAST_WRITE |
        FILE_NOTIFY_CHANGE_SIZE,
        &bytes, NULL, NULL);
    if (!ok || bytes == 0) {
      // 出错或停止：检查 stop 事件
      if (g_stop_event && WaitForSingleObject(g_stop_event, 0) == WAIT_OBJECT_0) break;
      // BUG-22：moonbit_watch_stop 用 CancelSynchronousIo 解除阻塞，此时
      // LastError == ERROR_OPERATION_ABORTED。若这里不认这个状态，线程会继续
      // Sleep(100) 空转 —— 表现为「stop 之后再无 stop 手段 + 线程永久泄漏」。
      if (ok == 0 && GetLastError() == ERROR_OPERATION_ABORTED) break;
      Sleep(100);
      continue;
    }

    // 解析 FILE_NOTIFY_INFORMATION 链表（全程宽字符拼接，避免 char/wchar 混用）
    FILE_NOTIFY_INFORMATION *fi = (FILE_NOTIFY_INFORMATION *)raw;
    while (TRUE) {
      // 根路径去尾部斜杠 + FileName 长度（字节数 / 2 = 宽字符数）
      int root_len = (int)strlen(g_watch_path);
      while (root_len > 0 &&
          (g_watch_path[root_len - 1] == '\\' || g_watch_path[root_len - 1] == '/')) {
        root_len--;
      }
      int fname_wlen = (int)(fi->FileNameLength / sizeof(WCHAR));
      wchar_t full_w[WATCH_PATH_MAX];
      int w = MultiByteToWideChar(CP_UTF8, 0, g_watch_path, root_len,
          full_w, WATCH_PATH_MAX);
      if (w <= 0) { w = 0; full_w[0] = L'\0'; }
      if (w + 1 + fname_wlen < WATCH_PATH_MAX) {
        full_w[w] = L'\\';
        w++;
        memcpy(full_w + w, fi->FileName, fname_wlen * sizeof(WCHAR));
        w += fname_wlen;
        full_w[w] = L'\0';
      } else {
        full_w[w] = L'\0';
      }

      // 宽字符转 UTF-8
      //
      // 修复（路径粘连）：WideCharToMultiByte 用显式长度 w（非 -1）时不会写入
      // '\0' 终止符，full[] 末尾是栈残留字节。原来的 buf_push 用 strlen(full)
      // 计算长度，会越过真实路径读到残留内容，导致连续事件路径互相粘连
      // （实测 keep.md 被拼成 keep.md.tmp）。
      // 这里显式写终止符，并把长度作为显式参数传给 buf_push，双保险。
      //
      // BUG-15 修复（长路径丢成空串）：旧实现用固定 `char full[WATCH_PATH_MAX]`
      // 承接 UTF-8 结果。WATCH_PATH_MAX 是**宽字符**上限，而一个非 ASCII 字符
      // 转 UTF-8 后要 3–4 字节 —— 长度 400 的纯中文路径就需要 1200+ 字节，
      // WideCharToMultiByte 返回 0（缓冲不足）→ fname_len 被置 0 →
      // 仍然 buf_push(kind, full, 0)，于是派发出一条 **path="" 的事件**
      // （静默给出错误路径，比丢事件更难排查）。现在按真实所需字节数
      // 动态 sizing，转不出来就跳过该条事件（不派发假事件）。
      int utf8_need = WideCharToMultiByte(CP_UTF8, 0, full_w, w, NULL, 0, NULL, NULL);
      char *full = NULL;
      int fname_len = 0;
      if (utf8_need > 0) {
        full = (char *)malloc((size_t)utf8_need + 1);
        if (full) {
          fname_len = WideCharToMultiByte(CP_UTF8, 0, full_w, w, full, utf8_need, NULL, NULL);
          if (fname_len <= 0) {
            free(full);
            full = NULL;
            fname_len = 0;
          } else {
            full[fname_len] = '\0';   // 关键：显式终止符
          }
        }
      }

      uint8_t kind = 0;
      switch (fi->Action) {
        case FILE_ACTION_ADDED: kind = 1; break;
        case FILE_ACTION_MODIFIED: kind = 2; break;
        case FILE_ACTION_REMOVED: kind = 3; break;
        case FILE_ACTION_RENAMED_OLD_NAME: kind = 3; break;  // 旧名消失
        case FILE_ACTION_RENAMED_NEW_NAME: kind = 1; break;  // 新名出现
        default: kind = 0; break;
      }
      // fname_len == 0 的事件不带有效路径，派发出去只会误导调用方 —— 跳过。
      if (kind != 0 && full != NULL && fname_len > 0) {
        buf_push(kind, full, (uint32_t)fname_len);
      }
      free(full);

      if (fi->NextEntryOffset == 0) break;
      fi = (FILE_NOTIFY_INFORMATION *)((char *)fi + fi->NextEntryOffset);
    }
  }

  if (hDir != INVALID_HANDLE_VALUE) {
    CloseHandle(hDir);
  }
  InterlockedDecrement(&g_active_threads);
  return 0;
}

// ---------------------------------------------------------------------------
// FFI：启动 / 拉取 / 停止
// ---------------------------------------------------------------------------

///|
/// 启动事件驱动监控（后台线程跑 ReadDirectoryChangesW）。
/// path：UTF-8 目录路径；recursive：是否递归子目录。
MOONBIT_FFI_EXPORT
void moonbit_watch_start(moonbit_bytes_t path, int32_t recursive) {
  if (!g_cs_ready) {
    InitializeCriticalSection(&g_cs);
    g_cs_ready = 1;
  }
  // BUG-22：同一进程再次 start（换目录 / 重连）时，必须先释放上一轮线程与句柄。
  // 旧实现直接覆盖 g_thread / g_stop_event，旧线程继续运行并共享 g_buf：旧目录的
  // 事件混入新订阅，且旧线程退出时还会关掉新 watcher 的目录句柄。
  moonbit_watch_stop();
  if (g_thread != NULL) {
    // stop 未能回收线程（极端超时）：宁可不启动，也不制造两个线程共享全局句柄。
    return;
  }
  EnterCriticalSection(&g_cs);
  g_head = 0;
  g_tail = 0;
  LeaveCriticalSection(&g_cs);

  int path_len = Moonbit_array_length(path);
  if (!path || path_len <= 0 || path_len >= WATCH_PATH_MAX) {
    return;
  }
  memcpy(g_watch_path, path, path_len);
  g_watch_path[path_len] = '\0';
  g_recursive = recursive ? 1 : 0;

  g_started_event = CreateEvent(NULL, TRUE, FALSE, NULL);
  if (!g_started_event) return;

  if (g_data_event) {
    CloseHandle(g_data_event);
    g_data_event = NULL;
  }
  g_data_event = CreateEvent(NULL, FALSE, FALSE, NULL);   // auto-reset：一次唤醒对应一轮拉取

  g_stop_event = CreateEvent(NULL, TRUE, FALSE, NULL);
  if (!g_stop_event) {
    CloseHandle(g_started_event);
    g_started_event = NULL;
    return;
  }

  g_thread = CreateThread(NULL, 0, watch_thread, NULL, 0, NULL);
  if (!g_thread) {
    CloseHandle(g_started_event);
    g_started_event = NULL;
    CloseHandle(g_stop_event);
    g_stop_event = NULL;
    return;
  }

  // 等线程完成目录句柄打开（就绪握手）：确保 start 返回时监听已生效，
  // 此后到达的内核事件不会落在监听建立之前而丢失。
  WaitForSingleObject(g_started_event, 2000);
}

///|
/// 拉取一批事件（编码字节流写入 out）。
/// 返回编码后总字节数；0 表示无事件。
/// 编码：每条 = kind(1) + path_len(4 大端) + path
MOONBIT_FFI_EXPORT
int32_t moonbit_watch_poll(moonbit_bytes_t out, int32_t out_cap) {
  if (!out || out_cap <= 0) return 0;
  int32_t pos = 0;
  EnterCriticalSection(&g_cs);
  while (g_tail != g_head) {
    watch_event_t *ev = &g_buf[g_tail];
    int need = 1 + 4 + (int)ev->path_len;
    if (pos + need > out_cap) break;  // 缓冲不足，留待下次
    out[pos++] = ev->kind;
    out[pos++] = (ev->path_len >> 24) & 0xFF;
    out[pos++] = (ev->path_len >> 16) & 0xFF;
    out[pos++] = (ev->path_len >> 8) & 0xFF;
    out[pos++] = ev->path_len & 0xFF;
    memcpy(out + pos, ev->path, ev->path_len);
    pos += ev->path_len;
    g_tail = (g_tail + 1) % WATCH_BUF_CAP;
  }
  LeaveCriticalSection(&g_cs);
  return pos;
}

///|
/// 阻塞等待新事件（CPU 归零，替代 MoonBit 侧 sleep 空转）。
/// 返回 1 表示缓冲已有事件或被唤醒；返回 0 表示超时无人打扰。
MOONBIT_FFI_EXPORT
int32_t moonbit_watch_wait(int32_t timeout_ms) {
  if (!g_cs_ready) return 0;
  int has = 0;
  EnterCriticalSection(&g_cs);
  has = (g_tail != g_head);
  LeaveCriticalSection(&g_cs);
  if (has) return 1;
  if (!g_data_event) {
    if (timeout_ms > 0) Sleep((DWORD)timeout_ms);
    return 0;
  }
  DWORD wait_ms = (timeout_ms < 0) ? 0 : (DWORD)timeout_ms;
  return (WaitForSingleObject(g_data_event, wait_ms) == WAIT_OBJECT_0) ? 1 : 0;
}

///|
/// 单调毫秒时钟（GetTickCount64）：用于去抖到期的真实时间基准。
MOONBIT_FFI_EXPORT
int64_t moonbit_watch_now_ms(void) {
  return (int64_t)GetTickCount64();
}

///|
/// 停止监控（置停止事件、取消阻塞中的 ReadDirectoryChangesW、等线程退出、清理句柄）。
MOONBIT_FFI_EXPORT
void moonbit_watch_stop() {
  if (g_stop_event) {
    SetEvent(g_stop_event);
  }
  if (g_thread) {
    // BUG-22：ReadDirectoryChangesW 是**同步**调用，只 SetEvent 无法让它返回，
    // 旧实现因此总是等满 2s 超时、随后 CloseHandle(g_thread) 却把线程仍在使用的
    // g_stop_event/g_data_event 一起关掉（use-after-close），线程还永久存活。
    // CancelSynchronousIo 才能真正解除阻塞，让线程走到 stop 检查并退出。
    //
    // BUG-22b（T0r12 巡检修复）：单次 Cancel 有**窗口**——线程恰好处于「解析事件」
    // 阶段（此刻没有在途 I/O）时 CancelSynchronousIo 没有可取消目标，线程随后又
    // 进入 ReadDirectoryChangesW 阻塞，于是本次 stop 等满 2s 超时：活跃线程计数
    // 停在 1（native 全量测试实测偶发红），且 g_thread 非 NULL 会让后续 start 直接
    // 放弃启动 ⇒ 进程内 watcher 永久失效。改为「有限轮 Cancel + 短等」，把窗口
    // 覆盖掉：线程一进 I/O 就被打断；线程侧同时补了进 I/O 前的停止检查（双保险）。
    const int STOP_ROUNDS = 40;   // 40 × 50ms ≈ 2s 总预算（与旧超时同量级）
    for (int i = 0; i < STOP_ROUNDS; i++) {
      if (WaitForSingleObject(g_thread, 0) == WAIT_OBJECT_0) break;
      CancelSynchronousIo(g_thread);
      if (WaitForSingleObject(g_thread, 50) == WAIT_OBJECT_0) break;
    }
    if (WaitForSingleObject(g_thread, 0) == WAIT_OBJECT_0) {
      CloseHandle(g_thread);
      g_thread = NULL;
    }
  }
  // 只有在确认后台线程已退出后，才能释放它仍可能引用的句柄。
  if (g_thread == NULL) {
    if (g_started_event) {
      CloseHandle(g_started_event);
      g_started_event = NULL;
    }
    if (g_stop_event) {
      CloseHandle(g_stop_event);
      g_stop_event = NULL;
    }
    if (g_data_event) {
      SetEvent(g_data_event);   // 唤醒可能阻塞中的拉取方，避免其卡死
      CloseHandle(g_data_event);
      g_data_event = NULL;
    }
  }
  // 注意：CRITICAL_SECTION 不再 Delete（g_cs_ready 保持），
  // 避免 reload 后重建监控时二次 Init/Delete 造成 use-after-delete 崩溃。
  if (g_cs_ready) {
    EnterCriticalSection(&g_cs);
    g_head = 0;
    g_tail = 0;
    LeaveCriticalSection(&g_cs);
  }
}

///|
/// 活跃后台监视线程数（0 = 无残留）。回归锁专用：stop 之后必须归零。
MOONBIT_FFI_EXPORT
int32_t moonbit_watch_active_threads(void) {
  return (int32_t)InterlockedCompareExchange(&g_active_threads, 0, 0);
}

#else /* 非 Windows：桩实现 —— 符号齐全防链接期 undefined reference；
         运行时优雅降级：start 空操作、poll 恒 0（无事件，MoonBit 侧拉取循环自然空转）、
         active_threads 恒 0（无残留）。事件驱动监控目前仅 Windows 提供。 */

MOONBIT_FFI_EXPORT
void moonbit_watch_start(moonbit_bytes_t path, int32_t recursive) {
  (void)path;
  (void)recursive;
}

MOONBIT_FFI_EXPORT
int32_t moonbit_watch_poll(moonbit_bytes_t out, int32_t out_cap) {
  (void)out;
  (void)out_cap;
  return 0;
}

MOONBIT_FFI_EXPORT
void moonbit_watch_stop(void) {}

MOONBIT_FFI_EXPORT
int32_t moonbit_watch_active_threads(void) {
  return 0;
}

#endif /* _WIN32 */
