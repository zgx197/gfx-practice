param(
    [ValidateSet("Staged", "Head")]
    [string]$Mode = "Staged"
)

$ErrorActionPreference = "Stop"

$binaryExtensions = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
@(
    ".png", ".jpg", ".jpeg", ".gif", ".webp", ".ico",
    ".pdf", ".zip", ".7z", ".rar",
    ".mp3", ".wav", ".ogg", ".mp4", ".mov",
    ".ttf", ".otf", ".woff", ".woff2",
    ".dll", ".exe", ".pdb",
    ".fbx", ".glb", ".bin"
) | ForEach-Object { [void]$binaryExtensions.Add($_) }

function Get-GitOutputLines {
    param(
        [string[]]$Arguments
    )

    $result = & git @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "git $($Arguments -join ' ') failed."
    }

    if ($null -eq $result) {
        return @()
    }

    return @($result | Where-Object { $_ -ne "" })
}

function Get-GitBlobBytes {
    param(
        [string]$BlobId
    )

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = "git"
    $startInfo.Arguments = "cat-file blob $BlobId"
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.CreateNoWindow = $true

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    [void]$process.Start()

    $memoryStream = New-Object System.IO.MemoryStream
    $process.StandardOutput.BaseStream.CopyTo($memoryStream)
    $stderr = $process.StandardError.ReadToEnd()
    $process.WaitForExit()

    if ($process.ExitCode -ne 0) {
        throw "git cat-file blob $BlobId failed. $stderr"
    }

    return $memoryStream.ToArray()
}

function Test-ContainsCrlf {
    param(
        [byte[]]$Bytes
    )

    for ($i = 0; $i -lt ($Bytes.Length - 1); $i++) {
        if ($Bytes[$i] -eq 13 -and $Bytes[$i + 1] -eq 10) {
            return $true
        }
    }

    return $false
}

function Test-ValidUtf8 {
    param(
        [byte[]]$Bytes
    )

    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 239 -and $Bytes[1] -eq 187 -and $Bytes[2] -eq 191) {
        throw "contains UTF-8 BOM; use UTF-8 without BOM."
    }

    $utf8 = [System.Text.UTF8Encoding]::new($false, $true)
    [void]$utf8.GetString($Bytes)
}

function Get-BlobIdForPath {
    param(
        [string]$Path,
        [string]$Revision
    )

    if ($Revision -eq ":") {
        $spec = ":$Path"
    } else {
        $spec = "$Revision`:$Path"
    }

    $blobId = & git rev-parse $spec 2>$null
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($blobId)) {
        return $null
    }

    return $blobId.Trim()
}

if ($Mode -eq "Staged") {
    $paths = Get-GitOutputLines -Arguments @("diff", "--cached", "--name-only", "--diff-filter=ACMR")
    $revision = ":"
} else {
    $hasHead = & git rev-parse --verify HEAD 2>$null
    if ($LASTEXITCODE -ne 0) {
        exit 0
    }

    $paths = Get-GitOutputLines -Arguments @("ls-tree", "-r", "--name-only", "HEAD")
    $revision = "HEAD"
}

if ($paths.Count -eq 0) {
    exit 0
}

$errors = New-Object System.Collections.Generic.List[string]

foreach ($path in $paths) {
    $extension = [System.IO.Path]::GetExtension($path)
    if ($binaryExtensions.Contains($extension)) {
        continue
    }

    $blobId = Get-BlobIdForPath -Path $path -Revision $revision
    if ($null -eq $blobId) {
        continue
    }

    try {
        $bytes = Get-GitBlobBytes -BlobId $blobId

        if (Test-ContainsCrlf -Bytes $bytes) {
            $errors.Add("${path}: contains CRLF line endings; use LF.")
            continue
        }

        Test-ValidUtf8 -Bytes $bytes
    } catch {
        $errors.Add("${path}: $($_.Exception.Message)")
    }
}

if ($errors.Count -gt 0) {
    Write-Host ""
    Write-Host "Text file validation failed:" -ForegroundColor Red
    $errors | ForEach-Object { Write-Host " - $_" -ForegroundColor Red }
    Write-Host ""
    Write-Host "Required format: LF + UTF-8 (without BOM)." -ForegroundColor Yellow
    exit 1
}

Write-Host "Text file validation passed ($Mode)." -ForegroundColor Green
