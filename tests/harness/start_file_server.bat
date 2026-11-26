@echo off
REM start_file_server.bat - single-file variant of the dual-process harness launcher
REM args: exe tmp_dir
REM Pair of start_server.bat: only --watch-dir becomes --file.
setlocal
set EXE=%1
set TMP=%2
set TARGET=%TMP%\target.txt
set RESULTS=%TMP%\results.jsonl
set READY=%TMP%\.ready
set DBG=%TMP%\server.dbg
set OUT=%TMP%\server.out
set ERR=%TMP%\server.err
if not exist "%TARGET%" echo v0> "%TARGET%"
powershell -NoProfile -Command "Start-Process -FilePath '%EXE%' -ArgumentList @('--file','%TARGET%','--results','%RESULTS%','--ready','%READY%','--stop-after','20','--poll-ms','30','--debug-log','%DBG%') -NoNewWindow -RedirectStandardOutput '%OUT%' -RedirectStandardError '%ERR%'"
endlocal
