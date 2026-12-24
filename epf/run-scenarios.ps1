param(
    [Parameter(Mandatory=$true)][string]$DbPath,
    [Parameter(Mandatory=$true)][string]$EpfPath,
    [Parameter(Mandatory=$true)][string]$Login,
    [Parameter(Mandatory=$true)][string]$Params,
    [Parameter(Mandatory=$true)][string]$OutLog,
    [int]$TimeoutSec = 240,
    [string]$V8Name = "1cv8c.exe"
)

$ErrorActionPreference = "Continue"
$V8   = "C:\Program Files (x86)\1cv8\8.3.27.1786\bin\$V8Name"
$ROOT = Split-Path -Parent $PSScriptRoot

if (-not (Test-Path $DbPath)) { Write-Output "RESULT: ERROR db not found"; exit 1 }
if (-not (Test-Path $EpfPath)) { Write-Output "RESULT: ERROR epf not found"; exit 1 }
if (Test-Path $OutLog) { Remove-Item $OutLog -Force -ErrorAction SilentlyContinue }

Get-Process 1cv8* -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 700

$start = Get-Date
$dumpsBefore = @(Get-ChildItem "$ROOT\*.zip" -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name)

$ProcBase = [IO.Path]::GetFileNameWithoutExtension($V8)
$job = Start-Job -ArgumentList $ProcBase -ScriptBlock {
    param($ProcBase)
    Add-Type @"
using System;using System.Text;using System.Collections.Generic;using System.Text.RegularExpressions;using System.Runtime.InteropServices;
public class W {
 public delegate bool CB(IntPtr h,IntPtr l);
 [DllImport("user32.dll")] public static extern bool EnumWindows(CB cb,IntPtr l);
 [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr h,CB cb,IntPtr l);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h,StringBuilder s,int n);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h,StringBuilder s,int n);
 [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
 [DllImport("user32.dll")] public static extern IntPtr PostMessage(IntPtr h,uint m,IntPtr w,IntPtr l);
 public static List<IntPtr> Dialogs(){
   var r=new List<IntPtr>();
   var re=new Regex("^1[\u0421C]:\u041f\u0440\u0435\u0434\u043f\u0440\u0438\u044f\u0442\u0438\u0435$");
   EnumWindows(delegate(IntPtr h,IntPtr l){
     if(!IsWindowVisible(h)) return true;
     var t=new StringBuilder(512); GetWindowText(h,t,512);
     var c=new StringBuilder(256); GetClassName(h,c,256);
     if(re.IsMatch(t.ToString()) && c.ToString()=="V8NewLocalFrameBaseWnd"){ r.Add(h); }
     return true;},IntPtr.Zero);
   return r;
 }
 public static void Dismiss(IntPtr h){
   EnumChildWindows(h,delegate(IntPtr ch,IntPtr l){
     var cc=new StringBuilder(256); GetClassName(ch,cc,256);
     var ct=new StringBuilder(512); GetWindowText(ch,ct,512);
     if(cc.ToString()=="Button" && IsWindowVisible(ch)){
       var txt=ct.ToString().Trim();
       if(txt=="OK"||txt=="\u041e\u041a"||txt=="\u0414\u0430"||txt=="Yes"){
         PostMessage(ch,0x00F5,IntPtr.Zero,IntPtr.Zero);
       }
     }
     return true;},IntPtr.Zero);
   PostMessage(h,0x0111,(IntPtr)1,IntPtr.Zero);
   PostMessage(h,0x0100,(IntPtr)0x0D,(IntPtr)0x001C0001);
   PostMessage(h,0x0101,(IntPtr)0x0D,(IntPtr)0xC01C0001);
 }
}
"@
    while ($true) {
        $p = Get-Process $ProcBase -ErrorAction SilentlyContinue
        if (-not $p) { break }
        try { foreach ($h in [W]::Dialogs()) { [W]::Dismiss($h) } } catch {}
        Start-Sleep -Milliseconds 700
    }
}

$argLine = "/F `"$DbPath`" /N `"$Login`" /P `"`" /Execute `"$EpfPath`" /C `"$Params`" /Out `"$OutLog`" /DisableStartupDialogs /Exit"
Write-Output "CMD: $V8 $argLine"
$proc = Start-Process -FilePath $V8 -ArgumentList $argLine -PassThru
Write-Output "PROC: $($proc.ProcessName) pid=$($proc.Id)"

$exited = $proc.WaitForExit($TimeoutSec * 1000)
if ($exited) { $exitCode = $proc.ExitCode } else { $exitCode = "TIMEOUT" }

Stop-Job $job -ErrorAction SilentlyContinue
Remove-Job $job -Force -ErrorAction SilentlyContinue
Get-Process 1cv8* -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 500

$elapsed = [int]((Get-Date) - $start).TotalSeconds
$dumpsAfter = @(Get-ChildItem "$ROOT\*.zip" -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name)
$newDumps = @($dumpsAfter | Where-Object { $dumpsBefore -notcontains $_ })
$leftover = @(Get-Process 1cv8* -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Id)
$logExists = Test-Path $OutLog
$logLen = 0
if ($logExists) { $logLen = (Get-Item $OutLog).Length }

Write-Output "RESULT: login=$Login exit=$exitCode seconds=$elapsed logExists=$logExists logLen=$logLen newDumps=[$($newDumps -join ';')] leftovers=[$($leftover -join ',')]"
