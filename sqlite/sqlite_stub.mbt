// ============================================================================
// sqlite_stub.mbt —— sqlite 包非 native 目标占位（js / wasm / wasm-gc）
//
// 本包真实实现（sqlite_native.mbt + stub.c）门控到 native。
// 非 native 目标无 SQLite 后端：当前没有任何非 native 消费者引用 @sqlite
// 符号（rhop / rhop_task 的 sqlite 消费面均为 #cfg(target="native") 门控），
// 本文件不定义任何符号，仅保证本包在全部目标可构建——否则跨目标包
// （rhop / rhop_task）的包级 import 会击穿 wasm/js 构建计划
// （"Selected backend 'wasm' is incompatible with the dependency graph"）。
//
// 若未来非 native 目标需要引用 @sqlite 符号：在此按仓内惯例补「可诊断
// 降级」实现（同签名、显式失败、不假装可用），与 fs_stubs_wasm.mbt /
// rhop_fs_native.mbt 的 #cfg(not(target="native")) 降级同口径。
// ============================================================================
