// fs_native_stubs.c —— monitor 包 native 文件系统 FFI 实现
// 平台：Windows (MSVC cl.exe) / POSIX (gcc/clang)
// 编译：由 MoonBit 工具链通过 native-stub 自动编译
//
// 注意：moonbit_bytes_t 是 uint8_t*，直接指向数据；
// 长度通过 Moonbit_array_length 宏从对象头获取。
//
// T0r166（2026-11-26）内存安全与功能修复轮（台账 BUG-6，fs_list_rhop）：
//   ① 旧固定 char json[65536] 栈缓冲无长度检查 → 条目数较多
//      （约 5000 个短名 / 约 330 个 200 字长名）时栈溢出（内存破坏）→ 改动态增长缓冲；
//   ② 旧实现文件名未做 JSON 转义 → POSIX 下含 " \ 控制字符的文件名产出非法
//      JSON → MoonBit 侧 @json.parse 失败静默返回 Ok([])（watcher 丢整目录）
//      → 改按 RFC 8259 最小集转义；
//   ③ 旧 Windows 分支宽字符 → UTF-8 固定 255 字节缓冲，截断长中文文件名
//      （255 宽字符 ≈ 765 UTF-8 字节 > 256）→ 按真实长度动态 sizing；
//   ④ 加固（非独立发现）：fs_stat / fs_exists / fs_remove 旧以 -1 长度调
//      MultiByteToWideChar，假设 FFI 入参 NUL 终止（潜在越界读）→ 改显式
//      传 MoonBit 侧真实长度并手工补 NUL。

#include <moonbit.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>

// ---------------------------------------------------------------------------
// 平台检测
// ---------------------------------------------------------------------------
#ifdef _WIN32
  #include <windows.h>
  #define PLATFORM_WINDOWS 1
  #define PLATFORM_POSIX   0
#else
  #include <sys/stat.h>
  #include <dirent.h>
  #include <unistd.h>
  #define PLATFORM_WINDOWS 0
  #define PLATFORM_POSIX   1
#endif

// ---------------------------------------------------------------------------
// 错误码约定
// ---------------------------------------------------------------------------
#define FS_OK          0
#define FS_ERR_NOTFOUND 1
#define FS_ERR_IO       2
#define FS_ERR_NOMEM    3

// ---------------------------------------------------------------------------
// fs_read_text: 读 UTF-8 文本文件
// ---------------------------------------------------------------------------
MOONBIT_FFI_EXPORT
moonbit_bytes_t moonbit_fs_read_text(moonbit_bytes_t path) {
  const char *path_str = (const char *)path;
  int32_t path_len = Moonbit_array_length(path);
  char path_buf[1024];

  if (!path_str || path_len <= 0) {
    return moonbit_make_bytes(0, 0);
  }
  if (path_len >= 1000) {
    return moonbit_make_bytes(0, 0);
  }
  memcpy(path_buf, path_str, path_len);
  path_buf[path_len] = '\0';

#if PLATFORM_WINDOWS
  // Windows: 宽字符 API 支持 Unicode 路径
  int wide_len = MultiByteToWideChar(CP_UTF8, 0, path_buf, path_len, NULL, 0);
  if (wide_len <= 0) return moonbit_make_bytes(0, 0);
  wchar_t *wide_path = (wchar_t *)malloc((wide_len + 1) * sizeof(wchar_t));
  if (!wide_path) return moonbit_make_bytes(0, 0);
  MultiByteToWideChar(CP_UTF8, 0, path_buf, path_len, wide_path, wide_len);
  wide_path[wide_len] = L'\0';

  FILE *f = _wfopen(wide_path, L"rb");
  free(wide_path);
  if (!f) {
    return moonbit_make_bytes(0, 0);
  }

  fseek(f, 0, SEEK_END);
  long file_size = ftell(f);
  fseek(f, 0, SEEK_SET);

  if (file_size <= 0) {
    fclose(f);
    return moonbit_make_bytes(0, 0);
  }

  moonbit_bytes_t result = moonbit_make_bytes(file_size, 0);
  if (!result) {
    fclose(f);
    return moonbit_make_bytes(0, 0);
  }

  size_t bytes_read = fread(result, 1, file_size, f);
  fclose(f);

  if ((long)bytes_read != file_size) {
    // 部分读取：截断结果
    (void)bytes_read;
  }
  return result;
#else
  // POSIX
  FILE *f = fopen(path_buf, "rb");
  if (!f) {
    return moonbit_make_bytes(0, 0);
  }

  fseek(f, 0, SEEK_END);
  long file_size = ftell(f);
  fseek(f, 0, SEEK_SET);

  if (file_size <= 0) {
    fclose(f);
    return moonbit_make_bytes(0, 0);
  }

  moonbit_bytes_t result = moonbit_make_bytes(file_size, 0);
  if (!result) {
    fclose(f);
    return moonbit_make_bytes(0, 0);
  }

  size_t bytes_read = fread(result, 1, file_size, f);
  fclose(f);

  if ((long)bytes_read != file_size) {
    (void)bytes_read;
  }
  return result;
#endif
}

// ---------------------------------------------------------------------------
// fs_write_atomic: 原子写文件（tmp + rename）
// Windows: MoveFileExW(MOVEFILE_REPLACE_EXISTING)
// POSIX:   rename()
// ---------------------------------------------------------------------------
MOONBIT_FFI_EXPORT
int32_t moonbit_fs_write_atomic(moonbit_bytes_t path, moonbit_bytes_t content) {
  const char *path_str = (const char *)path;
  int32_t path_len = Moonbit_array_length(path);
  const char *content_str = (const char *)content;
  int32_t content_len = Moonbit_array_length(content);
  char path_buf[1024];
  char tmp_buf[1032];

  if (!path_str || path_len <= 0) {
    return FS_ERR_IO;
  }
  if (path_len >= 1000) {
    return FS_ERR_IO;
  }
  memcpy(path_buf, path_str, path_len);
  path_buf[path_len] = '\0';

  // 构造临时文件名: path.tmp
  int tmp_len = snprintf(tmp_buf, sizeof(tmp_buf), "%s.tmp", path_buf);
  if (tmp_len <= 0 || (size_t)tmp_len >= sizeof(tmp_buf)) {
    return FS_ERR_IO;
  }

  // 确保父目录存在
  char dir_path[1024];
  int dir_len = snprintf(dir_path, sizeof(dir_path), "%s", path_buf);
  if (dir_len <= 0 || (size_t)dir_len >= sizeof(dir_path)) {
    return FS_ERR_IO;
  }
  // 找最后一个分隔符
  char *last_sep = NULL;
  for (int i = path_len - 1; i >= 0; i--) {
    if (path_buf[i] == '/' || path_buf[i] == '\\') {
      last_sep = &path_buf[i];
      break;
    }
  }
  if (last_sep != NULL) {
    int dlen = (int)(last_sep - path_buf);
    if (dlen > 0) {
      char parent_dir[1024];
      if (dlen >= 1024) return FS_ERR_IO;
      memcpy(parent_dir, path_buf, dlen);
      parent_dir[dlen] = '\0';

#if PLATFORM_WINDOWS
      // Windows: 创建目录（如果已存在则忽略错误）
      HANDLE h = CreateDirectoryW(NULL, NULL); // 占位，下面用宽字符
      (void)h;
      int wide_len = MultiByteToWideChar(CP_UTF8, 0, parent_dir, dlen, NULL, 0);
      if (wide_len > 0) {
        wchar_t *wd = (wchar_t *)malloc((wide_len + 1) * sizeof(wchar_t));
        if (wd) {
          MultiByteToWideChar(CP_UTF8, 0, parent_dir, dlen, wd, wide_len);
          wd[wide_len] = L'\0';
          if (!CreateDirectoryW(wd, NULL)) {
            DWORD err = GetLastError();
            if (err != ERROR_ALREADY_EXISTS) {
              free(wd);
              return FS_ERR_IO;
            }
          }
          free(wd);
        } else {
          return FS_ERR_NOMEM;
        }
      }
#else
      // POSIX: mkdir -p 风格（单层）
      struct stat st;
      if (stat(parent_dir, &st) != 0) {
        if (mkdir(parent_dir, 0755) != 0 && errno != EEXIST) {
          return FS_ERR_IO;
        }
      }
#endif
    }
  }

  // 写临时文件
#if PLATFORM_WINDOWS
  int wide_tmp_len = MultiByteToWideChar(CP_UTF8, 0, tmp_buf, tmp_len, NULL, 0);
  wchar_t *wide_tmp = (wchar_t *)malloc((wide_tmp_len + 1) * sizeof(wchar_t));
  if (!wide_tmp) return FS_ERR_NOMEM;
  MultiByteToWideChar(CP_UTF8, 0, tmp_buf, tmp_len, wide_tmp, wide_tmp_len);
  wide_tmp[wide_tmp_len] = L'\0';

  FILE *f = _wfopen(wide_tmp, L"wb");
  free(wide_tmp);
  if (!f) {
    return FS_ERR_IO;
  }

  if (content_len > 0) {
    size_t written = fwrite(content_str, 1, content_len, f);
    if ((int32_t)written != content_len) {
      fclose(f);
      _wremove(wide_tmp); // 清理失败的临时文件
      return FS_ERR_IO;
    }
  }
  fclose(f);

  // 原子 rename: MoveFileExW(MOVEFILE_REPLACE_EXISTING)
  int wide_path_len = MultiByteToWideChar(CP_UTF8, 0, path_buf, path_len, NULL, 0);
  wchar_t *wide_path = (wchar_t *)malloc((wide_path_len + 1) * sizeof(wchar_t));
  if (!wide_path) return FS_ERR_NOMEM;
  MultiByteToWideChar(CP_UTF8, 0, path_buf, path_len, wide_path, wide_path_len);
  wide_path[wide_path_len] = L'\0';

  // 重新构造宽字符 tmp 路径
  int wide_tmp2_len = MultiByteToWideChar(CP_UTF8, 0, tmp_buf, tmp_len, NULL, 0);
  wchar_t *wide_tmp2 = (wchar_t *)malloc((wide_tmp2_len + 1) * sizeof(wchar_t));
  if (!wide_tmp2) { free(wide_path); return FS_ERR_NOMEM; }
  MultiByteToWideChar(CP_UTF8, 0, tmp_buf, tmp_len, wide_tmp2, wide_tmp2_len);
  wide_tmp2[wide_tmp2_len] = L'\0';

  BOOL ok = MoveFileExW(wide_tmp2, wide_path, MOVEFILE_REPLACE_EXISTING);
  free(wide_path);
  free(wide_tmp2);
  if (!ok) {
    return FS_ERR_IO;
  }
  return FS_OK;
#else
  // POSIX
  FILE *f = fopen(tmp_buf, "wb");
  if (!f) {
    return FS_ERR_IO;
  }

  if (content_len > 0) {
    size_t written = fwrite(content_str, 1, content_len, f);
    if ((int32_t)written != content_len) {
      fclose(f);
      unlink(tmp_buf); // 清理失败的临时文件
      return FS_ERR_IO;
    }
  }
  fclose(f);

  // 原子 rename
  if (rename(tmp_buf, path_buf) != 0) {
    unlink(tmp_buf); // 清理
    return FS_ERR_IO;
  }
  return FS_OK;
#endif
}

// ---------------------------------------------------------------------------
// fs_list_rhop: 列目录下 *.rhop 文件（排除 .rhop.tmp）
// 返回 JSON 数组：["file1.rhop", "file2.rhop", ...]
//
// T0r166（2026-11-26）BUG-6 修复：
//   ① 动态增长缓冲（旧固定 char[65536] 栈缓冲溢出）；
//   ② 文件名 JSON 转义（旧无转义 → POSIX 特殊字符名产出非法 JSON，
//      MoonBit 侧 @json.parse 失败后静默 Ok([])，watcher 丢整目录）；
//   ③ Windows 宽字符→UTF-8 按真实长度动态 sizing（旧 255 字节固定缓冲
//      截断长中文文件名）。
// 语义保持：目录不存在 → 空字节（MoonBit 侧再经 fs_stat 判「不存在」）；
// 目录存在但无 .rhop 文件 → "[]" → MoonBit 侧 Ok([])。
// ---------------------------------------------------------------------------

// ---- JSON 缓冲（动态增长）----
typedef struct {
  char *buf;
  int len;
  int cap;
} list_jbuf_t;

static int jbuf_reserve(list_jbuf_t *jb, int need) {
  if (jb->len + need + 1 <= jb->cap) return 0;
  // cap 可能为 0（零初始化）：倍增从非零基数起步，否则 ncap*=2 恒 0 死循环
  int ncap = (jb->cap > 0) ? jb->cap : 64;
  while (ncap < jb->len + need + 1) ncap *= 2;
  char *nb = (char *)realloc(jb->buf, ncap);
  if (!nb) return -1;
  jb->buf = nb;
  jb->cap = ncap;
  return 0;
}

static int jbuf_append(list_jbuf_t *jb, const char *s, int n) {
  if (jbuf_reserve(jb, n) < 0) return -1;
  memcpy(jb->buf + jb->len, s, n);
  jb->len += n;
  return 0;
}

// JSON 字符串转义（RFC 8259 最小集： " → \"、\ → \\、控制字符 → \u00XX）
static int jbuf_append_escaped(list_jbuf_t *jb, const char *s, int n) {
  for (int i = 0; i < n; i++) {
    unsigned char c = (unsigned char)s[i];
    if (c == '"') {
      if (jbuf_append(jb, "\\\"", 2) < 0) return -1;
    } else if (c == '\\') {
      if (jbuf_append(jb, "\\\\", 2) < 0) return -1;
    } else if (c < 0x20) {
      char esc[8];
      int elen = snprintf(esc, sizeof(esc), "\\u%04x", (unsigned int)c);
      if (elen <= 0 || elen > (int)sizeof(esc)) return -1;
      if (jbuf_append(jb, esc, elen) < 0) return -1;
    } else {
      if (jbuf_append(jb, (const char *)&c, 1) < 0) return -1;
    }
  }
  return 0;
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t moonbit_fs_list_rhop(moonbit_bytes_t dir) {
  const char *dir_str = (const char *)dir;
  int32_t dir_len = Moonbit_array_length(dir);
  char dir_path[1024];

  if (!dir_str || dir_len <= 0) {
    return moonbit_make_bytes(0, 0);
  }
  if (dir_len >= 1000) {
    return moonbit_make_bytes(0, 0);
  }
  memcpy(dir_path, dir_str, dir_len);
  dir_path[dir_len] = '\0';

  list_jbuf_t jb = {0};
  jb.buf = (char *)malloc(4096);
  if (!jb.buf) return moonbit_make_bytes(0, 0);
  jb.cap = 4096;

  int ok = (jbuf_append(&jb, "[", 1) == 0);
  int first = 1;

#if PLATFORM_WINDOWS
  int wide_dir_len = MultiByteToWideChar(CP_UTF8, 0, dir_path, dir_len, NULL, 0);
  if (wide_dir_len <= 0) {
    free(jb.buf);
    return moonbit_make_bytes(0, 0);
  }
  wchar_t *wide_dir = (wchar_t *)malloc((wide_dir_len + 1) * sizeof(wchar_t));
  if (!wide_dir) {
    free(jb.buf);
    return moonbit_make_bytes(0, 0);
  }
  MultiByteToWideChar(CP_UTF8, 0, dir_path, dir_len, wide_dir, wide_dir_len);
  wide_dir[wide_dir_len] = L'\0';

  wchar_t search_path[1024];
  swprintf(search_path, 1024, L"%s\\*.rhop", wide_dir);
  free(wide_dir);

  WIN32_FIND_DATAW find_data;
  HANDLE hFind = FindFirstFileW(search_path, &find_data);
  if (hFind != INVALID_HANDLE_VALUE) {
    do {
      const wchar_t *fname = find_data.cFileName;
      int fname_len = (int)wcslen(fname);
      if (fname_len < 5) continue;  // 跳过 "." 和 ".."
      // 排除 .rhop.tmp
      if (fname_len >= 9 && wcscmp(fname + fname_len - 9, L".rhop.tmp") == 0) continue;
      // 只保留 .rhop 后缀
      if (fname_len >= 5 && wcscmp(fname + fname_len - 5, L".rhop") == 0) {
        // BUG-6③：按真实长度动态 sizing（旧固定 255 字节缓冲截断长中文名）
        int utf8_len = WideCharToMultiByte(CP_UTF8, 0, fname, fname_len, NULL, 0, NULL, NULL);
        if (utf8_len <= 0) continue;
        char *utf8_name = (char *)malloc(utf8_len + 1);
        if (!utf8_name) { ok = 0; break; }
        WideCharToMultiByte(CP_UTF8, 0, fname, fname_len, utf8_name, utf8_len, NULL, NULL);
        utf8_name[utf8_len] = '\0';
        // BUG-6②：JSON 转义（旧无转义）
        if (ok && !first) { if (jbuf_append(&jb, ",", 1) < 0) ok = 0; }
        if (ok && jbuf_append(&jb, "\"", 1) < 0) ok = 0;
        if (ok && jbuf_append_escaped(&jb, utf8_name, utf8_len) < 0) ok = 0;
        if (ok && jbuf_append(&jb, "\"", 1) < 0) ok = 0;
        if (ok) first = 0;
        free(utf8_name);
      }
    } while (ok && FindNextFileW(hFind, &find_data));
    FindClose(hFind);
  }
#else
  DIR *dirp = opendir(dir_path);
  if (dirp) {
    struct dirent *entry;
    while (ok && (entry = readdir(dirp)) != NULL) {
      const char *fname = entry->d_name;
      int fname_len = (int)strlen(fname);
      if (fname_len < 5) continue;  // 跳过 "." 和 ".."
      // 排除 .rhop.tmp
      if (fname_len >= 9 && strcmp(fname + fname_len - 9, ".rhop.tmp") == 0) continue;
      // 只保留 .rhop 后缀
      if (fname_len >= 5 && strcmp(fname + fname_len - 5, ".rhop") == 0) {
        if (!first) { if (jbuf_append(&jb, ",", 1) < 0) { ok = 0; break; } }
        if (jbuf_append(&jb, "\"", 1) < 0) { ok = 0; break; }
        // BUG-6②：JSON 转义（旧无转义）
        if (jbuf_append_escaped(&jb, fname, fname_len) < 0) { ok = 0; break; }
        if (jbuf_append(&jb, "\"", 1) < 0) { ok = 0; break; }
        first = 0;
      }
    }
    closedir(dirp);
  }
#endif

  moonbit_bytes_t result = moonbit_make_bytes(0, 0);
  if (ok) {
    if (jbuf_append(&jb, "]", 1) == 0) {
      result = moonbit_make_bytes(jb.len, 0);
      if (result) {
        memcpy(result, jb.buf, jb.len);
      } else {
        result = moonbit_make_bytes(0, 0);
      }
    }
  }
  free(jb.buf);
  return result;
}

// ---------------------------------------------------------------------------
// fs_stat: 获取文件修改时间和大小
// 返回：0 成功，非 0 错误码
// mtime_ns 和 size 通过指针输出
// ---------------------------------------------------------------------------
MOONBIT_FFI_EXPORT
int32_t moonbit_fs_stat(moonbit_bytes_t path, moonbit_bytes_t mtime_ns, moonbit_bytes_t size) {
  const char *path_str = (const char *)path;
  int32_t path_len = Moonbit_array_length(path);
  char path_buf[1024];

  if (!path_str || path_len <= 0) {
    return FS_ERR_NOTFOUND;
  }
  if (path_len >= 1000) {
    return FS_ERR_NOTFOUND;
  }
  memcpy(path_buf, path_str, path_len);
  path_buf[path_len] = '\0';

#if PLATFORM_WINDOWS
  // Windows: 宽字符 API
  // BUG-6④：显式传 path_len（旧 -1 依赖 NUL 终止假设）
  int wide_len = MultiByteToWideChar(CP_UTF8, 0, path_str, path_len, NULL, 0);
  if (wide_len <= 0) return FS_ERR_IO;
  wchar_t *wide_path = (wchar_t *)malloc((wide_len + 1) * sizeof(wchar_t));
  if (!wide_path) return FS_ERR_NOMEM;
  MultiByteToWideChar(CP_UTF8, 0, path_str, path_len, wide_path, wide_len);
  wide_path[wide_len] = L'\0';

  FILETIME creation, access, modification;
  WIN32_FILE_ATTRIBUTE_DATA fad;
  BOOL ok = GetFileAttributesExW(wide_path, GetFileExInfoStandard, &fad);
  if (!ok) {
    free(wide_path);
    return FS_ERR_NOTFOUND;
  }
  // 从 fad 获取 FILETIME
  ok = GetFileTime(NULL, &creation, &access, &modification);
  (void)ok;
  (void)creation;
  (void)access;

  // 使用 fad 的修改时间
  // WIN32_FILE_ATTRIBUTE_DATA 没有 FILETIME，需要用 BY_HANDLE_FILE_INFORMATION
  HANDLE hFile = CreateFileW(wide_path, 0, FILE_SHARE_READ, NULL, OPEN_EXISTING, 0, NULL);
  if (hFile == INVALID_HANDLE_VALUE) {
    free(wide_path);
    return FS_ERR_NOTFOUND;
  }
  BY_HANDLE_FILE_INFORMATION bfi;
  if (!GetFileInformationByHandle(hFile, &bfi)) {
    CloseHandle(hFile);
    free(wide_path);
    return FS_ERR_IO;
  }
  CloseHandle(hFile);
  free(wide_path);

  // FILETIME → Unix 纳秒
  ULARGE_INTEGER ft;
  ft.LowPart = bfi.ftLastWriteTime.dwLowDateTime;
  ft.HighPart = bfi.ftLastWriteTime.dwHighDateTime;
  // Windows FILETIME 是 100ns 间隔，从 1601-01-01 开始
  // Unix 时间戳从 1970-01-01 开始，差值 11644473600 秒
  int64_t unix_ns = (int64_t)(ft.QuadPart / 100) - 116444736000000000LL;

  *(int64_t *)mtime_ns = unix_ns;
  *(int64_t *)size = (int64_t)bfi.nFileSizeHigh << 32 | (int64_t)bfi.nFileSizeLow;
  return FS_OK;
#else
  struct stat st;
  if (stat(path_buf, &st) != 0) {
    return FS_ERR_NOTFOUND;
  }
  // 使用 st_mtim（纳秒精度）
  // BUG-6⑤：原代码 st.st_mtv_sec 为不存在的字段（笔误），POSIX 分支无法编译
  // → 改 st.st_mtim.tv_sec（glibc/WSL 口径）
  int64_t mtime = (int64_t)st.st_mtim.tv_sec * 1000000000LL + (int64_t)st.st_mtim.tv_nsec;
  *(int64_t *)mtime_ns = mtime;
  *(int64_t *)size = (int64_t)st.st_size;
  return FS_OK;
#endif
}

// ---------------------------------------------------------------------------
// fs_exists: 检查文件是否存在
// 返回：1 存在，0 不存在，-1 错误
// ---------------------------------------------------------------------------
MOONBIT_FFI_EXPORT
int32_t moonbit_fs_exists(moonbit_bytes_t path) {
  const char *path_str = (const char *)path;
  int32_t path_len = Moonbit_array_length(path);
  char path_buf[1024];

  if (!path_str || path_len <= 0) {
    return 0;
  }
  if (path_len >= 1000) {
    return 0;
  }
  memcpy(path_buf, path_str, path_len);
  path_buf[path_len] = '\0';

#if PLATFORM_WINDOWS
  int wide_len = MultiByteToWideChar(CP_UTF8, 0, path_str, path_len, NULL, 0);  // BUG-6④
  if (wide_len <= 0) return 0;
  wchar_t *wide_path = (wchar_t *)malloc((wide_len + 1) * sizeof(wchar_t));
  if (!wide_path) return -1;
  MultiByteToWideChar(CP_UTF8, 0, path_str, path_len, wide_path, wide_len);
  wide_path[wide_len] = L'\0';

  DWORD attrs = GetFileAttributesW(wide_path);
  free(wide_path);
  if (attrs == INVALID_FILE_ATTRIBUTES) {
    return 0;
  }
  return 1;
#else
  struct stat st;
  if (stat(path_buf, &st) != 0) {
    return 0;
  }
  return 1;
#endif
}

// ---------------------------------------------------------------------------
// fs_remove: 删除文件
// 返回：0 成功，非 0 错误码
// ---------------------------------------------------------------------------
MOONBIT_FFI_EXPORT
int32_t moonbit_fs_remove(moonbit_bytes_t path) {
  const char *path_str = (const char *)path;
  int32_t path_len = Moonbit_array_length(path);
  char path_buf[1024];

  if (!path_str || path_len <= 0) {
    return FS_ERR_IO;
  }
  if (path_len >= 1000) {
    return FS_ERR_IO;
  }
  memcpy(path_buf, path_str, path_len);
  path_buf[path_len] = '\0';

#if PLATFORM_WINDOWS
  int wide_len = MultiByteToWideChar(CP_UTF8, 0, path_str, path_len, NULL, 0);  // BUG-6④
  if (wide_len <= 0) return FS_ERR_IO;
  wchar_t *wide_path = (wchar_t *)malloc((wide_len + 1) * sizeof(wchar_t));
  if (!wide_path) return FS_ERR_NOMEM;
  MultiByteToWideChar(CP_UTF8, 0, path_str, path_len, wide_path, wide_len);
  wide_path[wide_len] = L'\0';

  BOOL ok = DeleteFileW(wide_path);
  free(wide_path);
  if (!ok) {
    DWORD err = GetLastError();
    if (err == ERROR_FILE_NOT_FOUND) {
      return FS_ERR_NOTFOUND;
    }
    return FS_ERR_IO;
  }
  return FS_OK;
#else
  if (unlink(path_buf) != 0) {
    if (errno == ENOENT) {
      return FS_ERR_NOTFOUND;
    }
    return FS_ERR_IO;
  }
  return FS_OK;
#endif
}

// ---------------------------------------------------------------------------
// moonbit_sleep_ms: 睡眠指定毫秒数
// ---------------------------------------------------------------------------
MOONBIT_FFI_EXPORT
void moonbit_sleep_ms(int32_t ms) {
#if PLATFORM_WINDOWS
  Sleep((DWORD)ms);
#else
  usleep((useconds_t)ms * 1000);
#endif
}
