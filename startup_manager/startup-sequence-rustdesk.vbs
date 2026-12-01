' startup-sequence.vbs — silent launcher, no console window
' Usage: double-click or place in shell:startup
'
' Launches background services in order with delays.
' All processes run hidden (window mode 0).

Dim shell : Set shell = CreateObject("Wscript.Shell")

' --- v2rayN ----------------------------------------------------------
shell.Run "E:\soft\magic\v2rayN-windows-64-SelfContained\v2rayN.exe", 0, False
WScript.Sleep 1000

' --- wsl-startup -----------------------------------------------------
shell.Run "wscript.exe ""E:\__work\__frequently\__ezAICompany\linux\wsl-maintenance\wsl-startup.vbs""", 0, False
WScript.Sleep 1000

' --- paperclip-daemon ------------------------------------------------
shell.Run "pwsh.exe -NoProfile -ExecutionPolicy Bypass -File ""E:\__work\__frequently\__ezAICompany\paperclip\src_op_js\paperclip-daemon-src.ps1"" -NoWait", 0, False

' --- RustDesk ---------------------------------------------------------
shell.Run "E:\soft\green\RustDesk\rustdesk.exe", 0, False

Set shell = Nothing
