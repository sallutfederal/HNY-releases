# HNY Global Installer for Windows
# Usage: irm https://sallutfederal.github.io/HNY-releases/install.ps1 | iex

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
} catch {
    # Ignore on newer .NET runtimes where TLS 1.2+ is enabled by default.
}

$Repo = if ($env:HNY_REPO) { $env:HNY_REPO.Trim() } else { "sallutfederal/HNY-releases" }
$RequestedVersion = if ($env:HNY_VERSION) { $env:HNY_VERSION.Trim() } else { "latest" }
$InstallDir = if ($env:HNY_INSTALL_DIR) { $env:HNY_INSTALL_DIR.Trim() } else { Join-Path $env:LOCALAPPDATA "HNY\bin" }
$LocalBinary = if ($env:HNY_LOCAL_BINARY) { $env:HNY_LOCAL_BINARY.Trim() } else { "" }

function Get-WindowsArch {
    $rawArch = if ($env:PROCESSOR_ARCHITEW6432) {
        $env:PROCESSOR_ARCHITEW6432
    } else {
        $env:PROCESSOR_ARCHITECTURE
    }
    switch -Regex ($rawArch) {
        "ARM64" { return "arm64" }
        "AMD64|x86_64" { return "x64" }
        default { throw "Arquitetura nao suportada: $rawArch (esperado x64 ou arm64)." }
    }
}

function Ensure-UserPathContains {
    param([Parameter(Mandatory = $true)][string]$TargetDir)

    if ($env:HNY_NO_PATH_MODIFY -eq "1") {
        $env:PATH = "$TargetDir;$env:PATH"
        return
    }

    $normalizedTarget = $TargetDir.TrimEnd("\")
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $existingParts = @()
    if ($userPath) {
        $existingParts = $userPath -split ";" | Where-Object { $_.Trim() -ne "" }
    }

    $alreadyInUserPath = $false
    foreach ($part in $existingParts) {
        if ($part.TrimEnd("\") -ieq $normalizedTarget) {
            $alreadyInUserPath = $true
            break
        }
    }

    if (-not $alreadyInUserPath) {
        $newUserPath = if ($existingParts.Count -gt 0) {
            ($existingParts + $TargetDir) -join ";"
        } else {
            $TargetDir
        }
        [Environment]::SetEnvironmentVariable("Path", $newUserPath, "User")
    }

    $sessionParts = ($env:PATH -split ";") | Where-Object { $_.Trim() -ne "" }
    $inSession = $false
    foreach ($part in $sessionParts) {
        if ($part.TrimEnd("\") -ieq $normalizedTarget) {
            $inSession = $true
            break
        }
    }
    if (-not $inSession) {
        $env:PATH = "$TargetDir;$env:PATH"
    }
}

function Verify-AssetChecksum {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string]$AssetName,
        [Parameter(Mandatory = $true)][string]$ChecksumsUrl,
        [Parameter(Mandatory = $true)][hashtable]$Headers
    )

    try {
        $checksumContent = (Invoke-WebRequest -Uri $ChecksumsUrl -Headers $Headers -UseBasicParsing).Content
    } catch {
        return
    }

    if (-not $checksumContent) { return }
    $expectedHash = $null
    foreach ($line in ($checksumContent -split "`r?`n")) {
        if ($line -match "^([0-9a-fA-F]{64})\s+\*?(.+)$") {
            $hashCandidate = $Matches[1].ToLowerInvariant()
            $nameCandidate = $Matches[2].Trim()
            if ($nameCandidate -eq $AssetName) {
                $expectedHash = $hashCandidate
                break
            }
        }
    }

    if ($expectedHash) {
        $actualHash = (Get-FileHash -Path $FilePath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actualHash -ne $expectedHash) {
            throw "Falha na verificacao SHA-256 de $AssetName. Esperado: $expectedHash, obtido: $actualHash"
        }
        Write-Host "  [ok] SHA-256 verificado" -ForegroundColor DarkGray
    }
}

Write-Host ""
Write-Host "=============================================" -ForegroundColor Yellow
Write-Host "  Instalando HNY / AP2 CLI globalmente" -ForegroundColor Yellow
Write-Host "=============================================" -ForegroundColor Yellow

$arch = Get-WindowsArch
$assetName = "hny-windows-$arch.exe"
$headers = @{ "User-Agent" = "HNY-Installer" }

$tempDir = Join-Path ([IO.Path]::GetTempPath()) ("hny-install-" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
$tempBinary = Join-Path $tempDir $assetName

try {
    if ($LocalBinary) {
        if (-not (Test-Path -LiteralPath $LocalBinary)) {
            throw "Binario local nao encontrado: $LocalBinary"
        }
        Write-Host "-> Usando binario local: $LocalBinary" -ForegroundColor Cyan
        Copy-Item -LiteralPath $LocalBinary -Destination $tempBinary -Force
    } else {
        $releaseTag = $RequestedVersion
        $assetUrl = $null
        $checksumsUrl = $null

        if ($RequestedVersion -eq "latest") {
            $release = $null
            if ($Repo -eq "sallutfederal/HNY-releases") {
                $manifestUrl = "https://sallutfederal.github.io/HNY-releases/latest.json"
                Write-Host "-> Consultando ultima release em $manifestUrl..." -ForegroundColor Cyan
                try {
                    $release = Invoke-RestMethod -Uri $manifestUrl -Headers ($headers + @{ "Cache-Control" = "no-cache" })
                } catch {
                    $release = $null
                }
            }

            if ($release -and $release.tag_name) {
                $releaseTag = $release.tag_name
                $matchedAsset = $release.assets | Where-Object { $_.name -eq $assetName } | Select-Object -First 1
                if ($matchedAsset) {
                    $assetUrl = $matchedAsset.browser_download_url
                }
                $matchedChecksums = $release.assets | Where-Object { $_.name -eq "checksums.txt" } | Select-Object -First 1
                if ($matchedChecksums) {
                    $checksumsUrl = $matchedChecksums.browser_download_url
                }
            } else {
                Write-Host "-> Consultando ultima release em $Repo..." -ForegroundColor Cyan
                try {
                    $webLatest = Invoke-WebRequest -Uri "https://github.com/$Repo/releases/latest" -Headers $headers -UseBasicParsing
                    $resolvedUri = $webLatest.BaseResponse.ResponseUri.AbsoluteUri
                    if ($resolvedUri -match "/releases/tag/([^/?#]+)") {
                        $releaseTag = $Matches[1]
                    }
                } catch {
                    $releaseTag = $null
                }

                if (-not $releaseTag -or $releaseTag -eq "latest") {
                    $releaseApiUrl = "https://api.github.com/repos/$Repo/releases/latest"
                    try {
                        $release = Invoke-RestMethod -Uri $releaseApiUrl -Headers $headers
                        $releaseTag = $release.tag_name
                    } catch {
                        throw "Nao foi possivel encontrar uma release publicada em https://github.com/$Repo/releases."
                    }
                }
                $assetUrl = "https://github.com/$Repo/releases/download/$releaseTag/$assetName"
                $checksumsUrl = "https://github.com/$Repo/releases/download/$releaseTag/checksums.txt"
            }
        } else {
            if (-not $releaseTag.StartsWith("hny-v")) {
                $releaseTag = "hny-v$releaseTag"
            }
            $assetUrl = "https://github.com/$Repo/releases/download/$releaseTag/$assetName"
            $checksumsUrl = "https://github.com/$Repo/releases/download/$releaseTag/checksums.txt"
        }

        if (-not $assetUrl) {
            throw "Asset $assetName nao encontrado na release $releaseTag de $Repo."
        }

        Write-Host "-> Baixando $assetName ($releaseTag)..." -ForegroundColor Cyan
        Invoke-WebRequest -Uri $assetUrl -OutFile $tempBinary -Headers $headers -UseBasicParsing

        if ($checksumsUrl) {
            Verify-AssetChecksum -FilePath $tempBinary -AssetName $assetName -ChecksumsUrl $checksumsUrl -Headers $headers
        }
    }

    if (-not (Test-Path -LiteralPath $InstallDir)) {
        New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
    }

    $targetExe = Join-Path $InstallDir "hny.exe"

    # Retira eventual Hub daemon antigo em execucao para que a versao nova assuma de imediato
    $hubLockFile = Join-Path $env:USERPROFILE ".cline\data\locks\hub\production.json"
    if (Test-Path -LiteralPath $hubLockFile) {
        try {
            $hubMeta = Get-Content -LiteralPath $hubLockFile -Raw | ConvertFrom-Json
            if ($hubMeta -and $hubMeta.pid) {
                $hubProc = Get-Process -Id ([int]$hubMeta.pid) -ErrorAction SilentlyContinue
                if ($hubProc -and ($hubProc.ProcessName -match "^(hny|bun)$")) {
                    Stop-Process -Id $hubProc.Id -Force -ErrorAction SilentlyContinue
                    Start-Sleep -Milliseconds 300
                }
            }
            Remove-Item -LiteralPath $hubLockFile -Force -ErrorAction SilentlyContinue
        } catch {
            # Ignora erros ao encerrar Hub antigo
        }
    }

    Copy-Item -LiteralPath $tempBinary -Destination $targetExe -Force

    Ensure-UserPathContains -TargetDir $InstallDir

    $installedVersion = (& $targetExe --version 2>$null | Out-String).Trim()
    if (-not $installedVersion) {
        throw "O binario foi copiado para $targetExe, mas falhou ao executar '--version'."
    }

    Write-Host ""
    Write-Host "  [OK] HNY v$installedVersion instalado em $InstallDir" -ForegroundColor Green
    Write-Host "  Comando global: hny" -ForegroundColor White
    Write-Host "  Execute agora no terminal: hny" -ForegroundColor Yellow
    Write-Host ""
} finally {
    Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}
