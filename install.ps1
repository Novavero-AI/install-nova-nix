<#
.SYNOPSIS
Installs, upgrades or removes nova-nix on Windows.

.DESCRIPTION
Downloads a nova-nix release archive and the release's SHA256SUMS, refuses an
archive that does not match, unpacks it in a folder of its own under the
temporary folder, runs that release's nova-nix self install or self uninstall,
and removes the folder. nova-nix says what it will do and asks before it does
it, and asks Windows for administrator rights where it takes them. After an
install, this session's Path holds nova-nix too.

The reference for what the program does:
https://novavero.ai/docs/nova-nix/cli#self-install

Runs in Windows PowerShell 5.1 and PowerShell 7.

.PARAMETER Version
The release to use, 0.26.0.0 or later. The latest release by default.

.PARAMETER From
A directory holding a release's archive and SHA256SUMS, used in place of a
download. Not with -Version.

.PARAMETER StoreOnly
Sets up C:\nix for the store, and installs nothing.

.PARAMETER Daemon
Installs nova-nix for every user of the machine. With -Uninstall, removes that
install.

.PARAMETER Uninstall
Removes nova-nix with the release this script downloads, so an install whose own
program is older or does not run is removed too. The store is kept.

.PARAMETER RemoveStore
With -Uninstall, removes the store and what nova-nix keeps for this user too.

.PARAMETER Yes
Goes ahead without asking. Without a terminal to ask in, nova-nix changes
nothing unless this is given.

.EXAMPLE
irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1 | iex

.EXAMPLE
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1))) -Daemon

.EXAMPLE
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1))) -Uninstall
#>
[CmdletBinding()] param(
    [string]$Version = '',
    [string]$From = '',
    [switch]$StoreOnly,
    [switch]$Daemon,
    [switch]$Uninstall,
    [switch]$RemoveStore,
    [switch]$Yes
)

# Nothing happens until the last line, so a download cut short does nothing.
# The work is in functions, so the preferences they set do not outlast the
# script in a session that runs it through Invoke-Expression.

$NovaNixRepository = 'Novavero-AI/nova-nix'
$NovaNixStem = 'nova-nix-windows-x64'
$NovaNixArchive = "$NovaNixStem.zip"
# The oldest release that has the self commands this script runs. action.yml
# reads it from this line.
$NovaNixSelfVersion = '0.26.0.0'
# The machine type of an Arm processor, IMAGE_FILE_MACHINE_ARM64, and the first
# build of Windows 11.
$MachineArm64 = 0xAA64
$Windows11Build = 22000
# How often the folder a release is unpacked in is tried for removal, and the
# wait between the tries.
$RemovalAttempts = 10
$RemovalWaitMilliseconds = 500

function Write-Step([string]$Message) {
    Write-Information -MessageData $Message -InformationAction Continue
}

# The machine type of this machine's processor, as IsWow64Process2 gives it.
# PROCESSOR_ARCHITECTURE and GetNativeSystemInfo tell a program that runs under
# emulation of an x86 or x64 processor instead. A Windows without the function
# is older than any 64-bit one on Arm, and has no type to give.
function Get-NativeMachine {
    # A session keeps a type it has compiled, and refuses to compile it again
    # from another text.
    if (-not ('NovaNix.Installer.Processor' -as [type])) {
        Add-Type -Namespace NovaNix.Installer -Name Processor -MemberDefinition @'
[DllImport("kernel32.dll")]
public static extern IntPtr GetCurrentProcess();

[DllImport("kernel32.dll")]
public static extern bool IsWow64Process2(IntPtr process, out ushort emulated, out ushort native);
'@
    }
    $emulated = [uint16]0
    $native = [uint16]0
    try {
        $answered = [NovaNix.Installer.Processor]::IsWow64Process2([NovaNix.Installer.Processor]::GetCurrentProcess(), [ref]$emulated, [ref]$native)
    } catch [System.EntryPointNotFoundException] {
        return $null
    }
    if (-not $answered) {
        throw "Windows did not give this machine's processor"
    }
    return $native
}

# The build of Windows this is, from the registry: [Environment]::OSVersion
# gives a host whose manifest does not name Windows 10 the build of Windows 8.
function Get-WindowsBuild {
    return [int](Get-ItemPropertyValue -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name CurrentBuildNumber)
}

# The release is an x64 program, which Windows runs on Arm only from Windows 11.
function Assert-ReleaseRunnable {
    if (-not [Environment]::Is64BitOperatingSystem) {
        throw 'nova-nix publishes no archive for 32-bit Windows'
    }
    if ((Get-WindowsBuild) -lt $Windows11Build -and (Get-NativeMachine) -eq $MachineArm64) {
        throw 'nova-nix publishes no archive for Windows 10 on Arm: the one for Windows is an x64 program, which Windows runs on Arm from Windows 11'
    }
}

# GitHub answers .../releases/latest with a redirect to the newest release's
# tag. Reading the version from it names one release for both downloads,
# where .../releases/latest/download/ could serve them from two releases if
# one is published in between. Invoke-WebRequest reports a redirect it does
# not follow differently in Windows PowerShell and PowerShell 7, and
# HttpWebRequest returns it the same way in both.
function Get-LatestVersion {
    $url = "https://github.com/$NovaNixRepository/releases/latest"
    $request = [System.Net.WebRequest]::Create($url)
    $request.AllowAutoRedirect = $false
    $response = $request.GetResponse()
    try {
        $status = [int]$response.StatusCode
        $location = $response.Headers['Location']
    } finally {
        $response.Close()
    }
    if ($status -lt 300 -or $status -ge 400) {
        throw "GitHub answered $url with HTTP $status"
    }
    $prefix = "https://github.com/$NovaNixRepository/releases/tag/v"
    if ($null -eq $location -or -not $location.StartsWith($prefix, [System.StringComparison]::Ordinal)) {
        throw "$NovaNixRepository has no release to install"
    }
    return $location.Substring($prefix.Length)
}

# Refuses a release that does not install itself.
function Assert-SelfCommand([string]$Release) {
    if ([version]$Release -lt [version]$NovaNixSelfVersion) {
        throw "nova-nix $Release has no self commands: install a release before $NovaNixSelfVersion with v1.9.2 of Novavero-AI/install-nova-nix"
    }
}

# The release to download: the one named, or the newest. A release becomes a
# path segment of the download URL, so nothing but its four numbers is let in.
function Resolve-Release([string]$Version) {
    if (-not $Version -or $Version -eq 'latest') {
        $Version = Get-LatestVersion
    }
    if ($Version -cnotmatch '\Av?[0-9]{1,9}(\.[0-9]{1,9}){3}\z') {
        throw 'a release is named by four numbers between dots, such as 0.26.0.0, or latest'
    }
    $release = $Version -creplace '\Av', ''
    Assert-SelfCommand -Release $release
    return $release
}

function Save-Download([string]$Url, [string]$Path) {
    Write-Step "Downloading $Url"
    Invoke-WebRequest -Uri $Url -OutFile $Path -UseBasicParsing
}

# The checksum on the one line of SHA256SUMS that names the archive. The name
# is compared as a string, since it is full of dots a pattern would let match
# anything.
function Get-ExpectedHash([string]$SumsPath) {
    $found = @(Get-Content -LiteralPath $SumsPath | ForEach-Object {
            $fields = $_.Trim() -split '\s+', 2
            if ($fields.Count -eq 2 -and $fields[1].TrimStart('*') -ceq $NovaNixArchive) {
                $fields[0].ToLowerInvariant()
            }
        })
    if ($found.Count -eq 0) {
        throw "SHA256SUMS lists no checksum for $NovaNixArchive"
    }
    if ($found.Count -ne 1 -or $found[0] -cnotmatch '\A[0-9a-f]{64}\z') {
        throw "SHA256SUMS does not list exactly one checksum for $NovaNixArchive"
    }
    return $found[0]
}

function Assert-Checksum([string]$ArchivePath, [string]$SumsPath) {
    $expected = Get-ExpectedHash -SumsPath $SumsPath
    $actual = (Get-FileHash -LiteralPath $ArchivePath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -cne $expected) {
        throw "$NovaNixArchive does not match its checksum in SHA256SUMS (expected $expected, got $actual); refusing to run it"
    }
    Write-Step "$NovaNixArchive matches its checksum in SHA256SUMS"
}

# Gets the release's archive and checksums into the folder, from the directory
# $From names or from the release's page, refuses an archive that does not match
# its checksum, unpacks it, and answers the path of its nova-nix once that is
# seen to run here and to install itself. A folder of -From can hold a release
# of any age.
function Expand-Release([string]$Folder, [string]$Version, [string]$From) {
    $zip = Join-Path $Folder $NovaNixArchive
    $sums = Join-Path $Folder 'SHA256SUMS'
    if ($From) {
        Copy-Item -LiteralPath (Join-Path $From $NovaNixArchive) -Destination $zip
        Copy-Item -LiteralPath (Join-Path $From 'SHA256SUMS') -Destination $sums
    } else {
        $base = "https://github.com/$NovaNixRepository/releases/download/v$Version"
        Save-Download -Url "$base/$NovaNixArchive" -Path $zip
        Save-Download -Url "$base/SHA256SUMS" -Path $sums
    }
    Assert-Checksum -ArchivePath $zip -SumsPath $sums
    Expand-Archive -LiteralPath $zip -DestinationPath $Folder
    $program = Join-Path $Folder "$NovaNixStem\bin\nova-nix.exe"
    $answer = "$(& $program --version)"
    if ($LASTEXITCODE -ne 0) {
        throw "the nova-nix in $NovaNixArchive does not run on this machine"
    }
    Assert-SelfCommand -Release ($answer -creplace '\Anova-nix ', '')
    return $program
}

# Runs the program in this console, where it can ask. It starts in the
# temporary folder, since a program that starts inside an install holds that
# folder open, and an uninstall then cannot remove it.
function Invoke-NovaNix([string]$Program, [string[]]$Arguments) {
    Push-Location -LiteralPath ([System.IO.Path]::GetTempPath())
    try {
        # Where the caller redirects stderr, Windows PowerShell makes an error of
        # each line the program writes there, which must not stop it half way.
        $ErrorActionPreference = 'Continue'
        & $Program @Arguments
        $status = $LASTEXITCODE
    } finally {
        # The folder the session was in can be one the program has removed,
        # which leaves the session in the temporary folder.
        Pop-Location -ErrorAction SilentlyContinue
    }
    if ($status -ne 0) {
        throw "nova-nix $($Arguments -join ' ') ended with exit code $status"
    }
}

# An install puts its folders in the Path that new sessions get. No program can
# change the Path of the session that started it, so this does.
function Add-SessionPath([switch]$Daemon) {
    $programs = if ($Daemon) { $env:ProgramW6432 } else { Join-Path $env:LOCALAPPDATA 'Programs' }
    $directories = "$env:USERPROFILE\.nix-profile\bin", (Join-Path $programs 'nova-nix\bin')
    $entries = @($env:Path -split ';')
    if ($Daemon) {
        # Last, as the machine Path has them: in front, an elevated session
        # would search a folder its user can write before System32.
        $entries += @($directories | Where-Object { $entries -notcontains $_ })
    } else {
        $entries = $directories + @($entries | Where-Object { $directories -notcontains $_ })
    }
    $env:Path = $entries -join ';'
}

function Invoke-NovaNixInstaller([string]$Version, [string]$From, [switch]$StoreOnly, [switch]$Daemon, [switch]$Uninstall, [switch]$RemoveStore, [switch]$Yes) {
    $ErrorActionPreference = 'Stop'
    # Windows PowerShell redraws its progress bar for every chunk a download
    # writes, which slows the download many times over.
    $ProgressPreference = 'SilentlyContinue'
    Set-StrictMode -Version Latest
    if ($From -and $Version -and $Version -ne 'latest') {
        throw '-From and -Version cannot be used together'
    }
    # SYSTEM's temporary folder lets every user create files, beside a program
    # that would then run as SYSTEM.
    if ([System.Security.Principal.WindowsIdentity]::GetCurrent().IsSystem) {
        throw 'nova-nix is not installed or removed as SYSTEM: run this as an administrator''s account'
    }
    Assert-ReleaseRunnable

    # nova-nix refuses the options that do not go together.
    $arguments = @('self', $(if ($Uninstall) { 'uninstall' } else { 'install' }))
    if ($Daemon) { $arguments += '--daemon' }
    if ($StoreOnly) { $arguments += '--store-only' }
    if ($RemoveStore) { $arguments += '--remove-store' }
    if ($Yes) { $arguments += '--yes' }

    # GitHub accepts TLS 1.2 or newer, which Windows PowerShell does not
    # always offer by default. The setting is the session's, so it is put
    # back on the way out.
    $sessionProtocols = [System.Net.ServicePointManager]::SecurityProtocol
    [System.Net.ServicePointManager]::SecurityProtocol = $sessionProtocols -bor [System.Net.SecurityProtocolType]::Tls12
    $scratch = Join-Path ([System.IO.Path]::GetTempPath()) ('nova-nix-' + [guid]::NewGuid().ToString('N'))
    try {
        if (-not $From) {
            $Version = Resolve-Release $Version
        }
        [void][System.IO.Directory]::CreateDirectory($scratch)
        $program = Expand-Release -Folder $scratch -Version $Version -From $From
        Invoke-NovaNix -Program $program -Arguments $arguments
    } finally {
        [System.Net.ServicePointManager]::SecurityProtocol = $sessionProtocols
        # A virus scanner may still hold the program that just ran. A failure
        # here must not take the place of the one that ended the run.
        for ($attempt = 1; Test-Path -LiteralPath $scratch; $attempt++) {
            try { Remove-Item -LiteralPath $scratch -Recurse -Force } catch {
                if ($attempt -lt $RemovalAttempts) { Start-Sleep -Milliseconds $RemovalWaitMilliseconds; continue }
                Write-Warning "could not remove ${scratch}; it can be deleted by hand: $($_.Exception.Message)"
                break
            }
        }
    }
    if (-not $Uninstall -and -not $StoreOnly) {
        Add-SessionPath -Daemon:$Daemon
    }
}

Invoke-NovaNixInstaller -Version $Version -From $From -StoreOnly:$StoreOnly -Daemon:$Daemon -Uninstall:$Uninstall -RemoveStore:$RemoveStore -Yes:$Yes
