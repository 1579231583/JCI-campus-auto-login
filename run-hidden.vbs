' run-hidden.vbs - launch campus-login.ps1 with no visible console window
Set fso = CreateObject("Scripting.FileSystemObject")
scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File """ & scriptDir & "\campus-login.ps1"""
Set sh = CreateObject("WScript.Shell")
sh.Run cmd, 0, False
