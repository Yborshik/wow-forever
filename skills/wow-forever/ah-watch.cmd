@echo off
rem WoW Forever AH watcher: refreshes auction data every hour. Close the window or press Ctrl+C to stop.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\collector\ah-watch.ps1" %*
if errorlevel 1 pause
