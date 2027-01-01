param(
    [switch]$BuildOnly,
    [string]$BuildSessionDirectory,
    [switch]$InitializeOnly,
    [switch]$Hosted,
    [switch]$BootstrapOnly
)

$ErrorActionPreference = "Stop"

$projectRoot = Split-Path -Parent $PSScriptRoot
$launcherScript = $MyInvocation.MyCommand.Path
$backgroundPath = Join-Path $PSScriptRoot "launcher\northernlab_launcher.png"
$applicationIcon = Join-Path $projectRoot "assets\ui\branding\releases\northernlab-logo-v1\northernlab-windows.ico"
$localEditorDirectory = Join-Path $PSScriptRoot ".local\godotsteam-editor"
$localGodot = Join-Path $localEditorDirectory "godot.exe"
$godotSteamDirectory = Join-Path $projectRoot "addons\godotsteam"
$outputDirectory = Join-Path $projectRoot "build\windows-dev"
$outputExecutable = Join-Path $outputDirectory "NorthernLab.exe"
$shortcutPath = Join-Path $projectRoot "NorthernLab.lnk"
$settingsDirectory = Join-Path $env:LOCALAPPDATA "NorthernLab"
$settingsPath = Join-Path $settingsDirectory "launcher_settings.json"
$mainMenuVideo = Join-Path $projectRoot "assets\ui\main_menu.ogv"
$buildLogDirectory = Join-Path $PSScriptRoot ".local\launcher-logs"


function Get-SteamLibraries {
    $libraries = @()
    $steamInstall = $null
    try {
        $steamInstall = Get-ItemPropertyValue `
            -Path "HKCU:\Software\Valve\Steam" `
            -Name "SteamPath" `
            -ErrorAction Stop
    }
    catch {
        Write-Verbose "Steam registry lookup unavailable. $($_.Exception.Message)"
    }

    if (-not [string]::IsNullOrWhiteSpace($steamInstall)) {
        $libraries += $steamInstall
        $libraryFile = Join-Path $steamInstall "steamapps\libraryfolders.vdf"
        if (Test-Path -LiteralPath $libraryFile) {
            foreach ($line in Get-Content -LiteralPath $libraryFile) {
                if ($line -match '"path"\s+"([^"]+)"') {
                    $libraries += ($Matches[1] -replace '\\\\', '\')
                }
            }
        }
    }

    return @($libraries | Select-Object -Unique)
}


function Find-SteamGodot {
    # A pinned development editor takes priority over Steam's auto-updated copy.
    if ($env:GODOT_DEV) {
        if (-not (Test-Path -LiteralPath $env:GODOT_DEV -PathType Leaf)) {
            throw "GODOT_DEV must point to a Godot executable: $env:GODOT_DEV"
        }
        return (Resolve-Path -LiteralPath $env:GODOT_DEV).Path
    }
    foreach ($steamLibrary in Get-SteamLibraries) {
        $candidate = Join-Path $steamLibrary (
            "steamapps\common\Godot Engine\godot.windows.opt.tools.64.exe"
        )
        if (Test-Path -LiteralPath $candidate) {
            return $candidate
        }
    }

    $runningGodot = Get-Process -ErrorAction SilentlyContinue |
        Where-Object { $_.ProcessName -like "godot*" -and $_.Path } |
        Select-Object -First 1
    if ($runningGodot) {
        return $runningGodot.Path
    }

    $godotCommand = Get-Command godot -ErrorAction SilentlyContinue
    if ($godotCommand) {
        return $godotCommand.Source
    }
    return $null
}


function Test-GitLfsPointer {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return $false
    }
    $item = Get-Item -LiteralPath $Path
    if ($item.Length -gt 1024) {
        return $false
    }
    $firstLine = Get-Content -LiteralPath $Path -TotalCount 1
    return $firstLine -eq "version https://git-lfs.github.com/spec/v1"
}


function Initialize-GitLfsAssets {
    $assetMissing = -not (Test-Path -LiteralPath $mainMenuVideo)
    $assetIsPointer = Test-GitLfsPointer $mainMenuVideo
    if (-not $assetMissing -and -not $assetIsPointer) {
        return
    }

    $gitDirectory = Join-Path $projectRoot ".git"
    if (-not (Test-Path -LiteralPath $gitDirectory)) {
        throw (
            "The menu video was not downloaded. This project must be " +
            "cloned with Git, not downloaded as a ZIP archive."
        )
    }

    $gitCommand = Get-Command git.exe -ErrorAction SilentlyContinue
    if (-not $gitCommand) {
        throw (
            "Git was not found. Install Git for Windows with Git LFS, " +
            "then run northern_lab.cmd again."
        )
    }

    New-Item -ItemType Directory -Path $buildLogDirectory -Force | Out-Null
    Invoke-GodotBuildStep -PlainArguments -Name 'git_lfs_version' -TimeoutSeconds 30 -Executable $gitCommand.Source -Arguments @('lfs', 'version')
    Invoke-GodotBuildStep -PlainArguments -Name 'git_lfs_install' -TimeoutSeconds 30 -Executable $gitCommand.Source -Arguments @('-C', "`"$projectRoot`"", 'lfs', 'install', '--local')
    Invoke-GodotBuildStep -PlainArguments -Name 'git_lfs_pull' -TimeoutSeconds 600 -Executable $gitCommand.Source -Arguments @('-C', "`"$projectRoot`"", 'lfs', 'pull', '--include=assets/ui/main_menu.ogv')

    if (
        -not (Test-Path -LiteralPath $mainMenuVideo) -or
        (Test-GitLfsPointer $mainMenuVideo)
    ) {
        throw (
            "Git LFS finished without downloading assets/ui/main_menu.ogv. " +
            "Check repository access and try again."
        )
    }
}


function Get-RuntimeFileHash {
    param([string]$Path)

    $algorithm = [System.Security.Cryptography.SHA256]::Create()
    $stream = $null
    try {
        $stream = [System.IO.File]::OpenRead($Path)
        return [System.Convert]::ToBase64String($algorithm.ComputeHash($stream))
    }
    finally {
        if ($null -ne $stream) { $stream.Dispose() }
        $algorithm.Dispose()
    }
}


function Copy-LocalRuntimeFile {
    param([string]$Source, [string]$Destination)

    if (Test-Path -LiteralPath $Destination) {
        if ((Get-Item -LiteralPath $Source).Length -eq (Get-Item -LiteralPath $Destination).Length -and
            (Get-RuntimeFileHash $Source) -eq (Get-RuntimeFileHash $Destination)) {
            # Loaded runtime files can be read but Windows forbids overwriting them.
            return
        }
    }

    $pending = $Destination + '.pending-' + [guid]::NewGuid().ToString('N')
    try {
        Copy-Item -LiteralPath $Source -Destination $pending
        if (Test-Path -LiteralPath $Destination) {
            # Atomic replacement keeps the existing file intact if it is in use.
            [System.IO.File]::Replace($pending, $Destination, [NullString]::Value)
        }
        else {
            [System.IO.File]::Move($pending, $Destination)
        }
    }
    catch {
        throw "Cannot update $Destination. Close Godot or the test process using this runtime, then retry. Existing runtime files have been kept. $($_.Exception.Message)"
    }
    finally {
        if (Test-Path -LiteralPath $pending) {
            Remove-Item -LiteralPath $pending -Force
        }
    }
}


function Initialize-LocalGodot {
    $requiredFiles = @(
        (Join-Path $godotSteamDirectory "godotsteam.gdextension"),
        (Join-Path $godotSteamDirectory "win64\libgodotsteam.windows.template_debug.x86_64.dll"),
        (Join-Path $godotSteamDirectory "win64\libgodotsteam.windows.template_release.x86_64.dll"),
        (Join-Path $godotSteamDirectory "win64\steam_api64.dll")
    )
    $missingFiles = @(
        $requiredFiles | Where-Object { -not (Test-Path -LiteralPath $_) }
    )
    if ($missingFiles.Count -gt 0) {
        throw "GodotSteam incomplete. Missing: $($missingFiles -join '; ')"
    }

    $sourceGodot = Find-SteamGodot
    if ([string]::IsNullOrWhiteSpace($sourceGodot)) {
        if (Test-Path -LiteralPath $localGodot) {
            return
        }
        throw "Godot was not found. Install it through Steam or add it to PATH."
    }

    New-Item -ItemType Directory -Path $localEditorDirectory -Force | Out-Null
    $resolvedSource = (Resolve-Path -LiteralPath $sourceGodot).Path
    $resolvedLocal = $localGodot
    if (Test-Path -LiteralPath $localGodot) {
        $resolvedLocal = (Resolve-Path -LiteralPath $localGodot).Path
    }
    if ($resolvedSource -ne $resolvedLocal) {
        Copy-LocalRuntimeFile -Source $resolvedSource -Destination $localGodot
    }

    Copy-LocalRuntimeFile `
        -Source (Join-Path $godotSteamDirectory "win64\steam_api64.dll") `
        -Destination (Join-Path $localEditorDirectory "steam_api64.dll")
}


function Initialize-ExportTemplate {
    New-Item -ItemType Directory -Path $buildLogDirectory -Force | Out-Null
    Invoke-GodotBuildStep -Name 'version' -TimeoutSeconds 30 -Arguments @('--version') -OutputCallback {}
    $versionOutput = (Get-Content -LiteralPath (Join-Path $buildLogDirectory 'version.stdout.log') -Encoding UTF8 | Select-Object -First 1).Trim()
    if ($versionOutput -notmatch '^(\d+\.\d+(?:\.\d+)?\.stable)(?:\.|$)') {
        throw "Cannot determine Godot template version from: $versionOutput"
    }

    $templateVersion = $Matches[1]
    $templateFileName = "windows_debug_x86_64.exe"
    $templateDirectory = Join-Path $env:APPDATA (
        "Godot\export_templates\$templateVersion"
    )
    $installedTemplate = Join-Path $templateDirectory $templateFileName
    if (Test-Path -LiteralPath $installedTemplate) {
        return $templateVersion
    }

    $sourceTemplate = $null
    foreach ($steamLibrary in Get-SteamLibraries) {
        $candidate = Join-Path $steamLibrary (
            "steamapps\common\Godot Engine\editor_data\export_templates\" +
            "$templateVersion\$templateFileName"
        )
        if (Test-Path -LiteralPath $candidate) {
            $sourceTemplate = $candidate
            break
        }
    }
    if ([string]::IsNullOrWhiteSpace($sourceTemplate)) {
        throw (
            "Export template $templateVersion is not installed. " +
            "In Godot open Editor > Manage Export Templates and install it."
        )
    }

    New-Item -ItemType Directory -Path $templateDirectory -Force | Out-Null
    Copy-Item -LiteralPath $sourceTemplate -Destination $installedTemplate -Force
    return $templateVersion
}


function New-LauncherShortcut {
    $hostExecutable = Initialize-LauncherHost
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($shortcutPath)
    $shortcut.TargetPath = $hostExecutable
    $shortcut.Arguments = ''
    $shortcut.WindowStyle = 1
    $shortcut.WorkingDirectory = $projectRoot
    $shortcut.Description = "Build and launch NorthernLab"
    if (Test-Path -LiteralPath $outputExecutable) {
        $shortcut.IconLocation = "$outputExecutable,0"
    }
    else {
        $shortcut.IconLocation = "$applicationIcon,0"
    }
    $shortcut.Save()
}

function Initialize-LauncherHost {
    $source = Join-Path $projectRoot 'tools/launcher/launcher_host.cs'
    $destination = Join-Path $projectRoot 'tools/.local/NorthernLabLauncher.exe'
    New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
    # The .NET Framework host otherwise uses legacy MAX_PATH handling, even for
    # extended paths. Limit this setting to the launcher and its build workers.
    $config = $destination + '.config'
    if (-not (Test-Path -LiteralPath $config -PathType Leaf)) {
        $xml = '<configuration><runtime><AppContextSwitchOverrides value="Switch.System.IO.UseLegacyPathHandling=false;Switch.System.IO.BlockLongPaths=false" /></runtime></configuration>'
        [IO.File]::WriteAllText($config, $xml, [Text.Encoding]::ASCII)
    }
    $stamp = $destination + '.sha256'
    $hash = Get-RuntimeFileHash $source
    if ((Test-Path -LiteralPath $destination) -and (Test-Path -LiteralPath $stamp) -and (Get-Content -LiteralPath $stamp -Raw).Trim() -eq $hash) { return $destination }
    $pending = Join-Path $projectRoot ('tools/.local/launcher-host-' + [guid]::NewGuid().ToString('N') + '.exe')
    try {
        Add-Type -Path $source -OutputAssembly $pending -OutputType WindowsApplication -ReferencedAssemblies @([System.Management.Automation.PowerShell].Assembly.Location, 'System.Windows.Forms.dll')
        Copy-Item -LiteralPath $pending -Destination $destination -Force
        Set-Content -LiteralPath $stamp -Value $hash -Encoding ASCII
    }
    finally { if (Test-Path -LiteralPath $pending) { Remove-Item -LiteralPath $pending -Force } }
    return $destination
}


function Get-GameVersion {
    $projectConfig = Get-Content -LiteralPath (Join-Path $projectRoot "project.godot") -Raw
    $versionMatch = [regex]::Match($projectConfig, '(?m)^config/version="([^"]+)"\s*$')
    if (-not $versionMatch.Success) {
        throw "Set Application > Config > Version in Godot Project Settings."
    }
    return $versionMatch.Groups[1].Value
}

function Assert-BuildNotRunning {
    if (Test-Path -LiteralPath $outputExecutable) {
        try {
            $handle = [System.IO.File]::Open($outputExecutable, 'Open', 'ReadWrite', 'None')
            $handle.Dispose()
        }
        catch {
            throw "Close NorthernLab.exe before rebuilding. The current build has been kept."
        }
    }
}


function Initialize-ExportAuditRuntime {
    param([string]$BuildDirectory, [string]$RuntimeDirectory)

    New-Item -ItemType Directory -Path $RuntimeDirectory -Force | Out-Null
    # Export templates forbid external scripts. Run their embedded pack with the
    # matching editor and the exact native libraries shipped beside the game.
    $auditEngine = Join-Path $RuntimeDirectory 'godot.exe'
    Copy-LocalRuntimeFile -Source $localGodot -Destination $auditEngine
    foreach ($runtimeFile in Get-ChildItem -LiteralPath $BuildDirectory -File -Filter '*.dll') {
        Copy-LocalRuntimeFile -Source $runtimeFile.FullName -Destination (Join-Path $RuntimeDirectory $runtimeFile.Name)
    }
    foreach ($configurationFile in @('steam_appid.txt', 'game_actions_480.vdf')) {
        Copy-Item -LiteralPath (Join-Path $BuildDirectory $configurationFile) -Destination (Join-Path $RuntimeDirectory $configurationFile) -Force
    }
    return $auditEngine
}

function Initialize-LauncherProcessCapture {
    if (-not ('NorthernLab.Launcher.ProcessCapture' -as [type])) {
        Add-Type -Path (Join-Path $projectRoot 'tools/launcher/process_capture.cs')
    }
}

function Invoke-GodotBuildStep {
    param([string]$Name, [int]$TimeoutSeconds, [string[]]$Arguments, [hashtable]$Environment = @{}, [string]$Executable = $localGodot,
        [scriptblock]$OutputCallback, [scriptblock]$PulseCallback, [switch]$PlainArguments)

    $logPath = Join-Path $buildLogDirectory "$Name.log"
    $stdoutPath = Join-Path $buildLogDirectory "$Name.stdout.log"
    $stderrPath = Join-Path $buildLogDirectory "$Name.stderr.log"
    # Truncate the previous run so a startup failure cannot reuse its success log.
    foreach ($stepLog in @($logPath, $stdoutPath, $stderrPath)) {
        Set-Content -LiteralPath $stepLog -Value "" -Encoding UTF8
    }
    # Native startup/shutdown errors may only appear on stdout/stderr.
    $finalArguments = @()
    $insertedLog = $false
    foreach ($argument in $Arguments) {
        if (-not $PlainArguments -and $argument -eq '--' -and -not $insertedLog) {
            $finalArguments += @('--log-file', "`"$logPath`"")
            $insertedLog = $true
        }
        $finalArguments += $argument
    }
    if (-not $PlainArguments -and -not $insertedLog) { $finalArguments += @('--log-file', "`"$logPath`"") }
    $workingDirectory = if ($Executable -eq $localGodot) { $projectRoot } else { Split-Path -Parent $Executable }
    Initialize-LauncherProcessCapture
    $process = [NorthernLab.Launcher.ProcessCapture]::new($Executable, ($finalArguments -join ' '), $workingDirectory, $Environment)
    $timedOut = $false
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $process.Start($stdoutPath, $stderrPath)
        while ($true) {
            foreach ($chunk in $process.Drain()) {
                $displayChunk = [regex]::Replace($chunk.Text, '\x1B\[[0-?]*[ -/]*[@-~]', '')
                if (($Name -eq 'export' -or $Name -like 'package-*') -and -not $chunk.IsError) {
                    # The full per-resource trace stays in the disk log.
                    $displayChunk = [regex]::Replace($displayChunk, '(?m)^\[[^\r\n]*\]\s+savepack\s+\|[^\r\n]*\r?\n?', '')
                }
                if ([string]::IsNullOrWhiteSpace($displayChunk)) { continue }
                if ($OutputCallback) { & $OutputCallback $displayChunk $chunk.IsError | Out-Null }
                else { Write-Host -NoNewline $displayChunk }
            }
            if ($PulseCallback) { & $PulseCallback | Out-Null }
            $process.CheckOutput()
            if (-not $process.HasExited -and $clock.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
                $timedOut = $true
                $process.Kill()
            }
            if ($process.HasExited -and $process.OutputFinished) { break }
            if ($clock.Elapsed.TotalSeconds -ge $TimeoutSeconds + 2) { $timedOut = $true; break }
            [System.Threading.Thread]::Sleep(20)
        }
        $exitCode = $process.ExitCode
    }
    finally { $process.Dispose() }
    if ($timedOut) {
        throw "Godot $Name timed out. See $logPath. The current build has been kept."
    }
    $engineError = Select-String -LiteralPath @($logPath, $stdoutPath, $stderrPath) -Pattern '^(SCRIPT ERROR:|ERROR:)' |
        Where-Object {
            # Godot 4.8 reports inherited methods bound again by the bundled Terrain3D.
            # Keep the diagnostics in the logs and surface them to the developer.
            if ($templateVersion -eq '4.8.stable' -and $_.Line -cmatch "^ERROR: Object '(?:Terrain3D(?:Mesh|Texture)Asset' already has member '(?:get|set)_name|Terrain3DRegion' already has member 'duplicate)'\.$") {
                Write-Warning $_.Line
                return $false
            }
            return $true
        } |
        Select-Object -First 1
    if ($exitCode -ne 0 -or $engineError) {
        if ($Name -like 'package-*') {
            $detail = Get-Content -LiteralPath $stderrPath -Encoding UTF8 -Tail 1
            if ($detail) { throw $detail }
        }
        throw "Godot $Name failed (code $exitCode). See $logPath. $engineError"
    }
}


function Publish-DevelopmentBuild {
    param([string]$StagingDirectory)

    Assert-BuildNotRunning
    $backupDirectory = Join-Path $projectRoot ("build\.windows-dev-previous-" + [guid]::NewGuid().ToString("N"))
    $safeRoot = [System.IO.Path]::GetFullPath((Join-Path $projectRoot "build"))
    foreach ($candidate in @($StagingDirectory, $outputDirectory, $backupDirectory)) {
        $absolute = [System.IO.Path]::GetFullPath($candidate)
        $leaf = [System.IO.Path]::GetFileName($absolute)
        if ([System.IO.Path]::GetDirectoryName($absolute) -ne $safeRoot -or
            ($leaf -ne 'windows-dev' -and -not $leaf.StartsWith('.windows-dev-'))) {
            throw "Unsafe build publication path: $absolute"
        }
    }
    if (-not [IO.Path]::GetFileName($StagingDirectory).StartsWith('.windows-dev-') -or
        -not (Test-Path -LiteralPath (Join-Path $StagingDirectory 'NorthernLab.exe') -PathType Leaf)) {
        throw "Missing staged game. The previous build and saves were kept."
    }
    foreach ($folder in @($safeRoot, $StagingDirectory, $outputDirectory, (Join-Path $outputDirectory 'saves'))) {
        if ((Test-Path -LiteralPath $folder) -and
            (Get-Item -Force -LiteralPath $folder).Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) {
            throw "Cannot publish through a linked directory: $folder"
        }
    }
    if (Test-Path -LiteralPath (Join-Path $StagingDirectory 'saves')) {
        throw "The verified build contains a save directory from an audit. The installed build and its saves have been kept."
    }
    $hadPrevious = Test-Path -LiteralPath $outputDirectory
    if ($hadPrevious) {
        Move-Item -LiteralPath $outputDirectory -Destination $backupDirectory
    }
    try {
        $previousSaves = Join-Path $backupDirectory 'saves'
        if ($hadPrevious -and (Test-Path -LiteralPath $previousSaves)) {
            Move-Item -LiteralPath $previousSaves -Destination $StagingDirectory
        }
        Move-Item -LiteralPath $StagingDirectory -Destination $outputDirectory
    }
    catch {
        if ($hadPrevious) {
            $stagedSaves = Join-Path $StagingDirectory 'saves'
            if (Test-Path -LiteralPath $stagedSaves) {
                Move-Item -LiteralPath $stagedSaves -Destination $backupDirectory
            }
            Move-Item -LiteralPath $backupDirectory -Destination $outputDirectory
        }
        throw
    }
    if ($hadPrevious) {
        # Publication and save migration have committed. Cleanup cannot undo them.
        try { Remove-BuildStagingDirectory $backupDirectory }
        catch { Write-Warning "Previous build retained at $backupDirectory. $($_.Exception.Message)" }
    }
}


function Remove-BuildStagingDirectory {
    param([string]$Path)

    if (Test-Path -LiteralPath $Path) {
        $resolved = (Resolve-Path -LiteralPath $Path).Path
        $safeRoot = [System.IO.Path]::GetFullPath((Join-Path $projectRoot "build"))
        $leaf = [System.IO.Path]::GetFileName($resolved)
        if ([System.IO.Path]::GetDirectoryName($resolved) -ne $safeRoot -or
            ($leaf -notmatch '^\.windows-dev-(?:src-|previous-)?[a-f0-9]{32}$' -and
             $leaf -notmatch '^\.audit-[a-f0-9]{32}$') -or
            ([IO.File]::GetAttributes($resolved) -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Unsafe staging path: $resolved"
        }
        # Windows PowerShell fails on Vulkan shader cache paths over 260 characters.
        $longPath = if ($resolved.StartsWith('\\')) { '\\?\UNC\' + $resolved.Substring(2) } else { '\\?\' + $resolved }
        try { [IO.Directory]::Delete($longPath, $true) }
        catch [UnauthorizedAccessException], [ArgumentException] {
            # Read-only files or a legacy host already open before the config update.
            Remove-Item -LiteralPath $resolved -Recurse -Force
        }
    }
}


function Copy-DevelopmentSources {
    param([string]$Source, [string]$Destination, [scriptblock]$PulseCallback)
    # Copy the runtime inputs, including local edits. Never import over the user's files.
    New-Item -ItemType Directory -Path $Destination -ErrorAction Stop | Out-Null
    $pending = New-Object 'System.Collections.Generic.Queue[string]'
    $pending.Enqueue($Source)
    $toolsRoot = Join-Path $Source 'tools'
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($pending.Count) {
        $folder = $pending.Dequeue()
        foreach ($entry in [IO.Directory]::EnumerateFileSystemEntries($folder)) {
            $name = [IO.Path]::GetFileName($entry)
            if ($name.StartsWith('.') -and $name -ne '.gdignore') { continue }
            $flags = [IO.File]::GetAttributes($entry)
            $relative = $entry.Substring($Source.Length + 1)
            # Only these preparation scripts run inside the source copy.
            if ($folder -eq $toolsRoot -and $name -notmatch '^(prepare_level_loading|prepare_export_resources|write_build_identity)\.gd(\.uid)?$') { continue }
            $target = [IO.Path]::Combine($Destination, $relative)
            if ($flags -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($flags -band [IO.FileAttributes]::Directory) {
                if ($folder -eq $Source -and $name -notin @('addons','assets','scenes','scripts','tools')) { continue }
                [IO.Directory]::CreateDirectory($target) | Out-Null
                $pending.Enqueue($entry)
            } else {
                if ($folder -eq $Source -and $name -notin @('project.godot','default_bus_layout.tres','export_presets.cfg','game_actions_480.vdf')) { continue }
                [IO.File]::Copy($entry, $target)
            }
            if ($PulseCallback -and $clock.ElapsedMilliseconds -gt 120) {
                & $PulseCallback | Out-Null
                $clock.Restart()
            }
        }
    }
}

function Restore-ImportSettings {
    param([string]$Copy, [string]$Cache)
    # Godot adds destination formats (e.g. ETC2) to sidecars during import.
    # Restore them only in the temporary copy and only for unchanged settings.
    # A changed asset is still revalidated by Godot against its imported .md5.
    $settings = @{}
    foreach ($path in [IO.Directory]::EnumerateFiles($Copy, '*.import', [IO.SearchOption]::AllDirectories)) {
        $key = (Get-RuntimeFileHash $path).Replace('/', '_').Replace('+', '-')
        $file = [IO.Path]::Combine($Cache, $key)
        $settings[$path] = $file
        if ([IO.File]::Exists($file)) {
            [IO.File]::Copy($file, $path, $true)
        }
    }
    return $settings
}

function Invoke-DevelopmentBuild {
    param([scriptblock]$StatusCallback, [scriptblock]$OutputCallback, [scriptblock]$PulseCallback)

    $buildRoot = Join-Path $projectRoot "build"
    New-Item -ItemType Directory -Path $buildRoot -Force | Out-Null
    $lockPath = Join-Path $buildRoot '.windows-dev.lock'
    try {
        # Windows PowerShell 5.1 cannot resolve the six-argument overload from strings.
        $buildLock = [IO.FileStream]::new(
            $lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite,
            [IO.FileShare]::None, 4096, [IO.FileOptions]::DeleteOnClose
        )
    }
    catch {
        $cause = $_.Exception.GetBaseException()
        # Only Windows sharing and lock violations indicate contention.
        if ($cause -is [IO.IOException] -and ($cause.HResult -band 0xffff) -in @(32, 33)) {
            throw "Another build is already running. Wait for it to finish before rebuilding."
        }
        throw "Cannot open the build lock '$lockPath': $($cause.Message)"
    }
    try {
        $stepCallbacks = @{ OutputCallback = $OutputCallback; PulseCallback = $PulseCallback }

        if ($StatusCallback) {
            & $StatusCallback "Checking Git LFS, Godot and GodotSteam..."
        }
        Assert-BuildNotRunning
        Initialize-GitLfsAssets
        Initialize-LocalGodot
        $templateVersion = Initialize-ExportTemplate

        if ($StatusCallback) {
            & $StatusCallback "Building NorthernLab v$(Get-GameVersion)..."
        }

        New-Item -ItemType Directory -Path $buildLogDirectory -Force | Out-Null
        $stagingDirectory = Join-Path $buildRoot (".windows-dev-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $stagingDirectory -Force | Out-Null
        $stagingExecutable = Join-Path $stagingDirectory "NorthernLab.exe"

        $auditUserData = $null
        $importComplete = $false
        $cache = Join-Path $PSScriptRoot ".local\dev-import\$templateVersion"
        $sourceCopy = Join-Path $buildRoot (".windows-dev-src-" + [guid]::NewGuid().ToString("N"))
        $imported = Join-Path $sourceCopy '.godot\imported'
        $sidecars = Join-Path $imported '.nl-settings'
        try {
            if ($StatusCallback) { & $StatusCallback "Preparing isolated sources..." }
            Copy-DevelopmentSources -Source $projectRoot -Destination $sourceCopy -PulseCallback $PulseCallback
            # Only reuse imported assets. Godot checks the source hashes again
            # and always rebuilds its class index in a fresh project.
            if ([IO.Directory]::Exists($cache)) {
                if ([IO.File]::GetAttributes($cache) -band [IO.FileAttributes]::ReparsePoint) {
                    throw "Unsafe import cache: $cache"
                }
                [void][IO.Directory]::CreateDirectory((Split-Path -Parent $imported))
                [IO.Directory]::Move($cache, $imported)
                if ($StatusCallback) { & $StatusCallback "Reusing Godot $templateVersion import cache..." }
            }
            $settings = Restore-ImportSettings $sourceCopy $sidecars
            $exportArguments = @(
                "--headless",
                "--path",
                "`"$sourceCopy`"",
                "--export-debug",
                "`"Windows`"",
                "`"$stagingExecutable`""
            )
            if ($StatusCallback) {
                & $StatusCallback "Importing project resources and script classes..."
            }
            # Script mode reads the editor's class cache; refresh it before loading autoloads.
            Invoke-GodotBuildStep @stepCallbacks -Name "import" -TimeoutSeconds 1200 -Arguments @(
                "--headless", "--editor", "--path", "`"$sourceCopy`"", "--import"
            )
            $importComplete = $true
            Invoke-GodotBuildStep @stepCallbacks -Name "loading_plan" -TimeoutSeconds 120 -Arguments @(
                "--headless", "--path", "`"$sourceCopy`"", "--script", "res://tools/prepare_level_loading.gd"
            )
            Invoke-GodotBuildStep @stepCallbacks -Name "identity" -TimeoutSeconds 120 -Arguments @(
                "--headless", "--path", "`"$sourceCopy`"", "--script", "res://tools/write_build_identity.gd"
            )
            Invoke-GodotBuildStep @stepCallbacks -Name "resources" -TimeoutSeconds 120 -Arguments @(
                "--headless", "--path", "`"$sourceCopy`"", "--script", "res://tools/prepare_export_resources.gd"
            )
            if ($StatusCallback) {
                & $StatusCallback "Exporting NorthernLab v$(Get-GameVersion)..."
            }
            Invoke-GodotBuildStep @stepCallbacks -Name "export" -TimeoutSeconds 600 -Arguments $exportArguments
            if (-not (Test-Path -LiteralPath $stagingExecutable)) {
                throw "Godot reported success but did not create $stagingExecutable"
            }

            Set-Content `
                -LiteralPath (Join-Path $stagingDirectory "steam_appid.txt") `
                -Value "480" `
                -Encoding ASCII
            Copy-Item `
                -LiteralPath (Join-Path $projectRoot "game_actions_480.vdf") `
                -Destination (Join-Path $stagingDirectory "game_actions_480.vdf") `
                -Force

            Copy-Item -LiteralPath (Join-Path $projectRoot "assets/monsters/attribution.md") -Destination (Join-Path $stagingDirectory "MONSTER_CREDITS.md") -Force
            Copy-Item -LiteralPath (Join-Path $projectRoot "assets/audio/attribution.md") -Destination (Join-Path $stagingDirectory "AUDIO_CREDITS.md") -Force
            Copy-Item -LiteralPath (Join-Path $projectRoot "assets/environments/snow/mountain_source_license.txt") -Destination (Join-Path $stagingDirectory "MOUNTAIN_CREDITS.txt") -Force
            Copy-Item -LiteralPath (Join-Path $projectRoot "assets/models/pine_tree/attribution.md") -Destination (Join-Path $stagingDirectory "PINE_CREDITS.md") -Force

            Copy-Item -LiteralPath (Join-Path $projectRoot "assets/models/snowmobile_ski_patrol/attribution.md") -Destination (Join-Path $stagingDirectory "SNOWMOBILE_CREDITS.md") -Force
            Copy-Item -LiteralPath (Join-Path $projectRoot "assets/models/lewis_corpse/attribution.md") -Destination (Join-Path $stagingDirectory "CORPSE_CREDITS.md") -Force
            Copy-Item -LiteralPath (Join-Path $projectRoot "assets/models/leather_journal/attribution.md") -Destination (Join-Path $stagingDirectory "JOURNAL_CREDITS.md") -Force
            Copy-Item -LiteralPath (Join-Path $projectRoot "assets/characters/attribution.md") -Destination (Join-Path $stagingDirectory "CHARACTER_CREDITS.md") -Force
            Copy-Item -LiteralPath (Join-Path $projectRoot "assets/models/item_model_credits.md") -Destination (Join-Path $stagingDirectory "item_model_credits.md") -Force

            $revision = "unavailable"
            $gitCommand = Get-Command git.exe -ErrorAction SilentlyContinue
            if ($gitCommand -and (Test-Path -LiteralPath (Join-Path $projectRoot '.git'))) {
                Invoke-GodotBuildStep -PlainArguments -Name 'git_revision' -TimeoutSeconds 30 -Executable $gitCommand.Source -Arguments @('-C', "`"$projectRoot`"", 'rev-parse', '--short', 'HEAD') -OutputCallback {}
                $revisionOutput = Get-Content -LiteralPath (Join-Path $buildLogDirectory 'git_revision.stdout.log') -Raw -Encoding UTF8
                if (
                    -not [string]::IsNullOrWhiteSpace($revisionOutput)
                ) {
                    $revision = $revisionOutput.Trim()
                    Invoke-GodotBuildStep -PlainArguments -Name 'git_status' -TimeoutSeconds 30 -Executable $gitCommand.Source -Arguments @('-C', "`"$projectRoot`"", 'status', '--porcelain') -OutputCallback {}
                    $workingTreeStatus = Get-Content -LiteralPath (Join-Path $buildLogDirectory 'git_status.stdout.log') -Raw -Encoding UTF8
                    if (-not [string]::IsNullOrWhiteSpace($workingTreeStatus)) {
                        $revision += "-dirty"
                    }
                }
            }
            Set-Content `
                -LiteralPath (Join-Path $stagingDirectory "build_info.txt") `
                -Value @(
                    "NorthernLab development build"
                    "Revision: $revision"
                    "Built: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss K')"
                ) `
                -Encoding UTF8

            if ($StatusCallback) {
                & $StatusCallback "Checking packaged resources, New Game and saved-game loading..."
            }
            # Run outside the source project so omitted resources cannot be resolved locally.
            # Redirect user data before autoloads start; never touch the player's real saves.
            # Keep Vulkan cache paths below the Windows PowerShell path limit.
            $auditUserData = Join-Path $buildRoot (".audit-" + [guid]::NewGuid().ToString("N"))
            New-Item -ItemType Directory -Path $auditUserData -Force | Out-Null
            $auditEnvironment = @{
                APPDATA = $auditUserData
                LOCALAPPDATA = $auditUserData
                NORTHERNLAB_EXPORT_MANIFEST = Join-Path $sourceCopy "tools/.local/export_resources.json"
                NORTHERNLAB_EXPECTED_VERSION = Get-GameVersion
                NORTHERNLAB_EXPECTED_IDENTITY = [regex]::Match((Get-Content (Join-Path $sourceCopy 'network_build.cfg') -Raw), 'identity="([0-9a-f]{64})"').Groups[1].Value
            }
            if (-not $auditEnvironment.NORTHERNLAB_EXPECTED_IDENTITY) { throw "Missing multiplayer build identity." }
            Copy-Item -LiteralPath $auditEnvironment.NORTHERNLAB_EXPORT_MANIFEST -Destination (Join-Path $stagingDirectory 'export_resources.json')
            $auditEngine = Initialize-ExportAuditRuntime -BuildDirectory $stagingDirectory -RuntimeDirectory (Join-Path $buildLogDirectory 'export-runtime')
            foreach ($audit in @('export_resources_regression', 'export_new_game_regression')) {
                if ($StatusCallback) {
                    $auditMessage = if ($audit -eq 'export_resources_regression') {
                        "Checking packaged resources (1/3)..."
                    } else { "Checking New Game, save and Continue (2/3)..." }
                    & $StatusCallback $auditMessage
                }
                $auditScript = Join-Path $projectRoot "tools/tests/$audit.gd"
                Invoke-GodotBuildStep @stepCallbacks -Name $audit -TimeoutSeconds 180 -Environment $auditEnvironment -Executable $auditEngine -Arguments @(
                    "--headless", "--path", "`"$stagingDirectory`"",
                    "--main-pack", "`"$stagingExecutable`"", "--script", "`"$auditScript`""
                )
            }
            if ($StatusCallback) { & $StatusCallback "Checking game executable startup (3/3)..." }
            Invoke-GodotBuildStep @stepCallbacks -Name 'export_startup' -TimeoutSeconds 60 -Environment $auditEnvironment -Executable $stagingExecutable -Arguments @(
                '--audio-driver', 'Dummy', '--resolution', '1280x720', '--', '--startup-check'
            )
            if ($PulseCallback) { & $PulseCallback | Out-Null }
            if ($StatusCallback) { & $StatusCallback "Publishing verified build to build/windows-dev..." }
            Publish-DevelopmentBuild $stagingDirectory
        }
        finally {
            try {
                if ($auditUserData) { Remove-BuildStagingDirectory $auditUserData }
            }
            catch {
                Write-Warning "Could not remove temporary audit data: $($_.Exception.Message)"
            }
            if ($importComplete -and [IO.Directory]::Exists($imported)) {
                try {
                    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $cache))
                    [void][IO.Directory]::CreateDirectory($sidecars)
                    foreach ($path in $settings.Keys) {
                        if ([IO.File]::Exists($path)) { [IO.File]::Copy($path, $settings[$path], $true) }
                    }
                    [IO.Directory]::Move($imported, $cache)
                }
                catch { Write-Warning "Could not retain import cache: $($_.Exception.Message)" }
            }
            try { Remove-BuildStagingDirectory $sourceCopy }
            catch { Write-Warning "Could not remove temporary source copy: $($_.Exception.Message)" }
            if (-not (Test-Path -LiteralPath (Join-Path $stagingDirectory 'saves'))) {
                Remove-BuildStagingDirectory $stagingDirectory
            }
        }
        if ($StatusCallback) {
            & $StatusCallback "Build ready: build/windows-dev"
        }
        return $outputExecutable
    }
    finally { $buildLock.Dispose() }
}


function Get-LauncherSettings {
    $defaults = [ordered]@{
        Resolution = "1920x1080"
        WindowMode = "fullscreen"
        Screen = 0
        VSync = $true
        PackageGodot = ""
    }
    if (-not (Test-Path -LiteralPath $settingsPath)) {
        return [PSCustomObject]$defaults
    }
    try {
        $saved = Get-Content -Raw -LiteralPath $settingsPath | ConvertFrom-Json
        foreach ($property in $saved.PSObject.Properties) {
            if ($null -ne $property.Value) {
                $defaults[$property.Name] = $property.Value
            }
        }
    }
    catch {
        # Invalid settings should never prevent a development build.
    }
    return [PSCustomObject]$defaults
}


function Save-LauncherSettings {
    param($Settings)
    New-Item -ItemType Directory -Path $settingsDirectory -Force | Out-Null
    $Settings | ConvertTo-Json -Depth 8 | Set-Content `
        -LiteralPath $settingsPath `
        -Encoding UTF8
}


function Start-NorthernLab {
    param($Settings)
    if (-not (Test-Path -LiteralPath $outputExecutable)) {
        throw "Build was not found: $outputExecutable"
    }

    $arguments = @()
    switch ($Settings.WindowMode) {
        "windowed" { $arguments += "--windowed" }
        "maximized" { $arguments += "--maximized" }
        default { $arguments += "--fullscreen" }
    }
    if (-not [string]::IsNullOrWhiteSpace($Settings.Resolution)) {
        $arguments += @("--resolution", $Settings.Resolution)
    }
    $arguments += @("--screen", [string]$Settings.Screen)
    if (-not [bool]$Settings.VSync) {
        $arguments += "--disable-vsync"
    }

    # Suppress a console without hiding the interactive game window.
    $gameStart = [System.Diagnostics.ProcessStartInfo]::new()
    $gameStart.FileName = $outputExecutable
    $gameStart.Arguments = $arguments -join ' '
    $gameStart.WorkingDirectory = $outputDirectory
    $gameStart.UseShellExecute = $false
    $gameStart.CreateNoWindow = $true
    $gameProcess = [System.Diagnostics.Process]::Start($gameStart)
    $gameProcess.Dispose()
}

function Write-BuildSessionState {
    param([string]$Directory, [string]$State, [string]$Message)
    $path = Join-Path $Directory 'state.json'
    $pending = Join-Path $Directory 'state.pending.json'
    [IO.File]::WriteAllText($pending, (@{ state = $State; message = $Message; updated = (Get-Date).ToString('o') } | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
    if (Test-Path -LiteralPath $path) { [IO.File]::Replace($pending, $path, [System.Management.Automation.Language.NullString]::Value) }
    else { [IO.File]::Move($pending, $path) }
}

function Test-LauncherPython {
    param([string]$Executable, [string[]]$Prefix = @(), [string]$ExactVersion = '')
    $process = [Diagnostics.Process]::new()
    try {
        $process.StartInfo.FileName = $Executable
        $process.StartInfo.Arguments = ($Prefix + '--version') -join ' '
        $process.StartInfo.UseShellExecute = $false
        $process.StartInfo.CreateNoWindow = $true
        $process.StartInfo.RedirectStandardOutput = $true
        $process.StartInfo.RedirectStandardError = $true
        if (-not $process.Start()) { return $false }
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(5000)) { $process.Kill(); return $false }
        $line = ($stdout.GetAwaiter().GetResult() + $stderr.GetAwaiter().GetResult()).Trim()
        if ($process.ExitCode -ne 0 -or $line -notmatch '^Python (3)\.(\d+)\.(\d+)$') { return $false }
        if ($ExactVersion) { return $line -eq ('Python ' + $ExactVersion) }
        return [int]$Matches[2] -ge 11
    }
    catch { return $false }
    finally { $process.Dispose() }
}

function Expand-LauncherPythonArchive {
    param([string]$Archive, [string]$Destination, [string]$ExpectedSha)
    if ((Get-FileHash -LiteralPath $Archive -Algorithm SHA256).Hash -ne $ExpectedSha) {
        throw 'Portable Python archive SHA-256 verification failed.'
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive)
    try {
        $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        if ($zip.Entries.Count -lt 4 -or $zip.Entries.Count -gt 100) { throw 'Unexpected Python ZIP layout.' }
        foreach ($entry in $zip.Entries) {
            if ($entry.FullName -notmatch '^[A-Za-z0-9_][A-Za-z0-9_.-]*$' -or
                $entry.FullName.EndsWith('.') -or -not $names.Add($entry.FullName)) {
                throw 'Unsafe or duplicate file path in portable Python ZIP.'
            }
        }
        foreach ($required in @('python.exe','python313.dll','python313.zip','python313._pth')) {
            if (-not $names.Contains($required)) { throw "Portable Python ZIP is missing $required." }
        }
        foreach ($entry in $zip.Entries) {
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, (Join-Path $Destination $entry.FullName), $false)
        }
    }
    finally { $zip.Dispose() }
}

function Resolve-LauncherPackagePython {
    param([string]$Session)
    foreach ($candidate in @('python.exe','py.exe')) {
        $prefix = if ($candidate -eq 'py.exe') { @('-3') } else { @() }
        foreach ($app in @(Get-Command $candidate -CommandType Application -All -ErrorAction SilentlyContinue)) {
            if ($app.Source -like '*\WindowsApps\*') { continue }
            if (Test-LauncherPython $app.Source $prefix) { return @{ Path = $app.Source; Prefix = @($prefix) } }
        }
    }
    $version = '3.13.17'
    $expected = '9e35319bffedab8b36ad44d8f377cb4f1733bcec257a0b6d04d94f01486ddb38'
    $url = 'https://www.python.org/ftp/python/3.13.17/python-3.13.17-embed-amd64.zip'
    $cache = Join-Path $PSScriptRoot '.local'
    $directory = Join-Path $cache ('python-' + $version + '-amd64')
    $exe = Join-Path $directory 'python.exe'
    if ((Test-Path -LiteralPath $exe -PathType Leaf) -and (Test-LauncherPython $exe @() $version)) {
        return @{ Path = $exe; Prefix = @() }
    }
    if (Test-Path -LiteralPath $directory) { throw "The local Python cache is damaged. Move it out of $cache and retry." }
    Write-BuildSessionState $Session 'running' "Downloading official portable Python $version (first build only)..."
    New-Item -ItemType Directory -Path $cache -Force | Out-Null
    $staging = Join-Path $cache ('python-stage-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $staging | Out-Null
    try {
        $zip = Join-Path $staging 'python-download.zip'
        $content = Join-Path $staging 'runtime'
        New-Item -ItemType Directory -Path $content | Out-Null
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $zip -TimeoutSec 60 -MaximumRedirection 0
        if (Test-Path -LiteralPath (Join-Path $Session 'cancel.flag')) { throw 'Build cancelled by the launcher.' }
        Expand-LauncherPythonArchive -Archive $zip -Destination $content -ExpectedSha $expected
        if (-not (Test-LauncherPython (Join-Path $content 'python.exe') @() $version)) {
            throw "Verified archive did not start as Python $version."
        }
        try { [IO.Directory]::Move($content, $directory) }
        catch {
            if (-not (Test-LauncherPython $exe @() $version)) { throw }
        }
        return @{ Path = $exe; Prefix = @() }
    }
    finally {
        if ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($staging)) -eq [IO.Path]::GetFullPath($cache) -and
            [IO.Path]::GetFileName($staging) -match '^python-stage-[a-f0-9]{32}$') {
            Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Invoke-ReleasePackage {
    param([string]$Target, [string]$Session)
    if ($Target -notin @('windows', 'linux-macos')) { throw "Unknown package target: $Target" }
    $buildLogDirectory = $Session
    $godotPath = Join-Path $Session 'godot.txt'
    if (Test-Path -LiteralPath $godotPath -PathType Leaf) {
        $packageGodot = (Get-Content -LiteralPath $godotPath -Encoding UTF8 -Raw).Trim()
        if (-not (Test-Path -LiteralPath $packageGodot -PathType Leaf)) { throw 'Selected Godot executable was not found. Choose it again.' }
    }
    elseif ($env:GODOT_RELEASE) {
        $packageGodot = (Resolve-Path -LiteralPath $env:GODOT_RELEASE -ErrorAction Stop).Path
    }
    elseif ($env:GODOT_PLAYTEST) {
        $packageGodot = (Resolve-Path -LiteralPath $env:GODOT_PLAYTEST -ErrorAction Stop).Path
    }
    else {
        $packageGodot = Join-Path $PSScriptRoot '.local\godot-release\godot.exe'
        if (-not (Test-Path -LiteralPath $packageGodot -PathType Leaf)) {
            $packageGodot = Join-Path $PSScriptRoot '.local\godot-playtest\godot.exe'
        }
        if (-not (Test-Path -LiteralPath $packageGodot -PathType Leaf)) {
            $packageGodot = Find-SteamGodot
            if (-not $packageGodot -and (Test-Path -LiteralPath $localGodot)) { $packageGodot = $localGodot }
            if (-not $packageGodot) { throw 'Выберите Godot 4.7 / 4.7.2 stable для упаковки.' }
        }
    }
    # Avoid downloading Python when the selected Steam editor is incompatible.
    Invoke-GodotBuildStep -Name 'release-version' -Executable $packageGodot -TimeoutSeconds 20 -PlainArguments -Arguments @('--version') -OutputCallback {}
    $version = Get-Content -LiteralPath (Join-Path $Session 'release-version.stdout.log') -Encoding UTF8 -Raw
    if ($version -notmatch '(?m)^4\.7(?:\.2)?\.stable(?:\.|$)') {
        throw "Для упаковки выберите Godot 4.7 или 4.7.2 stable. Сейчас выбран $($version.Trim())."
    }
    $python = Resolve-LauncherPackagePython -Session $Session
    $scriptPath = Join-Path $PSScriptRoot 'launcher_package.py'
    $quoted = @($scriptPath, '--target', $Target, '--root', $projectRoot, '--godot', $packageGodot, '--session', $Session) | ForEach-Object { '"' + $_ + '"' }
    Write-BuildSessionState $Session 'running' "Building $Target package..."
    Invoke-GodotBuildStep -Name ('package-' + $Target) -TimeoutSeconds 7200 -Executable $python.Path -Arguments (@($python.Prefix) + $quoted) -Environment @{ PYTHONUTF8 = '1'; PYTHONIOENCODING = 'utf-8' } -PlainArguments -OutputCallback {
        param($Text, $IsError)
        if (-not $IsError -and $Text -match '(?m)^(Preparing an isolated copy|Importing resources|Exporting (?:Linux|macOS)|Checking (?:linux|macos) package|Building and auditing Windows installer)') {
            Write-BuildSessionState $Session 'running' $Matches[1]
        }
        Write-Host -NoNewline $Text
    }
    $packageFolder = Join-Path $projectRoot ('build/packages/' + $Target + '/' + (Split-Path -Leaf $Session))
    if (-not (Test-Path -LiteralPath $packageFolder -PathType Container)) { throw 'Validated package folder was not published.' }
    Write-BuildSessionState $Session 'complete' "Ready. $Target package: $packageFolder"
}

if ($BuildOnly) {
    if ($Hosted) {
        # ProcessCapture reads both worker pipes as UTF-8, including localized .NET errors.
        $utf8 = [Text.UTF8Encoding]::new($false)
        $outputWriter = [IO.StreamWriter]::new([Console]::OpenStandardOutput(), $utf8)
        $errorWriter = [IO.StreamWriter]::new([Console]::OpenStandardError(), $utf8)
        $outputWriter.AutoFlush = $true
        $errorWriter.AutoFlush = $true
        [Console]::SetOut($outputWriter)
        [Console]::SetError($errorWriter)
    }
    try {
        $target = 'dev'
        if ($BuildSessionDirectory) {
            $targetPath = Join-Path $BuildSessionDirectory 'target.txt'
            if (Test-Path -LiteralPath $targetPath -PathType Leaf) { $target = (Get-Content -LiteralPath $targetPath -Raw).Trim() }
        }
        if ($target -ne 'dev') {
            Invoke-ReleasePackage -Target $target -Session $BuildSessionDirectory
            if ($Hosted) { return }
            exit 0
        }
        Invoke-DevelopmentBuild -StatusCallback {
            param($message)
            if ($BuildSessionDirectory) { Write-BuildSessionState $BuildSessionDirectory 'running' $message }
            if ($Hosted) { [Console]::Out.WriteLine($message) }
            else { Write-Host $message }
        } -PulseCallback {
            if ($BuildSessionDirectory -and (Test-Path -LiteralPath (Join-Path $BuildSessionDirectory 'cancel.flag'))) {
                throw [System.OperationCanceledException]::new('Build cancelled by the launcher.')
            }
        } | Out-Null
        if ($BuildSessionDirectory) { Write-BuildSessionState $BuildSessionDirectory 'complete' 'Ready. Windows Dev' }
        Write-Output "NorthernLab build is ready."
    }
    catch {
        if ($BuildSessionDirectory) { Write-BuildSessionState $BuildSessionDirectory 'failed' $_.Exception.Message }
        if ($Hosted) { throw }
        Write-Error $_ -ErrorAction Continue
        exit 1
    }
    if ($Hosted) { return }
    exit 0
}

if ($BootstrapOnly) {
    New-LauncherShortcut
    Start-Process -FilePath (Initialize-LauncherHost) -WindowStyle Hidden
    return
}


Add-Type -AssemblyName PresentationCore, PresentationFramework, WindowsBase
Add-Type -AssemblyName System.Windows.Forms

$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="NorthernLab Launcher"
        Width="780" Height="760"
        MinWidth="700" MinHeight="620"
        WindowStartupLocation="CenterScreen"
        ResizeMode="CanResizeWithGrip"
        Background="#071018">
    <Window.Resources>
        <Style TargetType="Button">
            <Setter Property="Background" Value="#A018242D"/>
            <Setter Property="Foreground" Value="#EFF6FA"/>
            <Setter Property="BorderBrush" Value="#6490A6"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Surface" Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1,0,0,0">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Surface" Property="Background" Value="#CC314854"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="Surface" Property="Background" Value="#DD426071"/>
                            </Trigger>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="Surface" Property="BorderBrush" Value="#F1FAFF"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="Surface" Property="Opacity" Value="0.45"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
    </Window.Resources>
    <Grid x:Name="RootGrid">
        <Grid.Background>
            <SolidColorBrush Color="#071018"/>
        </Grid.Background>
        <Rectangle>
            <Rectangle.Fill>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                    <GradientStop Color="#44030A10" Offset="0"/>
                    <GradientStop Color="#AA071018" Offset="0.58"/>
                    <GradientStop Color="#F2071018" Offset="1"/>
                </LinearGradientBrush>
            </Rectangle.Fill>
        </Rectangle>

        <ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
        <Grid Margin="40,34">
            <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="*"/>
                <RowDefinition Height="Auto"/>
            </Grid.RowDefinitions>

            <StackPanel>
                <TextBlock Text="NORTHERN LAB"
                           Foreground="#F4F8FA"
                           FontFamily="Segoe UI Semibold"
                           FontSize="34"
                           FontWeight="SemiBold"/>
                <TextBlock Text="DEVELOPMENT LAUNCHER"
                           Margin="2,2,0,0"
                           Foreground="#8EB2C5"
                           FontFamily="Segoe UI"
                           FontSize="12"/>
            </StackPanel>

            <Border Grid.Row="1"
                    Width="370"
                    HorizontalAlignment="Right"
                    VerticalAlignment="Center"
                    Padding="24"
                    Background="#D9071016"
                    BorderBrush="#446F8294"
                    BorderThickness="1">
                <StackPanel>
                    <TextBlock Text="&#x41D;&#x410;&#x421;&#x422;&#x420;&#x41E;&#x419;&#x41A;&#x418; &#x417;&#x410;&#x41F;&#x423;&#x421;&#x41A;&#x410;"
                               Foreground="#F0F5F7"
                               FontSize="17"
                               FontWeight="SemiBold"
                               Margin="0,0,0,20"/>

                    <TextBlock Text="&#x420;&#x435;&#x436;&#x438;&#x43C; &#x43E;&#x43A;&#x43D;&#x430;" Foreground="#9CB4C1" FontSize="12"/>
                    <ComboBox x:Name="WindowModeBox" Height="34" Margin="0,6,0,14">
                        <ComboBoxItem Tag="fullscreen" Content="&#x41F;&#x43E;&#x43B;&#x43D;&#x44B;&#x439; &#x44D;&#x43A;&#x440;&#x430;&#x43D;"/>
                        <ComboBoxItem Tag="windowed" Content="&#x41E;&#x43A;&#x43E;&#x43D;&#x43D;&#x44B;&#x439;"/>
                        <ComboBoxItem Tag="maximized" Content="&#x420;&#x430;&#x437;&#x432;&#x451;&#x440;&#x43D;&#x443;&#x442;&#x43E;&#x435; &#x43E;&#x43A;&#x43D;&#x43E;"/>
                    </ComboBox>

                    <TextBlock Text="&#x420;&#x430;&#x437;&#x440;&#x435;&#x448;&#x435;&#x43D;&#x438;&#x435;" Foreground="#9CB4C1" FontSize="12"/>
                    <ComboBox x:Name="ResolutionBox" Height="34" Margin="0,6,0,14"/>

                    <TextBlock Text="&#x41C;&#x43E;&#x43D;&#x438;&#x442;&#x43E;&#x440;" Foreground="#9CB4C1" FontSize="12"/>
                    <ComboBox x:Name="ScreenBox" Height="34" Margin="0,6,0,14"/>

                    <CheckBox x:Name="VSyncBox"
                              Content="&#x412;&#x435;&#x440;&#x442;&#x438;&#x43A;&#x430;&#x43B;&#x44C;&#x43D;&#x430;&#x44F; &#x441;&#x438;&#x43D;&#x445;&#x440;&#x43E;&#x43D;&#x438;&#x437;&#x430;&#x446;&#x438;&#x44F;"
                              Foreground="#D5E1E7"
                              Margin="0,2,0,22"/>

                    <Button x:Name="PlayButton"
                            Content="&#x418;&#x413;&#x420;&#x410;&#x422;&#x42C;"
                            Height="46"
                            IsEnabled="False"
                            Background="#99352326"
                            Foreground="White"
                            BorderBrush="#E45D53"
                            FontSize="15"
                            FontWeight="SemiBold"/>
                    <TextBlock Text="&#x426;&#x435;&#x43B;&#x44C; &#x441;&#x431;&#x43E;&#x440;&#x43A;&#x438;" Foreground="#D5E1E7" Margin="0,12,0,2"/>
                    <ComboBox x:Name="BuildTargetBox" Height="34" SelectedIndex="0"
                              AutomationProperties.Name="Build target">
                        <ComboBoxItem Tag="dev" Content="Windows x64"/>
                        <ComboBoxItem Tag="linux-macos" Content="Linux + macOS · TAR.GZ и ZIP"/>
                    </ComboBox>
                    <CheckBox x:Name="WindowsPackageBox" Content="Для передачи игрокам · установщик и ZIP"
                              Foreground="#D5E1E7" Margin="0,8,0,2" IsChecked="False"/>
                    <Button x:Name="PackageGodotButton" Content="Выбрать Godot для упаковки…" Height="30" Margin="0,6,0,0"
                            ToolTip="Godot 4.7 или 4.7.2 stable и шаблоны той же версии. На Windows Dev выбор не влияет."/>
                    <Grid Margin="0,10,0,0">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="10"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <Button x:Name="RebuildButton" Content="СОБРАТЬ" Height="34"/>
                        <Button x:Name="CancelBuildButton" Content="ОТМЕНИТЬ" Visibility="Collapsed" Height="34" Foreground="#F5AAA2"/>
                        <Button x:Name="OpenBuildButton" Grid.Column="2" Content="&#x41F;&#x410;&#x41F;&#x41A;&#x410; BUILD" Height="34"/>
                    </Grid>
                </StackPanel>
            </Border>

            <StackPanel Grid.Row="2">
            <Border
                    Padding="14,10"
                    Background="#C40A151D"
                    BorderBrush="#2D4857"
                    BorderThickness="1">
                <DockPanel>
                    <Ellipse x:Name="StatusDot" Width="8" Height="8" Fill="#D6A338" Margin="0,0,10,0"/>
                    <TextBlock x:Name="StatusText"
                               Text="Preparing launcher..."
                               Foreground="#D6E2E8"
                               FontSize="12"
                               TextWrapping="Wrap"
                               VerticalAlignment="Center"/>
                </DockPanel>
            </Border>
            <ProgressBar x:Name="BuildProgress" Height="3" Margin="0,6,0,6"
                         Foreground="#C35C51" Background="#263642"
                         IsIndeterminate="False" Visibility="Collapsed"/>
            <Expander Header="Журнал сборки" Foreground="#9CB4C1" IsExpanded="False" Margin="0,6,0,0">
                <TextBox x:Name="BuildLog" Height="110" IsReadOnly="True" IsUndoEnabled="False"
                         Background="#DD0A151D" Foreground="#D6E2E8" BorderBrush="#2D4857"
                         FontFamily="Consolas" FontSize="11" Padding="8"
                         VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"/>
            </Expander>
            </StackPanel>
        </Grid>
        </ScrollViewer>
    </Grid>
</Window>
'@

$reader = New-Object System.Xml.XmlNodeReader ([xml]$xaml)
$window = [Windows.Markup.XamlReader]::Load($reader)
$window.Height = [Math]::Min($window.Height, [System.Windows.SystemParameters]::WorkArea.Height)
$window.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create([System.Uri]::new($applicationIcon))
$rootGrid = $window.FindName("RootGrid")
$windowModeBox = $window.FindName("WindowModeBox")
$resolutionBox = $window.FindName("ResolutionBox")
$screenBox = $window.FindName("ScreenBox")
$vSyncBox = $window.FindName("VSyncBox")
$playButton = $window.FindName("PlayButton")
$rebuildButton = $window.FindName("RebuildButton")
$cancelBuildButton = $window.FindName("CancelBuildButton")
$openBuildButton = $window.FindName("OpenBuildButton")
$buildTargetBox = $window.FindName("BuildTargetBox")
$windowsPackageBox = $window.FindName("WindowsPackageBox")
$packageGodotButton = $window.FindName("PackageGodotButton")
$statusText = $window.FindName("StatusText")
$statusDot = $window.FindName("StatusDot")
$buildLog = $window.FindName("BuildLog")
$buildProgress = $window.FindName("BuildProgress")
$script:buildInProgress = $false
$script:activeBuildTarget = 'dev'

if (Test-Path -LiteralPath $backgroundPath) {
    $bitmap = New-Object System.Windows.Media.Imaging.BitmapImage
    $bitmap.BeginInit()
    $bitmap.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    $bitmap.UriSource = [System.Uri]::new($backgroundPath)
    $bitmap.EndInit()
    $brush = New-Object System.Windows.Media.ImageBrush
    $brush.ImageSource = $bitmap
    $brush.Stretch = [System.Windows.Media.Stretch]::UniformToFill
    $brush.AlignmentX = [System.Windows.Media.AlignmentX]::Center
    $brush.AlignmentY = [System.Windows.Media.AlignmentY]::Center
    $rootGrid.Background = $brush
}

foreach ($resolution in @(
    "3840x2160",
    "2560x1440",
    "1920x1080",
    "1600x900",
    "1366x768",
    "1280x720"
)) {
    [void]$resolutionBox.Items.Add($resolution)
}
$screens = [System.Windows.Forms.Screen]::AllScreens
for ($screenIndex = 0; $screenIndex -lt $screens.Count; $screenIndex++) {
    $screen = $screens[$screenIndex]
    $label = "Screen $($screenIndex + 1) - $($screen.Bounds.Width)x$($screen.Bounds.Height)"
    [void]$screenBox.Items.Add($label)
}

$script:launcherSettings = Get-LauncherSettings
for ($modeIndex = 0; $modeIndex -lt $windowModeBox.Items.Count; $modeIndex++) {
    if (
        [string]$windowModeBox.Items[$modeIndex].Tag -eq
        [string]$script:launcherSettings.WindowMode
    ) {
        $windowModeBox.SelectedIndex = $modeIndex
        break
    }
}
if ($windowModeBox.SelectedIndex -lt 0) {
    $windowModeBox.SelectedIndex = 0
}
$resolutionBox.SelectedItem = [string]$script:launcherSettings.Resolution
$screenBox.SelectedIndex = [Math]::Min(
    [Math]::Max([int]$script:launcherSettings.Screen, 0),
    [Math]::Max($screenBox.Items.Count - 1, 0)
)
$vSyncBox.IsChecked = [bool]$script:launcherSettings.VSync

function Update-SettingsFromUi {
    $script:launcherSettings.Resolution = [string]$resolutionBox.SelectedItem
    $script:launcherSettings.WindowMode = [string]$windowModeBox.SelectedItem.Tag
    $script:launcherSettings.Screen = [int]$screenBox.SelectedIndex
    $script:launcherSettings.VSync = [bool]$vSyncBox.IsChecked
    Save-LauncherSettings $script:launcherSettings
}

function Set-LauncherStatus {
    param(
        [string]$Message,
        [string]$Color = "#D6A338"
    )
    $statusText.Text = $Message
    $statusDot.Fill = [System.Windows.Media.SolidColorBrush]::new(
        [System.Windows.Media.ColorConverter]::ConvertFromString($Color)
    )

}

function Add-LauncherBuildOutput {
    param([string]$Text)
    if ($Text.Length -gt 60000) { $Text = $Text.Substring($Text.Length - 60000) }
    if ($buildLog.Text.Length + $Text.Length -gt 80000) {
        $buildLog.Text = $buildLog.Text.Substring([Math]::Max(0, $buildLog.Text.Length - 20000))
    }
    $buildLog.AppendText([regex]::Replace($Text, '\x1B\[[0-?]*[ -/]*[@-~]', ''))
    $buildLog.ScrollToEnd()
}

function Set-BuildControls([bool]$Busy) {
    $buildTargetBox.IsEnabled = -not $Busy
    $windowsPackageBox.IsEnabled = -not $Busy
    $packageGodotButton.IsEnabled = -not $Busy
    $playButton.IsEnabled = -not $Busy -and (Test-Path -LiteralPath $outputExecutable -PathType Leaf)
    $rebuildButton.IsEnabled = -not $Busy
    $rebuildButton.Visibility = if ($Busy) { 'Collapsed' } else { 'Visible' }
    $cancelBuildButton.Visibility = if ($Busy) { 'Visible' } else { 'Collapsed' }
    $cancelBuildButton.IsEnabled = $Busy
    $buildProgress.Visibility = $cancelBuildButton.Visibility
    $buildProgress.IsIndeterminate = $Busy
}

function Stop-LauncherBuild {
    if (-not $script:buildInProgress -or -not $cancelBuildButton.IsEnabled) { return }
    [IO.File]::WriteAllText((Join-Path $script:buildSession 'cancel.flag'), 'cancel')
    $cancelBuildButton.IsEnabled = $false
    Set-LauncherStatus 'Останавливаю сборку…'
}

function Update-LauncherBuild {
    if (-not $script:buildInProgress -or $null -eq $script:buildWorker) { return }
    try {
        # Engine output from both streams is relayed via Write-Host. The worker's
        # own stderr contains the PowerShell exception, saved in worker.stderr.log.
        $batch = [Text.StringBuilder]::new()
        foreach ($chunk in $script:buildWorker.Drain()) {
            if (-not $chunk.IsError) { [void]$batch.Append($chunk.Text) }
        }
        if ($batch.Length) { Add-LauncherBuildOutput $batch.ToString() }
        $statePath = Join-Path $script:buildSession 'state.json'
        $state = $null
        if (Test-Path -LiteralPath $statePath) {
            $stateFile = [IO.File]::Open($statePath, 'Open', 'Read', ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
            $stateReader = [IO.StreamReader]::new($stateFile, [Text.Encoding]::UTF8)
            try { $state = $stateReader.ReadToEnd() | ConvertFrom-Json }
            finally { $stateReader.Dispose() }
            if ($cancelBuildButton.IsEnabled -and $statusText.Text -ne $state.message) { Set-LauncherStatus $state.message }
        }
        $script:buildWorker.CheckOutput()
        if (-not $script:buildWorker.HasExited -or -not $script:buildWorker.OutputFinished) { return }
        $exitCode = $script:buildWorker.ExitCode
        $script:buildWorker.Dispose()
        $script:buildWorker = $null
        $script:buildTimer.Stop()
        $script:buildInProgress = $false
        Set-BuildControls $false
        $packageFolder = Join-Path $projectRoot ('build/packages/' + $script:activeBuildTarget + '/' + (Split-Path -Leaf $script:buildSession))
        $resultExists = if ($script:activeBuildTarget -eq 'dev') { Test-Path -LiteralPath $outputExecutable -PathType Leaf }
                        else { Test-Path -LiteralPath $packageFolder -PathType Container }
        if ($exitCode -eq 0 -and $state -and $state.state -eq 'complete' -and $resultExists) {
            Set-LauncherStatus $state.message '#55C58A'
        }
        elseif (Test-Path -LiteralPath (Join-Path $script:buildSession 'cancel.flag')) {
            Set-LauncherStatus 'Сборка отменена. Предыдущая версия сохранена.'
        }
        else {
            $message = if ($state -and $state.state -eq 'failed') { $state.message } else {
                "Build worker stopped unexpectedly (code $exitCode). Logs: $script:buildSession"
            }
            Add-LauncherBuildOutput "`r`n$message`r`n"
            if ($state -and $state.state -eq 'failed') {
                Add-LauncherBuildOutput "Logs: $script:buildSession`r`n"
            }
            $reason = ($message -split '\r?\n', 2)[0]
            Set-LauncherStatus "Build error: $reason" '#E45D53'
        }
        [IO.File]::WriteAllText((Join-Path $script:buildSession 'ui-result.json'), (@{
            hostPid = $PID; workerExitCode = $exitCode; playEnabled = $playButton.IsEnabled
            status = $statusText.Text; completedAt = (Get-Date).ToString('o')
        } | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
        if ($script:closeAfterBuild) { $window.Close() }
    }
    catch {
        # A display/logging failure must not bring down the launcher or worker.
        $detail = $_.ToString()
        try { Set-LauncherStatus "Launcher error: $detail" '#E45D53' } catch {}
        try { [IO.File]::AppendAllText((Join-Path $script:buildSession 'launcher-error.log'), $detail + "`r`n") } catch {}
    }
}

function Invoke-LauncherBuild {
    param([string]$Target = 'dev')
    if ($script:buildInProgress) { return }
    if ($Target -notin @('dev', 'windows', 'linux-macos')) { return }
    $script:activeBuildTarget = $Target
    $script:closeAfterBuild = $false
    $buildLog.Clear()
    $playButton.IsEnabled = $false
    try {
        Initialize-LauncherProcessCapture
        $script:buildSession = Join-Path $buildLogDirectory ('sessions/' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:buildSession -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $script:buildSession 'target.txt'), $Target, [Text.UTF8Encoding]::new($false))
        if ($Target -ne 'dev' -and -not [string]::IsNullOrWhiteSpace($script:launcherSettings.PackageGodot)) {
            [IO.File]::WriteAllText((Join-Path $script:buildSession 'godot.txt'), $script:launcherSettings.PackageGodot, [Text.UTF8Encoding]::new($false))
        }
        $hostExecutable = Initialize-LauncherHost
        $workerArguments = '--build "' + $script:buildSession + '"'
        $script:buildWorker = [NorthernLab.Launcher.ProcessCapture]::new($hostExecutable, $workerArguments, $projectRoot, @{})
        $script:buildWorker.Start((Join-Path $script:buildSession 'worker.stdout.log'), (Join-Path $script:buildSession 'worker.stderr.log'))
        $script:buildInProgress = $true
        Set-BuildControls $true
        Set-LauncherStatus 'Starting build...'
        $script:buildTimer.Start()
    }
    catch {
        if ($script:buildWorker) { $script:buildWorker.Dispose(); $script:buildWorker = $null }
        $script:buildInProgress = $false
        Set-BuildControls $false
        Set-LauncherStatus "Build error: $($_.Exception.Message)" '#E45D53'
        Add-LauncherBuildOutput $_.Exception.ToString()
    }
}

$script:buildWorker = $null
$script:closeAfterBuild = $false
$script:buildTimer = [System.Windows.Threading.DispatcherTimer]::new()
$script:buildTimer.Interval = [TimeSpan]::FromMilliseconds(100)
$script:buildTimer.Add_Tick({ Update-LauncherBuild })

$window.Add_Closing({
    param($sender, $eventArgs)
    if ($script:buildInProgress) {
        $eventArgs.Cancel = $true
        $script:closeAfterBuild = $true
        Stop-LauncherBuild
    }
})

$cancelBuildButton.Add_Click({ Stop-LauncherBuild })
function Get-BuildTarget {
    if ($buildTargetBox.SelectedItem.Tag -eq 'dev' -and $windowsPackageBox.IsChecked) { return 'windows' }
    return [string]$buildTargetBox.SelectedItem.Tag
}
function Update-BuildTarget {
    $target = Get-BuildTarget
    $windowsPackageBox.Visibility = if ($target -eq 'linux-macos') { 'Collapsed' } else { 'Visible' }
    $packageGodotButton.Visibility = if ($target -eq 'dev') { 'Collapsed' } else { 'Visible' }
    $rebuildButton.Content = if ($target -eq 'dev' -and $playButton.IsEnabled) { 'ПЕРЕСОБРАТЬ' } else { 'СОБРАТЬ' }
    $hint = switch ($target) {
        'dev' { if ($playButton.IsEnabled) { 'Локальная версия Windows готова к запуску.' } else { 'Соберите игру для запуска на этом ПК.' } }
        'linux-macos' { 'Один импорт для двух архивов. Linux x86_64 и macOS 15+ (Intel и Apple Silicon).' }
        'windows' { 'Windows x64 · установщик и ZIP. Требуется Inno Setup 7.' }
    }
    Set-LauncherStatus $hint
}
Set-BuildControls $false
Update-BuildTarget
$buildTargetBox.Add_SelectionChanged({ Update-BuildTarget })
$windowsPackageBox.Add_Checked({ Update-BuildTarget })
$windowsPackageBox.Add_Unchecked({ Update-BuildTarget })

$playButton.Add_Click({
    try {
        Update-SettingsFromUi
        Start-NorthernLab $script:launcherSettings
        $window.Close()
    }
    catch {
        Set-LauncherStatus "Launch error: $($_.Exception.Message)" "#E45D53"
    }
})

$packageGodotButton.Add_Click({
    $dialog = [Microsoft.Win32.OpenFileDialog]::new()
    $dialog.Title = 'Godot 4.7 / 4.7.2 stable для упаковки'
    $dialog.Filter = 'Godot executable (*.exe)|*.exe'
    $dialog.CheckFileExists = $true
    if ($dialog.ShowDialog($window)) {
        $script:launcherSettings.PackageGodot = $dialog.FileName
        Save-LauncherSettings $script:launcherSettings
        $packageGodotButton.ToolTip = $dialog.FileName
        Set-LauncherStatus ('Godot: ' + [IO.Path]::GetFileName($dialog.FileName))
    }
})

$rebuildButton.Add_Click({
    Invoke-LauncherBuild -Target (Get-BuildTarget)
})

$openBuildButton.Add_Click({
    $target = Get-BuildTarget
    $folder = $outputDirectory
    if ($target -ne 'dev') {
        $folder = Join-Path $projectRoot ('build/packages/' + $target)
        $latest = Get-ChildItem -LiteralPath $folder -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notlike '*.pending' } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if (-not $latest) { Set-LauncherStatus 'Для этой цели пока нет готовых пакетов.'; return }
        $folder = $latest.FullName
    }
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) { Set-LauncherStatus 'Сначала соберите Windows Dev.'; return }
    Start-Process explorer.exe -ArgumentList @("`"$folder`"")
})

$windowModeBox.Add_SelectionChanged({ Update-SettingsFromUi })
$resolutionBox.Add_SelectionChanged({ Update-SettingsFromUi })
$screenBox.Add_SelectionChanged({ Update-SettingsFromUi })
$vSyncBox.Add_Click({ Update-SettingsFromUi })

if (-not $InitializeOnly) { [void]$window.ShowDialog() }
