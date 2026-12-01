Set ws = CreateObject("Wscript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")

Dim tmpFile
tmpFile = fso.GetSpecialFolder(2) & "\wsl_running_check.txt"

' Run wsl --list --running, capture to temp file
ws.Run "cmd /c wsl --list --running --quiet > """ & tmpFile & """", 0, True

Dim isRunning
isRunning = False
If fso.FileExists(tmpFile) Then
    Dim f, content
    Set f = fso.OpenTextFile(tmpFile, 1)
    If Not f.AtEndOfStream Then
        content = f.ReadAll()
        If InStr(content, "Ubuntu") > 0 Then
            isRunning = True
        End If
    End If
    f.Close
    fso.DeleteFile tmpFile
End If

If Not isRunning Then
    ws.Run "wsl", 0, False
End If
