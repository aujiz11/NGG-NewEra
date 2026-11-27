<#
.SYNOPSIS
Build selected filterscripts with the project's sampctl compiler and includes.
.EXAMPLE
.\build-filterscripts.ps1
.EXAMPLE
.\build-filterscripts.ps1 -Mode Recommended
.EXAMPLE
.\build-filterscripts.ps1 -File 'filterscripts/Mapping/Server.pwn'
.EXAMPLE
.\build-filterscripts.ps1 -Mode All -ContinueOnError
.EXAMPLE
.\build-filterscripts.ps1 -Mode All -WhatIf
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateSet('Recommended', 'File', 'All')]
    [string]$Mode,

    [string[]]$File = @(),

    [switch]$ContinueOnError
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$projectRoot = $PSScriptRoot
$filterscriptRoot = Join-Path $projectRoot 'filterscripts'
$compilerPath = $null
$includeArguments = @()
$passed = 0
$failed = 0

try {
    if ($File.Count -gt 0) {
        if ($Mode -and $Mode -ne 'File') {
            throw '-File can only be combined with -Mode File.'
        }
        $Mode = 'File'
    }

    if (-not $Mode) {
        Write-Host '1. Recommended, yom_buttons.pwn and all Mapping/*.pwn files'
        Write-Host '2. Specified file'
        Write-Host '3. All filterscripts'
        switch (Read-Host 'Choose 1, 2 or 3') {
            '1' { $Mode = 'Recommended' }
            '2' { $Mode = 'File' }
            '3' { $Mode = 'All' }
            default { throw 'Invalid selection.' }
        }
    }

    $candidates = @(switch ($Mode) {
        'Recommended' {
            Get-Item -LiteralPath (Join-Path $filterscriptRoot 'yom_buttons.pwn')
            Get-ChildItem -LiteralPath (Join-Path $filterscriptRoot 'Mapping') -Filter '*.pwn' -File -Recurse
        }
        'All' {
            Get-ChildItem -LiteralPath $filterscriptRoot -Filter '*.pwn' -File -Recurse
        }
        'File' {
            if (-not $File) { $File = @(Read-Host 'Source path, relative to the project root or absolute') }
            foreach ($sourcePath in $File) {
                if (-not [IO.Path]::IsPathRooted($sourcePath)) {
                    $sourcePath = Join-Path $projectRoot $sourcePath
                }
                $source = Get-Item -LiteralPath $sourcePath
                if ($source.PSIsContainer) { throw 'Specify a .pwn file, not a directory.' }
                if (-not $source.FullName.StartsWith($filterscriptRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
                    throw 'The selected file must be inside filterscripts/.'
                }
                $source
            }
        }
    })

    $sources = @($candidates | Where-Object {
        $_.Extension -ieq '.pwn' -and $_.FullName -notmatch '[\\/]not_used[\\/]'
    } | Sort-Object FullName -Unique)
    if ($sources.Count -eq 0) { throw 'No eligible .pwn files selected, .inc files and not_used/ are excluded.' }

    Write-Host ('Selected {0} filterscript(s).' -f $sources.Count)
    Push-Location -LiteralPath $projectRoot
    try {
        foreach ($source in $sources) {
            $relativePath = $source.FullName.Substring($projectRoot.Length + 1)
            $outputPath = [IO.Path]::ChangeExtension($source.FullName, '.amx')
            if (-not $PSCmdlet.ShouldProcess($relativePath, 'Compile to adjacent .amx')) { continue }

            if (-not $compilerPath) {
                $sampctl = (Get-Command sampctl -CommandType Application).Source
                $manifest = Get-Content -LiteralPath (Join-Path $projectRoot 'pawn.json') -Raw | ConvertFrom-Json
                $build = @($manifest.builds | Where-Object { $_.name -eq 'main' })
                if ($build.Count -ne 1) { throw 'pawn.json must contain one build named main.' }
                $buildArguments = @($build[0].args)

                # Read sampctl's resolved paths without changing the root manifest.
                $ErrorActionPreference = 'Continue'
                try {
                    $dryRun = @(& $sampctl build main --dryRun 2>&1)
                    $sampctlExit = $LASTEXITCODE
                }
                finally { $ErrorActionPreference = 'Stop' }
                if ($sampctlExit -ne 0) {
                    $dryRun | ForEach-Object { Write-Host $_ }
                    throw 'sampctl could not resolve the build environment.'
                }
                $commandLine = @($dryRun | ForEach-Object { $_.ToString() } | Where-Object {
                    $_ -match 'pawncc\.exe .* -i'
                })
                if ($commandLine.Count -ne 1 -or $commandLine[0] -notmatch ' (?<Compiler>[A-Za-z]:[\\/].*?pawncc\.exe) ') {
                    throw 'Cannot read the compiler path from sampctl dry-run output.'
                }
                $compilerPath = $Matches.Compiler
                if (-not (Test-Path -LiteralPath $compilerPath -PathType Leaf)) { throw 'Resolved compiler does not exist.' }
                $includeArguments = @([regex]::Matches($commandLine[0], ' -i(.+?)(?= -i|$)') | ForEach-Object {
                    '-i' + $_.Groups[1].Value.Trim()
                })
                if ($includeArguments.Count -eq 0) { throw 'No include paths were resolved.' }
            }

            Write-Host ('[BUILD] {0}' -f $relativePath)
            $compilerArguments = @($source.FullName, ('-D' + $source.DirectoryName), ('-o' + $outputPath)) + $buildArguments + $includeArguments
            $ErrorActionPreference = 'Continue'
            try {
                & $compilerPath @compilerArguments 2>&1 | ForEach-Object { Write-Host $_ }
                $compilerExit = $LASTEXITCODE
            }
            finally { $ErrorActionPreference = 'Stop' }

            if ($compilerExit -ne 0 -or -not (Test-Path -LiteralPath $outputPath -PathType Leaf)) {
                ++$failed
                Write-Host ('[FAILED] {0}, compiler exit code {1}.' -f $relativePath, $compilerExit) -ForegroundColor Red
                if (-not $ContinueOnError) { break }
            }
            else {
                ++$passed
                Write-Host ('[OK] {0} -> {1}' -f $relativePath, [IO.Path]::GetFileName($outputPath)) -ForegroundColor Green
            }
        }
    }
    finally { Pop-Location }

    Write-Host ('Finished. Succeeded: {0}, failed: {1}.' -f $passed, $failed)
    if ($failed -gt 0) { exit 1 }
    exit 0
}
catch {
    Write-Error -Message $_.Exception.Message -ErrorAction Continue
    exit 1
}
