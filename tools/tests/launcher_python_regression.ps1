$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$scriptFile = Join-Path $root 'tools/northernlab_launcher.ps1'
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($scriptFile, [ref]$null, [ref]$errors)
if ($errors) { throw ($errors | Out-String) }
foreach ($name in @('Test-LauncherPython', 'Expand-LauncherPythonArchive')) {
    $def = $ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $name }, $true)
    if (-not $def) { throw "Missing $name" }
    . ([scriptblock]::Create($def.Extent.Text))
}
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('nlab-python-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testRoot | Out-Null
function New-Archive {
    param([string]$Path, [string[]]$Names)
    $archive = [IO.Compression.ZipFile]::Open($Path, [IO.Compression.ZipArchiveMode]::Create)
    try { foreach ($name in $Names) { $s = $archive.CreateEntry($name).Open(); $s.WriteByte(42); $s.Dispose() } }
    finally { $archive.Dispose() }
}
try {
    $out = Join-Path $testRoot 'out'
    New-Item -ItemType Directory -Path $out | Out-Null
    $required = @('python.exe','python313.dll','python313.zip','python313._pth')
    $good = Join-Path $testRoot 'valid.zip'
    New-Archive $good $required
    $rejected = $false
    try { Expand-LauncherPythonArchive $good $out ('0' * 64) } catch { $rejected = $_.Exception.Message -match 'SHA-256' }
    if (-not $rejected) { throw 'Incorrect archive hash was accepted.' }
    $bad = Join-Path $testRoot 'bad.zip'
    New-Archive $bad ($required + '../out-of-scope.txt')
    $rejected = $false
    try { Expand-LauncherPythonArchive $bad $out (Get-FileHash $bad).Hash } catch { $rejected = $_.Exception.Message -match 'Unsafe' }
    if (-not $rejected -or @(Get-ChildItem -LiteralPath $out).Count) { throw 'Unsafe archive was not rejected before extraction.' }
    Expand-LauncherPythonArchive $good $out (Get-FileHash $good).Hash
    if (@(Get-ChildItem -LiteralPath $out).Count -ne 4) { throw 'Safe archive did not extract completely.' }
    if (Test-LauncherPython (Join-Path $out 'python.exe')) { throw 'Invalid executable was accepted.' }
    Write-Output 'PASS invalid checksum and traversal denied; verified flat ZIP extracted; invalid interpreter rejected.'
}
finally {
    if ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($testRoot)) -eq [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') -and
        [IO.Path]::GetFileName($testRoot) -match '^nlab-python-test-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}