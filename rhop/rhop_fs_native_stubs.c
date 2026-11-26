// ============================================================================
// rhop_fs_native_stubs.c —— rhop 包 native 命令执行 FFI 实现
// 平台：Windows (MSVC cl.exe) / POSIX (gcc/clang)
// 编译：由 MoonBit 工具链通过 native-stub 自动编译
//
// 返回协议 v2（MoonBit 侧 task_exec.mbt 解析，保持兼容）：
//   成功：exit_code(4 字节大端) + stdout_len(4 字节大端) + stdout + stderr
//   启动失败 / OOM：空字节（长度 0）
//   超时：7 字节哨兵 "timeout"
//
// T0r166（2026-11-26）内存安全与功能修复轮（台账 BUG-7）：
//   ① Windows：argv → 命令行旧为固定 char[4096] 栈缓冲且无边界检查，
//      prog+args ≥ 4096 时栈溢出（内存破坏）→ 改动态增长缓冲；
//   ② Windows：argv 拼接无引号，含空格/制表符的参数被 CreateProcessW 的
//      命令行解析拆成多个参数（子进程收到错误 argv）→ 改按
//      CommandLineToArgvW 兼容规则逐参数加引号（程序名同样处理）；
//   ③ 两平台：输出只在进程退出后才读取，子进程输出超过管道容量
//      （Windows 匿名管道默认 4KB / POSIX 64KB）时子进程阻塞在 write、
//      父进程阻塞在等进程 → 死锁到超时被误报 "timeout"（默认策略
//      3600s 时表现为挂一小时后报错）→ 改为等待期间并发非阻塞抽干管道；
//      输出单流上限 CMD_OUT_MAX（64MB），超限只抽干不存（防子进程阻塞、
//      防调用方命令不可控导致的无界内存增长）；
//   ④ POSIX：waitpid 返回 -1（非 EINTR）路径下 status 未初始化即被
//      WIFEXITED 使用（UB）→ status 先初始化、仅在成功回收时采用。
// ============================================================================

#include <moonbit.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>

// ---------------------------------------------------------------------------
// 平台检测
// ---------------------------------------------------------------------------
#ifdef _WIN32
  #include <windows.h>
  #include <process.h>
  #define PLATFORM_WINDOWS 1
  #define PLATFORM_POSIX   0
#else
  #include <sys/wait.h>
  #include <sys/time.h>
  #include <unistd.h>
  #include <fcntl.h>
  #include <errno.h>
  #include <time.h>
  #include <signal.h>
  #define PLATFORM_WINDOWS 0
  #define PLATFORM_POSIX   1
#endif

// ---------------------------------------------------------------------------
// 错误码约定
// ---------------------------------------------------------------------------
#define CMD_OK          0
#define CMD_ERR_SPAWN   1
#define CMD_ERR_TIMEOUT 2
#define CMD_ERR_READ    3

// 单流（stdout / stderr）最大收集字节数；超限后只抽干不存（见文件头 BUG-7③）
#define CMD_OUT_MAX (64 * 1024 * 1024)

// ---------------------------------------------------------------------------
// 共享助手：动态字节缓冲
// ---------------------------------------------------------------------------

// 把缓冲区扩到至少 len+need+1 字节；成功返回 0，OOM 返回 -1。
// 注意：*cap 初值可能为 0（调用方零初始化），倍增必须从非零基数起步，
// 否则 ncap*=2 恒为 0 → 死循环（T0r166 门禁挂死根因）。
static int grow_char_buf(char **buf, int *len, int *cap, int need) {
  if (*len + need + 1 <= *cap) return 0;
  int ncap = (*cap > 0) ? *cap : 64;
  while (ncap < *len + need + 1) ncap *= 2;
  char *nb = (char *)realloc(*buf, ncap);
  if (!nb) return -1;
  *buf = nb;
  *cap = ncap;
  return 0;
}

// 追加 n 字节；成功返回 0，OOM 返回 -1。
static int append_bytes(char **buf, int *len, int *cap, const char *s, int n) {
  if (grow_char_buf(buf, len, cap, n) < 0) return -1;
  memcpy(*buf + *len, s, n);
  *len += n;
  return 0;
}

static int append_char(char **buf, int *len, int *cap, char c) {
  return append_bytes(buf, len, cap, &c, 1);
}

#if PLATFORM_WINDOWS

// ---------------------------------------------------------------------------
// Windows：命令行引号规则 + 管道抽干
// ---------------------------------------------------------------------------

// 按 Windows 命令行引号规则追加一个参数（与 CommandLineToArgvW 的解析兼容，
// BUG-7②：旧实现裸空格拼接，含空格的参数会被拆成多个参数）：
//   - 空参数 / 含 空格、tab、\r、\n → 整体加双引号
//   - 引号前有 n 个反斜杠 → 写 2n+1 个反斜杠 + \"
//   - 结尾反斜杠紧贴闭合引号 → 翻倍
static int append_arg(char **buf, int *len, int *cap,
                      const char *arg, int arg_len, int first) {
  if (!first && append_char(buf, len, cap, ' ') < 0) return -1;
  int need_quotes = (arg_len == 0);
  if (!need_quotes) {
    for (int i = 0; i < arg_len; i++) {
      if (arg[i] == ' ' || arg[i] == '\t' || arg[i] == '\r' || arg[i] == '\n') {
        need_quotes = 1;
        break;
      }
    }
  }
  if (!need_quotes) {
    return append_bytes(buf, len, cap, arg, arg_len);
  }
  if (append_char(buf, len, cap, '"') < 0) return -1;
  int i = 0;
  while (i < arg_len) {
    int nbs = 0;
    while (i < arg_len && arg[i] == '\\') { nbs++; i++; }
    if (i >= arg_len) {
      // 参数以反斜杠串结尾：原样写出（结尾翻倍由后续步骤统一做）
      for (int k = 0; k < nbs; k++) {
        if (append_char(buf, len, cap, '\\') < 0) return -1;
      }
      break;
    }
    if (arg[i] == '"') {
      // 规则：n 个反斜杠 + " → 2n+1 个反斜杠 + \"
      for (int k = 0; k < 2 * nbs + 1; k++) {
        if (append_char(buf, len, cap, '\\') < 0) return -1;
      }
      if (append_char(buf, len, cap, '"') < 0) return -1;
    } else {
      // 普通字符：前导反斜杠串原样写出 + 字符本身
      for (int k = 0; k < nbs; k++) {
        if (append_char(buf, len, cap, '\\') < 0) return -1;
      }
      if (append_char(buf, len, cap, arg[i]) < 0) return -1;
    }
    i++;
  }
  // 结尾反斜杠：闭合引号前再补同数量（与上面已写的合计翻倍）
  int trail = 0;
  for (int j = arg_len - 1; j >= 0 && arg[j] == '\\'; j--) trail++;
  for (int k = 0; k < trail; k++) {
    if (append_char(buf, len, cap, '\\') < 0) return -1;
  }
  return append_char(buf, len, cap, '"');
}

// 抽干管道当前可读数据进增长缓冲（BUG-7③：非阻塞——只读 PeekNamedPipe
// 报告的可读量；上限 CMD_OUT_MAX，超限只抽干不存）。
static void win_drain_pipe(HANDLE h, char **buf, int *len, int *cap) {
  char discard[65536];
  for (;;) {
    DWORD avail = 0;
    if (!PeekNamedPipe(h, NULL, 0, NULL, &avail, NULL)) break;
    if (avail == 0) break;
    DWORD to_read = (avail > 65536) ? 65536 : avail;
    if (*len >= CMD_OUT_MAX) {
      DWORD got = 0;
      if (!ReadFile(h, discard, to_read, &got, NULL) || got == 0) break;
      continue;
    }
    if (grow_char_buf(buf, len, cap, to_read) < 0) break;
    DWORD got = 0;
    if (!ReadFile(h, *buf + *len, to_read, &got, NULL)) break;
    if (got == 0) break;
    *len += (int)got;
  }
}

#else

// 非阻塞抽干一个管道 fd（POSIX 侧，BUG-7③）：读到 EAGAIN/EOF 为止，
// 上限行为与 Windows 侧一致。
static void posix_drain_fd(int fd, char **buf, int *len, int *cap, int *eof) {
  if (*eof) return;
  char discard[65536];
  for (;;) {
    ssize_t n;
    if (*len >= CMD_OUT_MAX) {
      n = read(fd, discard, sizeof(discard));
      if (n > 0) continue;
      if (n == 0) { *eof = 1; break; }
      if (errno == EAGAIN || errno == EWOULDBLOCK) break;
      break;
    }
    if (grow_char_buf(buf, len, cap, 65536) < 0) break;
    n = read(fd, *buf + *len, 65536);
    if (n > 0) {
      *len += (int)n;
      continue;
    }
    if (n == 0) { *eof = 1; break; }
    if (errno == EAGAIN || errno == EWOULDBLOCK) break;
    break;
  }
}

#endif

// ---------------------------------------------------------------------------
// 命令执行：运行外部程序，返回协议 v2 字节流
// ---------------------------------------------------------------------------
MOONBIT_FFI_EXPORT
moonbit_bytes_t moonbit_cmd_run(
    moonbit_bytes_t prog_bytes,
    moonbit_bytes_t args_bytes,
    int32_t args_count,
    int32_t timeout_ms
) {
  const char *prog = (const char *)prog_bytes;
  int32_t prog_len = Moonbit_array_length(prog_bytes);

  if (!prog || prog_len <= 0) {
    return moonbit_make_bytes(0, 0);
  }

  // 解析参数数组（FixedArray[Bytes] → moonbit_bytes_t*，元素连续，无对象头；
  // 长度由 MoonBit 侧显式传入，不可用 Moonbit_array_length 读取）

#if PLATFORM_WINDOWS
  // ---- 命令行构建（BUG-7①：动态缓冲，旧固定 char[4096] 栈缓冲无边界检查；
  //      BUG-7②：逐参数引号，含空格的参数不再被 CreateProcessW 拆分）----
  char *cmdline = (char *)malloc(4096);
  int cmdline_len = 0;
  int cmdline_cap = 4096;
  if (!cmdline) {
    return moonbit_make_bytes(0, 0);
  }

  int ok = append_arg(&cmdline, &cmdline_len, &cmdline_cap, prog, prog_len, 1);
  if (ok == 0) {
    for (int32_t i = 0; i < args_count && ok == 0; i++) {
      moonbit_bytes_t arg_bytes = ((moonbit_bytes_t *)args_bytes)[i];
      const char *arg = (const char *)arg_bytes;
      int32_t arg_len = Moonbit_array_length(arg_bytes);
      ok = append_arg(&cmdline, &cmdline_len, &cmdline_cap, arg, arg_len, 0);
    }
  }
  if (ok < 0) {
    free(cmdline);
    return moonbit_make_bytes(0, 0);
  }
  cmdline[cmdline_len] = '\0';

  // 转宽字符（按真实长度动态 sizing，不再依赖 NUL 终止假设）
  int wide_len = MultiByteToWideChar(CP_UTF8, 0, cmdline, cmdline_len, NULL, 0);
  if (wide_len <= 0) {
    free(cmdline);
    return moonbit_make_bytes(0, 0);
  }
  wchar_t *wide_cmdline = (wchar_t *)malloc((wide_len + 1) * sizeof(wchar_t));
  if (!wide_cmdline) {
    free(cmdline);
    return moonbit_make_bytes(0, 0);
  }
  MultiByteToWideChar(CP_UTF8, 0, cmdline, cmdline_len, wide_cmdline, wide_len);
  wide_cmdline[wide_len] = L'\0';
  free(cmdline);

  // 创建进程
  STARTUPINFOW si = {0};
  PROCESS_INFORMATION pi = {0};
  si.cb = sizeof(si);

  HANDLE stdout_read = NULL, stdout_write = NULL;
  HANDLE stderr_read = NULL, stderr_write = NULL;

  SECURITY_ATTRIBUTES sa = {0};
  sa.bInheritHandle = TRUE;
  sa.lpSecurityDescriptor = NULL;

  BOOL pipes_ok = CreatePipe(&stdout_read, &stdout_write, &sa, 0) &&
                  CreatePipe(&stderr_read, &stderr_write, &sa, 0);
  if (pipes_ok) {
    SetHandleInformation(stdout_read, HANDLE_FLAG_INHERIT, 0);
    SetHandleInformation(stderr_read, HANDLE_FLAG_INHERIT, 0);
  }

  si.hStdOutput = stdout_write;
  si.hStdError = stderr_write;
  si.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
  si.dwFlags = STARTF_USESTDHANDLES;

  BOOL ok_cp = pipes_ok &&
    CreateProcessW(
        NULL,           // 应用程序名
        wide_cmdline,   // 命令行（程序名已按引号规则编码在首段）
        NULL,           // 进程安全属性
        NULL,           // 线程安全属性
        TRUE,           // 继承句柄
        0,              // 创建标志
        NULL,           // 环境变量
        NULL,           // 当前目录
        &si,            // STARTUPINFO
        &pi             // PROCESS_INFORMATION
    );

  free(wide_cmdline);
  CloseHandle(stdout_write);
  CloseHandle(stderr_write);

  if (!ok_cp) {
    CloseHandle(stdout_read);
    CloseHandle(stderr_read);
    return moonbit_make_bytes(0, 0);
  }

  // ---- 等待 + 并发抽干管道（BUG-7③：旧实现退出后才读，大输出死锁误报 timeout）----
  char *stdout_buf = NULL;
  char *stderr_buf = NULL;
  int stdout_len = 0, stdout_cap = 0;
  int stderr_len = 0, stderr_cap = 0;

  ULONGLONG t0 = GetTickCount64();
  int timed_out = 0;
  for (;;) {
    DWORD wait_result = WaitForSingleObject(pi.hProcess, 10);
    if (wait_result == WAIT_OBJECT_0) break;  // 进程已退出
    if (wait_result != WAIT_TIMEOUT) {
      timed_out = 1;  // WAIT_FAILED
      break;
    }
    if (timeout_ms >= 0 &&
        (ULONGLONG)timeout_ms * 1000ULL <= GetTickCount64() - t0) {
      timed_out = 1;
      break;
    }
    win_drain_pipe(stdout_read, &stdout_buf, &stdout_len, &stdout_cap);
    win_drain_pipe(stderr_read, &stderr_buf, &stderr_len, &stderr_cap);
  }
  if (!timed_out) {
    // 进程退出后把管道残留抽干到 EOF
    win_drain_pipe(stdout_read, &stdout_buf, &stdout_len, &stdout_cap);
    win_drain_pipe(stderr_read, &stderr_buf, &stderr_len, &stderr_cap);
  }

  if (timed_out) {
    TerminateProcess(pi.hProcess, 1);
    CloseHandle(pi.hProcess);
    CloseHandle(pi.hThread);
    CloseHandle(stdout_read);
    CloseHandle(stderr_read);
    free(stdout_buf);
    free(stderr_buf);
    // 返回超时错误（7 字节哨兵 "timeout"，与 MoonBit 侧约定一致）
    moonbit_bytes_t result = moonbit_make_bytes(7, 0);
    if (result) {
      memcpy(result, "timeout", 7);
    }
    return result;
  }

  DWORD exit_code = 0;
  GetExitCodeProcess(pi.hProcess, &exit_code);
  CloseHandle(pi.hProcess);
  CloseHandle(pi.hThread);
  CloseHandle(stdout_read);
  CloseHandle(stderr_read);

  // 构建返回结果：exit_code(4) + stdout_len(4) + stdout + stderr（大端）
  int total_len = 8 + stdout_len + stderr_len;
  moonbit_bytes_t result = moonbit_make_bytes(total_len, 0);
  if (!result) {
    free(stdout_buf);
    free(stderr_buf);
    return moonbit_make_bytes(0, 0);
  }
  result[0] = (exit_code >> 24) & 0xFF;
  result[1] = (exit_code >> 16) & 0xFF;
  result[2] = (exit_code >> 8) & 0xFF;
  result[3] = exit_code & 0xFF;
  result[4] = (stdout_len >> 24) & 0xFF;
  result[5] = (stdout_len >> 16) & 0xFF;
  result[6] = (stdout_len >> 8) & 0xFF;
  result[7] = stdout_len & 0xFF;
  if (stdout_len > 0) {
    memcpy(result + 8, stdout_buf, stdout_len);
  }
  if (stderr_len > 0) {
    memcpy(result + 8 + stdout_len, stderr_buf, stderr_len);
  }
  free(stdout_buf);
  free(stderr_buf);
  return result;

#else
  // POSIX 实现：fork/exec + 非阻塞抽干管道
  // 构建参数数组
  char **argv = (char **)malloc((args_count + 2) * sizeof(char *));
  if (!argv) {
    return moonbit_make_bytes(0, 0);
  }

  argv[0] = (char *)malloc(prog_len + 1);
  if (!argv[0]) {
    free(argv);
    return moonbit_make_bytes(0, 0);
  }
  memcpy(argv[0], prog, prog_len);
  argv[0][prog_len] = '\0';

  for (int32_t i = 0; i < args_count; i++) {
    moonbit_bytes_t arg_bytes = ((moonbit_bytes_t *)args_bytes)[i];
    const char *arg = (const char *)arg_bytes;
    int32_t arg_len = Moonbit_array_length(arg_bytes);

    argv[i + 1] = (char *)malloc(arg_len + 1);
    if (!argv[i + 1]) {
      for (int32_t j = 0; j <= i; j++) {
        free(argv[j]);
      }
      free(argv);
      return moonbit_make_bytes(0, 0);
    }
    memcpy(argv[i + 1], arg, arg_len);
    argv[i + 1][arg_len] = '\0';
  }
  argv[args_count + 1] = NULL;

  // 创建管道
  int stdout_pipe[2], stderr_pipe[2];
  if (pipe(stdout_pipe) < 0 || pipe(stderr_pipe) < 0) {
    for (int32_t i = 0; i <= args_count; i++) {
      free(argv[i]);
    }
    free(argv);
    return moonbit_make_bytes(0, 0);
  }

  // fork 进程
  pid_t pid = fork();
  if (pid < 0) {
    close(stdout_pipe[0]); close(stdout_pipe[1]);
    close(stderr_pipe[0]); close(stderr_pipe[1]);
    for (int32_t i = 0; i <= args_count; i++) {
      free(argv[i]);
    }
    free(argv);
    return moonbit_make_bytes(0, 0);
  }

  if (pid == 0) {
    // 子进程
    close(stdout_pipe[0]);
    close(stderr_pipe[0]);
    dup2(stdout_pipe[1], STDOUT_FILENO);
    dup2(stderr_pipe[1], STDERR_FILENO);
    close(stdout_pipe[1]);
    close(stderr_pipe[1]);

    execvp(argv[0], argv);
    _exit(1);
  }

  // 父进程
  close(stdout_pipe[1]);
  close(stderr_pipe[1]);

  for (int32_t i = 0; i <= args_count; i++) {
    free(argv[i]);
  }
  free(argv);

  // 非阻塞抽干（BUG-7③：等待期间持续读管道，子进程大输出不再阻塞）
  int status = 0;  // BUG-7④：先初始化，仅在成功回收时采用
  fcntl(stdout_pipe[0], F_SETFL, O_NONBLOCK);
  fcntl(stderr_pipe[0], F_SETFL, O_NONBLOCK);

  int stdout_eof = 0;
  int stderr_eof = 0;
  char *stdout_buf = NULL;
  char *stderr_buf = NULL;
  int stdout_len = 0, stdout_cap = 0;
  int stderr_len = 0, stderr_cap = 0;

  struct timeval t0;
  gettimeofday(&t0, NULL);
  int child_done = 0;
  int timed_out = 0;
  pid_t wait_result = -1;

  for (;;) {
    if (!child_done) {
      wait_result = waitpid(pid, &status, WNOHANG);
      if (wait_result == pid) {
        child_done = 1;
      } else if (wait_result < 0 && errno != EINTR) {
        // 回收失败（ECHILD 等）：按「子进程已不可回收」收敛，status 保持初值
        child_done = 1;
        wait_result = -1;
        break;
      }
    }
    posix_drain_fd(stdout_pipe[0], &stdout_buf, &stdout_len, &stdout_cap, &stdout_eof);
    posix_drain_fd(stderr_pipe[0], &stderr_buf, &stderr_len, &stderr_cap, &stderr_eof);
    if (child_done && stdout_eof && stderr_eof) break;
    if (timeout_ms >= 0) {
      struct timeval now;
      gettimeofday(&now, NULL);
      long elapsed_ms = (now.tv_sec - t0.tv_sec) * 1000L +
                        (now.tv_usec - t0.tv_usec) / 1000L;
      if (elapsed_ms >= timeout_ms) {
        timed_out = 1;
        break;
      }
    }
    usleep(10000);  // 10ms
  }

  close(stdout_pipe[0]);
  close(stderr_pipe[0]);

  if (timed_out) {
    kill(pid, SIGKILL);
    waitpid(pid, &status, 0);
    free(stdout_buf);
    free(stderr_buf);
    // 返回超时错误（7 字节哨兵 "timeout"）
    moonbit_bytes_t result = moonbit_make_bytes(7, 0);
    if (result) {
      memcpy(result, "timeout", 7);
    }
    return result;
  }

  int exit_code = (wait_result > 0 && WIFEXITED(status)) ? WEXITSTATUS(status) : -1;

  // 构建返回结果：exit_code(4) + stdout_len(4) + stdout + stderr（大端）
  int out_len = stdout_len > 0 ? stdout_len : 0;
  int err_len = stderr_len > 0 ? stderr_len : 0;
  int total_len = 8 + out_len + err_len;
  moonbit_bytes_t result = moonbit_make_bytes(total_len, 0);
  if (!result) {
    free(stdout_buf);
    free(stderr_buf);
    return moonbit_make_bytes(0, 0);
  }
  result[0] = (exit_code >> 24) & 0xFF;
  result[1] = (exit_code >> 16) & 0xFF;
  result[2] = (exit_code >> 8) & 0xFF;
  result[3] = exit_code & 0xFF;
  result[4] = (out_len >> 24) & 0xFF;
  result[5] = (out_len >> 16) & 0xFF;
  result[6] = (out_len >> 8) & 0xFF;
  result[7] = out_len & 0xFF;
  if (out_len > 0) {
    memcpy(result + 8, stdout_buf, out_len);
  }
  if (err_len > 0) {
    memcpy(result + 8 + out_len, stderr_buf, err_len);
  }
  free(stdout_buf);
  free(stderr_buf);
  return result;
#endif
}
