# Chris's game library | Windows PowerShell 5.1 or PowerShell 7 on Windows
# Start under the Windows account used for gaming. No admin rights needed for inventory.
# The whole file can be pasted into PowerShell. The default action is always cancel.
# No direct file deletion, registry edits, shutdown commands, or silent uninstalls.
& {
    $ErrorActionPreference = 'Stop'
    $displayDrives = @('C:', 'D:', 'E:')
    $extraRoots = @{}
    $sizes = @{}

    function Clean-Text($value) {
        (([string]$value -replace '[\x00-\x1F\x7F-\x9F\u202A-\u202E\u2066-\u2069]', ' ').Trim())
    }
    function Local-Path($value) {
        $s = [Environment]::ExpandEnvironmentVariables(([string]$value).Trim().Trim('"')).Replace('/','\')
        if ($s -notmatch '^[a-z]:\\' -or $s.Substring(0,2) -notin $allDrives) { return '' }
        $s = $s.TrimEnd('\')
        while ($s.Contains('\\')) { $s = $s.Replace('\\','\') }
        if ($s.Length -lt 4 -or $s.Substring(2) -match '[:<>|*?"\x00-\x1f]|\\\.{1,2}(\\|$)|[. ](\\|$)') { return '' }
        $s.Substring(0,1).ToUpperInvariant() + $s.Substring(1)
    }
    function Parent-Of($s) { if ($s -match '^(.+)\\[^\\]+$') { return $Matches[1] }; return '' }
    function Tail-Of($s) { return ([string]$s -split '\\')[-1] }
    function Exists-Here($path, $type='Container') {
        if (-not $path) { return $false }
        return [bool](Test-Path -LiteralPath $path -PathType $type -ErrorAction SilentlyContinue)
    }
    function Has-Overlap($first, $second) {
        if (-not $first -or -not $second) { return $false }
        $a = $first.TrimEnd('\') + '\'
        $b = $second.TrimEnd('\') + '\'
        return ($a.StartsWith($b,[StringComparison]::OrdinalIgnoreCase) -or $b.StartsWith($a,[StringComparison]::OrdinalIgnoreCase))
    }
    function In-GiB($value) {
        if ([double]$value -le 0) { return '-' }
        if ($value -lt 1MB) { return '<1 MiB' }
        if ($value -lt 1GB) { return ('{0:N0} MiB' -f ($value / 1MB)) }
        return ('{0:N1} GiB' -f ($value / 1GB))
    }
    function As-Bytes($s,$factor=1) {
        $n = 0L
        if ([long]::TryParse([string]$s,[ref]$n) -and $n -gt 0 -and $n -lt (1PB / $factor)) { return ($n * $factor) }
        return 0L
    }
    function Get-Drives {
        Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3 OR DriveType=2' |
            Where-Object { $_.Size -gt 0 -and $_.DeviceID -match '^[A-Z]:$' }
    }
    function Read-Text($path) {
        if (-not (Exists-Here $path Leaf)) { return '' }
        try { return (Get-Content -LiteralPath $path -Raw -Encoding UTF8 -ErrorAction Stop) }
        catch { $db.Issues["Cannot read $(Tail-Of $path)"] = 1; return '' }
    }
    function Read-Json($path) {
        $raw = Read-Text $path
        if ($raw) {
            try { return ($raw | ConvertFrom-Json) }
            catch { $db.Issues["Invalid data in $(Tail-Of $path)"] = 1 }
        }
    }
    function List-Files($dir, $mask) {
        if (Exists-Here $dir) {
            try { Get-ChildItem -LiteralPath $dir -Force -File -Filter $mask | Select-Object -ExpandProperty Name }
            catch { $db.Issues["Cannot list $(Tail-Of $dir)"] = 1 }
        }
    }
    function Registry-Value($key,$field) {
        try { (Get-ItemProperty -LiteralPath $key -Name $field -ErrorAction Stop).$field } catch {}
    }
    function Get-Registrations {
        foreach ($hive in 'HKLM:', 'HKCU:') {
            foreach ($prefix in 'Software','Software\WOW6432Node') {
                $key = "$hive\$prefix\Microsoft\Windows\CurrentVersion\Uninstall"
                if (Test-Path -LiteralPath $key -ErrorAction SilentlyContinue) {
                    Get-ItemProperty -Path "$key\*" -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName }
                }
            }
        }
    }
    function Add-Entry {
        param($Store,$Kind,$Title,$Folder,$Origin,$Bytes=0L,$Reg=$null,$Identity='')
        $path = Local-Path $Folder
        $label = Clean-Text $Title
        if (-not $label) { return }
        if (-not $path -or -not (Exists-Here $path)) {
            if (-not $Reg) { return }
            $path = ''
        }
        if ($Store -ne 'Steam' -and $path -match '\\steamapps(\\|$)') { return }
        $key = "$Store|$Kind|$path"
        if (-not $path) { $key += "|$label" }
        if ($Store -eq 'Steam' -and $Identity) { $key = "Steam|$Kind|$Identity|$path" }
        if ($Reg -and -not $db.Rows.ContainsKey($key)) {
            $same = @($db.Rows.Values | Where-Object {
                $_.Store -eq $Store -and $_.Kind -eq $Kind -and
                ($_.Title -eq $label -or ($Identity -and $_.Identity -eq $Identity) -or $Kind -eq 'Launcher') -and
                (-not $path -or (Has-Overlap $_.Folder $path))
            })
            if ($same.Count -eq 1) { $key = $same[0].Key }
        }
        if ($db.Rows.ContainsKey($key)) {
            $old = $db.Rows[$key]
            if ($Reg) {
                if ($old.Origin -eq 'Folder marker') { $old.Title = $label }
                if ($old.Reg -and $old.Reg.PSPath -ne $Reg.PSPath) { $old.Ambiguous = $true }
                else { $old.Reg = $Reg }
                if ($old.Title -ne $label -and $Kind -eq 'Game') { $old.WindowsName = $label }
            }
            if ($Bytes -gt 0 -and $old.Bytes -le 0) { $old.Bytes = $Bytes }
            if ($old.Origin -notlike "*$Origin*") { $old.Origin += " + $Origin" }
            return
        }
        $drive = if ($path) { $path.Substring(0,2) } else { '?' }
        $db.Rows[$key] = [pscustomobject]@{
            Store=$Store; Kind=$Kind; Title=$label; Folder=$path; Drive=$drive; Origin=$Origin
            Bytes=$Bytes; Reg=$Reg; Key=$key; Identity=$Identity; WindowsName=''; Ambiguous=$false
        }
    }
    function Read-Acf($s,$key) {
        if ($s -match ('(?im)^\s*"' + $key + '"\s*"([^"]*)"')) { return $Matches[1] }
        return ''
    }
    function Add-SteamLibrary($location) {
        $root = Local-Path $location
        if (-not $root) { return }
        $apps = if ($root -match '\\steamapps$') { $root } else { "$root\steamapps" }
        if ($db.SteamRoots.ContainsKey($apps) -or -not (Exists-Here $apps)) { return }
        $db.SteamRoots[$apps] = 1
        foreach ($name in (List-Files $apps 'appmanifest_*.acf')) {
            $s = Read-Text "$apps\$name"
            $id = Read-Acf $s 'appid'
            $sub = Read-Acf $s 'installdir'
            $title = Read-Acf $s 'name'
            if ($id -notmatch '^\d+$' -or $id -eq '228980' -or -not $sub) { continue }
            if (-not $title) { $title = $sub }
            Add-Entry Steam Game $title "$apps\common\$sub" 'ACF' (As-Bytes (Read-Acf $s 'SizeOnDisk')) $null $id
        }
        foreach ($f in @("$apps\libraryfolders.vdf","$(Parent-Of $apps)\config\libraryfolders.vdf")) {
            $vdf = Read-Text $f
            foreach ($match in [regex]::Matches([string]$vdf,'(?im)^\s*"(?:path|[0-9]+)"\s+"([a-z]:[\\/][^"]+)"')) {
                Add-SteamLibrary $match.Groups[1].Value
            }
        }
    }
    function Find-Epic {
        $man = "$env:ProgramData\Epic\EpicGamesLauncher\Data\Manifests"
        foreach ($file in (List-Files $man '*.item')) {
            $m = Read-Json "$man\$file"
            if (-not $m -or -not $m.InstallLocation) { continue }
            if ($m.MainGameAppName -and $m.AppName -and $m.MainGameAppName -ne $m.AppName) { continue }
            if ($m.AppName -match '^(UE_|EpicGamesLauncher|EpicOnlineServices)' -or $m.DisplayName -match '^Unreal Engine') { continue }
            $name = if ($m.DisplayName) { $m.DisplayName } else { Tail-Of $m.InstallLocation }
            $origin = if ($m.bIsIncompleteInstall -eq $true) { 'Incomplete Epic install' } else { 'Epic manifest' }
            Add-Entry Epic Game $name $m.InstallLocation $origin (As-Bytes $m.InstallSize)
        }
        $data = Read-Json "$env:ProgramData\Epic\UnrealEngineLauncher\LauncherInstalled.dat"
        foreach ($app in $data.InstallationList) {
            if ($app.InstallLocation -and $app.AppName -notmatch '^(UE_|EpicGamesLauncher|EpicOnlineServices)') {
                $path = Local-Path $app.InstallLocation
                Add-Entry Epic Game (Tail-Of $path) $path 'Epic index'
            }
        }
    }
    function Add-RiotGame($folder,$product='',$source='Riot metadata') {
        $p = Local-Path $folder
        if (-not $p -or $p -match '\\Riot Client($|\\)') { return }
        if ($p -match '\\VALORANT$' -and (Exists-Here "$p\live\VALORANT.exe" Leaf)) { $p += '\live' }
        $title = switch -Regex ("$product $p") {
            'valorant' { 'VALORANT'; break }
            'league[_ ]of[_ ]legends|LeagueClient' { 'League of Legends'; break }
            'runeterra' { 'Legends of Runeterra'; break }
            '2xko|lion[.]' { '2XKO'; break }
            default { Tail-Of $p }
        }
        if ("$product $p" -match '(\.pbe\b|\\pbe\b|League of Legends PBE)') { $title += ' PBE' }
        Add-Entry Riot Game $title $p $source 0 $null $product
    }
    function Find-Riot {
        $base = "$env:ProgramData\Riot Games"
        $locations = Read-Json "$base\RiotClientInstalls.json"
        foreach ($field in 'rc_default','rc_live','rc_beta') {
            $client = Local-Path $locations.$field
            if ($client -and (Exists-Here $client Leaf)) {
                Add-Entry Riot Launcher 'Riot Client' (Parent-Of $client) 'Riot client index'
            }
        }
        $md = "$base\Metadata"
        if (Exists-Here $md) {
            foreach ($dir in (Get-ChildItem -LiteralPath $md -Directory -ErrorAction SilentlyContinue)) {
                if ($dir.Name -match '^(Riot_Client|Vanguard)') { continue }
                $sub = "$md\$($dir.Name)"
                foreach ($file in (List-Files $sub '*.product_settings.yaml')) {
                    $yaml = Read-Text "$sub\$file"
                    if ($yaml -match '(?im)^\s*product_install_full_path:\s*(.+?)\s*$') {
                        Add-RiotGame ($Matches[1].Trim().Trim('"').Trim("'")) $dir.Name
                    }
                }
            }
        }
        foreach ($pair in $locations.associated_client.PSObject.Properties) {
            if ($pair.Name -match '^[A-Z]:[\\/]') { Add-RiotGame $pair.Name }
        }
    }
    function Find-BattleLocations {
        # Recover candidate UTF-8 paths from a bounded copy of the Agent index.
        # Paths alone never register a game. A local Blizzard build marker must agree.
        $index = "$env:ProgramData\Battle.net\Agent\product.db"
        if (Exists-Here $index Leaf) {
            try {
                $fi = Get-Item -LiteralPath $index
                if ($fi.Length -gt 0 -and $fi.Length -lt 16MB) {
                    $text = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($fi.FullName))
                    $paths = [regex]::Matches($text,'(?i)[a-z]:[\\/][^\x00-\x1F\x7F\uFFFD|?*"<>:]{1,480}')
                    foreach ($candidate in ($paths | Select-Object -First 500)) {
                        $base = Local-Path $candidate.Value
                        if (-not $base -or $base -match '\\(steamapps|Battle\.net\\Agent)(\\|$)') { continue }
                        if ((Exists-Here "$base\.build.info" Leaf) -or (Exists-Here "$base\Battle.net Launcher.exe" Leaf)) {
                            Check-Folder $base
                        }
                    }
                }
            } catch { $db.Issues['Battle.net Agent index unavailable'] = 1 }
        }
        foreach ($root in 'HKLM:\Software\Blizzard Entertainment','HKLM:\Software\WOW6432Node\Blizzard Entertainment','HKCU:\Software\Blizzard Entertainment') {
            if (-not (Exists-Here $root)) { continue }
            foreach ($child in (Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue)) {
                $location = Local-Path (Registry-Value $child.PSPath 'InstallPath')
                if ($location) { Check-Folder $location }
            }
        }
    }
    function Find-Registered($row) {
        $label = Clean-Text $row.DisplayName
        $cmd = [string]$row.UninstallString
        $pub = [string]$row.Publisher
        $key = [string]$row.PSChildName
        $kind = 'Game'
        $id = ''
        if ($key -match '^Steam App (\d+)$') {
            $steamId = $Matches[1]
            $install = Local-Path $row.InstallLocation
            if ($steamId -ne '228980' -and $install -and $install -match '^(.+\\steamapps)\\common\\.+$') {
                Add-SteamLibrary $Matches[1]
                Add-Entry Steam Game $label $install 'Windows' (As-Bytes $row.EstimatedSize 1024) $null $steamId
            }
            return
        }
        if ($cmd -match 'steam://|\\steam\.exe"?(?:\s|$)') { return }
        if ($label -match '^(Riot Vanguard|Epic Online Services|Easy Anti-Cheat|BattlEye|Blizzard Update Agent|Epic Games Launcher Prerequisites|Unreal Engine|UE[45] Prerequisites|Riot Vanguard Installer)') { return }
        if ($label -match '^(Epic Games Launcher|Epic Games Launcher Preview)$') { $store='Epic'; $kind='Launcher' }
        elseif ($label -match '^(Riot Client|Riot Games Client)$') { $store='Riot'; $kind='Launcher' }
        elseif ($label -match '^(Blizzard\s+)?Battle\.net( Desktop App)?( Beta)?$|^Blizzard App$') { $store='Battle.net'; $kind='Launcher' }
        elseif ($key -like 'Riot Game *' -or $cmd -match 'RiotClientServices\.exe.+--uninstall-product=' -or $pub -match '^Riot Games') {
            $store='Riot'
            if ($key -match '^Riot Game (.+)$') { $id=$Matches[1] }
        }
        elseif ($cmd -match 'Blizzard Uninstaller\.exe|Battle\.net( Launcher)?\.exe.+uninstall' -or $pub -match '^Blizzard Entertainment') { $store='Battle.net' }
        elseif ($cmd -match 'EpicGamesLauncher\.exe|com\.epicgames\.launcher:' -or $key -like 'EpicGamesLauncher *') { $store='Epic' }
        else { return }
        $p = Local-Path $row.InstallLocation
        $icon = Local-Path (([string]$row.DisplayIcon -replace ',\s*-?\d+\s*$','').Trim().Trim('"'))
        if ((-not $p -or -not (Exists-Here $p)) -and $icon -match '\.exe$' -and (Exists-Here $icon Leaf)) {
            $p = Parent-Of $icon
            if ($kind -eq 'Launcher') { $p = $p -replace '\\(Launcher\\)?Portal\\Binaries\\Win(32|64)$','' }
            elseif ($p -match '\\Riot Client($|\\)|\\Battle\.net(\\|$)|\\Launcher\\Portal\\') { $p = '' }
            elseif ($store -eq 'Battle.net') { $p = $p -replace '\\(Support(64)?|_retail_|_classic_|_classic_era_)$','' }
        }
        if (-not $p -and $kind -eq 'Launcher' -and $cmd -match '^"([^"]+\\(?:RiotClientServices|Battle\.net Launcher|EpicGamesLauncher)\.exe)"') {
            $candidate = Local-Path $Matches[1]
            if ($candidate -and (Exists-Here $candidate Leaf)) { $p = Parent-Of $candidate }
        }
        if ($p -match '\\steamapps(\\|$)') { return }
        if ($kind -eq 'Launcher' -and $store -eq 'Epic' -and $p -and (Exists-Here "$p\Launcher\Portal")) { $p += '\Launcher' }
        Add-Entry $store $kind $label $p 'Windows' (As-Bytes $row.EstimatedSize 1024) $row $id
    }
    function Check-Folder($folder) {
        $p = Local-Path $folder
        if (-not $p -or -not (Exists-Here $p)) { return }
        if ((Tail-Of $p) -eq 'steamapps') { Add-SteamLibrary $p; return }
        if ($p -match '\\steamapps(\\|$)') { return }
        if (Exists-Here "$p\steamapps") { Add-SteamLibrary $p }
        if (Exists-Here "$p\Steam.exe" Leaf) { Add-Entry Steam Launcher Steam $p 'Launcher file' }
        if (Exists-Here "$p\RiotClientServices.exe" Leaf) { Add-Entry Riot Launcher 'Riot Client' $p 'Launcher file' }
        if (Exists-Here "$p\Battle.net Launcher.exe" Leaf) { Add-Entry Battle.net Launcher 'Battle.net' $p 'Launcher file' }
        if ((Exists-Here "$p\Portal\Binaries\Win64\EpicGamesLauncher.exe" Leaf) -or (Exists-Here "$p\Portal\Binaries\Win32\EpicGamesLauncher.exe" Leaf)) {
            Add-Entry Epic Launcher 'Epic Games Launcher' $p 'Launcher file'
        }
        if ((Exists-Here "$p\VALORANT.exe" Leaf) -or (Exists-Here "$p\LeagueClient.exe" Leaf) -or (Exists-Here "$p\LoR.exe" Leaf)) {
            Add-RiotGame $p '' 'Folder marker'
        }
        if ((Exists-Here "$p\.egstore") -and (Tail-Of $p) -notmatch '^(UE_|Launcher$)') { Add-Entry Epic Game (Tail-Of $p) $p 'Folder marker' }
        if (Exists-Here "$p\.build.info" Leaf) {
            $build = Read-Text "$p\.build.info"
            if ($build -match '(?im)^(Branch|Product|Region)!|Build Key!') { Add-Entry Battle.net Game (Tail-Of $p) $p 'Folder marker' }
        }
    }
    function Find-Folders {
        foreach ($drive in $allDrives) {
            foreach ($sub in 'steamapps','Steam','SteamLibrary','Program Files\Steam','Program Files (x86)\Steam','Riot Games\Riot Client','Riot Games\VALORANT\live','Riot Games\League of Legends','Program Files\Epic Games\Launcher','Program Files (x86)\Epic Games\Launcher','Program Files (x86)\Battle.net','Program Files\Battle.net','Battle.net') {
                Check-Folder "$drive\$sub"
            }
            foreach ($sub in 'Epic Games','Program Files\Epic Games','Program Files (x86)\Epic Games','Riot Games','Blizzard','Battle.net','Games','Games\Epic Games','Games\Riot Games','Games\Blizzard') {
                $base = "$drive\$sub"
                if (-not (Exists-Here $base)) { continue }
                foreach ($child in (Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue)) {
                    if (-not ($child.Attributes -band [IO.FileAttributes]::ReparsePoint)) { Check-Folder "$base\$($child.Name)" }
                }
            }
        }
        foreach ($root in $extraRoots.Keys) { Check-Folder $root }
    }
    function Scan-Inventory {
        $db = @{ Rows=@{}; SteamRoots=@{}; Issues=@{} }
        $regs = @(Get-Registrations)
        foreach ($key in 'HKCU:\Software\Valve\Steam','HKLM:\Software\Valve\Steam','HKLM:\Software\WOW6432Node\Valve\Steam') {
            foreach ($field in 'SteamPath','InstallPath') { Add-SteamLibrary (Registry-Value $key $field) }
        }
        foreach ($row in $regs) {
            if ($row.DisplayName -eq 'Steam') { Add-SteamLibrary $row.InstallLocation }
        }
        Find-Epic
        Find-Riot
        Find-BattleLocations
        Find-Folders
        foreach ($row in $regs) {
            try { Find-Registered $row }
            catch { $db.Issues['Unreadable Windows installation record'] = 1 }
        }
        foreach ($row in $db.Rows.Values) {
            if ($row.Store -eq 'Steam') { continue }
            if ($row.Folder -match '\\steamapps(\\|$)') { $row.Ambiguous = $true }
            foreach ($steamFolder in $db.SteamRoots.Keys) {
                if (Has-Overlap $row.Folder $steamFolder) { $row.Ambiguous = $true }
            }
        }
        return $db
    }

    # Optional full search. Avoid system data, cloud sync folders and directory links.
    # Reparse points are never followed by the tree walker. A skipped folder is not proof of absence.
    function Walk-Library($root, [switch]$MeasureOnly) {
        $stack = New-Object 'System.Collections.Generic.Stack[string]'
        $stack.Push($root)
        $sum = 0L
        $count = 0
        $missed = 0
        while ($stack.Count) {
            $dir = $stack.Pop()
            $count++
            if ($count % 400 -eq 0) { Write-Progress -Activity "Scanning $root" -Status "$count folders checked" }
            try {
                $info = [IO.DirectoryInfo]::new($dir)
                if ($info.Attributes -band [IO.FileAttributes]::ReparsePoint) { $missed++; continue }
                if ($MeasureOnly) {
                    foreach ($file in $info.EnumerateFiles()) {
                        if (-not ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $sum += $file.Length }
                    }
                } else {
                    if ($info.Name -eq 'steamapps') { $extraRoots[$dir]=1; continue }
                    if ($info.Name -eq '.egstore') { $extraRoots[$info.Parent.FullName]=1; continue }
                    $marked = $false
                    foreach ($file in $info.EnumerateFiles()) {
                        if ($file.Name -in @('RiotClientServices.exe','VALORANT.exe','LeagueClient.exe','LoR.exe','Battle.net Launcher.exe','Steam.exe','.build.info')) {
                            $extraRoots[$dir] = 1; $marked=$true; break
                        }
                        if ($file.Name -eq 'EpicGamesLauncher.exe' -and $dir -match '\\Portal\\Binaries\\Win(32|64)$') {
                            $extraRoots[($dir -replace '\\Portal\\Binaries\\Win(32|64)$','')]=1
                        }
                    }
                    if ($marked -and $info.GetFiles('Steam.exe').Count -eq 0) { continue }
                }
                foreach ($child in $info.EnumerateDirectories()) {
                    if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) { $missed++; continue }
                    if (-not $MeasureOnly -and $child.Name -match '^(Windows|WindowsApps|System Volume Information|\$Recycle.Bin|OneDrive( - .*)?|Recovery|Installer|Temp|WinSxS|ProgramData)$') { continue }
                    $stack.Push($child.FullName)
                }
            } catch { $missed++ }
        }
        Write-Progress -Activity "Scanning $root" -Completed
        if ($MeasureOnly) { return [pscustomobject]@{Bytes=$sum;Skipped=$missed} }
        Write-Host "$root  $count folders checked, $missed linked or inaccessible entries skipped."
    }

    # Convert a known, interactive vendor command to a structured plan.
    # Never run arbitrary UninstallString text, a shell, a silent switch or a script from the registry.
    function Has-VendorSignature($file,$brand) {
        if (-not (Exists-Here $file Leaf)) { return $false }
        try {
            $sig = Get-AuthenticodeSignature -LiteralPath $file
            if ($sig.Status -ne 'Valid' -or -not $sig.SignerCertificate) { return $false }
            $company = $sig.SignerCertificate.GetNameInfo([Security.Cryptography.X509Certificates.X509NameType]::SimpleName,$false)
            return ($company -match $brand)
        } catch { return $false }
    }
    function Plan-Uninstall($row,$db) {
        if ($row.Store -eq 'Steam' -or $row.Drive -notin $displayDrives -or $row.Ambiguous -or -not $row.Folder) {
            return @{Mode='Blocked'; Message='Protected, unconfirmed or overlapping installation. No action taken.'}
        }
        if ($row.Kind -eq 'Launcher') {
            $remaining = @($db.Rows.Values | Where-Object { $_.Store -eq $row.Store -and $_.Kind -eq 'Game' })
            if ($remaining.Count) {
                return @{Mode='Blocked'; Message=("Keep this launcher while its games are present. Remaining: " + (($remaining | ForEach-Object { "$($_.Title) [$($_.Drive)]" }) -join ', '))}
            }
        }
        $reg = $row.Reg
        $raw = ([string]$reg.UninstallString).Trim()
        $key = [string]$reg.PSChildName
        if ($row.Store -eq 'Epic' -and $row.Kind -eq 'Launcher' -and $reg.WindowsInstaller -eq 1 -and
            $key -match '^\{[0-9A-F]{8}-(?:[0-9A-F]{4}-){3}[0-9A-F]{12}\}$' -and
            $reg.PSPath -match 'HKEY_LOCAL_MACHINE\\' -and $reg.Publisher -match '^Epic Games(,? Inc\.?)?$' -and
            $reg.DisplayName -match '^Epic Games Launcher( Preview)?\s*$' -and
            $raw -match ('^(?:msiexec(?:\.exe)?)\s*/[IX]\s*' + [regex]::Escape($key) + '$')) {
            return @{Mode='Vendor'; Program="$env:SystemRoot\System32\msiexec.exe"; Args="/x $key /norestart"; Message='Windows Installer will ask to remove the Epic Games Launcher.'}
        }
        $exe = ''
        $tail = ''
        if ($raw -match '^"([^"]+\.exe)"\s+(.+)$' -or $raw -match '^([a-z]:\\[^"]+?\.exe)\s+(.+)$') {
            $exe = Local-Path $Matches[1]
            $tail = $Matches[2]
        }
        if ($row.Store -eq 'Riot' -and $exe -match '\\RiotClientServices\.exe$' -and
            $tail -match '^--uninstall-product=([a-z0-9_]+)\s+--uninstall-patchline=([a-z0-9_-]*)$') {
            $product=$Matches[1]; $channel=$Matches[2]
            $allowed = @{valorant='^VALORANT( PBE)?$'; league_of_legends='^League of Legends( PBE)?$'; bacon='^Legends of Runeterra$'; lion='^2XKO$'; Riot_Client='^Riot Client$'}
            $expected = ($product -eq 'Riot_Client' -and $row.Kind -eq 'Launcher') -or ($product -ne 'Riot_Client' -and $row.Kind -eq 'Game')
            if ($expected -and $allowed.ContainsKey($product) -and $row.Title -match $allowed[$product] -and
                $key -eq "Riot Game $product.$channel" -and $reg.Publisher -match '^Riot Games' -and
                (Has-VendorSignature $exe '^Riot Games(,? Inc\.?)?$')) {
                return @{Mode='Vendor'; Program=$exe; Args="--uninstall-product=$product --uninstall-patchline=$channel"; Message='Start the registered Riot uninstaller for this product.'}
            }
        }
        if ($row.Store -eq 'Battle.net' -and $exe -match '\\Battle\.net\\Agent\\(Agent\.\d+\\)?Blizzard Uninstaller\.exe$' -and
            $reg.Publisher -match '^Blizzard Entertainment' -and
            $tail -match '^--lang=([a-z]{4})\s+--uid=([a-z0-9_.-]+)\s+--displayname="([^"\r\n]+)"$') {
            $lang=$Matches[1]; $uid=$Matches[2]; $name=$Matches[3]
            $launcherUid=($uid -match '^(bna|battle\.net)(_|$)')
            if ($name -eq $reg.DisplayName -and $name -eq $row.Title -and
                $launcherUid -eq ($row.Kind -eq 'Launcher') -and
                (Has-VendorSignature $exe '^Blizzard Entertainment(,? Inc\.?)?$')) {
                return @{Mode='Vendor'; Program=$exe; Args=('--lang={0} --uid={1} --displayname="{2}"' -f $lang,$uid,$name); Message='Start the registered Blizzard uninstaller for this product.'}
            }
        }
        if ($row.Store -eq 'Epic' -and $row.Kind -eq 'Game') {
            foreach ($launcher in $db.Rows.Values) {
                if ($launcher.Kind -ne 'Launcher' -or $launcher.Store -ne 'Epic' -or -not $launcher.Folder) { continue }
                foreach ($sub in 'Portal\Binaries\Win64','Portal\Binaries\Win32','Launcher\Portal\Binaries\Win64','Launcher\Portal\Binaries\Win32') {
                    $file = "$($launcher.Folder)\$sub\EpicGamesLauncher.exe"
                    if (Has-VendorSignature $file '^Epic Games(,? Inc\.?)?$') {
                        return @{Mode='Library'; Program=$file; Message="Epic will open. Select Library > $($row.Title) > ... > Uninstall, then confirm."}
                    }
                }
            }
        }
        $display = if ($row.WindowsName) { $row.WindowsName } else { $row.Title }
        $msg = "Windows Installed apps will open. Find exactly '$display', select Uninstall and follow the prompts."
        if ($row.Kind -eq 'Game' -and $row.Store -eq 'Battle.net') { $msg += ' If missing, use Battle.net > game > gear next to Play > Uninstall.' }
        if ($row.Kind -eq 'Game' -and $row.Store -eq 'Epic') { $msg += ' If missing, use Epic > Library > game > ... > Uninstall.' }
        return @{Mode='Settings'; Message=$msg}
    }

    function Open-Uninstall($plan) {
        switch ($plan.Mode) {
            'Vendor' {
                $null = Start-Process -FilePath $plan.Program -ArgumentList $plan.Args -WorkingDirectory (Parent-Of $plan.Program) -PassThru
            }
            'Library' { Start-Process -FilePath $plan.Program -WorkingDirectory (Parent-Of $plan.Program) }
            'Settings' {
                try { Start-Process -FilePath 'ms-settings:appsfeatures' }
                catch { Start-Process -FilePath "$env:SystemRoot\System32\control.exe" -ArgumentList 'appwiz.cpl' }
            }
            default { throw 'Unsupported action.' }
        }
    }
    function Read-Choices($line,$limit) {
        $seen=@{}
        $selection = New-Object 'System.Collections.Generic.List[int]'
        if ($line -notmatch '^\s*[0-9]{1,5}(?:\s*,\s*[0-9]{1,5})*\s*$') { return }
        foreach ($part in ($line -split ',')) {
            $n = [int]$part.Trim()
            if ($n -lt 1 -or $n -gt $limit) { return }
            if (-not $seen[$n]) { $seen[$n]=$true; $selection.Add($n) }
        }
        return $selection.ToArray()
    }
    function Show-Details($item) {
        Write-Host ("{0}  |  {1} {2}" -f $item.Title,$item.Store,$item.Kind) -ForegroundColor Cyan
        if ($item.Folder) { Write-Host "Location   $($item.Folder)" } else { Write-Host 'Location   Could not confirm a local installation folder' }
        Write-Host "Found in   $($item.Origin)"
        if ($item.WindowsName) { Write-Host "Windows    $($item.WindowsName)" }
        if ($item.Ambiguous) { Write-Host 'Protected because install records overlap or disagree.' -ForegroundColor Yellow }
    }
    function Show-Menu($items,$inv) {
        Write-Host ''
        Write-Host 'GAME LIBRARY   |   Inventory and guided uninstall' -ForegroundColor Cyan
        foreach ($letter in $displayDrives) {
            $disk = $drives | Where-Object DeviceID -eq $letter | Select-Object -First 1
            if ($disk) { Write-Host ("{0}  {1} free of {2}" -f $letter,(In-GiB $disk.FreeSpace),(In-GiB $disk.Size)) }
            else { Write-Host "$letter  No local data volume detected" -ForegroundColor DarkGray }
        }
        Write-Host ''
        Write-Host ('{0,3}  {1,-3} {2,-10} {3,-9} {4,11}  {5}' -f '#','On','Source','Type','Size','Name')
        $index=0
        foreach ($item in $items) {
            $index++
            $amount = In-GiB $item.Bytes
            if ($sizes.ContainsKey($item.Key)) { $amount = (In-GiB $sizes[$item.Key].Bytes) + '*' }
            $locked = ($item.Store -eq 'Steam' -or $item.Ambiguous -or $item.Drive -eq '?')
            $tag = if ($locked) { ' [view only]' } elseif ($item.Origin -eq 'Folder marker') { ' [check location]' } else { '' }
            $c = if ($locked) { 'Gray' } elseif ($item.Kind -eq 'Launcher') { 'Yellow' } else { 'White' }
            Write-Host ('{0,3}  {1,-3} {2,-10} {3,-9} {4,11}  {5}{6}' -f $index,$item.Drive,$item.Store,$item.Kind,$amount,$item.Title,$tag) -ForegroundColor $c
        }
        if (-not $items.Count) { Write-Host 'No matching installations detected. Try the deeper scan.' }
        $outside = @($inv.Rows.Values | Where-Object { $_.Drive -notin ($displayDrives + '?') })
        if ($outside.Count) { Write-Host "$($outside.Count) records on other drives are outside the menu. They still count for launcher safety." }
        foreach ($issue in $inv.Issues.Keys) { Write-Host "Scan note  $issue" -ForegroundColor Yellow }
        Write-Host ''
        Write-Host 'Sizes are estimates. * = folder measurement. - = unavailable. ? = path unconfirmed.'
        Write-Host 'Steam, CS2 and shared components are protected. No changes until confirmation.'
        Write-Host 'Enter an item number or a list such as 2,5. Each item requires its own approval.' -ForegroundColor Green
        Write-Host 'I 3 = details   S 3 = measure game   F = deeper scan   R = refresh   Q = quit'
    }

    function Run-Cleanup {
        if ($env:OS -ne 'Windows_NT') { Write-Host 'Please run this on Windows.'; return }
        while ($true) {
            $drives = @(Get-Drives)
            $allDrives = @($drives | ForEach-Object { $_.DeviceID })
            if (-not $allDrives.Count) { Write-Warning 'No local data volumes could be detected.'; return }
            Write-Host 'Reading launcher records and Windows Installed Apps...'
            $inv = Scan-Inventory
            $items = @($inv.Rows.Values | Where-Object { $_.Drive -in ($displayDrives + '?') } |
                Sort-Object @{Expression={if ($_.Kind -eq 'Launcher') { 1 } else { 0 }}},Store,Drive,Title,Folder)
            Show-Menu $items $inv
            $command = ([string](Read-Host 'Choice [Q]')).Trim()
            if ($command -in @('','q','quit','exit')) { return }
            if ($command -eq 'r') { $sizes.Clear(); continue }
            if ($command -eq 'f') {
                Write-Host 'Optional scan of C:, D: and E: for moved games. It can take several minutes on a hard drive.'
                Write-Host 'Wait until downloads finish to reduce disk contention. Windows system folders and links are skipped.'
                if ((Read-Host 'Type SCAN to begin or press Enter to cancel') -eq 'SCAN') {
                    foreach ($d in $displayDrives) {
                        if ($d -in $allDrives) { Walk-Library ($d + '\') }
                    }
                }
                continue
            }
            if ($command -match '^([is])\s+(\d{1,5})$') {
                $action = $Matches[1]
                $num = [int]$Matches[2]
                if ($num -lt 1 -or $num -gt $items.Count) { Write-Host 'Choose a listed number.'; continue }
                $target = $items[$num-1]
                Show-Details $target
                if ($action -eq 's') {
                    if ($target.Folder -and $target.Kind -eq 'Game' -and $target.Folder -notmatch '^[a-z]:\\(Windows|Users|Program Files( \(x86\))?|ProgramData|Games|SteamLibrary)$') {
                        $sizes[$target.Key] = Walk-Library $target.Folder -MeasureOnly
                        $size = $sizes[$target.Key]
                        Write-Host "File lengths total $(In-GiB $size.Bytes). Skipped $($size.Skipped) linked or inaccessible entries. Reclaimable space may differ."
                    } else { Write-Host 'Only games with a specific local folder can be measured.' }
                }
                $null = Read-Host 'Press Enter to return'
                continue
            }
            $numbers = @(Read-Choices $command $items.Count)
            if (-not $numbers.Count) { Write-Host 'Invalid selection. Nothing changed.' -ForegroundColor Yellow; continue }
            $queue = foreach ($n in $numbers) {
                $chosen = $items[$n-1]
                [pscustomobject]@{Number=$n; Item=$chosen; Last=[int]($chosen.Kind -eq 'Launcher')}
            }
            Write-Host 'Review each entry before confirming. Save games and back up local saves or mods first.' -ForegroundColor Yellow
            Write-Host 'Close the selected game normally. Choose Restart later if offered. The script never restarts Windows.'
            foreach ($step in ($queue | Sort-Object Last,Number)) {
                $old = $step.Item
                $number = $step.Number
                Write-Host ''
                Write-Host "Selection #$number" -ForegroundColor Cyan
                if ($old.Store -eq 'Steam' -or $old.Ambiguous -or $old.Drive -eq '?') {
                    Write-Host "$($old.Title) is view only. Skipped." -ForegroundColor Yellow
                    continue
                }
                $fresh = Scan-Inventory
                $target = $fresh.Rows[$old.Key]
                if (-not $target -or $target.Title -ne $old.Title -or $target.Reg.UninstallString -ne $old.Reg.UninstallString -or
                    $target.Reg.PSPath -ne $old.Reg.PSPath -or $target.Folder -ne $old.Folder) {
                    Write-Host 'The installation changed. Refresh and review it again.' -ForegroundColor Yellow
                    continue
                }
                Show-Details $target
                $plan = Plan-Uninstall $target $fresh
                Write-Host $plan.Message -ForegroundColor Yellow
                if ($plan.Mode -eq 'Blocked') { continue }
                if ($target.Store -eq 'Riot') { Write-Host 'Exit Riot Client from the system tray first. Vanguard is a separate shared component.' }
                if ($target.Kind -eq 'Launcher') {
                    Write-Host 'Check the launcher Library on ALL drives. Removing a launcher can also remove its games or make them unusable.' -ForegroundColor Yellow
                    if ($fresh.Issues.Count) { Write-Host 'Some install records could not be read. Check these before continuing.' -ForegroundColor Yellow }
                    if ((Read-Host 'Type EMPTY only if you verified its library has no installed games') -ne 'EMPTY') { continue }
                }
                $confirm = ([string](Read-Host "Type REMOVE $number to proceed, Q to quit, or Enter to skip")).Trim()
                if ($confirm -eq 'Q') { return }
                if ($confirm -ne "REMOVE $number") { Write-Host 'Skipped.'; continue }
                # Compare the selection again after the user responds, before opening anything.
                $latest = Scan-Inventory
                $now = $latest.Rows[$old.Key]
                if (-not $now -or $now.Title -ne $target.Title -or $now.Reg.PSPath -ne $target.Reg.PSPath -or
                    $now.Reg.UninstallString -ne $target.Reg.UninstallString -or $now.Folder -ne $target.Folder) {
                    Write-Host 'This installation changed during confirmation. Skipping.' -ForegroundColor Yellow
                    continue
                }
                $verified = Plan-Uninstall $now $latest
                if ($verified.Mode -ne $plan.Mode -or $verified.Program -ne $plan.Program -or $verified.Args -ne $plan.Args -or
                    $verified.Mode -eq 'Blocked') {
                    Write-Host 'The available uninstall method changed. Skipping.' -ForegroundColor Yellow
                    continue
                }
                try {
                    Open-Uninstall $verified
                    Write-Host 'Finish or cancel in the official window. Check its title before agreeing.' -ForegroundColor Green
                } catch {
                    Write-Host 'The official uninstall window could not be opened or was cancelled. No retry was attempted.' -ForegroundColor Yellow
                    continue
                }
                if ((Read-Host 'After the window finishes, press Enter to check again or Q to quit') -eq 'Q') { return }
                $post = Scan-Inventory
                $stillListed = @($post.Rows.Values | Where-Object {
                    $_.Store -eq $target.Store -and ($_.Key -eq $target.Key -or $_.Title -eq $target.Title -or ($_.Folder -and $_.Folder -eq $target.Folder))
                })
                if ($stillListed.Count) {
                    Write-Host 'Still detected. The uninstall may be pending, cancelled or have remaining files. No folders will be erased.' -ForegroundColor Yellow
                } else {
                    Write-Host 'This entry is no longer detected. Local saves, caches or other files may remain.' -ForegroundColor Green
                }
                $sizes.Remove($target.Key)
            }
            $null = Read-Host 'Press Enter to refresh the menu'
        }
    }
    try { Run-Cleanup }
    catch {
        Write-Warning ("Stopped. " + $_.Exception.Message)
        $null = Read-Host 'Press Enter to close'
    }
}
