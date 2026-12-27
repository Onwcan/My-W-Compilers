<#
.SYNOPSIS
  Runs a program in a console without a window, and presses Ctrl+C there later.

.DESCRIPTION
  Ctrl+C goes to every program of a console, so this needs one of its own: start it with
  CreateNoWindow. Exits with the program's exit code. The program gets the temporary folder
  in the variable MYWC_TMP, if there is one: Windows' C# compiler, which this script needs,
  can't use folders with every letter.

.PARAMETER Program
  Its arguments are in the variable MYWC_ARGUMENTS, because PowerShell would change them.

.PARAMETER Log
  Gets the program's output and error output, or an error of this script.

.PARAMETER Stop
  As soon as this file is there, Ctrl+C is pressed.
#>
param(
    [Parameter(Mandatory = $true)] [string] $Program,
    [Parameter(Mandatory = $true)] [string] $Log,
    [Parameter(Mandatory = $true)] [string] $Stop
)

$ErrorActionPreference = 'Stop'
trap {
    [IO.File]::WriteAllText($Log, "ctrl-c.ps1: $_")
    exit 1
}
Add-Type -TypeDefinition @'
using System; using System.Diagnostics; using System.IO; using System.Runtime.InteropServices;
public static class HiddenConsole {
    delegate bool Handler(uint key);
    static readonly Handler Ignore = key => true; // a field, so that it is never collected
    [DllImport("kernel32.dll")] static extern bool SetConsoleCtrlHandler(Handler handler, bool add);
    [DllImport("kernel32.dll")] static extern bool GenerateConsoleCtrlEvent(uint key, uint group);

    public static int Run(string program, string arguments, string log, string stop) {
        // The program gets Ctrl+C, even if whoever started this has turned it off.
        SetConsoleCtrlHandler(null, false);
        SetConsoleCtrlHandler(Ignore, true);
        using (var file = new StreamWriter(new FileStream(log, FileMode.Create, FileAccess.Write, FileShare.ReadWrite))) {
            file.AutoFlush = true;
            var start = new ProcessStartInfo(program, arguments) {
                UseShellExecute = false, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
                StandardOutputEncoding = new System.Text.UTF8Encoding(false), StandardErrorEncoding = new System.Text.UTF8Encoding(false) };
            var process = Process.Start(start);
            process.StandardInput.Close();
            DataReceivedEventHandler write = (sender, line) => { if (line.Data != null) lock (file) file.WriteLine(line.Data); };
            process.OutputDataReceived += write;
            process.ErrorDataReceived += write;
            process.BeginOutputReadLine();
            process.BeginErrorReadLine();
            var pressed = new Stopwatch();
            while (!process.WaitForExit(50)) {
                if (!pressed.IsRunning && File.Exists(stop)) { GenerateConsoleCtrlEvent(0, 0); pressed.Start(); }
                if (pressed.ElapsedMilliseconds > 15000) { process.Kill(); return 1000; }
            }
            process.WaitForExit();
            return process.ExitCode;
        }
    }
}
'@
if ($env:MYWC_TMP) { $env:TMP = $env:TEMP = $env:MYWC_TMP }
exit [HiddenConsole]::Run($Program, $env:MYWC_ARGUMENTS, $Log, $Stop)
