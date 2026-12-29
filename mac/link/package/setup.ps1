# Installs or updates the Antcloud helper on a Windows cloud PC. With
# ANTCLOUD_HELPER set to 'remove' it removes the program and the shortcut, with
# 'forget' the sign-in on this PC too.
# Run it as one line in Windows PowerShell; see README.md. No admin rights.
# Everything is inside a script block so nothing stays in the session.

& {
    # Set at release time to the SHA-256 of antcloud-link.exe in this release.
    $Sha256 = 'A52325AC5A27A487C6050A59B0B947FF69C908F18F0B4432A4D469EF341562D5'
    $Url = 'https://github.com/SKgiet2021/antcloud-launcher/releases/download/helper-1/antcloud-link.exe'

    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    $oldTls = [Net.ServicePointManager]::SecurityProtocol
    $tmp = $null
    # Used up at once, so that the same window can install again afterwards.
    $mode = $env:ANTCLOUD_HELPER
    $global:LASTEXITCODE = 0
    Remove-Item Env:ANTCLOUD_HELPER -ErrorAction SilentlyContinue

    # Our own errors are already plain sentences, so the catch below knows.
    function Fail([string]$Message) {
        $e = New-Object System.Exception -ArgumentList $Message
        $e.Data['antcloud'] = $true
        throw $e
    }

    # Windows can hold a file for a moment after its program has closed.
    function Retry([scriptblock]$Do) {
        foreach ($i in 1..20) {
            try { & $Do; return } catch { Start-Sleep -Milliseconds 250 }
        }
        & $Do
    }

    function Show-Next {
        # The switch in the dot's list is remembered.
        if (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'AntcloudLink\host\off')) {
            Write-Host 'The helper is turned off. Click the small arrow (^) next to the clock,'
            Write-Host 'right-click the round dot and choose Turn on.'
            return
        }
        Write-Host 'Next: wait about half a minute. Then click the small arrow (^) next to the clock,'
        Write-Host 'right-click the round dot and choose Sign in. Use the same account as on the Mac.'
        Write-Host 'Already signed in on this PC? Then you are done.'
    }

    # Only a process whose file is exactly this helper counts.
    function Test-Running([string]$Path) {
        [bool](Get-Process antcloud-link -ErrorAction SilentlyContinue | Where-Object Path -eq $Path)
    }

    function Stop-Helper([string]$Path) {
        Get-Process antcloud-link -ErrorAction SilentlyContinue |
            Where-Object Path -eq $Path |
            Stop-Process -Force -ErrorAction SilentlyContinue
        foreach ($i in 1..50) {
            if (-not (Test-Running $Path)) { return }
            Start-Sleep -Milliseconds 100
        }
        Fail 'The helper did not close. Nothing was changed.'
    }

    function Test-Same([string]$Path) {
        try { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -eq $Sha256.Trim() } catch { $false }
    }

    # The new file is whole before it takes the old one's place, so a power cut
    # leaves the one or the other.
    function Put-File([string]$From, [string]$To) {
        $next = "$To.new"
        Copy-Item -LiteralPath $From -Destination $next -Force
        if (Test-Path -LiteralPath $To) { [IO.File]::Replace($next, $To, [NullString]::Value) }
        else { [IO.File]::Move($next, $To) }
    }

    # WScript.Shell cannot handle letters outside the PC's own language, for
    # example in the user name. Explorer's shortcut object can, but it only
    # changes a shortcut that exists.
    function Get-ExplorerLink([string]$Lnk) {
        $folder = (New-Object -ComObject Shell.Application).NameSpace([string](Split-Path $Lnk))
        $folder.ParseName([string](Split-Path $Lnk -Leaf)).GetLink
    }

    function Read-Shortcut([string]$Lnk) {
        $target = $null
        try { $target = (New-Object -ComObject WScript.Shell).CreateShortcut($Lnk).TargetPath } catch { }
        if (-not $target -or $target.Contains('?')) { $target = (Get-ExplorerLink $Lnk).Path }
        $target
    }

    function Save-Shortcut([string]$Lnk, [string]$Target) {
        try {
            $link = (New-Object -ComObject WScript.Shell).CreateShortcut($Lnk)
            $link.TargetPath = $Target
            if ($link.TargetPath -ne $Target) { throw 'letters were lost' }
            $link.Arguments = 'host'
            $link.WorkingDirectory = Split-Path $Target
            $link.Save()
        } catch {
            [IO.File]::Create($Lnk).Close()
            $link = Get-ExplorerLink $Lnk
            $link.Path = $Target
            $link.Arguments = 'host'
            $link.WorkingDirectory = Split-Path $Target
            $link.Save($Lnk)
        }
    }

    # The helper's own Startup shortcuts. One of yours with a similar name stays out of it.
    function Get-Shortcuts {
        $folder = [Environment]::GetFolderPath('Startup')
        Get-ChildItem -LiteralPath $folder -Filter 'Antcloud Link*.lnk' -ErrorAction SilentlyContinue | ForEach-Object {
            $target = $null
            try { $target = Read-Shortcut $_.FullName } catch { }
            $ours = $target -and (Split-Path $target -Leaf) -eq 'antcloud-link.exe'
            if ($ours -or $_.Name -eq 'Antcloud Link (host).lnk') {
                New-Object PSObject -Property @{ Path = $_.FullName; Target = $target; Ours = $ours }
            }
        }
    }

    # Finds a helper through the Startup shortcut, or through a running copy.
    function Find-Installed {
        $link = @(Get-Shortcuts) | Sort-Object { -not $_.Ours } | Select-Object -First 1
        $start = $null
        $exe = $null
        if ($link) {
            $start = $link.Path
            $exe = $link.Target
            if (-not $exe) { Fail 'I could not read the Startup shortcut. Nothing was changed.' }
        }
        if (-not $exe) {
            $proc = Get-Process antcloud-link -ErrorAction SilentlyContinue |
                Where-Object { $_.Path -and (Split-Path $_.Path -Leaf) -eq 'antcloud-link.exe' } |
                Select-Object -First 1
            if ($proc) { $start = $exe = $proc.Path }
        }
        return @{ Start = $start; Exe = $exe }
    }

    try {
        if (-not $env:LOCALAPPDATA) {
            Fail 'I could not find your local app folder. Nothing was changed.'
        }
        $startup = [Environment]::GetFolderPath('Startup')
        if (-not $startup) {
            Fail 'I could not find the Startup folder. Nothing was changed.'
        }

        if ($mode -eq 'remove' -or $mode -eq 'forget') {
            $found = Find-Installed
            $lnks = @(Get-Shortcuts | Where-Object { $_.Ours })
            $exe = $found.Exe
            if ($exe -and ((Split-Path $exe -Leaf) -ne 'antcloud-link.exe' -or -not (Test-Path -LiteralPath $exe))) {
                $exe = $null
            }
            if (-not $exe) {
                $proc = Get-Process antcloud-link -ErrorAction SilentlyContinue |
                    Where-Object { $_.Path -and (Split-Path $_.Path -Leaf) -eq 'antcloud-link.exe' } |
                    Select-Object -First 1
                if ($proc) { $exe = $proc.Path }
            }
            if (-not $exe) {
                $default = Join-Path $env:LOCALAPPDATA 'AntcloudLink\bin\antcloud-link.exe'
                # What an earlier removal could not delete counts too.
                if (@($default, "$default.old", "$default.new") | Where-Object { Test-Path -LiteralPath $_ }) { $exe = $default }
            }
            $saved = Join-Path $env:LOCALAPPDATA 'AntcloudLink\host'
            $forget = $mode -eq 'forget' -and (Test-Path -LiteralPath $saved)
            if (-not $exe -and $lnks.Count -eq 0 -and -not $forget) {
                Write-Host 'The Antcloud helper is not installed. Nothing was changed.'
                return
            }
            if ($exe) {
                Stop-Helper $exe
                try {
                    foreach ($file in $exe, "$exe.old", "$exe.new") {
                        if (Test-Path -LiteralPath $file) { Retry { Remove-Item -LiteralPath $file -Force } }
                    }
                    $bin = Split-Path $exe
                    if ($bin -eq (Join-Path $env:LOCALAPPDATA 'AntcloudLink\bin')) {
                        $left = Get-ChildItem -LiteralPath $bin -Force -ErrorAction SilentlyContinue | Select-Object -First 1
                        if (-not $left) { Remove-Item -LiteralPath $bin -Force -ErrorAction SilentlyContinue }
                    }
                } catch {
                    Fail 'The helper file could not be removed. Try again from a new PowerShell window.'
                }
            }
            try {
                foreach ($l in $lnks) { Remove-Item -LiteralPath $l.Path -Force }
            } catch {
                Fail 'The Startup shortcut could not be removed. Try again from a new PowerShell window.'
            }
            if ($forget) {
                try {
                    Retry { Remove-Item -LiteralPath $saved -Recurse -Force }
                } catch {
                    Fail 'The helper is removed, but its sign-in on this PC is not. Run the same line again.'
                }
            }
            if ($mode -eq 'forget') {
                Write-Host 'The Antcloud helper and its sign-in are removed from this PC.'
            } else {
                Write-Host 'The Antcloud helper is removed. Its sign-in on this PC is still there.'
            }
            return
        }

        if ($Sha256 -eq 'PUT-CHECKSUM-HERE' -or -not $Sha256.Trim()) {
            Fail 'The helper cannot be installed yet. Nothing was changed.'
        }

        $found = Find-Installed
        # Windows may have taken the file away. The shortcut then gets a new one.
        if ($found.Exe -and -not (Test-Path -LiteralPath $found.Exe)) { $found.Exe = $null }
        # A copy that runs without the shortcut would be gone after a restart.
        $loose = $null
        if ($found.Exe -and $found.Start -eq $found.Exe) {
            $loose = $found.Exe
            $found = @{ Start = $null; Exe = $null }
        }
        # A second time in a row: a restart would break off a sign-in under way.
        if ($found.Exe -and (Test-Same $found.Exe) -and (Test-Running $found.Exe)) {
            Write-Host 'The Antcloud helper is already installed and running.'
            Show-Next
            return
        }

        # A new temporary folder, removed at the end. The progress bar makes
        # Windows PowerShell 5.1 downloads very slow, so it is off.
        $tmp = Join-Path ([IO.Path]::GetTempPath()) ('antcloud-link-setup-' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        $new = Join-Path $tmp 'antcloud-link.exe'
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Write-Host 'Downloading the Antcloud helper. This can take a minute.'
        try {
            Invoke-WebRequest -Uri $Url -OutFile $new -UseBasicParsing
        } catch {
            Fail 'The helper could not be downloaded. Nothing was changed. Check the internet on this PC and run the same line again.'
        }
        try {
            $hash = (Get-FileHash -LiteralPath $new -Algorithm SHA256).Hash
        } catch {
            Fail 'The downloaded file could not be checked. Nothing was changed. Windows may have blocked it: look in Windows Security under Protection history.'
        }
        if ($hash -ne $Sha256.Trim()) {
            Fail 'The download is not complete, or it is not the expected file. Nothing was changed. Run the same line again.'
        }

        $start = $found.Start
        $exe = $found.Exe

        if ($exe) {
            if ((Split-Path $exe -Leaf) -ne 'antcloud-link.exe') {
                Fail 'The Antcloud Link shortcut in the Startup folder opens another program. Nothing was changed.'
            }
            # Keep the old file first, so it can be put back if the new one fails.
            $old = "$exe.old"
            $oldExisted = Test-Path -LiteralPath $old
            try {
                # After an update that broke off, the file kept then is the good
                # one: only a helper that runs may take its place.
                if (-not $oldExisted -or (Test-Running $exe)) { Put-File $exe $old }
            } catch {
                Fail 'The installed helper could not be copied. Nothing was changed.'
            }
            try {
                Stop-Helper $exe
            } catch {
                if (-not $oldExisted) { Remove-Item -LiteralPath $old -Force -ErrorAction SilentlyContinue }
                Fail 'The helper did not close. Nothing was changed.'
            }
            $works = $false
            $back = $false
            try {
                Retry { Put-File $new $exe }
                Start-Process -FilePath $start
                Start-Sleep -Seconds 5
                $works = Test-Running $exe
            } catch {
                $works = $false
            } finally {
                if (-not $works) {
                    try {
                        Stop-Helper $exe
                        Retry { Put-File $old $exe }
                        Start-Process -FilePath $start
                        Start-Sleep -Seconds 3
                        $back = Test-Running $exe
                    } catch {
                        $back = $false
                    }
                }
            }
            if ($works) {
                Write-Host 'The Antcloud helper is up to date and running.'
                Show-Next
                return
            }
            if ($back) { Fail 'The new helper did not stay open, so the old one is back.' }
            Fail 'The new helper did not stay open, and the old one does not run either. Restart this PC, then run the same line again.'
        }

        # Fresh install.
        $exe = Join-Path $env:LOCALAPPDATA 'AntcloudLink\bin\antcloud-link.exe'
        $dir = Split-Path $exe
        $lnk = $found.Start
        if (-not $lnk) {
            $lnk = Join-Path $startup 'Antcloud Link (host).lnk'
        }
        $hadExe = Test-Path -LiteralPath $exe
        $prev = Join-Path $tmp 'previous.exe'
        if ($hadExe) {
            try {
                Copy-Item -LiteralPath $exe -Destination $prev -Force
            } catch {
                Fail 'The existing file could not be copied. Nothing was changed.'
            }
        }
        $ok = $false
        try {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            if ($loose) { Stop-Helper $loose }
            Stop-Helper $exe
            Retry { Put-File $new $exe }
            Save-Shortcut $lnk $exe
            Start-Process -FilePath $lnk
            Start-Sleep -Seconds 5
            $ok = Test-Running $exe
        } catch {
            $ok = $false
        }
        if (-not $ok) {
            try { Stop-Helper $exe } catch { }
            Remove-Item -LiteralPath $lnk -Force -ErrorAction SilentlyContinue
            if ($hadExe) {
                Copy-Item -LiteralPath $prev -Destination $exe -Force -ErrorAction SilentlyContinue
            } else {
                Remove-Item -LiteralPath $exe -Force -ErrorAction SilentlyContinue
                $left = Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue | Select-Object -First 1
                if (-not $left) { Remove-Item -LiteralPath $dir -Force -ErrorAction SilentlyContinue }
            }
            if ($loose) { Start-Process -FilePath $loose -ErrorAction SilentlyContinue }
            Fail 'The helper did not start, so nothing was changed. Windows may have blocked it: look in Windows Security under Protection history.'
        }
        Write-Host 'The Antcloud helper is running.'
        Write-Host 'Did Windows ask about its firewall? You can choose Cancel. The helper works without it.'
        Show-Next
    } catch {
        $e = $_.Exception
        if (-not $e.Data['antcloud'] -and $e.InnerException) { $e = $e.InnerException }
        if ($e.Data['antcloud']) { Write-Host $e.Message }
        else { Write-Host 'The setup could not finish. Run the same line again.' }
        $global:LASTEXITCODE = 1 # for a program that runs this; the window stays open
    } finally {
        [Net.ServicePointManager]::SecurityProtocol = $oldTls
        if ($tmp -and (Test-Path -LiteralPath $tmp)) {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
