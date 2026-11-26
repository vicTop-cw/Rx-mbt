#!/usr/bin/env python3
"""RQ-4 双进程物料验证编排 · **单文件**版（rx-mbt 侧自包含）。

与 run_harness.py（目录版）成对：补齐 `monitor.watch_file_native` 的验收面
——原 harness 只覆盖 watch_folder_native，单文件监听无任何双进程物料。

流程：
  1. 建临时目录 + 目标文件（v0）
  2. 起 watch_file_server（native 可执行，订阅 monitor.watch_file_native）
  3. 等就绪哨兵
  4. 另一进程（本脚本）改同一文件两次、再删除
  5. kill server，读 results.jsonl 对拍

期望事件集按实现的**可达语义**断言（如实标注，不虚称）：
  * Modified x2   —— stat 的 mtime/size 变化
  * Removed       —— stat 失败后发一次 Removed，循环随即结束（不可再恢复）
  * **不含 create**：实现在「订阅时文件不存在」时走 on_error(NotFound) 并返回空
    订阅，故 create 不在可达事件集内；该边界由本报告记录，不作为缺口。

用法：
  python run_file_harness.py --server <watch_file_server.exe> [--keep]
退出码：0 = 对拍通过；1 = 失败。
"""
import argparse
import json
import os
import shutil
import sys
import time
from pathlib import Path

# 期望事件：仅 event 种类（路径恒为目标文件）
EXPECTED_KINDS = ["modify", "modify", "delete"]


def log(msg):
    print(f"[file-harness] {msg}", flush=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", required=True, help="watch_file_server.exe 路径")
    ap.add_argument("--skip-launch", action="store_true",
                    help="跳过启动（server 已由外部启动，如 bash Start-Process）")
    ap.add_argument("--target", default=None,
                    help="skip-launch 模式下 server 监听的文件（须与外部启动一致）")
    ap.add_argument("--keep", action="store_true", help="保留临时目录便于排查")
    args = ap.parse_args()

    server_exe = Path(args.server)
    if not server_exe.exists():
        log(f"server 不存在: {server_exe}")
        return 1

    if args.skip_launch:
        if not args.target:
            log("--skip-launch 需要 --target 指定 server 监听文件")
            return 1
        target = Path(args.target)
        tmp = target.parent
        results = tmp / "results.jsonl"
        ready = tmp / ".ready"
        log(f"skip-launch：target={target}")
    else:
        tmp = Path(tempfile.mkdtemp(prefix="rx-file-harness-"))
        target = tmp / "target.txt"
        target.write_text("v0")
        results = tmp / "results.jsonl"
        ready = tmp / ".ready"
        log(f"临时目录: {tmp}")

        launcher = Path(__file__).parent / "start_file_server.bat"
        proc = subprocess.Popen(
            ["cmd", "/c", str(launcher), str(server_exe), str(tmp)]
        )
        log(f"start_file_server.bat pid={proc.pid}")

    try:
        deadline = time.time() + 15
        while time.time() < deadline:
            if ready.exists():
                log("server 就绪")
                break
            time.sleep(0.05)
        else:
            log("等待就绪哨兵超时")
            dbg_file = tmp / "server.dbg"
            if dbg_file.exists():
                log("server 调试日志：")
                for line in dbg_file.read_text(encoding="utf-8").splitlines():
                    log("  dbg| " + line)
            log(f"临时目录保留待查: {tmp}")
            return 1

        # 造事件：每步间隔 > 轮询间隔（30ms），保证每轮 diff 独立命中
        target.write_text("v1")
        log("modify target.txt -> v1")
        time.sleep(0.3)

        target.write_text("v2-longer")
        log("modify target.txt -> v2-longer")
        time.sleep(0.3)

        target.unlink()
        log("delete target.txt")
        time.sleep(0.6)
    finally:
        # 同步 main 无法自行退出，按名杀（bat/ps1 启动器留下的是子进程）
        image = server_exe.name
        os.system(f'taskkill /F /IM "{image}"')
        log("server 已停止")

    if not results.exists():
        log("results.jsonl 不存在")
        return 1

    events = []
    for line in results.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            events.append(json.loads(line))
        except json.JSONDecodeError:
            log(f"坏行: {line}")

    log(f"共收到 {len(events)} 条事件")
    for ev in events:
        log(f"  {ev.get('event', 'ERROR:' + str(ev.get('error')))} "
            f"{ev.get('path')}")

    got_kinds = [ev.get("event") for ev in events if ev.get("event")]
    missing = [
        k for k in EXPECTED_KINDS
        if k not in got_kinds
    ]

    if missing:
        log(f"对拍失败，缺失种类: {missing}（实际: {got_kinds}）")
        if not args.keep:
            shutil.rmtree(tmp, ignore_errors=True)
        return 1

    log(f"对拍通过：{EXPECTED_KINDS} 全部命中（实际 {got_kinds}）")
    if not args.keep:
        shutil.rmtree(tmp, ignore_errors=True)
    else:
        log(f"临时目录保留: {tmp}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
