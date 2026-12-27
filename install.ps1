<#
.SYNOPSIS
Installs nova-nix for the current user on Windows, or for every user of the
machine, upgrades it, removes it, or sets up its store alone.

.DESCRIPTION
Downloads a nova-nix release archive and the release's SHA256SUMS, refuses an
archive that does not match, sets up C:\nix for the store, unpacks the archive
into %LOCALAPPDATA%\Programs\nova-nix and adds its bin directory to the user
Path, with the bin directory of nova-nix's default profile,
%USERPROFILE%\.nix-profile, ahead of it. It leaves this script in the install
directory as uninstall.ps1, which removes the install when it is run, and lists
nova-nix in Windows' installed apps, whose Uninstall runs it. Run this script
again to upgrade: the install is replaced by the release it names.

With -Daemon, from an elevated PowerShell, it installs nova-nix for every user of
the machine instead. The archive goes into C:\Program Files\nova-nix, which only
administrators can change, and its bin directory into the machine Path, with the
bin directory of nova-nix's default profile ahead of it. Then nova-nix daemon
install makes the build accounts, hands the store in C:\nix to nova-nix's Windows
service and registers the service, which this script starts. nova-nix is listed
in Windows' installed apps for every user, whose Uninstall asks for administrator
rights. It turns on Windows' long path setting, which it leaves on when it is
removed.

Runs in Windows PowerShell 5.1 and PowerShell 7.

.PARAMETER Version
The release to install, such as 0.10.0.0. The latest release by default.

.PARAMETER From
A directory holding a release's archive and SHA256SUMS, installed in place of a
download.

.PARAMETER StoreOnly
Sets up C:\nix for the store, and installs nothing.

.PARAMETER Uninstall
Removes nova-nix, its entry in Windows' installed apps and the user Path entries
this script added. The store is kept.

.PARAMETER RemoveStore
With -Uninstall, also removes the store in C:\nix\store, and the profiles and
caches nova-nix keeps for this user.

.PARAMETER Daemon
Installs nova-nix for every user of the machine, from an elevated PowerShell,
and starts its Windows service, which owns the store in C:\nix and builds for
the other users. With -Uninstall, removes that install. Not with -StoreOnly.

.EXAMPLE
powershell -c "irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1 | iex"

.EXAMPLE
powershell -c "& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1))) -Version 0.10.0.0"

.EXAMPLE
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1))) -Daemon
#>
param(
    [string]$Version = '',
    [string]$From = '',
    [switch]$StoreOnly,
    [switch]$Uninstall,
    [switch]$RemoveStore,
    [switch]$Daemon
)

# Nothing happens until the last line, so a download cut short does nothing.
# The work is in functions, so the preferences they set do not outlast the
# script in a session that runs it through Invoke-Expression.

$NovaNixRepository = 'Novavero-AI/nova-nix'
$NovaNixStem = 'nova-nix-windows-x64'
$NovaNixArchive = "$NovaNixStem.zip"
# Normalised once, so a LOCALAPPDATA ending in a separator or written with
# forward slashes names the same folder in every open, listing and delete.
$NovaNixUserRoot = $null
if ($env:LOCALAPPDATA) {
    $NovaNixUserRoot = [System.IO.Path]::GetFullPath("$env:LOCALAPPDATA\Programs\nova-nix")
}
# The folder of the install a run works on: this user's, unless it is for every
# user.
$NovaNixRoot = $NovaNixUserRoot
# The profile nova-nix keeps for this user links the programs of the packages
# added to it from this folder. It goes in the user Path as this reference,
# unexpanded, so it follows the user's profile folder, and ahead of everything
# there, nova-nix's own bin included, as upstream Nix puts a profile first.
$NovaNixProfileBin = '%USERPROFILE%\.nix-profile\bin'
# What nova-nix keeps for this user besides the store: the default profile's
# link in the home folder, the profiles under its state folder, the fetches it
# recorded under the user cache folder, and the downloads it recorded under the
# folder upstream Nix keeps its caches in.
$NovaNixProfileLink = '.nix-profile'
$NovaNixProfilesFolder = 'profiles'
$NovaNixDefaultProfile = 'profile'
$NovaNixCacheName = 'nova-nix'
$NovaNixFetchesName = 'fetch'
$NovaNixDownloadsName = 'nova-nix-fetcher-v1'
# Where nova-nix puts the home of a user whose USERPROFILE is not set.
$NovaNixDefaultHome = 'C:\Users\Default'
# The most links followed along one chain before it is taken for a loop and
# left. A chain nova-nix makes is three links long, so this is well clear of it.
$NovaNixMaxLinkHops = 40
# nova-nix keeps its store in C:\nix\store whatever the system drive is, and
# only its --store option moves it.
$NovaNixStoreRoot = 'C:\nix'
$NovaNixStore = 'C:\nix\store'
$NovaNixStoreInheritance = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
# The local group nova-nix's build accounts are in, and the rights nova-nix
# gives it on the store directory alone, applying to that directory itself:
# FILE_ADD_FILE, FILE_ADD_SUBDIRECTORY, FILE_TRAVERSE, FILE_READ_ATTRIBUTES
# and SYNCHRONIZE, to create entries there and nothing else.
$NovaNixBuildersGroup = 'nixbld'
$NovaNixBuildersCreate = 0x1000A6
# The flags of an entry that passes to what a directory holds.
$NovaNixPassingDown = [int][System.Security.AccessControl.AceFlags]'ObjectInherit, ContainerInherit, InheritOnly'
$FileAttributeDirectory = 0x10
$FileAttributeReparsePoint = 0x400
# Windows refuses to delete or rename a file that another program has open
# without letting it be deleted, and to rename a folder that holds one. A
# virus scanner can hold a program so for a moment after it is written or
# run, and the installer runs the release's nova-nix just before it moves the
# unpacked archive into place. The refusal is a sharing violation
# (ERROR_SHARING_VIOLATION) or access denied (ERROR_ACCESS_DENIED). A file
# another program holds while letting it be deleted keeps its name until it
# is closed where Windows does not delete it at once, as on a FAT volume, so
# its folder cannot be removed meanwhile (ERROR_DIR_NOT_EMPTY). Each passes
# once the other program lets go, so a removal or a move refused any of these
# ways is tried again after each of these waits, in milliseconds, about ten
# seconds in all.
$NovaNixLockErrors = @(32, 5, 145)
$NovaNixLockWaitsMs = @(100, 200, 400, 800, 1600, 3200, 3200)
# The machine type of an Arm processor, IMAGE_FILE_MACHINE_ARM64, and the first
# build of Windows 11.
$MachineArm64 = 0xAA64
$Windows11Build = 22000

# What nova-nix --version prints before the release.
$NovaNixReportPrefix = 'nova-nix '
# Settings' Installed apps and Control Panel's Programs and Features list the
# keys under Uninstall in the user's registry hive, and show these values.
$NovaNixUninstallKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\nova-nix'
$NovaNixDisplayName = 'nova-nix'
$NovaNixPublisher = 'Novavero AI Inc.'
$NovaNixHomepage = 'https://github.com/Novavero-AI/nova-nix'
# The script the install keeps in its own folder to remove itself with, and the
# program that runs it, relative to the system folder.
$NovaNixUninstallerName = 'uninstall.ps1'
$NovaNixUninstallShell = 'WindowsPowerShell\v1.0\powershell.exe'
# What tells a copy of this script from any other file: the function that runs
# it. The uninstaller every earlier release kept in an install holds it, and an
# install is recognised by it, so it never changes.
$NovaNixInstallerMarker = 'function Invoke-InstallerAction'
# The parameters this script declares, which identify it among the script blocks
# around it.
$NovaNixInstallerParameters = @('Version', 'From', 'StoreOnly', 'Uninstall', 'RemoveStore', 'Daemon')

# The install for every user (-Daemon). Its program is in the 64-bit Program Files
# folder, which only administrators can change, whichever kind of process asks,
# and that folder is how the uninstaller the install keeps knows that it removes
# an install for every user.
$NovaNixDaemonRoot = $null
if ($env:ProgramW6432) {
    $NovaNixDaemonRoot = [System.IO.Path]::GetFullPath("$env:ProgramW6432\nova-nix")
}
$NovaNixDaemonDisplayName = 'nova-nix (all users)'
# The first nova-nix release whose service builds as build accounts, makes a
# store that does not exist and serves a store to the users who cannot write it,
# and the oldest build of Windows that runs the service, Windows 10 version 1809.
$NovaNixDaemonMinVersion = '0.17.0.0'
$NovaNixDaemonMinBuild = 17763
# The Windows service nova-nix daemon install registers, by its name and the key
# it is registered under, and the longest waits, in seconds, for it to start and
# to stop. A service stops once its builds end, which nova-nix allows 95 seconds
# for.
$NovaNixServiceName = 'nova-nix'
$NovaNixServiceKey = "SYSTEM\CurrentControlSet\Services\$NovaNixServiceName"
$NovaNixServiceStartSeconds = 60
$NovaNixServiceStopSeconds = 100
$NovaNixServicePollMilliseconds = 500
# What Windows answers a start of a service that runs already,
# ERROR_SERVICE_ALREADY_RUNNING.
$ServiceAlreadyRunning = 1056
# The local group of the accounts nova-nix runs fixed-output builds as, which a
# store's directory lets create entries there as it does the group of the others.
$NovaNixFixedOutputGroup = 'nixfod'
# The capability novaNixStore, which the container of every sandboxed build
# holds, by the SID Windows derives from that name. Windows lets a build in a
# container create an entry only where its account and its container are both
# granted that, so the directory of a store the service keeps grants the
# capability what it grants the groups.
$NovaNixStoreCapability = 'S-1-15-3-1024-3078285395-60709427-1723996929-106848047-3045348684-3465852029-1662368167-1827777910'
# The security of the program an install for every user unpacks: owned by
# Administrators, in a protected list that gives SYSTEM and Administrators full
# control, and Users read and execute, since every user runs nova-nix from here
# and the service's token holds Users. The last entry limits the owner of what
# is made below to reading, so owning a node is no way to change its list. The
# entries are inherited by what is made below.
$NovaNixProgramSddl = 'O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)(A;OICIIO;0x1200a9;;;OW)'

# Where Windows keeps whether a program that asks for it may use paths of 260
# characters and more, which a group policy sets too. It is off unless someone
# turned it on, and a program reads it once, as it runs.
$LongPathKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem'
$LongPathName = 'LongPathsEnabled'

# What a broadcast that the environment changed is made of: to every top-level
# window (HWND_BROADCAST), the message WM_SETTINGCHANGE, sent so that a window
# whose program is hung is skipped (SMTO_ABORTIFHUNG), and the longest wait for
# a window that does not answer, in milliseconds.
$HwndBroadcast = [IntPtr]0xffff
$WmSettingChange = 0x1a
$SmtoAbortIfHung = 0x2
$SettingChangeTimeoutMs = 5000

function Write-Step([string]$Message) {
    Write-Information -MessageData $Message -InformationAction Continue
}

# A release version: digits separated by dots, with an optional leading v.
# It becomes a path segment of the download URL, so nothing else is let in.
function Test-Release([string]$Value) {
    return $Value -cmatch '\Av?[0-9]+(\.[0-9]+)*\z'
}

function Test-Link([System.IO.FileSystemInfo]$Item) {
    return [bool]($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
}

# The namespace for types compiled from a source, named for its text: Add-Type
# refuses a second definition of a name the session holds. .NET's hash, not
# Get-FileHash, as this runs before Initialize-ModulePath.
function Get-NativeNamespace([string]$Source) {
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        $digest = $sha256.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Source))
    } finally {
        $sha256.Dispose()
    }
    return 'NovaNix.Source' + [System.BitConverter]::ToString($digest).Replace('-', '')
}

# The type of the given name in a source that declares it in the namespace
# NovaNix, compiled inside the source's own namespace the first time it is
# asked for.
function Import-NativeType([string]$Name, [string]$Source, [string]$Namespace = (Get-NativeNamespace $Source)) {
    $type = "$Namespace.NovaNix.$Name" -as [type]
    if ($null -eq $type) {
        Add-Type -TypeDefinition "namespace $Namespace`n{`n$Source`n}"
        $type = [type]"$Namespace.NovaNix.$Name"
    }
    return $type
}

# ---------------------------------------------------------------------------
# The machine
# ---------------------------------------------------------------------------

# The machine type of this machine's processor, as IsWow64Process2 gives it.
# PROCESSOR_ARCHITECTURE and GetNativeSystemInfo tell a program that runs under
# emulation of an x86 or x64 processor instead. A Windows without the function
# is older than any 64-bit one on Arm, and has no type to give.
function Get-NativeMachine {
    $source = @'
using System;
using System.Runtime.InteropServices;

namespace NovaNix
{
    public static class Processor
    {
        [DllImport("kernel32.dll")]
        private static extern IntPtr GetCurrentProcess();

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool IsWow64Process2(IntPtr process, out ushort emulated, out ushort native);

        public static int NativeMachine()
        {
            ushort emulated;
            ushort native;
            if (!IsWow64Process2(GetCurrentProcess(), out emulated, out native))
            {
                throw new InvalidOperationException("Windows did not give this machine's processor: error " + Marshal.GetLastWin32Error());
            }
            return native;
        }
    }
}
'@
    $native = Import-NativeType -Name Processor -Source $source
    try {
        return $native::NativeMachine()
    } catch [System.EntryPointNotFoundException] {
        return $null
    }
}

# The build of Windows this is, from the registry: [Environment]::OSVersion
# gives a host whose manifest does not name Windows 10 the build of Windows 8.
function Get-WindowsBuild {
    return [int](Get-ItemPropertyValue -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name CurrentBuildNumber)
}

# The release is an x64 program, which Windows runs on Arm only from Windows 11.
function Assert-ReleaseRunnable {
    if ((Get-WindowsBuild) -lt $Windows11Build -and (Get-NativeMachine) -eq $MachineArm64) {
        throw 'nova-nix publishes no archive for Windows 10 on Arm: the one for Windows is an x64 program, which Windows runs on Arm from Windows 11'
    }
}

# ---------------------------------------------------------------------------
# Download and verification
# ---------------------------------------------------------------------------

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
    $latest = $location.Substring($prefix.Length)
    if (-not (Test-Release $latest)) {
        throw 'the latest release is not tagged with a version'
    }
    return $latest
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
        throw "$NovaNixArchive does not match its checksum in SHA256SUMS (expected $expected, got $actual); refusing to install it"
    }
    Write-Step "$NovaNixArchive matches its checksum in SHA256SUMS"
}

# Runs the nova-nix in the unpacked archive, so one that cannot run here, or
# reports another version, is refused before anything changes.
function Get-ReportedVersion([string]$Executable, [string]$Expected) {
    $output = & $Executable --version
    if ($LASTEXITCODE -ne 0) {
        throw "the nova-nix in $NovaNixArchive does not run on this machine (exit code $LASTEXITCODE)"
    }
    $reported = ($output | Out-String).Trim()
    if (-not $reported.StartsWith($NovaNixReportPrefix, [System.StringComparison]::Ordinal)) {
        throw "the nova-nix in $NovaNixArchive reports its version as '$reported'"
    }
    if ($Expected -and $reported -cne "$NovaNixReportPrefix$Expected") {
        throw "$NovaNixArchive holds $reported, not nova-nix $Expected"
    }
    return $reported
}

# ---------------------------------------------------------------------------
# Files and the install directory
# ---------------------------------------------------------------------------

# Opens an entry without following it when it is a link, and reads its
# attributes and its owner and DACL through that one handle, or writes a
# DACL through it. Get-Acl, Set-Acl, FileSystemInfo.Attributes and the
# listing a directory gives all go by path, which a link or junction put in
# place of an entry redirects.
$NovaNixEntrySource = @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace NovaNix
{
    public static class Entry
    {
        private const uint ReadAttributes = 0x00000080;
        private const uint ReadControl = 0x00020000;
        private const uint WriteDac = 0x00040000;
        private const uint ShareAll = 0x00000007;
        private const uint OpenExisting = 3;
        private const uint OpenReparsePoint = 0x00200000;
        private const uint BackupSemantics = 0x02000000;
        private const int FileObject = 1;
        private const uint OwnerInformation = 0x00000001;
        private const uint DaclInformation = 0x00000004;
        private const uint ProtectedDaclInformation = 0x80000000;
        private const uint DirectoryAttribute = 0x00000010;
        private const uint ReparsePointAttribute = 0x00000400;
        private const uint Delete = 0x00010000;
        private const int FileBasicInfo = 0;
        private const int FileDispositionInfo = 4;
        private const int FileDispositionInfoEx = 21;
        private const uint DispositionDelete = 0x00000001;
        private const uint DispositionPosixSemantics = 0x00000002;
        private const uint DispositionIgnoreReadOnly = 0x00000010;
        private const uint WriteAttributesAccess = 0x00000100;
        private const uint ReadOnlyAttribute = 0x00000001;
        private const uint NormalAttribute = 0x00000080;
        private const int InvalidFunction = 1;
        private const int InvalidParameter = 87;
        private const int NotSupported = 50;
        private const int FileNotFound = 2;
        private const int PathNotFound = 3;
        private const int NoneMapped = 1332;
        private const int AliasSidType = 4;
        private const int MaxComputerName = 15;
        private const int MaxSidSize = 68;
        private const string LongPathPrefix = @"\\?\";
        private const string LongSharePrefix = @"\\?\UNC\";
        private const string DevicePathPrefix = @"\\.\";
        private const string SharePathPrefix = @"\\";
        private const uint GetReparsePoint = 0x000900A8;
        private const uint MountPointTag = 0xA0000003;
        private const int MaximumReparseDataSize = 16384;
        private const int MountPointNameStart = 16;
        private const string ObjectManagerPrefix = @"\??\";
        private const string VolumeNamePrefix = "Volume{";
        private const string VolumeRootSuffix = @"}\";
        private const int FindExInfoBasic = 1;
        private const int FindExSearchNameMatch = 0;
        private const int GuidTextLength = 36;
        private const uint VolumeNameLength = 50;
        private const int MoreData = 234;

        [StructLayout(LayoutKind.Sequential)]
        private struct FileTime
        {
            public uint Low;
            public uint High;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct FileInformation
        {
            public uint Attributes;
            public FileTime Created;
            public FileTime Accessed;
            public FileTime Written;
            public uint VolumeSerialNumber;
            public uint SizeHigh;
            public uint SizeLow;
            public uint Links;
            public uint IndexHigh;
            public uint IndexLow;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetFileInformationByHandle(SafeFileHandle handle, out FileInformation information);

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct FindData
        {
            public uint Attributes;
            public FileTime Created;
            public FileTime Accessed;
            public FileTime Written;
            public uint SizeHigh;
            public uint SizeLow;
            public uint ReparseTag;
            public uint Reserved;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
            public string Name;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)]
            public string ShortName;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr FindFirstFileExW(string name, int level, out FindData data, int search, IntPtr filter, uint flags);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool FindClose(IntPtr find);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool GetVolumeNameForVolumeMountPointW(string mountPoint, char[] volume, uint length);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool GetVolumePathNamesForVolumeNameW(string volume, char[] paths, uint length, out uint needed);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool DeviceIoControl(SafeFileHandle handle, uint code, IntPtr input, uint inputSize, byte[] output, uint outputSize, out uint returned, IntPtr overlapped);

        [DllImport("advapi32.dll")]
        private static extern uint GetSecurityInfo(SafeFileHandle handle, int type, uint information, IntPtr owner, IntPtr group, IntPtr dacl, IntPtr sacl, out IntPtr descriptor);

        [DllImport("advapi32.dll")]
        private static extern uint SetSecurityInfo(SafeFileHandle handle, int type, uint information, IntPtr owner, IntPtr group, IntPtr dacl, IntPtr sacl);

        [DllImport("advapi32.dll", SetLastError = true)]
        private static extern bool SetKernelObjectSecurity(SafeFileHandle handle, uint information, byte[] descriptor);

        [StructLayout(LayoutKind.Sequential)]
        private struct BasicInformation
        {
            public long Created;
            public long Accessed;
            public long Written;
            public long Changed;
            public uint Attributes;
        }

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetFileInformationByHandle(SafeFileHandle handle, int type, ref uint information, uint size);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetFileInformationByHandle(SafeFileHandle handle, int type, ref byte information, uint size);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetFileInformationByHandle(SafeFileHandle handle, int type, ref BasicInformation information, uint size);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool MoveFileExW(string existing, string destination, uint flags);

        [DllImport("advapi32.dll")]
        private static extern uint GetSecurityDescriptorLength(IntPtr descriptor);

        [DllImport("kernel32.dll")]
        private static extern IntPtr LocalFree(IntPtr memory);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool GetComputerNameW(char[] name, ref uint size);

        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool LookupAccountNameW(string system, string account, byte[] sid, ref uint sidSize, char[] domain, ref uint domainSize, out int use);

        // A full path in its extended-length form, which no length limit
        // applies to: a share's \\server\share\... becomes
        // \\?\UNC\server\share\..., and a device path's \\.\ prefix becomes
        // \\?\, the full path given being already normalized.
        private static string LongPath(string path)
        {
            if (path.StartsWith(LongPathPrefix, StringComparison.Ordinal))
            {
                return path;
            }
            if (path.StartsWith(DevicePathPrefix, StringComparison.Ordinal))
            {
                return LongPathPrefix + path.Substring(DevicePathPrefix.Length);
            }
            if (path.StartsWith(SharePathPrefix, StringComparison.Ordinal))
            {
                return LongSharePrefix + path.Substring(SharePathPrefix.Length);
            }
            return LongPathPrefix + path;
        }

        private static SafeFileHandle Open(string path, uint access, out int error)
        {
            SafeFileHandle handle = CreateFileW(LongPath(path), access, ShareAll, IntPtr.Zero, OpenExisting, OpenReparsePoint | BackupSemantics, IntPtr.Zero);
            error = handle.IsInvalid ? Marshal.GetLastWin32Error() : 0;
            return handle;
        }

        private static SafeFileHandle OpenOrThrow(string path, uint access, string failure)
        {
            int error;
            SafeFileHandle handle = Open(path, access, out error);
            if (handle.IsInvalid)
            {
                handle.Dispose();
                throw new InvalidOperationException(failure + " (Windows error " + error + ")");
            }
            return handle;
        }

        private static uint AttributesOf(SafeFileHandle handle, string path)
        {
            FileInformation information;
            if (!GetFileInformationByHandle(handle, out information))
            {
                throw new InvalidOperationException("the attributes of " + path + " cannot be read (Windows error " + Marshal.GetLastWin32Error() + ")");
            }
            return information.Attributes;
        }

        // Whether text is a GUID as the mount manager writes one in a volume's
        // name: 32 hexadecimal digits in groups of 8, 4, 4, 4 and 12, joined
        // by dashes, and nothing else.
        private static bool IsGuidText(string text)
        {
            if (text.Length != GuidTextLength)
            {
                return false;
            }
            for (int i = 0; i < text.Length; i++)
            {
                char c = text[i];
                bool dash = i == 8 || i == 13 || i == 18 || i == 23;
                bool hex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
                if (dash ? c != '-' : !hex)
                {
                    return false;
                }
            }
            return true;
        }

        // The root of the volume mounted in the directory the handle is open
        // to, as a path names it (\\?\Volume{GUID}\), or null where the entry
        // is no volume's mount point: no directory, a directory of its own, a
        // junction or a symbolic link. A volume's mount point and a junction
        // carry the same reparse tag, and where they lead tells them apart:
        // the mount manager names a volume by its GUID, and the separator
        // after the name makes it the volume's root directory, where a
        // junction names a directory's path. The name is looked up among the
        // opener's own device names before the machine's, and an account may
        // add a name of that form to its own without being an administrator,
        // so the mount manager is asked which volume is mounted at the
        // folder, and it must be the one the reparse data names.
        private static string MountedVolumeOf(SafeFileHandle handle, string path, uint attributes)
        {
            if ((attributes & DirectoryAttribute) == 0 || (attributes & ReparsePointAttribute) == 0)
            {
                return null;
            }
            byte[] data = new byte[MaximumReparseDataSize];
            uint returned;
            if (!DeviceIoControl(handle, GetReparsePoint, IntPtr.Zero, 0, data, (uint)data.Length, out returned, IntPtr.Zero))
            {
                throw new InvalidOperationException("what " + path + " leads to cannot be read (Windows error " + Marshal.GetLastWin32Error() + ")");
            }
            if (returned < MountPointNameStart || BitConverter.ToUInt32(data, 0) != MountPointTag)
            {
                return null;
            }
            int offset = MountPointNameStart + BitConverter.ToUInt16(data, 8);
            int length = BitConverter.ToUInt16(data, 10);
            if (offset + length > returned)
            {
                return null;
            }
            string target = System.Text.Encoding.Unicode.GetString(data, offset, length);
            if (!target.StartsWith(ObjectManagerPrefix + VolumeNamePrefix, StringComparison.Ordinal) || !target.EndsWith(VolumeRootSuffix, StringComparison.Ordinal))
            {
                return null;
            }
            int start = ObjectManagerPrefix.Length + VolumeNamePrefix.Length;
            string guid = target.Substring(start, target.Length - start - VolumeRootSuffix.Length);
            if (!IsGuidText(guid))
            {
                return null;
            }
            string volume = LongPathPrefix + VolumeNamePrefix + guid + VolumeRootSuffix;
            string folder = path.StartsWith(LongPathPrefix, StringComparison.Ordinal) ? path.Substring(LongPathPrefix.Length) : path;
            char[] mounted = new char[VolumeNameLength];
            if (!GetVolumeNameForVolumeMountPointW(folder.TrimEnd('\\') + "\\", mounted, VolumeNameLength))
            {
                return null;
            }
            int named = Array.IndexOf(mounted, '\0');
            if (named < 0)
            {
                return null;
            }
            return string.Equals(new string(mounted, 0, named), volume, StringComparison.OrdinalIgnoreCase) ? volume : null;
        }

        // Every path the volume is reached by: its drive letters and the
        // folders it is mounted in, each ending in a separator.
        public static string[] VolumePaths(string volume)
        {
            uint needed = 1024;
            char[] paths;
            while (true)
            {
                paths = new char[needed];
                if (GetVolumePathNamesForVolumeNameW(volume, paths, needed, out needed))
                {
                    break;
                }
                int error = Marshal.GetLastWin32Error();
                if (error != MoreData)
                {
                    throw new InvalidOperationException("the paths of " + volume + " cannot be read (Windows error " + error + ")");
                }
            }
            System.Collections.Generic.List<string> found = new System.Collections.Generic.List<string>();
            int from = 0;
            while (from < paths.Length && paths[from] != '\0')
            {
                int end = Array.IndexOf(paths, '\0', from);
                if (end < 0)
                {
                    break;
                }
                found.Add(new string(paths, from, end - from));
                from = end + 1;
            }
            return found.ToArray();
        }

        // The root of the volume mounted in the directory at path, or null
        // where it is no volume's mount point.
        public static string MountedVolume(string path)
        {
            using (SafeFileHandle handle = OpenOrThrow(path, ReadAttributes, path + " cannot be opened"))
            {
                return MountedVolumeOf(handle, path, AttributesOf(handle, path));
            }
        }

        // The attributes of the entry at path as the directory that holds it
        // lists it, read from that directory's listing without opening the
        // entry, which a folder closed to every account but SYSTEM refuses.
        public static uint ListedAttributes(string path)
        {
            FindData data;
            IntPtr find = FindFirstFileExW(LongPath(path), FindExInfoBasic, out data, FindExSearchNameMatch, IntPtr.Zero, 0);
            if (find == new IntPtr(-1))
            {
                throw new InvalidOperationException(path + " cannot be found in its directory's listing (Windows error " + Marshal.GetLastWin32Error() + ")");
            }
            FindClose(find);
            return data.Attributes;
        }

        // Whether there is an entry at path, a link that leads nowhere included.
        public static bool Exists(string path)
        {
            int error;
            using (SafeFileHandle handle = Open(path, ReadAttributes, out error))
            {
                if (!handle.IsInvalid)
                {
                    return true;
                }
                if (error == FileNotFound || error == PathNotFound)
                {
                    return false;
                }
                throw new InvalidOperationException(path + " cannot be opened (Windows error " + error + ")");
            }
        }

        // The attributes of the entry at path itself.
        public static uint Attributes(string path)
        {
            using (SafeFileHandle handle = OpenOrThrow(path, ReadAttributes, path + " cannot be opened"))
            {
                return AttributesOf(handle, path);
            }
        }

        // The owner and DACL of the entry at path itself, in binary form, and
        // its attributes, read through one handle.
        public static byte[] Read(string path, out uint attributes)
        {
            string volume;
            return Read(path, false, out attributes, out volume);
        }

        // Read, with the root of the volume mounted at path, where it is a
        // volume's mount point, read through the same handle.
        public static byte[] ReadMount(string path, out uint attributes, out string volume)
        {
            return Read(path, true, out attributes, out volume);
        }

        private static byte[] Read(string path, bool mount, out uint attributes, out string volume)
        {
            using (SafeFileHandle handle = OpenOrThrow(path, ReadAttributes | ReadControl, path + " cannot be opened, so whose it is cannot be told; leaving the store in place"))
            {
                attributes = AttributesOf(handle, path);
                volume = mount ? MountedVolumeOf(handle, path, attributes) : null;
                IntPtr descriptor;
                uint error = GetSecurityInfo(handle, FileObject, OwnerInformation | DaclInformation, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, out descriptor);
                if (error != 0)
                {
                    throw new InvalidOperationException("the owner of " + path + " cannot be read (Windows error " + error + "); leaving the store in place");
                }
                try
                {
                    byte[] bytes = new byte[GetSecurityDescriptorLength(descriptor)];
                    Marshal.Copy(descriptor, bytes, 0, bytes.Length);
                    return bytes;
                }
                finally
                {
                    LocalFree(descriptor);
                }
            }
        }

        // A refusal from Windows as a Win32Exception, which keeps its error
        // code for a caller to tell a refusal that passes from one that does
        // not, and names the code at the end of the message.
        private static Win32Exception Refusal(int error, string failure)
        {
            return new Win32Exception(error, failure + " (Windows error " + error + ")");
        }

        // Renames the entry at path to destination, which must not be there.
        // With no flags Windows neither copies the entry nor replaces what is
        // at destination, so the entry is moved whole or not at all.
        public static void Move(string path, string destination)
        {
            if (!MoveFileExW(LongPath(path), LongPath(destination), 0))
            {
                throw Refusal(Marshal.GetLastWin32Error(), path + " could not be moved to " + destination);
            }
        }

        // Deletes the entry at path itself, a link and never what it leads
        // to, through a handle that does not follow it. A read-only entry is
        // deleted as it is; where Windows cannot do that in one step, which
        // it can from Windows 10 1809, the read-only attribute is cleared
        // through the same handle first, its other bits kept as they are.
        public static void Remove(string path)
        {
            int error;
            using (SafeFileHandle handle = Open(path, Delete | ReadAttributes | WriteAttributesAccess, out error))
            {
                if (handle.IsInvalid)
                {
                    throw Refusal(error, path + " could not be removed: it cannot be opened");
                }
                uint flags = DispositionDelete | DispositionPosixSemantics | DispositionIgnoreReadOnly;
                if (SetFileInformationByHandle(handle, FileDispositionInfoEx, ref flags, sizeof(uint)))
                {
                    return;
                }
                error = Marshal.GetLastWin32Error();
                if (error != InvalidParameter && error != InvalidFunction && error != NotSupported)
                {
                    throw Refusal(error, path + " could not be removed");
                }
                uint attributes = AttributesOf(handle, path);
                if ((attributes & ReadOnlyAttribute) != 0)
                {
                    BasicInformation basic = new BasicInformation();
                    uint kept = attributes & ~ReadOnlyAttribute & ~DirectoryAttribute & ~ReparsePointAttribute;
                    basic.Attributes = kept == 0 ? NormalAttribute : kept;
                    if (!SetFileInformationByHandle(handle, FileBasicInfo, ref basic, (uint)Marshal.SizeOf(typeof(BasicInformation))))
                    {
                        throw Refusal(Marshal.GetLastWin32Error(), path + " could not be made writable to remove it");
                    }
                }
                byte delete = 1;
                if (!SetFileInformationByHandle(handle, FileDispositionInfo, ref delete, 1))
                {
                    throw Refusal(Marshal.GetLastWin32Error(), path + " could not be removed");
                }
            }
        }

        // Writes the DACL of descriptor, protected, to the root of the volume
        // and then to the folder at path, through a handle to each, where the
        // folder is the volume's mount point. The call that writes each
        // changes it alone: the one ProtectDirectory makes also passes the
        // DACL's inheritable entries on to what a directory holds, and a
        // volume's root holds System Volume Information, which Windows keeps
        // closed to every account but SYSTEM, while what the store makes in
        // it takes a DACL of its own.
        public static void ProtectMountedVolume(string path, string volume, byte[] descriptor)
        {
            using (SafeFileHandle folder = OpenOrThrow(path, ReadAttributes | ReadControl | WriteDac, "the permissions of " + path + " could not be written: it cannot be opened to write them"))
            {
                if (MountedVolumeOf(folder, path, AttributesOf(folder, path)) != volume)
                {
                    throw new InvalidOperationException(path + " is no longer where " + volume + " is mounted; run this again");
                }
                using (SafeFileHandle root = OpenOrThrow(volume, ReadAttributes | ReadControl | WriteDac, "the permissions of the root of the volume mounted at " + path + " could not be written: it cannot be opened to write them"))
                {
                    uint attributes = AttributesOf(root, volume);
                    if ((attributes & DirectoryAttribute) == 0 || (attributes & ReparsePointAttribute) != 0)
                    {
                        throw new InvalidOperationException("the root of the volume mounted at " + path + " is not a directory of its own");
                    }
                    WriteAlone(root, "the root of the volume mounted at " + path, descriptor);
                }
                WriteAlone(folder, path, descriptor);
            }
        }

        private static void WriteAlone(SafeFileHandle handle, string shown, byte[] descriptor)
        {
            if (!SetKernelObjectSecurity(handle, DaclInformation | ProtectedDaclInformation, descriptor))
            {
                throw new InvalidOperationException("the permissions of " + shown + " could not be written (Windows error " + Marshal.GetLastWin32Error() + ")");
            }
        }

        // The SID, in binary form, of this machine's local group of the name,
        // or null where it has no local group of that name: none at all, or
        // an account of another kind. The name is qualified by the
        // computer's, so no domain's account answers for it.
        public static byte[] LocalGroupSid(string name)
        {
            char[] computer = new char[MaxComputerName + 1];
            uint computerSize = (uint)computer.Length;
            if (!GetComputerNameW(computer, ref computerSize))
            {
                throw new InvalidOperationException("the computer's name cannot be read (Windows error " + Marshal.GetLastWin32Error() + ")");
            }
            byte[] sid = new byte[MaxSidSize];
            uint sidSize = (uint)sid.Length;
            char[] domain = new char[MaxComputerName + 1];
            uint domainSize = (uint)domain.Length;
            int use;
            if (!LookupAccountNameW(null, new string(computer, 0, (int)computerSize) + "\\" + name, sid, ref sidSize, domain, ref domainSize, out use))
            {
                int error = Marshal.GetLastWin32Error();
                if (error == NoneMapped)
                {
                    return null;
                }
                throw new InvalidOperationException("the group " + name + " cannot be looked up (Windows error " + error + ")");
            }
            return use == AliasSidType ? sid : null;
        }

        // Writes dacl, protected, to the directory at path through a handle
        // that refuses anything but a directory of its own.
        public static void ProtectDirectory(string path, byte[] dacl)
        {
            using (SafeFileHandle handle = OpenOrThrow(path, ReadAttributes | ReadControl | WriteDac, "the permissions of " + path + " could not be written: it cannot be opened to write them"))
            {
                uint attributes = AttributesOf(handle, path);
                if ((attributes & DirectoryAttribute) == 0 || (attributes & ReparsePointAttribute) != 0)
                {
                    throw new InvalidOperationException(path + " is not a directory of its own; move it away, then run this again");
                }
                GCHandle pinned = GCHandle.Alloc(dacl, GCHandleType.Pinned);
                try
                {
                    uint error = SetSecurityInfo(handle, FileObject, DaclInformation | ProtectedDaclInformation, IntPtr.Zero, IntPtr.Zero, pinned.AddrOfPinnedObject(), IntPtr.Zero);
                    if (error != 0)
                    {
                        throw new InvalidOperationException("the permissions of " + path + " could not be written (Windows error " + error + ")");
                    }
                }
                finally
                {
                    pinned.Free();
                }
            }
        }
    }
}
'@

# Named once, since the store's check and a removal ask for the type at every
# entry.
$NovaNixEntryNamespace = Get-NativeNamespace $NovaNixEntrySource

function Import-EntryNative {
    return Import-NativeType -Name Entry -Source $NovaNixEntrySource -Namespace $NovaNixEntryNamespace
}

# The attribute bits of the entry at a path itself, a link not followed, as
# the number Windows keeps: some bits it sets, such as those OneDrive and
# attrib +P use, System.IO.FileAttributes does not define.
function Get-EntryAttribute([string]$Path) {
    $native = Import-EntryNative
    return $native::Attributes($Path)
}

# Runs an action that removes or moves an entry through NovaNix.Entry, and
# while Windows refuses it with one of $NovaNixLockErrors, as it does while
# another program holds the entry for a moment, runs it again after each of
# $NovaNixLockWaitsMs, saying so the first time. The last refusal, or any
# other failure at once, is reported as the action's own.
function Invoke-PastLock([scriptblock]$Action) {
    $told = $false
    foreach ($wait in $NovaNixLockWaitsMs) {
        try {
            & $Action
            return
        } catch [System.ComponentModel.Win32Exception] {
            # It arrives wrapped in a method invocation error, whose own
            # message names the call and not the cause.
            $cause = if ($null -ne $_.Exception.InnerException) { $_.Exception.InnerException } else { $_.Exception }
            if ($NovaNixLockErrors -notcontains $cause.NativeErrorCode) {
                throw
            }
            if (-not $told) {
                Write-Step "$($cause.Message); trying again for a few seconds, in case another program has it open"
                $told = $true
            }
        }
        Start-Sleep -Milliseconds $wait
    }
    & $Action
}

# Deletes a file or a directory tree. Whether each entry is a directory to
# go into is read from the entry itself, through a handle that does not
# follow a link, just before its contents are listed, and each entry is
# deleted through such a handle too, so a link or junction there at that
# moment is removed itself and never followed. The listing goes by path, so
# a junction put in place of a directory between that read and the listing
# would be listed through: what this removes is this user's install, a store
# the checks before it have shown no other account can change, or the fetch
# cache in this user's cache folder, so only this user or an administrator
# could make that swap, unless this user has shared that folder. An entry that
# something else may change is removed with NovaNix.Entry's Remove instead,
# which takes that entry and nothing below it.
#
# The entries in Last go after everything else in their folder, in the order
# Last lists them, and so does a folder that holds one, so that a removal that
# stops partway has taken the rest first and leaves them, and the folders above
# them, for the next run to finish. OnEmptied runs once everything in the folder
# at Path is gone and before the folder is, for a caller that must act at the
# moment only that folder is left. It does not run for a link, which has nothing
# in it to remove, nor for a folder below Path.
function Remove-Tree {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string[]]$Last = @(),
        [scriptblock]$OnEmptied
    )

    if (-not $PSCmdlet.ShouldProcess($Path, 'Remove')) {
        return
    }
    $native = Import-EntryNative
    $attributes = $native::Attributes($Path)
    if (($attributes -band $FileAttributeDirectory) -and -not ($attributes -band $FileAttributeReparsePoint)) {
        $children = [System.IO.Directory]::GetFileSystemEntries($Path)
        if ($Last.Count -gt 0) {
            $children = @(Get-RemovalOrder -Children $children -Last $Last)
        }
        foreach ($child in $children) {
            Remove-Tree -Path $child -Last $Last
        }
        if ($null -ne $OnEmptied) {
            & $OnEmptied
        }
    }
    Invoke-PastLock { $native::Remove($Path) }
}

# The entries of a folder in the order they are removed: those that hold none of
# the Last entries, then those that hold one, in the order Last lists them. The
# listing's own order, which the file system does not promise, decides only the
# order of the entries that hold none.
function Get-RemovalOrder([string[]]$Children, [string[]]$Last) {
    $held = [System.Collections.Generic.List[string]]::new()
    foreach ($entry in $Last) {
        foreach ($child in $Children) {
            if ((Test-EntryWithin -Entry $entry -Path $child) -and -not $held.Contains($child)) {
                $held.Add($child)
            }
        }
    }
    $rest = @($Children | Where-Object { -not $held.Contains($_) })
    return @($rest) + @($held)
}

# Whether an entry is the path or inside it, without regard to case, as Windows
# does not tell it apart.
function Test-EntryWithin([string]$Entry, [string]$Path) {
    return $Entry.Equals($Path, [System.StringComparison]::OrdinalIgnoreCase) -or
        $Entry.StartsWith("$Path\", [System.StringComparison]::OrdinalIgnoreCase)
}

# Whether two paths name the same directory, as the installer compares two:
# without regard to case, to the separators used, or to a separator at the end,
# and with no link followed. The characters are compared one by one, as a file
# system compares names, and not by culture as -eq does.
function Test-SameDirectory([string]$Left, [string]$Right) {
    $cleanLeft = $Left.Replace('/', '\').TrimEnd('\')
    $cleanRight = $Right.Replace('/', '\').TrimEnd('\')
    return [string]::Equals($cleanLeft, $cleanRight, [System.StringComparison]::OrdinalIgnoreCase)
}

# Whether a path is in a list of paths, each compared as text, character by
# character and without regard to case, as Test-SameDirectory compares.
function Test-PathInList([string]$Path, [string[]]$List) {
    foreach ($entry in $List) {
        if ([string]::Equals($entry, $Path, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}

# Whether a file is a copy of this script, which is what an install keeps as its
# uninstaller. Any copy is, wherever it is saved, so it says nothing about the
# folder it is in.
function Test-KeptUninstaller([string]$Path) {
    return (Test-Path -LiteralPath $Path -PathType Leaf) -and
        [System.IO.File]::ReadAllText($Path).Contains($NovaNixInstallerMarker)
}

# Whether the list of installed apps has an entry for the install in a folder.
function Test-Registered([string]$Folder, [switch]$Daemon) {
    $location = Get-RegisteredRoot -Daemon:$Daemon
    return ($null -ne $location) -and (Test-SameDirectory $location $Folder)
}

# Whether a folder is an install: it holds the program, or the uninstaller the
# install keeps, which a removal that stopped partway leaves, so that running the
# uninstall again finishes it. Any copy of this script saved as uninstall.ps1 is
# an uninstaller as far as its text goes, and any folder can hold a
# bin\nova-nix.exe of its own, so when the script that runs is that file (Kept)
# the list of installed apps must name the folder as well, or a copy saved among
# someone's files would remove them. An install whose entry could not be written
# is finished by the installer's -Uninstall, which only looks in the folder under
# LOCALAPPDATA that installs go to, and not by its kept copy.
function Test-Install([string]$Path, [switch]$Kept, [switch]$Daemon) {
    $item = Get-Item -LiteralPath $Path -Force
    if (($item -isnot [System.IO.DirectoryInfo]) -or (Test-Link $item)) {
        return $false
    }
    if ($Kept -and -not (Test-Registered $Path -Daemon:$Daemon)) {
        return $false
    }
    return (Test-Path -LiteralPath (Join-Path $Path 'bin\nova-nix.exe') -PathType Leaf) -or
        (Test-KeptUninstaller (Join-Path $Path $NovaNixUninstallerName))
}

# Removes the install in the install directory: everything else, then the
# program, then the uninstaller, so that a removal that stops partway leaves a
# folder Test-Install still recognises, for the uninstall to finish. The entry in
# the list of installed apps, which runs the uninstaller, goes once the
# uninstaller has and before the folder does, so that a folder that cannot be
# removed, because a process has it as its working directory, is left empty and
# unlisted, and the installer's -Uninstall removes it.
function Remove-Install {
    [CmdletBinding(SupportsShouldProcess)]
    [System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Daemon', Justification = 'The block given to Remove-Tree uses it.')]
    param([switch]$Daemon)

    if (-not $PSCmdlet.ShouldProcess($NovaNixRoot, 'Remove')) {
        return
    }
    $last = @((Join-Path $NovaNixRoot 'bin\nova-nix.exe'), (Join-Path $NovaNixRoot $NovaNixUninstallerName))
    Remove-Tree -Path $NovaNixRoot -Last $last -OnEmptied { Unregister-NovaNix -Daemon:$Daemon }
}

# Whether a path is a folder with nothing in it, which has nothing to protect:
# what an uninstall that stopped after removing its contents leaves.
function Test-EmptyFolder([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force
    return ($item -is [System.IO.DirectoryInfo]) -and -not (Test-Link $item) -and
        ([System.IO.Directory]::GetFileSystemEntries($Path).Count -eq 0)
}

# Refuses to go on when the install directory holds something else, before
# anything is downloaded or changed.
function Assert-InstallRoot([string]$Refusal, [switch]$Kept, [switch]$Daemon) {
    if ((Test-Path -LiteralPath $NovaNixRoot) -and -not (Test-Install $NovaNixRoot -Kept:$Kept -Daemon:$Daemon) -and -not (Test-EmptyFolder $NovaNixRoot)) {
        throw "$NovaNixRoot $Refusal"
    }
}

# Whether a path is the install directory or inside it. Case is not told apart,
# as Windows does not.
function Test-InsideInstall([string]$Path) {
    $full = [System.IO.Path]::GetFullPath($Path).TrimEnd('\')
    return $full.Equals($NovaNixRoot, [System.StringComparison]::OrdinalIgnoreCase) -or
        $full.StartsWith("$NovaNixRoot\", [System.StringComparison]::OrdinalIgnoreCase)
}

# A folder cannot be removed while a process has it as its working directory,
# which this one does when it was started in the install directory, as Explorer
# starts a script in the folder that holds it. The removal would then take every
# entry in it and fail on the folder itself, leaving an empty one. This process
# and the session's location, where they are in the install directory, move to
# the temporary folder first.
function Move-OutOfInstall {
    $outside = [System.IO.Path]::GetTempPath()
    if (Test-InsideInstall ([Environment]::CurrentDirectory)) {
        [Environment]::CurrentDirectory = $outside
    }
    $location = Get-Location
    if ($location.Provider.Name -eq 'FileSystem' -and (Test-InsideInstall $location.ProviderPath)) {
        Set-Location -LiteralPath $outside
    }
}

# Moves the unpacked archive into place. The previous install is moved to a
# folder of its own beside it, outside the scratch folder, so that a failed
# or interrupted move leaves it to be put back rather than deleted with the
# scratch folder. Each move is one rename, which takes a folder whole or
# leaves it where it was: Move-Item in Windows PowerShell can move a folder
# file by file, and a move stopped partway would leave part of an install in
# each place.
function Move-Install([string]$Staged) {
    $native = Import-EntryNative
    $previous = $null
    if (Test-Path -LiteralPath $NovaNixRoot) {
        $previous = "$NovaNixRoot.previous-" + [guid]::NewGuid().ToString('N')
        Invoke-PastLock { $native::Move($NovaNixRoot, $previous) }
    }
    $moved = $false
    try {
        Invoke-PastLock { $native::Move($Staged, $NovaNixRoot) }
        $moved = $true
    } finally {
        if ($null -ne $previous) {
            Restore-PreviousInstall $previous $moved
        }
    }
}

# Removes the previous install once the new one has been moved into its
# place, or else puts it back, naming where it is if that fails too. Whether
# the move succeeded is what decides, not whether something is at the
# install's path, which another program could have made meanwhile. The error
# that stopped the move is the one reported.
function Restore-PreviousInstall([string]$Previous, [bool]$Moved) {
    if ($Moved) {
        try {
            Remove-Tree -Path $Previous
        } catch {
            Write-Warning "could not remove the previous install in ${Previous}: $($_.Exception.Message)"
        }
        return
    }
    try {
        $native = Import-EntryNative
        Invoke-PastLock { $native::Move($Previous, $NovaNixRoot) }
        Write-Step "Put the previous install back in $NovaNixRoot"
    } catch {
        Write-Warning "the previous install is in $Previous; move it back to $NovaNixRoot"
    }
}

# ---------------------------------------------------------------------------
# The Path
# ---------------------------------------------------------------------------

# The key that holds the machine Path, which a program starts from before it
# adds the user's. A 32-bit process is redirected to a 32-bit view of the
# registry, so the 64-bit view is asked for.
$NovaNixMachineEnvironmentKey = 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment'

# The 64-bit view of the machine's registry hive, which a 32-bit process is
# redirected away from. The caller closes it.
function Open-MachineHive {
    return [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
}

# The key that holds the Path of a scope, User or Machine, open for reading, or
# for writing when it is created if the scope has none: $null where there is
# no key to read. The caller closes it.
function Open-PathKey([ValidateSet('User', 'Machine')][string]$Scope, [switch]$Writable) {
    if ($Scope -eq 'User') {
        if ($Writable) {
            return [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
        }
        return [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment')
    }
    $machine = Open-MachineHive
    try {
        return $machine.OpenSubKey($NovaNixMachineEnvironmentKey, [bool]$Writable)
    } finally {
        $machine.Close()
    }
}

# What a scope's Path is called in what the installer says.
function Get-PathName([string]$Scope) {
    if ($Scope -eq 'User') {
        return 'your user Path'
    }
    return 'the machine Path'
}

# The Path of a scope as the registry holds it, with %VARIABLE% references left
# unexpanded so that writing it back keeps them. Reading it through
# [Environment]::GetEnvironmentVariable would expand them, and writing it
# through SetEnvironmentVariable would store it as a plain string.
function Read-Path([string]$Scope) {
    $key = Open-PathKey -Scope $Scope
    if ($null -eq $key) {
        return ''
    }
    try {
        return [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    } finally {
        $key.Close()
    }
}

# Tells every top-level window that the environment changed, by broadcasting
# WM_SETTINGCHANGE naming the area that did. Explorer answers by reading the
# variables from the registry again, so a program started from it afterwards has
# the new Path; without the broadcast that comes only with the next sign-in. A
# window that misses the message keeps the old Path, which is no failure of the
# install, so the answers are not read.
function Send-SettingChange {
    $source = @'
using System;
using System.Runtime.InteropServices;

namespace NovaNix
{
    public static class Settings
    {
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern IntPtr SendMessageTimeout(
            IntPtr window, uint message, UIntPtr wordParameter, string area,
            uint flags, uint timeoutMs, out UIntPtr answer);

        public static void Broadcast(IntPtr window, uint message, string area, uint flags, uint timeoutMs)
        {
            UIntPtr answer;
            SendMessageTimeout(window, message, UIntPtr.Zero, area, flags, timeoutMs, out answer);
        }
    }
}
'@
    $native = Import-NativeType -Name Settings -Source $source
    $native::Broadcast($HwndBroadcast, $WmSettingChange, 'Environment', $SmtoAbortIfHung, $SettingChangeTimeoutMs)
}

function Write-Path([string]$Scope, [string]$Value) {
    $key = Open-PathKey -Scope $Scope -Writable
    try {
        if ($Value) {
            $key.SetValue('Path', $Value, [Microsoft.Win32.RegistryValueKind]::ExpandString)
        } else {
            $key.DeleteValue('Path', $false)
        }
    } finally {
        $key.Close()
    }
    Send-SettingChange
}

# Puts the directory in the Path of a scope, as given, first or last, and in
# this session's, first, with any %VARIABLE% in it expanded, unless it is there
# already: in the scope's Path, an entry that names it once both are expanded.
# The rest of the Path is kept as it is.
function Add-PathEntry([string]$Scope, [string]$Directory, [ValidateSet('First', 'Last')][string]$Position) {
    $name = Get-PathName $Scope
    $current = Read-Path $Scope
    $expanded = [Environment]::ExpandEnvironmentVariables($Directory)
    $listed = @($current -split ';' | ForEach-Object { [Environment]::ExpandEnvironmentVariables($_) })
    if (Test-PathInList -Path $expanded -List $listed) {
        Write-Step "$Directory is already in $name"
    } else {
        if (-not $current) {
            $updated = $Directory
        } elseif ($Position -eq 'First') {
            $updated = "$Directory;$current"
        } else {
            $updated = "$current;$Directory"
        }
        Write-Path $Scope $updated
        Write-Step "Added $Directory to $name"
    }
    if (-not (Test-PathInList -Path $expanded -List @($env:Path -split ';'))) {
        $env:Path = if ($Position -eq 'First') { "$expanded;$env:Path" } else { "$env:Path;$expanded" }
    }
}

# Takes the entries the installer added out of the Path of a scope, each as it
# was given, and out of this session's, expanded. The rest is kept as it is.
function Remove-PathEntry {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][ValidateSet('User', 'Machine')][string]$Scope,
        [Parameter(Mandatory)][string[]]$Directories
    )

    $name = Get-PathName $Scope
    if (-not $PSCmdlet.ShouldProcess(($Directories -join ';'), "Remove from $name")) {
        return
    }
    $entries = @((Read-Path $Scope) -split ';')
    $kept = @($entries | Where-Object { -not (Test-PathInList -Path $_ -List $Directories) })
    if ($kept.Count -ne $entries.Count) {
        Write-Path $Scope ($kept -join ';')
        foreach ($directory in $Directories) {
            if (Test-PathInList -Path $directory -List $entries) {
                Write-Step "Removed $directory from $name"
            }
        }
    }
    $expanded = @($Directories | ForEach-Object { [Environment]::ExpandEnvironmentVariables($_) })
    $env:Path = (@($env:Path -split ';') | Where-Object { -not (Test-PathInList -Path $_ -List $expanded) }) -join ';'
}

# ---------------------------------------------------------------------------
# The store: C:\nix, writable only by this user, SYSTEM and Administrators
# ---------------------------------------------------------------------------
#
# A directory made at a drive root inherits the root's permissions, which
# on Windows client editions let every signed-in user modify what is in it.
# C:\nix gets a protected DACL instead, which C:\nix\store and everything
# nova-nix puts in it inherit: full control for this user, SYSTEM and
# Administrators, and read and execute for other users. C:\nix itself is
# covered, not only the store, since whoever can rename C:\nix can put
# another store in its place. It is created with that DACL, so it never
# carries the drive root's for another user to create something in.
#
# Only the DACL is written, never the owner or audit sections: an owner may
# write its own directory's DACL with no privilege, which Set-Acl, writing
# every section it can, does not manage for a protected directory.
#
# An install, and an uninstall that removes the store, establishes before it
# changes anything that the store is this user's: C:\nix and everything below
# it is owned by this user, SYSTEM or Administrators, and no entry grants another
# account a change, inherited grants included, so a C:\nix that still
# carries the drive root's is refused. Anything else, including an entry
# whose owner cannot be read, is refused with nothing changed, on this run
# and on every run after.
#
# C:\nix may be the folder a volume on another disk is mounted in, which keeps
# the store's paths, and so what is built in it, as they are on any machine.
# The mount manager must report that volume mounted there, and the folder must
# be its one path. The folder and the root of the volume are each held to the
# rules C:\nix is held to and given its DACL, and what the volume holds is
# walked as C:\nix's contents are, but for the folder Windows keeps in every
# volume's root. A junction there, which leads to a directory's path where a
# mount point leads to a volume's root, is refused as any other link is.

function Get-StoreIdentity {
    $wellKnown = [System.Security.Principal.WellKnownSidType]
    return [pscustomobject]@{
        User = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        System = [System.Security.Principal.SecurityIdentifier]::new($wellKnown::LocalSystemSid, $null)
        Administrators = [System.Security.Principal.SecurityIdentifier]::new($wellKnown::BuiltinAdministratorsSid, $null)
        Users = [System.Security.Principal.SecurityIdentifier]::new($wellKnown::BuiltinUsersSid, $null)
    }
}

function Get-StoreGrant {
    $full = [System.Security.AccessControl.FileSystemRights]::FullControl
    $read = [System.Security.AccessControl.FileSystemRights]::ReadAndExecute
    $sids = Get-StoreIdentity
    if ($sids.User.Value -ne $sids.System.Value) {
        [pscustomobject]@{ Sid = $sids.User; Rights = $full }
    }
    [pscustomobject]@{ Sid = $sids.System; Rights = $full }
    [pscustomobject]@{ Sid = $sids.Administrators; Rights = $full }
    [pscustomobject]@{ Sid = $sids.Users; Rights = $read }
}

# The accounts that may own, or be granted changes to, anything in the store: this
# user, SYSTEM and Administrators, and with -Service the service nova-nix
# installs for every user, which owns a store it keeps.
function Get-TrustedSid([switch]$Service) {
    $sids = Get-StoreIdentity
    $trusted = @($sids.User.Value, $sids.System.Value, $sids.Administrators.Value)
    if ($Service) {
        $trusted += (Get-ServiceSid $NovaNixServiceName).Value
    }
    return $trusted
}

# The SIDs nova-nix lets create entries in a store's directory: those of its
# build accounts' local groups that this machine has, nixbld, and with -Service
# nixfod too, and where there is a group, the capability of the builds'
# containers. Only a store that the service keeps grants the last two.
function Get-BuilderSid([switch]$Service) {
    $native = Import-EntryNative
    $groups = @($NovaNixBuildersGroup)
    if ($Service) {
        $groups += $NovaNixFixedOutputGroup
    }
    $sids = @(foreach ($group in $groups) {
            $bytes = $native::LocalGroupSid($group)
            if ($null -ne $bytes) {
                [System.Security.Principal.SecurityIdentifier]::new($bytes, 0).Value
            }
        })
    if ($Service -and $sids.Count -gt 0) {
        $sids += $NovaNixStoreCapability
    }
    return $sids
}

# The rights that let an account change an entry, generic ones included.
function Get-WriteRight {
    $specific = [int][System.Security.AccessControl.FileSystemRights]'WriteData, AppendData, WriteExtendedAttributes, DeleteSubdirectoriesAndFiles, WriteAttributes, Delete, ChangePermissions, TakeOwnership'
    $genericAll = 0x10000000
    $genericWrite = 0x40000000
    return $specific -bor $genericAll -bor $genericWrite
}

# The owner and DACL of the entry at a path itself, with its attributes in
# Attributes, a link read as itself and not followed. With -Mount, Volume holds
# the root of the volume mounted there, where it is a volume's mount point, read
# through the same handle; it is read for C:\nix alone, the one entry that may
# be one.
function Read-EntrySecurity([string]$Path, [switch]$Mount) {
    $native = Import-EntryNative
    $attributes = [uint32]0
    $volume = $null
    if ($Mount) {
        $bytes = $native::ReadMount($Path, [ref]$attributes, [ref]$volume)
    } else {
        $bytes = $native::Read($Path, [ref]$attributes)
    }
    return [pscustomobject]@{
        Attributes = $attributes
        Descriptor = [System.Security.AccessControl.RawSecurityDescriptor]::new($bytes, 0)
        Volume = $volume
    }
}

# What C:\nix is made of, each with the name a message gives it and what a
# refusal of it asks for: the folder, and where a volume is mounted in it, the
# root of that volume, which is what the store is in. A store on another disk
# keeps its path that way, and both are held to the same rules: whoever can
# change the folder can mount something else there, and whoever can change the
# volume's root can change what is in it.
function Get-StoreRoot {
    $volume = (Read-EntrySecurity $NovaNixStoreRoot -Mount).Volume
    if ($null -eq $volume) {
        [pscustomobject]@{ Path = $NovaNixStoreRoot; Shown = $NovaNixStoreRoot; Part = 'Directory' }
        return
    }
    [pscustomobject]@{ Path = $NovaNixStoreRoot; Shown = $NovaNixStoreRoot; Part = 'Folder' }
    [pscustomobject]@{ Path = $volume; Shown = "the root of the volume mounted at $NovaNixStoreRoot"; Part = 'Volume' }
}

# What a refusal of a part of the store asks for: a C:\nix of its own is moved
# aside for a new one; the folder a volume is mounted in is made again, which
# needs the volume unmounted from it first; and the volume's root, or anything
# on the volume, is put right on the volume, or another volume is mounted.
function Get-StoreAdvice([string]$Part) {
    switch ($Part) {
        'Folder' {
            return "unmount the volume from $NovaNixStoreRoot, move $NovaNixStoreRoot aside, make it again with -StoreOnly and mount the volume in it, then run this again"
        }
        'Volume' {
            return "correct that on the volume, or mount another volume at $NovaNixStoreRoot, then run this again"
        }
        default {
            return "move $NovaNixStoreRoot aside, then run this again"
        }
    }
}

# The owner of a directory can change its DACL whatever the DACL says, so a
# C:\nix or store that another account owns, made before this script ran,
# could be opened up again by them, and one that is a link leads elsewhere.
# Both are refused rather than used. C:\nix may be a volume's mount point,
# which leads to the root of that volume and nowhere else, never a junction,
# which carries the same reparse tag and leads to a directory's path. With
# -Service the service nova-nix installs for every user may own it too.
function Assert-StoreDirectory([string]$Path, [string]$Shown = $Path, [string]$Advice = 'move it away, then run this again', [switch]$Service) {
    $root = $Path -eq $NovaNixStoreRoot
    $entry = Read-EntrySecurity $Path -Mount:$root
    $mount = $root -and ($null -ne $entry.Volume)
    if (-not ($entry.Attributes -band $FileAttributeDirectory) -or (($entry.Attributes -band $FileAttributeReparsePoint) -and -not $mount)) {
        throw "$Shown is not a directory of its own; $Advice"
    }
    $owner = if ($null -ne $entry.Descriptor.Owner) { $entry.Descriptor.Owner.Value } else { 'no one' }
    if ((Get-TrustedSid -Service:$Service) -notcontains $owner) {
        throw "$Shown belongs to $owner, not to you, SYSTEM or Administrators, so it could be changed by them; $Advice"
    }
}

# Assert-StoreDirectory of each part of C:\nix, with -Service as it is given.
function Assert-StoreRoot([switch]$Service) {
    foreach ($root in @(Get-StoreRoot)) {
        switch ($root.Part) {
            'Directory' {
                Assert-StoreDirectory -Path $root.Path -Service:$Service
            }
            'Folder' {
                Assert-StoreDirectory -Path $root.Path -Advice (Get-StoreAdvice 'Folder') -Service:$Service
            }
            'Volume' {
                Assert-StoreDirectory -Path $root.Path -Shown $root.Shown -Advice (Get-StoreAdvice 'Volume') -Service:$Service
            }
        }
    }
}

# Dies unless a volume mounted at C:\nix is reached by that folder alone: a
# drive letter or another folder would give the store a second path, and
# Windows names a volume's files by its drive letter where it has one. It is
# checked after the store's owners and access lists, so that a refusal comes
# in the order the README's steps put each right.
function Assert-StoreVolumeAlone {
    $native = Import-EntryNative
    foreach ($root in @(Get-StoreRoot | Where-Object { $_.Part -eq 'Volume' })) {
        $others = @($native::VolumePaths($root.Path) | Where-Object { $_ -ne "$NovaNixStoreRoot\" })
        if ($others.Count -gt 0) {
            throw "the volume mounted at $NovaNixStoreRoot is also at $($others -join ', '), so the store would have more than one path; take those away (Remove-PartitionAccessPath), then run this again"
        }
    }
}

# Whether the entry at a path in the root of a volume is System Volume
# Information, the folder Windows keeps in the root of every volume for its
# own services and closes to every account but SYSTEM: a directory of that
# name, and no link. It is no part of the store, and is left unopened, since
# opening it is refused: its attributes are read from the root's listing.
function Test-VolumeSystemEntry([string]$Path) {
    if ([System.IO.Path]::GetFileName($Path) -ne 'System Volume Information') {
        return $false
    }
    $native = Import-EntryNative
    $attributes = $native::ListedAttributes($Path)
    return [bool]($attributes -band $FileAttributeDirectory) -and -not ($attributes -band $FileAttributeReparsePoint)
}

# Dies unless the entry at Path is owned by this user, SYSTEM or
# Administrators and grants no other account a change, inherited grants
# included: a store any other account could have written cannot be trusted,
# whoever made it. Read and execute for Users is no change. The DACL is read
# as Windows keeps it, every allow entry counted, inherit-only and callback
# entries among them, which a FileSecurity built for a file would drop.
#
# One grant to another account is trusted, as nova-nix trusts it: on the
# store directory alone, an entry for each of Builders, the build accounts'
# groups and the capability of their builds' containers, that applies to the
# directory itself and passes to nothing in it, and grants creating entries
# there and nothing more.
function Assert-StoreEntry([string]$Path, [psobject]$Entry, [string[]]$Trusted, [int]$Writes, [string[]]$Builders, [string]$Advice) {
    $untrusted = "so the store in $NovaNixStoreRoot cannot be trusted; $Advice"
    $owner = if ($null -ne $Entry.Descriptor.Owner) { $Entry.Descriptor.Owner.Value } else { 'no one' }
    if ($Trusted -notcontains $owner) {
        throw "$Path belongs to $owner, $untrusted"
    }
    $dacl = $Entry.Descriptor.DiscretionaryAcl
    if ($null -eq $dacl) {
        throw "$Path has no DACL, which lets every account change it, $untrusted"
    }
    foreach ($ace in $dacl) {
        if (-not ($ace -is [System.Security.AccessControl.KnownAce])) {
            throw "$Path carries an access entry of a kind this installer cannot read, $untrusted"
        }
        if ($ace -is [System.Security.AccessControl.QualifiedAce]) {
            $allows = $ace.AceQualifier -eq [System.Security.AccessControl.AceQualifier]::AccessAllowed
        } else {
            $allows = $ace.AceType -eq [System.Security.AccessControl.AceType]::AccessAllowedCompound
        }
        $creates = $Path -eq $NovaNixStore -and $Builders -contains $ace.SecurityIdentifier.Value -and
            ($ace.AccessMask -band -bnot $NovaNixBuildersCreate) -eq 0 -and ([int]$ace.AceFlags -band $NovaNixPassingDown) -eq 0
        if ($allows -and ($ace.AccessMask -band $Writes) -and $Trusted -notcontains $ace.SecurityIdentifier.Value -and -not $creates) {
            throw "$Path lets $($ace.SecurityIdentifier.Value) change it, $untrusted"
        }
    }
}

# C:\nix and everything below it, links read as themselves and not followed;
# with -Shallow, each part of C:\nix and the store's directory below it and
# nothing deeper. The listing of C:\nix goes through a volume mounted there to
# its root, in which System Volume Information, Windows' own, is passed over.
function Assert-StoreTree([switch]$Service, [switch]$Shallow) {
    $trusted = Get-TrustedSid -Service:$Service
    $writes = Get-WriteRight
    $builders = @(Get-BuilderSid -Service:$Service)
    $roots = @(Get-StoreRoot)
    $mounted = $roots.Count -gt 1
    foreach ($root in $roots) {
        Assert-StoreEntry -Path $root.Shown -Entry (Read-EntrySecurity $root.Path) -Trusted $trusted -Writes $writes -Builders $builders -Advice (Get-StoreAdvice $root.Part)
    }
    $inside = Get-StoreAdvice $(if ($mounted) { 'Volume' } else { 'Directory' })
    if ($Shallow) {
        $native = Import-EntryNative
        if ($native::Exists($NovaNixStore)) {
            Assert-StoreEntry -Path $NovaNixStore -Entry (Read-EntrySecurity $NovaNixStore) -Trusted $trusted -Writes $writes -Builders $builders -Advice $inside
        }
        return
    }
    $pending = [System.Collections.Generic.Stack[string]]::new()
    $pending.Push($NovaNixStoreRoot)
    while ($pending.Count -gt 0) {
        $directory = $pending.Pop()
        foreach ($path in [System.IO.Directory]::GetFileSystemEntries($directory)) {
            if ($mounted -and $directory -eq $NovaNixStoreRoot -and (Test-VolumeSystemEntry $path)) {
                continue
            }
            $entry = Read-EntrySecurity $path
            Assert-StoreEntry -Path $path -Entry $entry -Trusted $trusted -Writes $writes -Builders $builders -Advice $inside
            if (($entry.Attributes -band $FileAttributeDirectory) -and -not ($entry.Attributes -band $FileAttributeReparsePoint)) {
                $pending.Push($path)
            }
        }
    }
}

# Establishes that C:\nix and the store are this user's, or with -Service that
# they are as well the service's, changing nothing, and with -Shallow by
# C:\nix and the store's directory alone.
function Assert-StoreOwned([switch]$Service, [switch]$Shallow) {
    $native = Import-EntryNative
    Assert-StoreRoot -Service:$Service
    if ($native::Exists($NovaNixStore)) {
        Assert-StoreDirectory $NovaNixStore -Service:$Service
    }
    Assert-StoreTree -Service:$Service -Shallow:$Shallow
    Assert-StoreVolumeAlone
}

# The protected DACL. Only its access rules are set, so writing it writes
# the DACL alone.
function Get-StoreSecurity {
    $security = [System.Security.AccessControl.DirectorySecurity]::new()
    $security.SetAccessRuleProtection($true, $false)
    foreach ($grant in Get-StoreGrant) {
        $security.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
                $grant.Sid, $grant.Rights, $NovaNixStoreInheritance,
                [System.Security.AccessControl.PropagationFlags]::None,
                [System.Security.AccessControl.AccessControlType]::Allow))
    }
    return $security
}

# Creates a directory with its security in one call, so that it never exists
# with the DACL its parent passes down. Windows PowerShell has it on
# DirectoryInfo and PowerShell 7 on FileSystemAclExtensions. When something
# made the directory first, this does nothing, and the checks after it find out
# whose it is.
function Initialize-ProtectedDirectory {
    [System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseCompatibleTypes', '', Justification = 'FileSystemAclExtensions is called only in PowerShell 7, which has it.')]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][System.Security.AccessControl.DirectorySecurity]$Security
    )
    $directory = [System.IO.DirectoryInfo]::new($Path)
    if ($PSVersionTable.PSEdition -eq 'Desktop') {
        $directory.Create($Security)
    } else {
        [System.IO.FileSystemAclExtensions]::Create($directory, $Security)
    }
}

# Writes the DACL of a descriptor to a directory as a protected one, through a
# handle that refuses a path that is not a directory of its own.
function Protect-Directory([string]$Path, [System.Security.AccessControl.RawSecurityDescriptor]$Descriptor) {
    $native = Import-EntryNative
    $dacl = [byte[]]::new($Descriptor.DiscretionaryAcl.BinaryLength)
    $Descriptor.DiscretionaryAcl.GetBinaryForm($dacl, 0)
    $native::ProtectDirectory($Path, $dacl)
}

# Writes the protected DACL to C:\nix, which its children then inherit,
# through a handle that refuses a C:\nix that is not a directory of its own,
# or where a volume is mounted at C:\nix, to the volume's root and to the
# folder itself.
function Protect-StoreRoot([psobject[]]$Roots) {
    $native = Import-EntryNative
    $binary = (Get-StoreSecurity).GetSecurityDescriptorBinaryForm()
    if ($Roots.Count -gt 1) {
        $native::ProtectMountedVolume($NovaNixStoreRoot, $Roots[1].Path, $binary)
        return
    }
    Protect-Directory -Path $NovaNixStoreRoot -Descriptor ([System.Security.AccessControl.RawSecurityDescriptor]::new($binary, 0))
}

# Whether each part of C:\nix has the protected DACL.
function Test-StoreAcl([psobject[]]$Roots) {
    foreach ($root in $Roots) {
        if (-not (Test-EntryAcl $root.Path)) {
            return $false
        }
    }
    return $true
}

# Whether the entry at a path has the protected DACL, read as the entry
# itself, so that the folder a volume is mounted in is read and not the
# volume's root: protected, and holding the store's grants and no other entry
# of any kind, so that anything else is walked in full. Windows adds
# Synchronize to every allow entry, so it is added to the expected rights
# before they are compared.
function Test-EntryAcl([string]$Path) {
    $descriptor = (Read-EntrySecurity $Path).Descriptor
    $protected = [System.Security.AccessControl.ControlFlags]::DiscretionaryAclProtected
    if (-not ($descriptor.ControlFlags -band $protected) -or $null -eq $descriptor.DiscretionaryAcl) {
        return $false
    }
    $aces = @($descriptor.DiscretionaryAcl)
    $grants = @(Get-StoreGrant)
    if ($aces.Count -ne $grants.Count) {
        return $false
    }
    $synchronize = [int][System.Security.AccessControl.FileSystemRights]::Synchronize
    $inherit = [System.Security.AccessControl.AceFlags]'ObjectInherit, ContainerInherit'
    foreach ($grant in $grants) {
        $matching = @($aces | Where-Object {
                $_ -is [System.Security.AccessControl.CommonAce] -and
                $_.AceQualifier -eq [System.Security.AccessControl.AceQualifier]::AccessAllowed -and
                -not $_.IsCallback -and
                $_.SecurityIdentifier.Value -eq $grant.Sid.Value -and
                $_.AccessMask -eq ([int]$grant.Rights -bor $synchronize) -and
                $_.AceFlags -eq $inherit
            })
        if ($matching.Count -ne 1) {
            return $false
        }
    }
    return $true
}

# Creates C:\nix where it is not there and writes its DACL where it is not the
# protected one. Callers run Assert-ExistingStoreOwned first, which walks a
# C:\nix that is already there, so it is walked here only where that walk no
# longer vouches for it:
#   - A C:\nix made now is walked once it exists. It is empty unless something
#     else made it first, which the walk finds out.
#   - One with the protected DACL is not walked again: only this user, SYSTEM
#     and Administrators can have changed it since. Its owner is read again,
#     so a C:\nix another account made since is still refused.
#   - Any other is walked before its DACL is written, so a store that is not
#     this user's is refused without being changed, and again after, so a
#     refusal holds on every run.
function Install-Store {
    $native = Import-EntryNative
    if (-not $native::Exists($NovaNixStoreRoot)) {
        Write-Step "Creating $NovaNixStoreRoot for the store, writable only by you, SYSTEM and Administrators"
        Initialize-ProtectedDirectory -Path $NovaNixStoreRoot -Security (Get-StoreSecurity)
        Assert-StoreOwned
    }
    $roots = @(Get-StoreRoot)
    if (Test-StoreAcl $roots) {
        Assert-StoreRoot
        Assert-StoreVolumeAlone
        return
    }
    Assert-StoreOwned
    if ($roots.Count -gt 1) {
        Write-Step "Making $NovaNixStoreRoot and the root of the volume mounted there writable only by you, SYSTEM and Administrators"
    } else {
        Write-Step "Making $NovaNixStoreRoot writable only by you, SYSTEM and Administrators"
    }
    Protect-StoreRoot $roots
    if (-not (Test-StoreAcl $roots)) {
        throw "the permissions set on $NovaNixStoreRoot did not take effect"
    }
    Assert-StoreTree
}

# Shows C:\nix and everything in it to be this user's where it exists, and
# changes nothing; where it does not exist there is nothing to refuse. What
# -RemoveStore removes is C:\nix\store and then C:\nix once nothing else is in
# it, so both must be shown to be this user's first: a link would be removed
# while what it leads to is kept, and another account's store is theirs.
function Assert-ExistingStoreOwned([switch]$Service, [switch]$Shallow) {
    $native = Import-EntryNative
    if ($native::Exists($NovaNixStoreRoot)) {
        Assert-StoreOwned -Service:$Service -Shallow:$Shallow
    }
}

# Whether this process runs with an administrator's elevated token.
function Test-Elevated {
    $principal = [System.Security.Principal.WindowsPrincipal]::new([System.Security.Principal.WindowsIdentity]::GetCurrent())
    return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Whether Developer Mode is on, which lets an account that is not an
# administrator make symbolic links.
function Test-DeveloperMode {
    $unlock = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock' -Name AllowDevelopmentWithoutDevLicense -ErrorAction SilentlyContinue
    return ($null -ne $unlock) -and ($unlock.AllowDevelopmentWithoutDevLicense -eq 1)
}

# nova-nix creates symbolic links, inside store paths and for --out-link,
# which Windows lets a program create only in Developer Mode or elevated.
function Test-SymlinkAllowed {
    return (Test-Elevated) -or (Test-DeveloperMode)
}

function Write-SymlinkWarning {
    if (-not (Test-SymlinkAllowed)) {
        Write-Warning 'nova-nix makes symbolic links, which Windows allows only in Developer Mode or an elevated shell. Turn on Developer Mode in Settings, under For developers, or building a path that holds a link fails.'
    }
}

function Test-LongPathEnabled {
    $setting = Get-ItemProperty -LiteralPath $LongPathKey -Name $LongPathName -ErrorAction SilentlyContinue
    return ($null -ne $setting) -and ($setting.$LongPathName -eq 1)
}

# nova-nix itself reaches a path of any length. The programs a build runs do
# only with the setting on.
function Write-LongPathWarning {
    if (-not (Test-LongPathEnabled)) {
        Write-Warning "Windows' long path setting is off, so a build whose own files have paths of 260 characters or more fails. To turn it on, run this in an elevated PowerShell: New-ItemProperty '$LongPathKey' $LongPathName -Value 1 -PropertyType DWord -Force"
    }
}

# ---------------------------------------------------------------------------
# What nova-nix keeps for this user
# ---------------------------------------------------------------------------
#
# Besides the store, nova-nix keeps its profiles in a state folder and the
# fetches and downloads it recorded in cache folders, in the places upstream
# Nix uses, so a real Nix install can hold the same places. -RemoveStore removes
# what it recorded and each profile link and generation that leads into the
# store, which are dead once it is gone. A link that leads anywhere else is
# left, and named. So is the folder nova-nix pc keeps beside the recorded
# fetches: it holds the files and settings pc replaced, which the user may have
# nowhere else.

# Whether a path is absolute and on a drive: a drive letter and a separator. A
# UNC path is not taken, since entries are opened with the \\?\ prefix, which
# a UNC path does not take in that form.
function Test-DrivePath([string]$Path) {
    return $Path -match '\A[A-Za-z]:[\\/]'
}

# The full form of a path on a drive, without a trailing separator unless it is
# the drive's root. A path that ends in a separator names what a link there
# leads to, where the entry to look at is the link.
function Get-NormalizedPath([string]$Path) {
    $full = [System.IO.Path]::GetFullPath($Path)
    if ($full.Length -gt 3) {
        return $full.TrimEnd('\')
    }
    return $full
}

# The folders nova-nix makes for what it keeps where upstream Nix does, the
# innermost first: the variable as it is set, else a folder of this name in nix
# in the Local AppData known folder, which nova-nix asks Windows for and never
# reads from LOCALAPPDATA. None where that is not a path on a drive, which names
# no place to look in.
function Get-NixUserFolder([string]$Variable, [string]$Name) {
    $named = [Environment]::GetEnvironmentVariable($Variable)
    if ($null -ne $named) {
        if (Test-DrivePath $named) {
            return Get-NormalizedPath $named
        }
        return
    }
    $localAppData = [Environment]::GetFolderPath('LocalApplicationData')
    if (-not (Test-DrivePath $localAppData)) {
        return
    }
    $outer = [System.IO.Path]::Combine((Get-NormalizedPath $localAppData), 'nix')
    return @([System.IO.Path]::Combine($outer, $Name), $outer)
}

# The folders nova-nix makes to keep this user's profiles in, the state folder
# first.
function Get-NovaNixStateFolder {
    return Get-NixUserFolder -Variable 'NIX_STATE_HOME' -Name 'state'
}

# The folders nova-nix makes to keep the downloads it recorded in, the folder
# upstream Nix keeps its caches in first.
function Get-NixCacheFolder {
    return Get-NixUserFolder -Variable 'NIX_CACHE_HOME' -Name 'cache'
}

# The folder nova-nix keeps its recorded fetches in: nova-nix in the user cache
# folder, which is XDG_CACHE_HOME when nova-nix reads it as absolute and the
# Local AppData known folder otherwise. It reads a drive and a separator, or
# two separators, a UNC path among them, as absolute, and a path of one
# separator, \cache or /cache, as relative to the current drive, so not taken.
# None where the folder named is absolute and not on a drive, since a cache
# there is not the default one to take in its place.
function Get-NovaNixCacheFolder {
    $base = [Environment]::GetEnvironmentVariable('XDG_CACHE_HOME')
    if ($base -notmatch '\A([A-Za-z]:[\\/]|[\\/]{2})') {
        $base = [Environment]::GetFolderPath('LocalApplicationData')
    }
    if (Test-DrivePath $base) {
        return [System.IO.Path]::Combine((Get-NormalizedPath $base), $NovaNixCacheName)
    }
}

# The user's home as nova-nix finds it: USERPROFILE as it is set, else the
# default user's profile folder. None where that is not a path on a drive.
function Get-NovaNixHomeFolder {
    $named = [Environment]::GetEnvironmentVariable('USERPROFILE')
    if ($null -eq $named) {
        $named = $NovaNixDefaultHome
    }
    if (Test-DrivePath $named) {
        return Get-NormalizedPath $named
    }
}

# Whether an entry is at a path, a link that leads nowhere included: $true or
# $false, or $null where Windows cannot open the path for any reason but that
# nothing is there, such as a drive with no media or a share it cannot reach.
function Get-EntryPresence([string]$Path) {
    $native = Import-EntryNative
    try {
        return $native::Exists($Path)
    } catch [System.InvalidOperationException] {
        return $null
    }
}

# Whether a path is a link. A path that is not there, or that Windows cannot
# open, is not.
function Test-LinkEntry([string]$Path) {
    $native = Import-EntryNative
    try {
        return $native::Exists($Path) -and
            [bool]((Get-EntryAttribute $Path) -band $FileAttributeReparsePoint)
    } catch [System.InvalidOperationException] {
        return $false
    }
}

# The path a link leads to, in full form: its target, taken from the folder of
# the link when that is relative. $null for a target that is empty, rooted
# without a drive, or has a . or .. component, which Windows resolves before it
# looks at the links between, and for a link or target Windows cannot read or
# form a path from: reading a target reopens the link by its path, and a target
# can name a stream or hold a character a path cannot.
function Get-LinkNextHop([string]$Link) {
    try {
        # The target as the link holds it, with the prefix of an extended-length path taken off.
        $target = [string](@(([System.IO.DirectoryInfo]::new($Link)).Target)[0]) -replace '/', '\' -replace '\A\\(\?\?|\\\?)\\', ''
        if (-not $target -or $target -match '(\A|\\)\.\.?(\\|\z)') {
            return $null
        }
        if ([System.IO.Path]::IsPathRooted($target)) {
            if (Test-DrivePath $target) {
                return Get-NormalizedPath $target
            }
            return $null
        }
        return Get-NormalizedPath ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($Link), $target))
    } catch [System.ComponentModel.Win32Exception], [System.NotSupportedException], [System.ArgumentException], [System.IO.IOException], [System.UnauthorizedAccessException] {
        return $null
    }
}

# Where the chain of links from a path ends: the first entry on it that is not
# a link, which need not exist. $null for a chain of more than
# $NovaNixMaxLinkHops links, for an entry on it that Windows cannot open for any
# reason but that it is not there, and for a link whose next hop is $null.
function Get-LinkChainEnd([string]$Path) {
    $native = Import-EntryNative
    $current = $Path
    for ($hop = 0; $hop -le $NovaNixMaxLinkHops; $hop++) {
        try {
            $isLink = $native::Exists($current) -and
                [bool]((Get-EntryAttribute $current) -band $FileAttributeReparsePoint)
        } catch [System.InvalidOperationException] {
            return $null
        }
        if (-not $isLink) {
            return $current
        }
        $current = Get-LinkNextHop $current
        if (-not $current) {
            return $null
        }
    }
    return $null
}

# Whether a path is inside the store, spelled as nova-nix writes a store path
# in a link: C:\nix\store, a separator and a name. Case is not told apart, as
# Windows does not, and a path with a . or .. component is not inside, since it
# could lead out of it.
function Test-InsideStore([string]$Path) {
    $inside = "$NovaNixStore\"
    return ($Path.Length -gt $inside.Length) -and
        $Path.StartsWith($inside, [System.StringComparison]::OrdinalIgnoreCase) -and
        ($Path -notmatch '(\A|\\)\.\.?(\\|\z)')
}

# Whether a path is a link whose chain of links ends inside the store.
function Test-LinkIntoStore([string]$Path) {
    return (Test-LinkEntry $Path) -and (Test-InsideStore (Get-LinkChainEnd $Path))
}

# Removes each of the links whose chain of links ends inside the store, never
# what one leads to, and says of each of the others that is there that it is
# left. Every chain is read before any link is removed, so that removing one
# does not cut the chain another follows. The lock file nova-nix leaves beside
# a profile goes with its link. Each is removed as the one entry it is, and
# not as a tree: if something else has put a folder with contents in its place
# since it was read, removing it fails and the folder is not touched.
function Remove-LinkIntoStore {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string[]]$Path)

    if (-not $PSCmdlet.ShouldProcess(($Path -join ', '), 'Remove')) {
        return
    }
    $native = Import-EntryNative
    $leading = @($Path | Where-Object { Test-LinkIntoStore $_ })
    foreach ($candidate in $Path) {
        # Left and named unless it is known to be gone.
        if (($leading -notcontains $candidate) -and ($false -ne (Get-EntryPresence $candidate))) {
            Write-Step "Left $candidate in place: it is not a link into $NovaNixStore"
        }
    }
    foreach ($link in $leading) {
        $native::Remove($link)
        Write-Step "Removed $link"
        $lock = "$link.lock"
        if ([System.IO.File]::Exists($lock)) {
            $native::Remove($lock)
            Write-Step "Removed $lock"
        }
    }
}

# Removes a cache, when it is there. One that is a link is removed as the link,
# and what it leads to is left.
function Remove-Cache {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Path)

    if (-not $PSCmdlet.ShouldProcess($Path, 'Remove')) {
        return
    }
    $presence = Get-EntryPresence $Path
    if ($null -eq $presence) {
        Write-Step "Left $Path in place: Windows cannot open it"
    } elseif ($presence) {
        Remove-Tree -Path $Path
        Write-Step "Removed $Path"
    }
}

# Removes a folder once nothing is in it, and says when something is. A link
# in its place is not a folder of nova-nix's, and is not looked at. The folder
# is removed as the one entry it is, which fails on a folder that has gained
# contents since it was read, and takes nothing below it.
function Remove-EmptyDirectory {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Path)

    if (-not $PSCmdlet.ShouldProcess($Path, 'Remove')) {
        return
    }
    $native = Import-EntryNative
    $folder = [System.IO.DirectoryInfo]::new($Path)
    if (-not $folder.Exists -or (Test-Link $folder)) {
        return
    }
    if ([System.IO.Directory]::GetFileSystemEntries($folder.FullName).Count -eq 0) {
        $native::Remove($folder.FullName)
        Write-Step "Removed $Path"
    } else {
        Write-Step "Left $Path in place: it holds more than -RemoveStore removes"
    }
}

# Removes the caches and the profiles nova-nix keeps for this user, once the
# store is gone, and the folders that leaves empty. The links are the default
# profile's, in the home folder and in the state folder, and each link in the
# profiles folder, which is not entered when it is itself a link. Of the folder
# the fetch cache is in, only the cache is removed, unless that folder is a
# link, which goes as the link.
function Uninstall-NovaNixState {
    $fetchFolders = @()
    $cache = Get-NovaNixCacheFolder
    if (-not $cache) {
        Write-Step "Left nova-nix's fetch cache in place: where it keeps it is not a path on a drive"
    } elseif (Test-LinkEntry $cache) {
        Remove-Cache -Path $cache
    } else {
        Remove-Cache -Path ([System.IO.Path]::Combine($cache, $NovaNixFetchesName))
        $fetchFolders = @($cache)
    }
    $cacheFolders = @(Get-NixCacheFolder)
    if ($cacheFolders.Count -eq 0) {
        Write-Step 'Left the downloads nova-nix recorded in place: where it keeps them is not a path on a drive'
    } else {
        Remove-Cache -Path ([System.IO.Path]::Combine($cacheFolders[0], $NovaNixDownloadsName))
    }
    $userHome = Get-NovaNixHomeFolder
    $made = @(Get-NovaNixStateFolder)
    if (-not $userHome -or $made.Count -eq 0) {
        Write-Step "Left nova-nix's profiles in place: where it keeps them is not a path on a drive"
        $made = @()
    } else {
        $state = $made[0]
        $profiles = [System.IO.Path]::Combine($state, $NovaNixProfilesFolder)
        $candidates = @(
            [System.IO.Path]::Combine($userHome, $NovaNixProfileLink),
            [System.IO.Path]::Combine($state, $NovaNixDefaultProfile)
        )
        $folder = [System.IO.DirectoryInfo]::new($profiles)
        if ($folder.Exists -and -not (Test-Link $folder)) {
            $candidates += @([System.IO.Directory]::GetFileSystemEntries($folder.FullName) |
                    Where-Object { Test-LinkEntry $_ })
        }
        Remove-LinkIntoStore -Path $candidates
        $made = @($profiles) + $made
    }
    # Each folder once, without regard to case, and after the folders inside
    # it, which have longer paths.
    foreach ($directory in ($fetchFolders + $cacheFolders + $made | Sort-Object -Unique | Sort-Object -Property Length -Descending)) {
        Remove-EmptyDirectory -Path $directory
    }
}

# ---------------------------------------------------------------------------
# The list of installed apps
# ---------------------------------------------------------------------------
#
# Settings' Installed apps and Control Panel's Programs and Features list a
# program that has a key under Uninstall in the registry, and run the key's
# UninstallString to remove it. An install for one user has its key in the user's
# hive, which a standard user can write, and lists nova-nix for that user alone.
# An install for every user has it in the machine's, which lists it for every
# user and only an administrator can write.
#
# The command runs the uninstaller the install keeps in its own folder: this
# script as it was when it installed, so removing needs no download, and removes
# what that install made, not what a later copy of this script would. Run under
# that name, this script only uninstalls, and the install it removes is the one
# that holds it. For an install for every user, the folder it is in is also what
# tells that it is one.

# Whether a node of a syntax tree is the script block that declares this
# script's own parameters.
function Test-InstallerBlock($Node) {
    if ($Node -isnot [System.Management.Automation.Language.ScriptBlockAst] -or $null -eq $Node.ParamBlock) {
        return $false
    }
    $declared = @($Node.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
    foreach ($name in $NovaNixInstallerParameters) {
        if ($declared -cnotcontains $name) {
            return $false
        }
    }
    return $true
}

# This script's own text, whichever way it was run: from a file, as a script
# block, or through Invoke-Expression, which leaves no file to copy. A
# function's script block keeps the syntax tree it was compiled from, and every
# position in a tree returns the whole text it was parsed from. A wrapper such
# as iex "& { $(irm ...) } -Version 0.10.0.0" parses this script as a block
# inside its own text, which would run the install again; what is kept is the
# text of that block, without its braces, which a script holds the same way.
# None where there is no such block: a host that runs a script one statement at
# a time, such as a prompt reading it from standard input, gives each function
# only its own statement.
function Get-InstallerSource {
    $block = $MyInvocation.MyCommand.ScriptBlock.Ast
    while ($null -ne $block -and -not (Test-InstallerBlock $block)) {
        $block = $block.Parent
    }
    if ($null -eq $block) {
        return $null
    }
    if ($null -eq $block.Parent) {
        return $block.Extent.StartScriptPosition.GetFullScript()
    }
    $braced = $block.Extent.Text
    return $braced.Substring(1, $braced.Length - 2)
}

# The folder this script is in when it is the uninstaller an install keeps
# there, and nothing under any other name or when it is not run from a file.
# The name is what tells that copy from the installer, and the folder it is in
# is the install it removes, wherever LOCALAPPDATA points when it runs.
function Get-UninstallerRoot {
    $path = [string]$MyInvocation.MyCommand.ScriptBlock.File
    if ($path -and [System.IO.Path]::GetFileName($path) -eq $NovaNixUninstallerName) {
        return [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($path))
    }
}

# Windows PowerShell started from PowerShell 7 inherits its module path, and
# then fails to load the PowerShell 7 copies of the modules it needs. What starts
# the uninstaller, Windows or a package manager run from a PowerShell 7 prompt,
# may be such a parent, so Windows PowerShell's own modules come first in the
# path of the uninstaller's process. It changes the environment, so it is for
# the uninstaller, a process of its own, and not for an install run through
# Invoke-Expression in someone's session. It runs before any command that is not
# built in is used, and so uses none itself.
function Initialize-ModulePath {
    if ($PSVersionTable.PSEdition -ne 'Desktop') {
        return
    }
    $own = "$PSHOME\Modules"
    if ($env:PSModulePath) {
        $env:PSModulePath = "$own;$env:PSModulePath"
    } else {
        $env:PSModulePath = $own
    }
}

# Puts the uninstaller in the unpacked install, so the move that puts the
# install in place puts it there too. It has a byte order mark, without which
# Windows PowerShell 5.1 reads a file in the ANSI code page rather than UTF-8.
function Write-Uninstaller([string]$Staged, [string]$Source) {
    $path = Join-Path $Staged $NovaNixUninstallerName
    [System.IO.File]::WriteAllText($path, $Source, [System.Text.UTF8Encoding]::new($true))
}

# The command line Windows runs to remove the install, in the form it reads an
# UninstallString: a quoted program, then its arguments. The program is Windows
# PowerShell, which comes with every Windows, by its full path in the system
# folder so no PATH entry can stand in for it. A default Windows client refuses
# to run any script, so its execution policy is bypassed for this run. The
# quiet form hides the window, for what removes programs with no one at the
# screen.
function Get-UninstallCommand([switch]$Quiet) {
    $shell = Join-Path ([Environment]::SystemDirectory) $NovaNixUninstallShell
    $window = if ($Quiet) { ' -WindowStyle Hidden' } else { '' }
    $uninstaller = Join-Path $NovaNixRoot $NovaNixUninstallerName
    return '"{0}" -NoProfile -ExecutionPolicy Bypass{1} -File "{2}" -Uninstall' -f $shell, $window, $uninstaller
}

# The size of the install in KB, rounded up, as the registry's EstimatedSize
# holds it. It lists with .NET, so a failure is the file system's own exception,
# which the caller catches by type, and not a cmdlet's error record.
function Get-InstallSize {
    [long]$bytes = 0
    $files = [System.IO.DirectoryInfo]::new($NovaNixRoot).EnumerateFiles('*', [System.IO.SearchOption]::AllDirectories)
    foreach ($file in $files) {
        $bytes += $file.Length
    }
    return [int][Math]::Ceiling([double]$bytes / 1KB)
}

# The registry hive that lists the installed apps of a kind of install: the
# user's for an install for one user, and the machine's, in its 64-bit view,
# which a 32-bit process is redirected away from, for one for every user. The
# caller closes it, which does nothing to the user's.
function Open-UninstallHive([switch]$Daemon) {
    if ($Daemon) {
        return Open-MachineHive
    }
    return [Microsoft.Win32.Registry]::CurrentUser
}

# Writes the entry, over the one a previous install wrote. NoModify and NoRepair
# take away the buttons for what this install cannot do. What is written is
# worked out first, so that a failure to work it out leaves nothing half written.
function Register-NovaNix([string]$Release, [switch]$Daemon) {
    $displayName = $NovaNixDisplayName
    if ($Daemon) {
        $displayName = $NovaNixDaemonDisplayName
    }
    $strings = [ordered]@{
        DisplayName = $displayName
        DisplayVersion = $Release
        Publisher = $NovaNixPublisher
        InstallLocation = $NovaNixRoot
        DisplayIcon = (Join-Path $NovaNixRoot 'bin\nova-nix.exe')
        URLInfoAbout = $NovaNixHomepage
        UninstallString = (Get-UninstallCommand)
        QuietUninstallString = (Get-UninstallCommand -Quiet)
    }
    $numbers = [ordered]@{
        EstimatedSize = Get-InstallSize
        NoModify = 1
        NoRepair = 1
    }
    $hive = Open-UninstallHive -Daemon:$Daemon
    try {
        $key = $hive.CreateSubKey($NovaNixUninstallKey)
        try {
            foreach ($name in $strings.Keys) {
                $key.SetValue($name, $strings[$name], [Microsoft.Win32.RegistryValueKind]::String)
            }
            foreach ($name in $numbers.Keys) {
                $key.SetValue($name, $numbers[$name], [Microsoft.Win32.RegistryValueKind]::DWord)
            }
        } finally {
            $key.Close()
        }
    } finally {
        $hive.Close()
    }
    Write-Step 'Added nova-nix to the list of installed apps'
}

# The folder the entry in the list of installed apps names as the install's, and
# nothing where there is no entry. An install for every user is listed in the
# machine's hive.
function Get-RegisteredRoot([switch]$Daemon) {
    $hive = Open-UninstallHive -Daemon:$Daemon
    try {
        $key = $hive.OpenSubKey($NovaNixUninstallKey)
        if ($null -eq $key) {
            return
        }
        try {
            return [string]$key.GetValue('InstallLocation')
        } finally {
            $key.Close()
        }
    } finally {
        $hive.Close()
    }
}

# Removes the entry for the install in $NovaNixRoot, whether or not the folder
# is still there, so one left behind by a folder deleted by hand goes too. An
# entry for an install somewhere else is that install's, and stays.
function Unregister-NovaNix([switch]$Daemon) {
    $location = Get-RegisteredRoot -Daemon:$Daemon
    if ($null -eq $location) {
        return
    }
    if (-not (Test-SameDirectory $location $NovaNixRoot)) {
        Write-Step "Left the entry for the install in '$location' in the list of installed apps"
        return
    }
    $hive = Open-UninstallHive -Daemon:$Daemon
    try {
        $hive.DeleteSubKeyTree($NovaNixUninstallKey)
    } finally {
        $hive.Close()
    }
    Write-Step 'Removed nova-nix from the list of installed apps'
}

# ---------------------------------------------------------------------------
# Install and uninstall
# ---------------------------------------------------------------------------

# Lists the install in the installed apps, whose entry runs the uninstaller the
# install keeps. Where there is no such uninstaller, says how to remove the
# install instead. The install works without its entry, and has changed the Path
# by now, so an entry that cannot be sized or written is a warning and not a
# refusal. Only the file system's and the registry's refusals are caught:
# anything else is a fault in this script, and is reported as one. They arrive
# wrapped in a method invocation error, whose own message names the call and not
# the cause.
function Register-InstalledApp([string]$Release, [bool]$HasUninstaller, [switch]$Daemon) {
    if (-not $HasUninstaller) {
        $removal = if ($Daemon) { '-Daemon -Uninstall' } else { '-Uninstall' }
        Write-Warning "nova-nix is installed without uninstall.ps1 and an entry in the list of installed apps: this host runs a script one statement at a time, so the installer cannot read its own text to keep a copy. To remove nova-nix, run the installer with $removal."
        return
    }
    try {
        Register-NovaNix -Release $Release -Daemon:$Daemon
    } catch [System.UnauthorizedAccessException], [System.Security.SecurityException], [System.IO.IOException] {
        $cause = if ($null -ne $_.Exception.InnerException) { $_.Exception.InnerException } else { $_.Exception }
        Write-Warning "nova-nix is installed, but could not be added to the list of installed apps: $($cause.Message)"
    }
}

# Removes the scratch folder an install unpacked in. Windows can refuse to delete
# a file something still has open. That must neither replace the error that
# stopped the install nor fail an install that finished: what is left holds only
# what the install no longer needs.
function Remove-Scratch {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Scratch)

    if (-not $PSCmdlet.ShouldProcess($Scratch, 'Remove')) {
        return
    }
    if (Test-Path -LiteralPath $Scratch) {
        try {
            Remove-Tree -Path $Scratch
        } catch {
            Write-Warning "could not remove the scratch folder ${Scratch}; it can be deleted by hand: $($_.Exception.Message)"
        }
    }
}

# Gets the release's archive and checksums into the scratch folder, from the
# folder $From names or from the release's page, refuses an archive that does not
# match its checksum, unpacks it and runs its nova-nix to learn its version. The
# unpacked folder is Staged, and Reported what nova-nix says its version is.
function Expand-Release([string]$Scratch, [string]$Version, [string]$From) {
    $zip = Join-Path $Scratch $NovaNixArchive
    $sums = Join-Path $Scratch 'SHA256SUMS'
    if ($From) {
        Copy-Item -LiteralPath (Join-Path $From $NovaNixArchive) -Destination $zip
        Copy-Item -LiteralPath (Join-Path $From 'SHA256SUMS') -Destination $sums
    } else {
        if (-not $Version) {
            $Version = Get-LatestVersion
        }
        $base = "https://github.com/$NovaNixRepository/releases/download/v$Version"
        Save-Download -Url "$base/$NovaNixArchive" -Path $zip
        Save-Download -Url "$base/SHA256SUMS" -Path $sums
    }
    Assert-Checksum -ArchivePath $zip -SumsPath $sums

    $unpack = Join-Path $Scratch 'unpack'
    Expand-Archive -LiteralPath $zip -DestinationPath $unpack
    $staged = Join-Path $unpack $NovaNixStem
    $executable = Join-Path $staged 'bin\nova-nix.exe'
    if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) {
        throw "$NovaNixArchive does not hold $NovaNixStem\bin\nova-nix.exe"
    }
    return [pscustomobject]@{
        Staged = $staged
        Reported = Get-ReportedVersion -Executable $executable -Expected $Version
    }
}

function Install-NovaNix([string]$Version, [string]$From) {
    Assert-InstallRoot 'exists and does not hold a nova-nix install; move it away, then run this again'
    # Before anything is downloaded or unpacked: a store that is refused needs
    # no archive to be refused, and nothing is left to clean up.
    Assert-ExistingStoreOwned
    # The uninstaller is this script's own text, read before anything is
    # downloaded. A host that cannot give it installs without one.
    $uninstaller = Get-InstallerSource
    $programs = Split-Path -Parent $NovaNixRoot
    [void](New-Item -ItemType Directory -Force -Path $programs)
    # Beside the install, so the unpacked archive moves into place by renaming.
    $scratch = Join-Path $programs ('.nova-nix-' + [guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $scratch)
    try {
        $release = Expand-Release -Scratch $scratch -Version $Version -From $From
        $staged = $release.Staged
        $reported = $release.Reported

        if ($null -ne $uninstaller) {
            Write-Uninstaller -Staged $staged -Source $uninstaller
        }
        Install-Store
        Move-Install -Staged $staged
        # The profile's entry is put first after nova-nix's, so it is ahead.
        Add-PathEntry -Scope User -Directory (Join-Path $NovaNixRoot 'bin') -Position First
        Add-PathEntry -Scope User -Directory $NovaNixProfileBin -Position First
    } finally {
        Remove-Scratch $scratch
    }
    Register-InstalledApp -Release $reported.Substring($NovaNixReportPrefix.Length) -HasUninstaller ($null -ne $uninstaller)
    Write-SymlinkWarning
    Write-LongPathWarning
    Write-Step "$reported is installed in $NovaNixRoot."
    Write-Step 'Open a new terminal to use it.'
}

# Removes the store, C:\nix once nothing else is in it, and what nova-nix keeps
# for this user.
function Uninstall-NovaNixStore {
    $native = Import-EntryNative
    if ($native::Exists($NovaNixStore)) {
        Remove-Tree -Path $NovaNixStore
        Write-Step "Removed $NovaNixStore"
    }
    if ($native::Exists($NovaNixStoreRoot)) {
        if ($null -ne $native::MountedVolume($NovaNixStoreRoot)) {
            Write-Step "Left $NovaNixStoreRoot in place: a volume is mounted there, which stays mounted"
        } elseif ([System.IO.Directory]::GetFileSystemEntries($NovaNixStoreRoot).Count -eq 0) {
            Remove-Tree -Path $NovaNixStoreRoot
            Write-Step "Removed $NovaNixStoreRoot"
        } else {
            Write-Step "Left $NovaNixStoreRoot in place: it holds more than the store"
        }
    }
    Uninstall-NovaNixState
}

# Everything that can refuse runs before anything is removed, so a refusal
# leaves the install as it was.
function Uninstall-NovaNix([switch]$RemoveStore, [switch]$Kept) {
    Assert-InstallRoot 'does not hold a nova-nix install; leaving it in place' -Kept:$Kept
    if ($RemoveStore) {
        Assert-ExistingStoreOwned
    }
    Move-OutOfInstall
    Remove-PathEntry -Scope User -Directories @((Join-Path $NovaNixRoot 'bin'), $NovaNixProfileBin)

    if (Test-Path -LiteralPath $NovaNixRoot) {
        Remove-Install
        Write-Step "Removed $NovaNixRoot"
    } else {
        Write-Step "nova-nix is not installed in $NovaNixRoot"
    }
    Unregister-NovaNix

    if (-not $RemoveStore) {
        if (Test-Path -LiteralPath $NovaNixStore) {
            $removal = if (Test-DaemonInstall) { '-Daemon -Uninstall -RemoveStore' } else { '-Uninstall -RemoveStore' }
            Write-Step "The store in $NovaNixStore is kept; $removal removes it"
        }
        return
    }
    Uninstall-NovaNixStore
}

# ---------------------------------------------------------------------------
# The install for every user
# ---------------------------------------------------------------------------
#
# The service nova-nix daemon install registers runs the nova-nix it was
# installed from, and refuses to start it from a folder that an account other
# than SYSTEM, Administrators and TrustedInstaller owns or can change, or from
# below one. So the program goes into Program Files, owned by Administrators,
# before nova-nix sets the service up. From then on the store in C:\nix is the
# service's, and this script changes nothing in it.

# Whether this process runs as SYSTEM, which nova-nix refuses as the account it
# hands the store to the service from.
function Test-SystemAccount {
    return [System.Security.Principal.WindowsIdentity]::GetCurrent().IsSystem
}

# Refuses a process that cannot set the service up or take it down. A 32-bit
# process is shown another registry and another system folder than the service
# and Windows use. The build of Windows matters to an install alone, since the
# service that an older one cannot run has nothing to remove there.
function Assert-DaemonHost([switch]$Removal) {
    if (-not [Environment]::Is64BitProcess) {
        throw '-Daemon needs 64-bit PowerShell: this process is 32-bit, which Windows shows another registry and system folder than the service uses'
    }
    if (-not (Test-Elevated)) {
        throw '-Daemon needs an elevated PowerShell: start it with Run as administrator, then run this again'
    }
    if (Test-SystemAccount) {
        throw '-Daemon cannot run as SYSTEM, which nova-nix refuses as the account that hands the store to its service: run it as an administrator'
    }
    $build = Get-WindowsBuild
    if (-not $Removal -and $build -lt $NovaNixDaemonMinBuild) {
        throw "-Daemon needs Windows 10 version 1809 (build $NovaNixDaemonMinBuild) or later, or Windows Server 2019 or later; this is build $build"
    }
}

# Whether the folder is the one an install for every user is in, without regard
# to case, as Windows does not.
function Test-DaemonRoot([string]$Folder) {
    return ($null -ne $NovaNixDaemonRoot) -and $Folder.Equals($NovaNixDaemonRoot, [System.StringComparison]::OrdinalIgnoreCase)
}

# Whether a release is the minimum or newer. The parts are compared as numbers
# of any length, a missing part reading as 0, so that no release is too large to
# compare.
function Test-ReleaseAtLeast([string]$Release, [string]$Minimum) {
    $have = @(($Release -replace '\Av', '') -split '\.')
    $need = @($Minimum -split '\.')
    $count = [Math]::Max($have.Count, $need.Count)
    for ($index = 0; $index -lt $count; $index++) {
        $left = if ($index -lt $have.Count) { $have[$index].TrimStart('0') } else { '' }
        $right = if ($index -lt $need.Count) { $need[$index].TrimStart('0') } else { '' }
        if ($left.Length -ne $right.Length) {
            return $left.Length -gt $right.Length
        }
        $order = [string]::CompareOrdinal($left, $right)
        if ($order -ne 0) {
            return $order -gt 0
        }
    }
    return $true
}

# Refuses a release that does not serve a store to every user.
function Assert-DaemonRelease([string]$Release) {
    if (-not (Test-Release $Release)) {
        throw "nova-nix reports its version as '$Release', which cannot be compared with the $NovaNixDaemonMinVersion that -Daemon needs"
    }
    if (-not (Test-ReleaseAtLeast -Release $Release -Minimum $NovaNixDaemonMinVersion)) {
        throw "nova-nix $Release does not serve a store to every user; -Daemon needs $NovaNixDaemonMinVersion or newer"
    }
}

# The SID Windows gives a service from its name: S-1-5-80 and the five 32-bit
# numbers, in little-endian order, that make up the SHA-1 of the name in upper
# case, in UTF-16. It is worked out and not looked up, since the SID of a service
# that is not registered, as after an install that stopped part way, is still the
# one a store was handed to.
function Get-ServiceSid([string]$Name) {
    $algorithm = [System.Security.Cryptography.SHA1]::Create()
    try {
        $hash = $algorithm.ComputeHash([System.Text.Encoding]::Unicode.GetBytes($Name.ToUpperInvariant()))
    } finally {
        $algorithm.Dispose()
    }
    $parts = for ($index = 0; $index -lt 5; $index++) {
        [BitConverter]::ToUInt32($hash, 4 * $index)
    }
    return [System.Security.Principal.SecurityIdentifier]::new("S-1-5-80-$($parts -join '-')")
}

# The command line the service is registered with, as the registry holds it with
# no variable expanded, or $null where no such service is registered.
function Get-ServiceCommand {
    $machine = Open-MachineHive
    try {
        $key = $machine.OpenSubKey($NovaNixServiceKey)
        if ($null -eq $key) {
            return $null
        }
        try {
            return $key.GetValue('ImagePath', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        } finally {
            $key.Close()
        }
    } finally {
        $machine.Close()
    }
}

# The command line nova-nix registers the service with: its program, always
# quoted, then daemon and the store, quoted where it holds a space.
$NovaNixServiceCommandPattern = '\A"(?<program>[^"]+)" daemon --store (?:"(?<store>[^"]+)"|(?<store>\S+))\z'

# Whether a program the service is registered with is this install's: nova-nix
# registers the path it found with every link followed, so a Program Files that
# is reached through a junction is told by the file the two paths lead to.
function Test-ServiceProgram([string]$Registered) {
    $ours = Join-Path $NovaNixRoot 'bin\nova-nix.exe'
    if ($Registered.Equals($ours, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $true
    }
    $native = Import-ProgramNative
    return $native::SameFile($Registered, $ours)
}

# Refuses a service of the name that is not this install's, which another
# nova-nix set up for another program or store, and is not this script's to
# change.
function Assert-ServiceRegistration {
    $command = Get-ServiceCommand
    if ($null -eq $command) {
        return
    }
    $parsed = [regex]::Match($command, $NovaNixServiceCommandPattern)
    if ($parsed.Success -and
        (Test-SameDirectory $parsed.Groups['store'].Value $NovaNixStore) -and
        (Test-ServiceProgram $parsed.Groups['program'].Value)) {
        return
    }
    throw "the $NovaNixServiceName service is registered as '$command', which does not run $(Join-Path $NovaNixRoot 'bin\nova-nix.exe') for the store $NovaNixStore; remove that service with its own nova-nix daemon uninstall, then run this again"
}

# Whether the store has been handed to the service, which shows in the access
# list of C:\nix naming it.
function Test-StoreHandedOver {
    $native = Import-EntryNative
    if (-not $native::Exists($NovaNixStoreRoot)) {
        return $false
    }
    $service = (Get-ServiceSid $NovaNixServiceName).Value
    $dacl = (Read-EntrySecurity $NovaNixStoreRoot).Descriptor.DiscretionaryAcl
    if ($null -eq $dacl) {
        return $false
    }
    foreach ($ace in $dacl) {
        if ($ace -is [System.Security.AccessControl.KnownAce] -and $ace.SecurityIdentifier.Value -eq $service) {
            return $true
        }
    }
    return $false
}

# Establishes, changing nothing, that a store in C:\nix is one nova-nix may hand
# to the service: everything in it is owned by this account, SYSTEM,
# Administrators or the service, and no other account may change any of it but
# the build accounts' groups and their builds' containers, which may create
# entries in the store's directory; and the root holds that directory alone,
# which nova-nix refuses to hand over otherwise. A store handed over already is
# shown by its two directories, since only the service, SYSTEM and
# Administrators can have changed anything below them since; walking what the
# service has been building in would find nodes of its build accounts. A volume
# mounted at C:\nix holds Windows' own System Volume Information at its root,
# which is passed over here as the walk passes over it; whether the service
# takes a store on a mounted volume is nova-nix's own check, which its dry run
# makes before anything changes.
function Assert-DaemonStore {
    $native = Import-EntryNative
    if (-not $native::Exists($NovaNixStoreRoot)) {
        return
    }
    Assert-StoreOwned -Service -Shallow:(Test-StoreHandedOver)
    $mounted = $null -ne $native::MountedVolume($NovaNixStoreRoot)
    foreach ($path in [System.IO.Directory]::GetFileSystemEntries($NovaNixStoreRoot)) {
        if ($mounted -and (Test-VolumeSystemEntry $path)) {
            continue
        }
        if (-not $path.Equals($NovaNixStore, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "$NovaNixStoreRoot holds $path besides the store, and nova-nix hands over a root that holds the store alone; move it away, then run this again"
        }
    }
}

# Refuses a user who has nova-nix installed for themselves, whose install
# -Daemon replaces and whose store it takes over: it is removed first, which
# keeps the store, so that nothing is taken over by surprise.
function Assert-NoUserInstall {
    $folder = ($null -ne $NovaNixUserRoot) -and (Test-Path -LiteralPath $NovaNixUserRoot)
    $entry = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($NovaNixUninstallKey)
    $listed = $null -ne $entry
    if ($listed) {
        $entry.Close()
    }
    if ($folder -or $listed) {
        throw 'nova-nix is installed for this user alone: remove that install with -Uninstall, which keeps the store, then run this again, and -Daemon takes the store over'
    }
}

# Whether the machine has an install for every user, one that stopped partway
# included: its service, its folder, its entry in the list of installed apps, or
# a store handed to the service. The store is looked at last, since C:\nix may
# be unreadable to an account that is no administrator where the others show
# the install.
function Test-DaemonInstall {
    if ($null -ne (Get-ServiceCommand)) {
        return $true
    }
    if (($null -ne $NovaNixDaemonRoot) -and (Test-Path -LiteralPath $NovaNixDaemonRoot)) {
        return $true
    }
    $hive = Open-UninstallHive -Daemon
    try {
        $entry = $hive.OpenSubKey($NovaNixUninstallKey)
        if ($null -ne $entry) {
            $entry.Close()
            return $true
        }
    } finally {
        $hive.Close()
    }
    return Test-StoreHandedOver
}

# Refuses what would make or remove a store for one user while an install for
# every user holds C:\nix, whose store is the service's.
function Assert-NoDaemonInstall {
    if (Test-DaemonInstall) {
        throw 'nova-nix is installed for every user of this machine, and its store belongs to its service: remove that install with -Daemon -Uninstall, from an elevated PowerShell, before installing for one user, setting up a store here or removing it'
    }
}

# ---------------------------------------------------------------------------
# The program of an install for every user
# ---------------------------------------------------------------------------
#
# Every node of the unpacked archive is made Administrators' before it is moved
# into place. A folder an elevated administrator makes, and what is unpacked
# into it, can be owned by that administrator's own account, which nova-nix
# refuses as an owner of the program, and which could change the list of what it
# owns. The owner is written through a handle that does not follow a link, so
# one in the tree is changed itself. It is a type of its own, so that only a run
# for an install for every user compiles it.

$NovaNixProgramSource = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace NovaNix
{
    public static class ProgramTree
    {
        private const uint ReadAttributes = 0x00000080;
        private const uint WriteOwner = 0x00080000;
        private const uint ShareAll = 0x00000007;
        private const uint OpenExisting = 3;
        private const uint OpenReparsePoint = 0x00200000;
        private const uint BackupSemantics = 0x02000000;
        private const int FileObject = 1;
        private const uint OwnerInformation = 0x00000001;
        private const uint DirectoryAttribute = 0x00000010;
        private const uint ReparsePointAttribute = 0x00000400;
        private const string LongPathPrefix = @"\\?\";

        [StructLayout(LayoutKind.Sequential)]
        private struct FileTime
        {
            public uint Low;
            public uint High;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct FileInformation
        {
            public uint Attributes;
            public FileTime Created;
            public FileTime Accessed;
            public FileTime Written;
            public uint VolumeSerialNumber;
            public uint SizeHigh;
            public uint SizeLow;
            public uint Links;
            public uint IndexHigh;
            public uint IndexLow;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetFileInformationByHandle(SafeFileHandle handle, out FileInformation information);

        [DllImport("advapi32.dll")]
        private static extern uint SetSecurityInfo(SafeFileHandle handle, int type, uint information, byte[] owner, IntPtr group, IntPtr dacl, IntPtr sacl);

        // Makes the SID, in binary form, the owner of the entry at root and of
        // every entry below it. A link is changed itself and not followed, and
        // a directory is listed only where the handle that changed it shows it
        // to be a directory and not a link.
        public static void SetOwner(string root, byte[] owner)
        {
            Stack<string> pending = new Stack<string>();
            pending.Push(root);
            while (pending.Count > 0)
            {
                string path = pending.Pop();
                uint attributes = SetOwnerOf(path, owner);
                if ((attributes & DirectoryAttribute) != 0 && (attributes & ReparsePointAttribute) == 0)
                {
                    foreach (string child in Directory.GetFileSystemEntries(path))
                    {
                        pending.Push(child);
                    }
                }
            }
        }

        // Whether two paths lead to one file, as Windows identifies it: on the
        // same volume with the same index, whatever links or spellings the
        // paths go through. False where either cannot be opened.
        public static bool SameFile(string first, string second)
        {
            FileInformation one;
            FileInformation other;
            return Identify(first, out one) && Identify(second, out other)
                && one.VolumeSerialNumber == other.VolumeSerialNumber
                && one.IndexHigh == other.IndexHigh
                && one.IndexLow == other.IndexLow;
        }

        private static bool Identify(string path, out FileInformation information)
        {
            information = new FileInformation();
            string name = path.StartsWith(LongPathPrefix, StringComparison.Ordinal) ? path : LongPathPrefix + path;
            using (SafeFileHandle handle = CreateFileW(name, ReadAttributes, ShareAll, IntPtr.Zero, OpenExisting, BackupSemantics, IntPtr.Zero))
            {
                return !handle.IsInvalid && GetFileInformationByHandle(handle, out information);
            }
        }

        private static uint SetOwnerOf(string path, byte[] owner)
        {
            string name = path.StartsWith(LongPathPrefix, StringComparison.Ordinal) ? path : LongPathPrefix + path;
            using (SafeFileHandle handle = CreateFileW(name, ReadAttributes | WriteOwner, ShareAll, IntPtr.Zero, OpenExisting, OpenReparsePoint | BackupSemantics, IntPtr.Zero))
            {
                if (handle.IsInvalid)
                {
                    throw new InvalidOperationException(path + " cannot be opened to make Administrators its owner (Windows error " + Marshal.GetLastWin32Error() + ")");
                }
                FileInformation information;
                if (!GetFileInformationByHandle(handle, out information))
                {
                    throw new InvalidOperationException("the attributes of " + path + " cannot be read (Windows error " + Marshal.GetLastWin32Error() + ")");
                }
                uint error = SetSecurityInfo(handle, FileObject, OwnerInformation, owner, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
                if (error != 0)
                {
                    throw new InvalidOperationException("Administrators could not be made the owner of " + path + " (Windows error " + error + ")");
                }
                return information.Attributes;
            }
        }
    }
}
'@

function Import-ProgramNative {
    return Import-NativeType -Name ProgramTree -Source $NovaNixProgramSource
}

# The owner and protected list a folder of the program is made with: the
# descriptor $NovaNixProgramSddl spells out.
function Get-ProgramSecurity {
    $security = [System.Security.AccessControl.DirectorySecurity]::new()
    $security.SetSecurityDescriptorSddlForm($NovaNixProgramSddl)
    return $security
}

# Makes Administrators the owner of the unpacked program, every node of it.
function Protect-ProgramTree([string]$Path) {
    $native = Import-ProgramNative
    $administrators = (Get-StoreIdentity).Administrators
    $sid = [byte[]]::new($administrators.BinaryLength)
    $administrators.GetBinaryForm($sid, 0)
    $native::SetOwner($Path, $sid)
}

# Writes the program's list, protected, to its folder once it is in place. The
# nodes below carry what they inherited from the scratch folder it was unpacked
# in, which is this list, and the folder takes nothing from Program Files.
function Protect-ProgramRoot {
    Protect-Directory -Path $NovaNixRoot -Descriptor ([System.Security.AccessControl.RawSecurityDescriptor]::new($NovaNixProgramSddl))
}

# ---------------------------------------------------------------------------
# The service
# ---------------------------------------------------------------------------

# Waits until a service is in one of the states given, and answers the state it
# is in then: another one when the time ran out.
function Wait-ServiceState($Service, [string[]]$Until, [int]$Seconds) {
    $deadline = [DateTime]::UtcNow.AddSeconds($Seconds)
    $Service.Refresh()
    while ($Until -notcontains $Service.Status.ToString() -and [DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds $NovaNixServicePollMilliseconds
        $Service.Refresh()
    }
    return $Service.Status.ToString()
}

# How the service starts, in sc.exe's words, or nothing where there is no
# service.
function Get-ServiceStart {
    $machine = Open-MachineHive
    try {
        $key = $machine.OpenSubKey($NovaNixServiceKey)
        if ($null -eq $key) {
            return $null
        }
        try {
            $start = @{ 2 = 'auto'; 3 = 'demand'; 4 = 'disabled' }[$key.GetValue('Start')]
            if ($start -eq 'auto' -and $key.GetValue('DelayedAutostart') -eq 1) {
                return 'delayed-auto'
            }
            return $start
        } finally {
            $key.Close()
        }
    } finally {
        $machine.Close()
    }
}

# Sets how the service starts. Windows PowerShell's Set-Service has no delayed
# start.
function Set-ServiceStart {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Start)

    if (-not $PSCmdlet.ShouldProcess($NovaNixServiceName, "Set the start to $Start")) {
        return
    }
    $said = & (Join-Path ([Environment]::SystemDirectory) 'sc.exe') config $NovaNixServiceName start= $Start
    if ($LASTEXITCODE -ne 0) {
        throw "how the $NovaNixServiceName service starts could not be set to ${Start}: $($said -join ' ')"
    }
}

# Stops the service, which waits for the builds it is running to end first, and
# answers whether it was running. A service that has not stopped in time is
# refused before anything of the install has changed; it was asked to stop, so
# it may still stop once its builds end.
function Stop-DaemonService {
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([bool])]
    param()

    $service = Get-Service -Name $NovaNixServiceName -ErrorAction SilentlyContinue
    if ($null -eq $service -or $service.Status -eq 'Stopped') {
        return $false
    }
    if (-not $PSCmdlet.ShouldProcess($NovaNixServiceName, 'Stop')) {
        return $false
    }
    Write-Step "Stopping the $NovaNixServiceName service, which lets the builds it is running end first"
    $settled = Wait-ServiceState -Service $service -Until @('Running', 'Stopped', 'StopPending') -Seconds $NovaNixServiceStartSeconds
    if ($settled -eq 'Running') {
        $service.Stop()
    }
    $status = Wait-ServiceState -Service $service -Until @('Stopped') -Seconds $NovaNixServiceStopSeconds
    if ($status -ne 'Stopped') {
        throw "the $NovaNixServiceName service is still $status $NovaNixServiceStopSeconds seconds after it was asked to stop, which builds it is running may be keeping it from; nothing of the install has changed, but the service may stop once they end: run this again then, or start it with Start-Service $NovaNixServiceName"
    }
    return $true
}

# Starts the service and waits for it to run. Its own account is checked by
# nova-nix's checks at every start, and the event log says which fails.
function Start-DaemonService {
    [CmdletBinding(SupportsShouldProcess)]
    param()

    if (-not $PSCmdlet.ShouldProcess($NovaNixServiceName, 'Start')) {
        return
    }
    $service = Get-Service -Name $NovaNixServiceName
    $events = "its messages are in the Application event log, under the source $NovaNixServiceName"
    try {
        if ($service.Status -eq 'Stopped') {
            $service.Start()
        }
    } catch [System.InvalidOperationException] {
        $cause = if ($null -ne $_.Exception.InnerException) { $_.Exception.InnerException } else { $_.Exception }
        # Windows may have started it since, for a client of its pipe.
        $started = $cause -is [System.ComponentModel.Win32Exception] -and $cause.NativeErrorCode -eq $ServiceAlreadyRunning
        if (-not $started) {
            throw "the $NovaNixServiceName service did not start: $($cause.Message); $events"
        }
    }
    $status = Wait-ServiceState -Service $service -Until @('Running', 'Stopped') -Seconds $NovaNixServiceStartSeconds
    if ($status -ne 'Running') {
        throw "the $NovaNixServiceName service is $status $NovaNixServiceStartSeconds seconds after it was started; $events"
    }
    Write-Step "The $NovaNixServiceName service is running"
}

# Runs nova-nix, showing what it prints as it prints it, and throws what it
# wrote to its error stream where it fails. Windows PowerShell 5.1 turns a native
# command's output on the error stream into a terminating error while the error
# preference is Stop, which would end the command's output at its first line.
function Invoke-NovaNixCommand([string]$Executable, [string[]]$Arguments) {
    $ErrorActionPreference = 'Continue'
    $errors = [System.Collections.Generic.List[string]]::new()
    & $Executable @Arguments 2>&1 | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) {
            $errors.Add($_.ToString())
        }
        Write-Step $_.ToString()
    }
    if ($LASTEXITCODE -ne 0) {
        $detail = if ($errors.Count -gt 0) { ": $($errors -join ' ')" } else { '' }
        throw "nova-nix $($Arguments -join ' ') ended with exit code $LASTEXITCODE$detail"
    }
}

# Warns when Developer Mode is off: the accounts the service builds as need it
# to make symbolic links, which the service itself makes without it.
function Write-DaemonSymlinkWarning {
    if (-not (Test-DeveloperMode)) {
        Write-Warning 'The accounts nova-nix builds as may make symbolic links only in Developer Mode. Turn on Developer Mode in Settings, under For developers, or a build whose own tool makes a symbolic link fails.'
    }
}

# Turns Windows' long path setting on, for the programs the service's builds
# run. An install works without it, so a machine that does not let it be set
# gets a warning.
function Enable-LongPath {
    if (Test-LongPathEnabled) {
        return
    }
    try {
        [void](New-ItemProperty -LiteralPath $LongPathKey -Name $LongPathName -Value 1 -PropertyType DWord -Force)
        Write-Step "Turned on Windows' long path setting ($LongPathName), so a build's files can have paths of 260 characters or more. It stays on when nova-nix is removed."
    } catch {
        Write-Warning "Windows' long path setting could not be turned on: $($_.Exception.Message)"
        Write-LongPathWarning
    }
}

# ---------------------------------------------------------------------------
# Install and uninstall for every user
# ---------------------------------------------------------------------------

# Puts the unpacked program in place of the install, with the service stopped
# for it, since a folder cannot be replaced while a program runs from it. An
# install that cannot be replaced stays as it was, and the service, which
# started as Start says before it was disabled, is started again.
function Install-DaemonProgram([string]$Staged, [string]$Start) {
    $wasRunning = Stop-DaemonService
    try {
        Move-Install -Staged $Staged
    } catch {
        $reason = $_.Exception.Message
        if ($wasRunning) {
            try {
                Set-ServiceStart -Start $Start
                Start-DaemonService
            } catch {
                Write-Warning "the $NovaNixServiceName service could not be started again: $($_.Exception.Message)"
            }
        }
        throw "the install in $NovaNixRoot could not be replaced: $reason; if a program is running from that folder, or a terminal is in it, close it, then run this again"
    }
}

# What an error says of the service where it is registered and not running, as
# an install that stopped after its program was replaced leaves it: the way to
# start it. Nothing where it runs or is not registered.
function Get-StoppedServiceNote {
    $service = Get-Service -Name $NovaNixServiceName -ErrorAction SilentlyContinue
    if ($null -eq $service -or $service.Status -eq 'Running') {
        return ''
    }
    return "; the $NovaNixServiceName service is $($service.Status), and Start-Service $NovaNixServiceName starts it"
}

# Protects the program's folder, puts it in the machine Path, with the profile's
# bin directory ahead of it, and has nova-nix register its service and hand the
# store over.
function Install-DaemonService {
    Protect-ProgramRoot
    Add-PathEntry -Scope Machine -Directory $NovaNixProfileBin -Position Last
    Add-PathEntry -Scope Machine -Directory (Join-Path $NovaNixRoot 'bin') -Position Last
    Invoke-NovaNixCommand -Executable (Join-Path $NovaNixRoot 'bin\nova-nix.exe') -Arguments @('daemon', 'install', '--store', $NovaNixStore)
}

# Everything that can refuse runs before anything outside the scratch folder
# changes: this script's checks first, then nova-nix's own, which it makes of
# the unpacked program without changing anything. What changes after that is
# not rolled back: where it stops, the message says how to finish it or to
# remove it.
function Install-NovaNixDaemon([string]$Version, [string]$From) {
    Assert-DaemonHost
    Assert-InstallRoot 'exists and does not hold a nova-nix install; move it away, then run this again'
    Assert-NoUserInstall
    Assert-ServiceRegistration
    Assert-DaemonStore
    $uninstaller = Get-InstallerSource
    if (-not $From) {
        if (-not $Version) {
            $Version = Get-LatestVersion
        }
        Assert-DaemonRelease $Version
    }
    # Beside the install, so the unpacked archive moves into place by renaming,
    # and made with its owner and list in one call, so that it never exists with
    # what Program Files would give it.
    $scratch = Join-Path (Split-Path -Parent $NovaNixRoot) ('.nova-nix-' + [guid]::NewGuid().ToString('N'))
    Initialize-ProtectedDirectory -Path $scratch -Security (Get-ProgramSecurity)
    try {
        $release = Expand-Release -Scratch $scratch -Version $Version -From $From
        $reported = $release.Reported
        Assert-DaemonRelease $reported.Substring($NovaNixReportPrefix.Length)
        if ($null -ne $uninstaller) {
            Write-Uninstaller -Staged $release.Staged -Source $uninstaller
        }
        Protect-ProgramTree -Path $release.Staged
        Write-Step 'Checking what the service needs of this machine'
        Invoke-NovaNixCommand -Executable (Join-Path $release.Staged 'bin\nova-nix.exe') -Arguments @('daemon', 'install', '--store', $NovaNixStore, '--dry-run')
        # Windows starts a stopped service again for a client of its pipe, and one
        # that failed a moment before, but not a disabled one. nova-nix has it
        # start automatically when it registers it.
        $start = Get-ServiceStart
        $registered = $false
        try {
            if ($null -ne $start) {
                Set-ServiceStart -Start 'disabled'
            }
            Install-DaemonProgram -Staged $release.Staged -Start $start
            try {
                Install-DaemonService
            } catch {
                throw "$($_.Exception.Message); the install in $NovaNixRoot is not set up: run this again to finish it, or with -Daemon -Uninstall to remove it$(Get-StoppedServiceNote)"
            }
            $registered = $true
        } finally {
            # An interrupt runs this too, and no catch.
            if (-not $registered -and $null -ne $start) {
                try {
                    Set-ServiceStart -Start $start
                } catch {
                    Write-Warning $_.Exception.Message
                }
            }
        }
    } finally {
        Remove-Scratch $scratch
    }
    Register-InstalledApp -Release $reported.Substring($NovaNixReportPrefix.Length) -HasUninstaller ($null -ne $uninstaller) -Daemon
    # Before the service starts, whose builds then find it on.
    Enable-LongPath
    Start-DaemonService
    Write-DaemonSymlinkWarning
    Write-Step "$reported is installed in $NovaNixRoot, for every user."
    Write-Step 'Open a new terminal to use it.'
}

# Shows the store to be this user's after nova-nix has handed it back, which is
# when its nodes stop being the service's and so can be told from another
# account's, and before anything of it is removed. A refusal says what is gone,
# since nova-nix has taken the service down by then.
function Assert-HandedBackStoreOwned {
    try {
        Assert-ExistingStoreOwned
    } catch {
        throw "$($_.Exception.Message); the service and the build accounts are removed, and the program and the store are left"
    }
}

# Everything that can refuse runs before anything is removed, so a refusal
# leaves the install as it was, the service running: this script's checks, then
# nova-nix's own, which it makes without changing anything. The store is
# checked once nova-nix has handed it back, and before it is removed.
function Uninstall-NovaNixDaemon([switch]$RemoveStore, [switch]$Kept) {
    Assert-DaemonHost -Removal
    Assert-InstallRoot 'does not hold a nova-nix install; leaving it in place' -Kept:$Kept -Daemon
    Assert-ServiceRegistration
    $executable = Join-Path $NovaNixRoot 'bin\nova-nix.exe'
    $installed = Test-Path -LiteralPath $executable -PathType Leaf
    if (-not $installed -and ($null -ne (Get-ServiceCommand) -or (Test-StoreHandedOver))) {
        throw "the $NovaNixServiceName service or its store is set up, and only the nova-nix that set them up can take them down, which is not in $NovaNixRoot; run this with -Daemon to put it back, then with -Daemon -Uninstall"
    }
    if ($installed) {
        Write-Step 'Checking what removing the service needs of this machine'
        Invoke-NovaNixCommand -Executable $executable -Arguments @('daemon', 'uninstall', '--store', $NovaNixStore, '--dry-run')
        Invoke-NovaNixCommand -Executable $executable -Arguments @('daemon', 'uninstall', '--store', $NovaNixStore)
    }
    if ($RemoveStore) {
        Assert-HandedBackStoreOwned
    }
    try {
        Uninstall-DaemonProgram -RemoveStore:$RemoveStore
    } catch {
        throw "$($_.Exception.Message); run this again to finish removing nova-nix"
    }
}

# Removes what the install put outside the service: the program, its Path
# entries and its entry in the installed apps, and with -RemoveStore the store,
# which nova-nix has handed back to the account that runs this.
function Uninstall-DaemonProgram([switch]$RemoveStore) {
    Move-OutOfInstall
    Remove-PathEntry -Scope Machine -Directories @((Join-Path $NovaNixRoot 'bin'), $NovaNixProfileBin)
    if (Test-Path -LiteralPath $NovaNixRoot) {
        Remove-Install -Daemon
        Write-Step "Removed $NovaNixRoot"
    } else {
        Write-Step "nova-nix is not installed in $NovaNixRoot"
    }
    Unregister-NovaNix -Daemon
    if (-not $RemoveStore) {
        if (Test-Path -LiteralPath $NovaNixStore) {
            Write-Step "The store in $NovaNixStore is kept; -Daemon -Uninstall -RemoveStore removes it"
        }
        return
    }
    Uninstall-NovaNixStore
}

# Runs the uninstaller an install for every user keeps again with an elevated
# token, which Windows asks the user to allow, and waits for it. It is what
# Settings' Uninstall does when it starts the uninstaller without one: removing
# the service takes an administrator.
function Invoke-ElevatedUninstall([string]$Uninstaller, [switch]$RemoveStore) {
    $shell = Join-Path ([Environment]::SystemDirectory) $NovaNixUninstallShell
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$Uninstaller`"", '-Uninstall')
    if ($RemoveStore) {
        $arguments += '-RemoveStore'
    }
    $process = Start-Process -FilePath $shell -ArgumentList $arguments -Verb RunAs -Wait -PassThru
    if ($process.ExitCode -ne 0) {
        throw "the uninstall ended with exit code $($process.ExitCode); run the installer with -Daemon -Uninstall from an elevated PowerShell to see why"
    }
}

# ---------------------------------------------------------------------------
# Running the installer
# ---------------------------------------------------------------------------

function Invoke-NovaNixInstaller([string]$Version, [string]$From, [switch]$StoreOnly, [switch]$Uninstall, [switch]$RemoveStore, [switch]$Daemon) {
    $ErrorActionPreference = 'Stop'
    # Windows PowerShell redraws its progress bar for every chunk a download
    # writes, which slows the download many times over.
    $ProgressPreference = 'SilentlyContinue'
    Set-StrictMode -Version Latest
    # GitHub accepts TLS 1.2 or newer, which Windows PowerShell does not
    # always offer by default. The setting is the session's, so it is put
    # back on the way out.
    $sessionProtocols = [System.Net.ServicePointManager]::SecurityProtocol
    [System.Net.ServicePointManager]::SecurityProtocol = $sessionProtocols -bor [System.Net.SecurityProtocolType]::Tls12
    try {
        Invoke-InstallerAction -Version $Version -From $From -StoreOnly:$StoreOnly -Uninstall:$Uninstall -RemoveStore:$RemoveStore -Daemon:$Daemon
    } finally {
        [System.Net.ServicePointManager]::SecurityProtocol = $sessionProtocols
    }
}

# Checks the arguments and runs the install, the store setup or the
# uninstall they ask for.
function Invoke-InstallerAction([string]$Version, [string]$From, [switch]$StoreOnly, [switch]$Uninstall, [switch]$RemoveStore, [switch]$Daemon) {
    # The uninstaller an install keeps only uninstalls, and the install it
    # removes is the one that holds it: the folder it is in replaces the one
    # found from LOCALAPPDATA for every function this one calls, and says
    # whether that is an install for every user, which it removes as such.
    $kept = Get-UninstallerRoot
    if ($null -ne $kept) {
        Initialize-ModulePath
        if ($Version -or $From -or $StoreOnly -or $Daemon) {
            throw "$NovaNixUninstallerName only uninstalls: it takes -RemoveStore, and no -Version, -From, -StoreOnly or -Daemon"
        }
        $NovaNixRoot = $kept
        $Uninstall = $true
        $Daemon = Test-DaemonRoot $kept
    }
    if ($Version -eq 'latest') {
        $Version = ''
    }
    if ($Version) {
        if (-not (Test-Release $Version)) {
            throw '-Version must name a release, such as 0.10.0.0, or be latest'
        }
        $Version = $Version -replace '\Av', ''
    }
    if ($From -and $Version) {
        throw '-From and -Version cannot be used together'
    }
    if ($Uninstall -and ($From -or $Version)) {
        throw '-Uninstall takes no -Version or -From'
    }
    if ($StoreOnly -and $Uninstall) {
        throw '-StoreOnly and -Uninstall cannot be used together'
    }
    if ($StoreOnly -and ($From -or $Version)) {
        throw '-StoreOnly takes no -Version or -From'
    }
    if ($StoreOnly -and $Daemon) {
        throw '-StoreOnly and -Daemon cannot be used together'
    }
    if ($RemoveStore -and -not $Uninstall) {
        throw '-RemoveStore goes with -Uninstall'
    }
    if (-not [Environment]::Is64BitOperatingSystem) {
        throw 'nova-nix publishes no archive for 32-bit Windows'
    }
    # An uninstall runs nothing of the release's.
    if (-not $Uninstall) {
        Assert-ReleaseRunnable
    }
    # What makes or removes a store for one user is not let go on where the
    # store is the service's. Removing nova-nix for one user takes no store.
    if (-not $Daemon -and ($StoreOnly -or -not $Uninstall -or $RemoveStore)) {
        Assert-NoDaemonInstall
    }
    # The store is all -StoreOnly sets up, so it needs no install folder.
    if ($StoreOnly) {
        Assert-ExistingStoreOwned
        Install-Store
        Write-SymlinkWarning
        Write-LongPathWarning
        return
    }
    $unset = 'LOCALAPPDATA'
    if ($Daemon) {
        $NovaNixRoot = $NovaNixDaemonRoot
        $unset = 'ProgramW6432'
    }
    if (-not $NovaNixRoot) {
        throw "$unset is not set, so there is no folder to install nova-nix in"
    }

    if ($Daemon -and $Uninstall -and $null -ne $kept -and -not (Test-Elevated)) {
        # The elevated process removes the folder this one waits in, if it is
        # in it, and Windows does not remove a folder that is a process's
        # working directory.
        Move-OutOfInstall
        Invoke-ElevatedUninstall -Uninstaller (Join-Path $kept $NovaNixUninstallerName) -RemoveStore:$RemoveStore
    } elseif ($Daemon -and $Uninstall) {
        Uninstall-NovaNixDaemon -RemoveStore:$RemoveStore -Kept:($null -ne $kept)
    } elseif ($Daemon) {
        Install-NovaNixDaemon -Version $Version -From $From
    } elseif ($Uninstall) {
        Uninstall-NovaNix -RemoveStore:$RemoveStore -Kept:($null -ne $kept)
    } else {
        Install-NovaNix -Version $Version -From $From
    }
}

Invoke-NovaNixInstaller -Version $Version -From $From -StoreOnly:$StoreOnly -Uninstall:$Uninstall -RemoveStore:$RemoveStore -Daemon:$Daemon
