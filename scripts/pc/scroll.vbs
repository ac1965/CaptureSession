' scroll.vbs - send PageDown to the foreground window at a fixed interval.
' Fallback when PowerShell is not available. Double-click to run.
' To stop: end wscript.exe in Task Manager.
' Edit the three values below before running.
' (Keep this file ASCII only: wscript reads it as ANSI, not UTF-8.)

Const START_DELAY_MS = 10000   ' D: wait before the first PageDown (ms)
Const INTERVAL_MS = 5000       ' T: interval between PageDown (ms)
Const COUNT = 49               ' N: number of PageDown = pages - 1

Set ws = CreateObject("WScript.Shell")
WScript.Sleep START_DELAY_MS
For i = 1 To COUNT
    ws.SendKeys "{PGDN}"
    WScript.Sleep INTERVAL_MS
Next
