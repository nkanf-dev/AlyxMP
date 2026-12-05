$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) {
    $dotnetDir = "C:\Program Files\dotnet"
    if (Test-Path (Join-Path $dotnetDir "dotnet.exe")) {
        $env:PATH = "$dotnetDir;$env:PATH"
    } else {
        throw "dotnet CLI not found."
    }
}

& "$root\build.ps1"
if ($LASTEXITCODE -ne 0) { throw "build.ps1 failed" }

dotnet run --project "$root\tests\Verify\Verify.csproj" -c Release --nologo
if ($LASTEXITCODE -ne 0) { throw "Verify tests failed" }
