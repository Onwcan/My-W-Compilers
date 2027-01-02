; The installer. make-setup.ps1 compiles it and passes Version, Folder, FileList and Out.
; It installs for the current user only, so it needs no administrator. Version 7 of Inno
; Setup is needed, because older versions make 32-bit installers.

#define Name "My_W_Compilers"
; Windows and later installers recognize an installed version by this. Never change it.
#define Id "9E434CEA-F9F4-418B-A370-6D06F7F9900D"
; The texts of the checkboxes.
#define GccTask "Put gcc, g++, gdb and make on PATH too (the whole toolchain)"
#define UpdatesTask "Once a day, ask GitHub whether there is a new version"

[Setup]
AppId={{{#Id}}
AppName={#Name}
AppVersion={#Version}
AppPublisher=Onwcan (Onur Can Urhan)
AppPublisherURL=https://github.com/Onwcan/My-W-Compilers
AppSupportURL=https://github.com/Onwcan/My-W-Compilers/issues
AppUpdatesURL=https://github.com/Onwcan/My-W-Compilers/releases
AppCopyright=Copyright 2026 Onwcan (Onur Can Urhan). Apache License 2.0
VersionInfoVersion={#Version}
SetupArchitecture=x64
MinVersion=10.0.22000
PrivilegesRequired=lowest
DefaultDirName={userpf}\{#Name}
DisableProgramGroupPage=yes
UninstallDisplayName={#Name}
SetupMutex={#Name}_Setup
; mywc has this name while it runs. Setup asks the user to close it, instead of replacing
; half of the files.
AppMutex={#Name}_Running
ChangesEnvironment=yes
WizardStyle=modern dynamic
#ifdef Fast
Compression=lzma2/fast
#else
Compression=lzma2/ultra64
#endif
SolidCompression=yes
OutputDir={#Out}
; "mywc update" looks for this name (crates/mywc/src/update.rs).
OutputBaseFilename={#Name}-{#Version}-x64-setup

[Messages]
; Setup uses this text for a second Setup too.
SetupAppRunningError=%1 is still running, or a program that it started.%n%nPlease close it, then click OK to continue, or Cancel to exit.
UninstallAppRunningError=%1 is still running, or a program that it started.%n%nPlease close it, then click OK to continue, or Cancel to exit.
FinishedLabelNoIcons=[name] is installed.%n%nTerminals and editors that are open now don't know the new commands yet, so open a new one. Then try:%n%n    mywc run main.c

[Tasks]
Name: gcc; Description: "{#GccTask}"; GroupDescription: "The commands mywc and mywcpp work in every folder. They need nothing else. Optional:"; Flags: unchecked
; The same as PRIVACY.md says.
Name: updates; Description: "{#UpdatesTask}"; GroupDescription: "Updates. mywc only tells you about a new version. GitHub sees your internet address, as with every web page. mywc sends nothing about you, your PC or your programs."

[Files]
; install.ps1 is for the zip: it does what this installer does with PATH.
Source: "{#Folder}\*"; DestDir: "{app}"; Excludes: "\install.ps1"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#FileList}"; DestDir: "{app}\share"; DestName: "installed-files.txt"; Flags: ignoreversion

[Run]
Filename: "{app}\bin\mywc.exe"; Parameters: "doctor"; Description: "Check the setup now (mywc doctor)"; Flags: postinstall nowait skipifsilent
; The same as PRIVACY.md says. Later, the first project asks for it, or "mywc tools install".
Filename: "{app}\bin\mywc.exe"; Parameters: "tools install"; Description: "Download CMake and Ninja now, for projects with several files (54 MB, from GitHub)"; Flags: postinstall nowait skipifsilent unchecked; Check: ToolsAreMissing

[UninstallDelete]
; The programs that "mywc run" keeps, and CMake and Ninja if mywc has downloaded them.
Type: filesandordirs; Name: "{localappdata}\{#Name}"

[Code]
var
  OldFiles: TStringList;

function SetEnvironmentVariable(Name, Value: string): Boolean;
external 'SetEnvironmentVariableW@kernel32.dll stdcall';

function ExpandEnvironmentStrings(Source, Target: string; Size: Cardinal): Cardinal;
external 'ExpandEnvironmentStringsW@kernel32.dll stdcall';

function ToolsAreMissing: Boolean;
begin
  Result := not DirExists(ExpandConstant('{localappdata}\{#Name}\tools'));
end;

procedure InitializeWizard;
var
  State: Cardinal;
begin
  if RegQueryDWordValue(HKEY_LOCAL_MACHINE, 'SYSTEM\CurrentControlSet\Control\CI\Policy', 'VerifiedAndReputablePolicyState', State) and (State = 1) then
    CreateOutputMsgPage(wpWelcome, 'Smart App Control is on', 'Please read this before you install.',
      'Smart App Control blocks programs that aren''t signed, and nobody can predict which ones. ' +
      'The files in this installer aren''t signed, so parts of {#Name} may not start on this PC.' + #13#10#13#10 +
      'Better here: the version in the Microsoft Store. Microsoft signs it. To get it, close this installer ' +
      'and search for {#Name} in the Microsoft Store.' + #13#10#13#10 +
      'The programs that you build have no signature in either version, so Windows may still block some of ' +
      'them. Please don''t turn Smart App Control off just for that: it protects the whole PC.' + #13#10#13#10 +
      'You can install {#Name} here anyway. The command "mywc doctor" explains more.');
end;

{ The page "Ready to Install". Without this, it would repeat the long texts above the
  checkboxes too, and they don't fit on it. }
function UpdateReadyMemo(Space, NewLine, MemoUserInfoInfo, MemoDirInfo, MemoTypeInfo, MemoComponentsInfo, MemoGroupInfo, MemoTasksInfo: string): string;
var
  Tasks, Shown: string;
begin
  if WizardIsTaskSelected('gcc') then
    Tasks := Tasks + NewLine + Space + '{#GccTask}';
  if WizardIsTaskSelected('updates') then
    Tasks := Tasks + NewLine + Space + '{#UpdatesTask}';
  Result := MemoDirInfo;
  if (Result <> '') and (Tasks <> '') then
    Result := Result + NewLine + NewLine;
  if Tasks <> '' then
    Result := Result + SetupMessage(msgReadyMemoTasks) + Tasks;
  Shown := Result;
  StringChangeEx(Shown, NewLine, ' ', True);
  Log('Ready to Install shows: ' + Shown);
end;

{ The PATH of the whole PC. Windows searches it before the PATH of a user. %NAMES% in it are
  filled in. }
function SystemPath: string;
var
  Path: string;
  Size: Cardinal;
begin
  Result := '';
  if not RegQueryStringValue(HKEY_LOCAL_MACHINE, 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment', 'Path', Path) then
    exit;
  Size := ExpandEnvironmentStrings(Path, '', 0);
  if Size < 2 then
    exit;
  SetLength(Result, Size);
  ExpandEnvironmentStrings(Path, Result, Size);
  SetLength(Result, Size - 1);
end;

{ The first folder of a PATH that has this program. }
function FindFirstOnPath(const Path, Name: string): string;
var
  Entries: TArrayOfString;
  Folder: string;
  I: Integer;
begin
  Result := '';
  Entries := StringSplit(Path, [';'], stExcludeEmpty);
  for I := 0 to GetArrayLength(Entries) - 1 do begin
    Folder := RemoveBackslashUnlessRoot(RemoveQuotes(Trim(Entries[I])));
    if ((Copy(Folder, 2, 1) = ':') or (Copy(Folder, 1, 2) = '\\')) and FileExists(AddBackslash(Folder) + Name) then begin
      Result := Folder;
      exit;
    end;
  end;
end;

{ The checkbox for gcc can't do what it says if another compiler is on the PATH of the whole PC,
  so this tells the user which commands stay with it. "mywc doctor" explains the same. }
function NextButtonClick(CurPageID: Integer): Boolean;
var
  Names: TArrayOfString;
  Path, Folder, Others, Shown: string;
  I: Integer;
begin
  Result := True;
  if (CurPageID <> wpSelectTasks) or not WizardIsTaskSelected('gcc') then
    exit;
  Path := SystemPath;
  Names := StringSplit('gcc g++ gdb make', [' '], stAll);
  for I := 0 to GetArrayLength(Names) - 1 do begin
    Folder := FindFirstOnPath(Path, Names[I] + '.exe');
    if Folder <> '' then
      Others := Others + '    ' + Names[I] + ':  ' + Folder + #13#10;
  end;
  Shown := Others;
  StringChangeEx(Shown, #13#10, ' ', True);
  Log('Commands of others on the PATH of the whole PC: ' + Shown);
  if (Others <> '') and not WizardSilent then
    MsgBox('This PC has other programs with these names:' + #13#10#13#10 + Others + #13#10 +
      'These commands will still start them, because Windows searches the PATH of the whole PC before yours. ' +
      'Only an administrator can change that PATH.' + #13#10#13#10 +
      'mywc and mywcpp aren''t affected. They always use their own GCC.', mbInformation, MB_OK);
end;

{ Puts a folder in front of the user's PATH, or takes it out. Everything else in there stays
  exactly as it is, and so does a folder that is there already. }
procedure SetOnPath(const Folder: string; const Wanted: Boolean);
var
  Path, Rest: string;
  Entries: TArrayOfString;
  I: Integer;
  First, Found, Ok: Boolean;
begin
  if not RegQueryStringValue(HKEY_CURRENT_USER, 'Environment', 'Path', Path) then begin
    if RegValueExists(HKEY_CURRENT_USER, 'Environment', 'Path') then begin
      Log('The PATH of this user has an unknown type, so it stays as it is.');
      exit;
    end;
    Path := '';
  end;
  Entries := StringSplit(Path, [';'], stAll);
  Rest := '';
  First := True;
  Found := False;
  for I := 0 to GetArrayLength(Entries) - 1 do
    if PathSame(RemoveBackslashUnlessRoot(Entries[I]), Folder) then
      Found := True
    else begin
      if not First then
        Rest := Rest + ';';
      Rest := Rest + Entries[I];
      First := False;
    end;
  if Found = Wanted then
    exit;
  if not Wanted then
    Path := Rest
  else if Path = '' then
    Path := Folder
  else
    Path := Folder + ';' + Path;
  { This keeps the type of the value, which says whether %NAMES% in it are filled in. }
  if Path = '' then
    Ok := RegDeleteValue(HKEY_CURRENT_USER, 'Environment', 'Path')
  else
    Ok := RegWriteStringValue(HKEY_CURRENT_USER, 'Environment', 'Path', Path);
  if not Ok then
    SuppressibleMsgBox('The PATH of this user couldn''t be changed. Please change it yourself in Windows'' settings: ' +
      Folder, mbError, MB_OK, IDOK);
end;

{ Deletes what an older version installed and this one doesn't have. Files that the user added
  stay. }
procedure DeleteOldFiles;
var
  NewFiles: TStringList;
  App, Name, Folder: string;
  I: Integer;
begin
  App := ExpandConstant('{app}');
  NewFiles := TStringList.Create;
  try
    NewFiles.Sorted := True;
    NewFiles.LoadFromFile(App + '\share\installed-files.txt');
    for I := 0 to OldFiles.Count - 1 do
      if (OldFiles[I] <> '') and (NewFiles.IndexOf(OldFiles[I]) < 0) then begin
        Name := App + '\' + OldFiles[I];
        Log('Deleting a file of the older version: ' + Name);
        DeleteFile(Name);
        Folder := ExtractFileDir(Name);
        while (Length(Folder) > Length(App)) and RemoveDir(Folder) do
          Folder := ExtractFileDir(Folder);
      end;
  finally
    NewFiles.Free;
  end;
end;

{ "mywc update off" and "on" write and delete the same file. Without pages, nobody has chosen
  anything, so it stays as it is. }
procedure SetUpdateCheck;
var
  Folder: string;
begin
  if WizardSilent and (ExpandConstant('{param:TASKS|-}{param:MERGETASKS|-}') = '--') then
    exit;
  Folder := ExpandConstant('{localappdata}\{#Name}');
  ForceDirectories(Folder);
  if WizardIsTaskSelected('updates') then begin
    DeleteFile(Folder + '\update-check-off');
    { mywc doesn't need to explain it again. }
    if not FileExists(Folder + '\update-check') then
      SaveStringToFile(Folder + '\update-check', '', False);
  end else
    SaveStringToFile(Folder + '\update-check-off', '', False);
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  FileList: string;
begin
  if CurStep = ssInstall then begin
    OldFiles := TStringList.Create;
    FileList := ExpandConstant('{app}\share\installed-files.txt');
    if FileExists(FileList) then
      OldFiles.LoadFromFile(FileList);
  end else if CurStep = ssPostInstall then begin
    DeleteOldFiles;
    SetOnPath(ExpandConstant('{app}\toolchain\bin'), WizardIsTaskSelected('gcc'));
    SetOnPath(ExpandConstant('{app}\bin'), True);
    SetUpdateCheck;
    { For "mywc doctor" on the last page, which starts with the environment of this program. The
      folders have the same order as in a new terminal. }
    if WizardIsTaskSelected('gcc') then
      SetEnvironmentVariable('PATH', SystemPath + ExpandConstant(';{app}\toolchain\bin;{app}\bin;') + GetEnv('PATH'))
    else
      SetEnvironmentVariable('PATH', ExpandConstant('{app}\bin;') + GetEnv('PATH'));
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usPostUninstall then begin
    SetOnPath(ExpandConstant('{app}\toolchain\bin'), False);
    SetOnPath(ExpandConstant('{app}\bin'), False);
  end;
end;
