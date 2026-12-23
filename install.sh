#!/bin/sh
# Install nova-nix for one user or for every user on Linux or macOS, upgrade
# it, remove it, or set up its store alone.
#
#   curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh
#
# Arguments go after `sh -s --`; --help lists them. The script downloads a
# release archive and the release's SHA256SUMS, refuses an archive that does
# not match, sets up /nix for the store, unpacks the archive into
# ~/.nova-nix and adds its bin/ to PATH in the shell startup files, with the
# bin/ of nova-nix's default profile, ~/.nix-profile, ahead of it. With
# --daemon the archive goes to /nix/var/nova-nix instead, the store goes to
# nova-nix's daemon, which runs as a service, and PATH is set for every user.
#
# Nothing happens until main, on the last line, so a download cut short does
# nothing.

set -eu
# What the installer and root write is readable by everyone, whatever umask
# the calling shell had, as upstream's installer sets.
umask 022

repo=Novavero-AI/nova-nix
install_dir=.nova-nix
nix_root=/nix
store=/nix/store
# The system state directory and, in it, the database upstream Nix keeps for
# the store in /nix/store. nova-nix refuses to build in a store that database
# manages, and looks for that file alone: nova-nix's own daemon makes the
# directories above it for its socket.
system_state=/nix/var/nix
upstream_db=${system_state}/db/db.sqlite
download_retries=3
usage_status=2
root_uid=0

# The daemon install. The program has a directory of its own beside the system
# state directory, since nova-nix reads that directory's profiles as garbage
# collection roots. The socket and the pool of build users are where nova-nix
# looks for them by default.
daemon_min_version=0.15.0.0
daemon_root=${nix_root}/var/nova-nix
daemon_bin=${daemon_root}/bin
socket_rel=var/nix/daemon-socket
pool_rel=var/nix/userpool
socket_dir=${nix_root}/${socket_rel}
socket=${socket_dir}/socket
pool_dir=${nix_root}/${pool_rel}
# The directories under /nix the daemon keeps its state in, parent first, which
# must be root's before it runs.
daemon_dirs="var var/nix ${socket_rel} ${pool_rel}"
# The file in /nix that records that this installer made /nix root's, for the
# daemon, and how far it got: converting while an install has taken /nix and is
# not done, installed once its daemon ran and settled, and removing once an
# uninstall has begun taking it apart. It stays until /nix is given back or
# removed, so that a run that stops after it is written is found by it, and a /nix
# that is root's for another reason is not taken for this installer's. A program
# under /nix is this installer's to put back only when the record says
# installed.
daemon_record_name=.nova-nix-daemon
daemon_record=${nix_root}/${daemon_record_name}
daemon_record_note="/nix is root's for the nova-nix daemon; install.sh --uninstall --daemon gives it back"
state_converting=converting
state_installed=installed
state_removing=removing
daemon_unit_name=nova-nix-daemon.service
daemon_unit=/etc/systemd/system/${daemon_unit_name}
# How long a start waits for the daemon to answer, how often it looks, and how
# long the daemon must then stay the same process: a daemon that answers and
# dies is not up. Under systemd a daemon that dies is started again after
# daemon_restart_seconds, and one that dies daemon_start_burst times in
# daemon_start_window_seconds is left stopped.
daemon_wait_seconds=60
poll_seconds=1
daemon_settle_seconds=3
daemon_restart_seconds=5
daemon_start_window_seconds=60
daemon_start_burst=5
# The expression a client asks the daemon to add to the store to show that it
# answers: a derivation, which is added to the store as a file and never built,
# so its system is a fixed string and not the machine's.
daemon_probe_expression='derivation { name = "nova-nix-installer-check"; system = "x86_64-linux"; builder = "/bin/sh"; args = [ "-c" ":" ]; }'
# How long one question to the daemon may take before the daemon is taken as not
# answering, since nova-nix's client waits for as long as the daemon is silent,
# and the PATH the question is asked with.
daemon_probe_seconds=10
probe_path=/usr/bin:/bin
# The open files and tasks the daemon may hold, as upstream's unit allows its
# daemon, since each client and each build holds several.
daemon_limit=1048576
# The build users, as upstream's installer makes them: build_user_count
# accounts, numbered from 1, in the group build_group.
build_group=nixbld
build_user_count=32

# What nova-nix keeps for this user besides the store: the default profile's
# link in the home directory, the profiles under its state directory, the
# fetches it recorded under the user cache directory, and the downloads it
# recorded under the directory upstream Nix keeps its caches in.
profile_link=.nix-profile
profiles_dir=profiles
default_profile=profile
cache_dir_name=nova-nix
download_dir_name=nova-nix-fetcher-v1
# The most links followed along one chain before it is taken for a loop and
# left. A chain nova-nix makes is three links long, so this is well clear of it.
max_link_hops=40

# The line added to each shell startup file for a directory under HOME. It
# expands HOME when the shell starts and adds the directory only once, so a
# file read twice leaves PATH as it was.
# shellcheck disable=SC2016 # The variables expand in the startup file, not here.
path_line_for() {
  printf 'case ":${PATH}:" in *":${HOME}/%s:"*) ;; *) export PATH="${HOME}/%s:${PATH}" ;; esac # added by the nova-nix installer' "$1" "$1"
}
# fish reads none of the files above; it reads every file in its conf.d.
# shellcheck disable=SC2016
fish_line_for() {
  printf 'if not contains -- "$HOME/%s" $PATH; set -gx PATH "$HOME/%s" $PATH; end # added by the nova-nix installer' "$1" "$1"
}
path_line=$(path_line_for "${install_dir}/bin")
fish_line=$(fish_line_for "${install_dir}/bin")
# The profile nova-nix keeps for this user links the programs of the packages
# added to it from its bin/. Its line comes after nova-nix's, so the profile
# goes ahead of everything on PATH, nova-nix's own bin/ included, as upstream
# Nix's profile script puts it.
profile_bin=.nix-profile/bin
profile_path_line=$(path_line_for "${profile_bin}")
profile_fish_line=$(fish_line_for "${profile_bin}")
# The same lines for a directory of the machine's, which the system's startup
# files give every user's shell.
# shellcheck disable=SC2016
abs_path_line_for() {
  printf 'case ":${PATH}:" in *":%s:"*) ;; *) export PATH="%s:${PATH}" ;; esac # added by the nova-nix installer' "$1" "$1"
}
# shellcheck disable=SC2016
abs_fish_line_for() {
  printf 'if not contains -- "%s" $PATH; set -gx PATH "%s" $PATH; end # added by the nova-nix installer' "$1" "$1"
}
daemon_path_line=$(abs_path_line_for "${daemon_bin}")
daemon_fish_line=$(abs_fish_line_for "${daemon_bin}")

# macOS: the volume that holds /nix, how fstab mounts it, and the
# LaunchDaemon that mounts it at boot. The volume is case-sensitive, so
# names in the store that differ only in case need no case-hack.
volume_label='nova-nix Store'
volume_fs='Case-sensitive APFS'
fstab=/etc/fstab
fstab_options=rw,noauto,nobrowse,suid,owners
synthetic_conf=/etc/synthetic.conf
synthetic_line=nix
mount_label=ai.novavero.nova-nix.store
mount_plist=/Library/LaunchDaemons/${mount_label}.plist
# macOS: the LaunchDaemon that runs the daemon, the file its standard error
# goes to, and the directory whose files add to every login shell's PATH.
daemon_label=ai.novavero.nova-nix.daemon
daemon_plist=/Library/LaunchDaemons/${daemon_label}.plist
daemon_log=/var/log/nova-nix-daemon.log
paths_dir=/etc/paths.d
paths_file=${paths_dir}/nova-nix

# System tools by absolute path. sudo on macOS keeps the caller's PATH, in
# which a directory the user can write, such as Homebrew's, comes first, so a
# name looked up there could run anything as root. chown, and the flag stat
# takes a format with, are set with the platform.
sudo=/usr/bin/sudo
env=/usr/bin/env
tee=/usr/bin/tee
touch=/usr/bin/touch
mktemp=/usr/bin/mktemp
find=/usr/bin/find
root_curl=/usr/bin/curl
sh=/bin/sh
cat=/bin/cat
mkdir=/bin/mkdir
rmdir=/bin/rmdir
chmod=/bin/chmod
mv=/bin/mv
rm=/bin/rm
cp=/bin/cp
cmp=/usr/bin/cmp
ed=/bin/ed
tar=/usr/bin/tar
stat=/usr/bin/stat
root_probe=/usr/bin/true
diskutil=/usr/sbin/diskutil
launchctl=/bin/launchctl
plutil=/usr/bin/plutil
dscl=/usr/bin/dscl
shasum=/usr/bin/shasum
dseditgroup=/usr/sbin/dseditgroup
vifs=/usr/sbin/vifs
fdesetup=/usr/bin/fdesetup
apfs_util=/System/Library/Filesystems/apfs.fs/Contents/Resources/apfs.util
# Where a volume not yet mounted is mounted for a moment, to see whose it is.
look_parent=/private/tmp

say() { printf '%s\n' "$*" >&2; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Install nova-nix for this user or for every user, upgrade or remove it, or set
up its store alone.

Usage: install.sh [--daemon] [--version VERSION | --from DIR]
       install.sh --store-only
       install.sh --uninstall [--daemon] [--remove-store]

  --daemon           install for every user of this machine: make the build
                     users, give the store to nova-nix's daemon, and start the
                     daemon now and at boot; with --uninstall, remove that
                     install
  --version VERSION  install this release (for example 0.10.0.0), not the latest
  --from DIR         install the archive in DIR, checked against DIR/SHA256SUMS
  --store-only       set up /nix for the store, and install nothing
  --uninstall        remove nova-nix and the PATH lines this script added
  --remove-store     with --uninstall, also remove /nix/store and its setup, and
                     the profiles and caches nova-nix keeps for this user
  -h, --help         show this help

Run it again to upgrade: the install is replaced by the release it names.
EOF
}

usage_error() {
  printf 'error: %s\n\n' "$*" >&2
  usage >&2
  exit "${usage_status}"
}

# A release version: digits separated by dots, with an optional leading v.
# It becomes a path segment of the download URL, so nothing else is let in.
is_release() {
  case ${1#v} in
    '' | .* | *. | *..* | *[!0-9.]*) return 1 ;;
  esac
}

# Runs a command as root, through sudo unless this already is root. Every
# command given to it is named by absolute path, and anything it writes
# arrives on stdin or as an argument, never from a file the user can change.
as_root() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  elif [ -x "${sudo}" ]; then
    "${sudo}" "$@"
  else
    die "this step needs root and ${sudo} is not installed; run the installer as root"
  fi
}

# ---------------------------------------------------------------------------
# Platform
# ---------------------------------------------------------------------------

# The user's primary group when it is theirs alone, or nothing: a group
# named after the user that lists no members and is no other account's
# primary group. A user-private group can still be given members, and
# macOS puts every user in staff.
user_private_group() {
  group=$(id -gn)
  [ "${group}" = "$(id -un)" ] || return 0
  command -v getent >/dev/null 2>&1 || return 0
  entry=$(getent group "${group}") || return 0
  members=$(printf '%s\n' "${entry}" | cut -d: -f4)
  [ -z "${members}" ] || return 0
  others=$(getent passwd | awk -F: -v gid="$(id -g)" -v user="$(id -un)" '$4 == gid && $1 != user { print $1; exit }') || return 0
  [ -z "${others}" ] || return 0
  id -g
}

detect_platform() {
  case $(uname -s) in
    Linux) os=linux ;;
    Darwin) os=macos ;;
    *) die "nova-nix publishes no archive for $(uname -s); on Windows, use install.ps1" ;;
  esac
  case $(uname -m) in
    x86_64 | amd64) arch=x64 ;;
    arm64 | aarch64) arch=arm64 ;;
    *) arch=$(uname -m) ;;
  esac
  # A shell running under Rosetta reports x86_64 on Apple silicon, where the
  # arm64 build runs natively.
  if [ "${os}" = macos ] && [ "$(sysctl -in hw.optional.arm64 2>/dev/null)" = 1 ]; then
    arch=arm64
  fi
  case ${os}-${arch} in
    linux-x64 | macos-arm64) ;;
    *) die "nova-nix publishes no archive for ${os}-${arch}" ;;
  esac
  stem=nova-nix-${os}-${arch}
  archive=${stem}.tar.gz
  case ${os} in
    linux)
      requirement='it needs glibc 2.38 or newer, libgmp.so.10 and libz.so.1'
      chown=/bin/chown
      stat_flag=-c
      private_group=$(user_private_group)
      build_gid=30000
      build_first_uid=30001
      build_user_prefix=nixbld
      service_file=${daemon_unit}
      ;;
    macos)
      requirement='it needs macOS 26 or newer'
      chown=/usr/sbin/chown
      stat_flag=-f
      private_group=
      build_gid=350
      build_first_uid=351
      build_user_prefix=_nixbld
      service_file=${daemon_plist}
      ;;
  esac
  # The ids on either side of the build users', which find compares with.
  uid_above=$((build_first_uid - 1))
  uid_below=$((build_first_uid + build_user_count))
}

# ---------------------------------------------------------------------------
# Download and verification
# ---------------------------------------------------------------------------

download() {
  say "Downloading $1"
  curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
    --retry "${download_retries}" --output "$2" "$1" \
    || die "downloading $1 failed"
}

# GitHub answers .../releases/latest with a redirect to the newest release's
# tag. Reading the version from it names one release for both downloads,
# where .../releases/latest/download/ could serve them from two releases if
# one is published in between.
latest_version() {
  url=https://github.com/${repo}/releases/latest
  answer=$(curl --silent --show-error --proto '=https' --tlsv1.2 \
    --retry "${download_retries}" --output /dev/null --write-out '%{http_code} %{redirect_url}' "${url}") \
    || die "could not reach ${url}"
  status=${answer%% *}
  location=${answer#* }
  case ${status} in
    3??) ;;
    *) die "GitHub answered ${url} with HTTP ${status}" ;;
  esac
  tag_prefix=https://github.com/${repo}/releases/tag/v
  case ${location} in
    "${tag_prefix}"*) latest=${location#"${tag_prefix}"} ;;
    *) die "${repo} has no release to install" ;;
  esac
  is_release "${latest}" || die "the latest release is not tagged with a version"
  printf '%s\n' "${latest}"
}

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sum=$(sha256sum -b "$1")
  elif command -v shasum >/dev/null 2>&1; then
    sum=$(shasum -a 256 -b "$1")
  elif command -v openssl >/dev/null 2>&1; then
    sum=$(openssl dgst -sha256 -r "$1")
  else
    die "no sha256sum, shasum or openssl to check the download with"
  fi || die "could not compute the SHA-256 of $1"
  printf '%s\n' "${sum%% *}" | tr 'A-F' 'a-f'
}

# Prints the checksum that the listing $1, the text of a SHA256SUMS file, lists
# for the archive, in lower case, or dies when it lists none or more than one.
# The name is compared as a string, since it is full of dots a pattern would let
# match anything.
checksum_listed() {
  listed=$(printf '%s\n' "$1" \
    | awk -v name="${archive}" '{ file = $2; sub(/^\*/, "", file); if (file == name) print $1 }' \
    | tr 'A-F' 'a-f') || die "could not read SHA256SUMS"
  case ${listed} in
    '') die "SHA256SUMS lists no checksum for ${archive}" ;;
    *[!0-9a-f]*) die "SHA256SUMS does not list exactly one checksum for ${archive}" ;;
  esac
  printf '%s\n' "${listed}"
}

# Checks the archive against the one line of SHA256SUMS that names it. Both are
# this user's files, read as this user; stage_program checks the copies root
# holds.
verify() {
  listing=$("${cat}" "${scratch}/SHA256SUMS") || die "could not read ${scratch}/SHA256SUMS"
  expected=$(checksum_listed "${listing}") || exit 1
  actual=$(sha256_of "${scratch}/${archive}") || exit 1
  if [ "${actual}" != "${expected}" ]; then
    die "${archive} does not match its checksum in SHA256SUMS (expected ${expected}, got ${actual}); refusing to install it"
  fi
  say "${archive} matches its checksum in SHA256SUMS"
}

fetch_release() {
  if [ -n "${from}" ]; then
    [ -d "${from}" ] || die "${from} is not a directory"
    cp "${from}/${archive}" "${scratch}/${archive}" || die "${from} holds no ${archive}"
    cp "${from}/SHA256SUMS" "${scratch}/SHA256SUMS" || die "${from} holds no SHA256SUMS"
    return 0
  fi
  command -v curl >/dev/null 2>&1 || die "curl is needed to download nova-nix"
  if [ -z "${version}" ]; then
    version=$(latest_version) || exit 1
  fi
  base=https://github.com/${repo}/releases/download/v${version}
  download "${base}/${archive}" "${scratch}/${archive}"
  download "${base}/SHA256SUMS" "${scratch}/SHA256SUMS"
}

# Unpacks the verified archive and runs the nova-nix in it, so one that cannot
# run here, or reports another version, is refused before anything changes.
unpack() {
  mkdir "${scratch}/unpack" || die "could not create ${scratch}/unpack"
  tar -xzf "${scratch}/${archive}" -C "${scratch}/unpack" || die "could not unpack ${archive}"
  staged=${scratch}/unpack/${stem}
  [ -f "${staged}/bin/nova-nix" ] || die "${archive} does not hold ${stem}/bin/nova-nix"
  reported=$("${staged}/bin/nova-nix" --version) \
    || die "the nova-nix in ${archive} does not run on this machine: ${requirement}"
  case ${reported} in
    'nova-nix '*) ;;
    *) die "the nova-nix in ${archive} reports its version as '${reported}'" ;;
  esac
  if [ -n "${version}" ] && [ "${reported}" != "nova-nix ${version}" ]; then
    die "${archive} holds ${reported}, not nova-nix ${version}"
  fi
}

# ---------------------------------------------------------------------------
# The install directory
# ---------------------------------------------------------------------------

is_install() {
  [ -d "$1" ] && [ ! -L "$1" ] && [ -f "$1/bin/nova-nix" ]
}

# Refuses to go on when the install directory holds something else, before
# anything is downloaded or changed.
check_root() {
  if { [ -e "${root}" ] || [ -L "${root}" ]; } && ! is_install "${root}"; then
    die "${root} exists and does not hold a nova-nix install; move it away, then run this again"
  fi
}

# Moves the unpacked archive into place. The previous install is moved to a
# directory of its own beside it, outside the scratch directory, so that a
# failed or interrupted move leaves it for cleanup to put back rather than
# deleting it with the scratch directory.
place() {
  if [ -e "${root}" ]; then
    previous=$(mktemp -d "${root}.previous.XXXXXX") || die "could not create a directory beside ${root}"
    mv "${root}" "${previous}/install" || die "could not move the existing install in ${root} aside"
  fi
  mv "${staged}" "${root}" || die "could not move nova-nix into ${root}"
  if [ -n "${previous}" ]; then
    rm -rf "${previous}" || warn "could not remove the previous install in ${previous}"
    previous=
  fi
}

# Whether fstab holds this installer's line for volume $1.
fstab_records() {
  [ -f "${fstab}" ] && grep -qxF -e "$(fstab_line "$1")" "${fstab}"
}

# Deletes the volume this run made, which the run ended before fstab
# recorded, so it is not left as a volume of no record that no later run
# takes over or removes. Only once it is shown to be root's and to hold
# nothing anyone put there, on a mount point of root's as
# check_volume_owner looks; otherwise it is left, and named.
discard_made_volume() {
  mounted=$(volume_field "${made_uuid}" MountPoint) || mounted=
  if [ -z "${mounted}" ]; then
    look=$(as_root "${mktemp}" -d "${look_parent}/nova-nix-volume.XXXXXX") || look=
    if [ -z "${look}" ] || ! as_root "${diskutil}" mount -mountPoint "${look}" "${made_uuid}" >&2; then
      warn "the volume ${made_uuid} this run made, which fstab does not record, is left in place"
      return 0
    fi
    mounted=${look}
  fi
  if [ "$(owner_of "${mounted}")" = "${root_uid}" ] && (check_root_unclaimed "${mounted}") 2>/dev/null; then
    as_root "${diskutil}" unmount force "${mounted}" >&2 || :
    if as_root "${diskutil}" apfs deleteVolume "${made_uuid}" >&2; then
      say "Deleted the volume ${made_uuid} this run made, which fstab did not record yet"
      return 0
    fi
  fi
  warn "the volume ${made_uuid} this run made, which fstab does not record, is left in place"
}

# Runs on every exit. A previous install still set aside goes back unless
# the new one is in its place, and is named if it cannot. The same goes for the
# program of an install for every user, which roll_back_program puts back. A
# question to the daemon that is still being asked, and the watch that ends it,
# are stopped.
cleanup() {
  roll_back_program
  if [ -n "${probe_pid}" ]; then
    kill "${probe_pid}" 2>/dev/null || :
  fi
  if [ -n "${watchdog_pid}" ]; then
    kill "${watchdog_pid}" 2>/dev/null || :
  fi
  if [ -n "${edit_tmp}" ]; then
    as_root "${rm}" -f "${edit_tmp}" || warn "could not remove ${edit_tmp}"
  fi
  if [ -n "${made_uuid}" ] && ! fstab_records "${made_uuid}"; then
    discard_made_volume
  fi
  if [ -n "${previous}" ] && [ -e "${previous}/install" ]; then
    if [ -e "${root}" ]; then
      rm -rf "${previous}" || warn "could not remove the previous install in ${previous}"
    elif mv "${previous}/install" "${root}"; then
      rmdir "${previous}" || :
      say "Put the previous install back in ${root}"
    else
      warn "the previous install is in ${previous}/install; move it back to ${root}"
    fi
  elif [ -n "${previous}" ]; then
    rmdir "${previous}" 2>/dev/null || :
  fi
  if [ -n "${look}" ]; then
    as_root "${diskutil}" unmount force "${look}" >&2 || :
    as_root "${rmdir}" "${look}" || :
  fi
  if [ -n "${scratch}" ]; then
    rm -rf "${scratch}"
  fi
}

# ---------------------------------------------------------------------------
# PATH in the shell startup files
# ---------------------------------------------------------------------------

zsh_env() { printf '%s\n' "${ZDOTDIR:-${HOME}}/.zshenv"; }
fish_conf_dir() { printf '%s\n' "${XDG_CONFIG_HOME:-${HOME}/.config}/fish/conf.d"; }
fish_conf() { printf '%s\n' "$(fish_conf_dir)/nova-nix.fish"; }

# Login shells read ~/.profile, or bash's own login file in its place when
# one exists, and interactive bash reads ~/.bashrc; fish reads its conf.d.
# zsh reads .zshenv in every shell, from ZDOTDIR when that is set and from
# HOME otherwise, and a ZDOTDIR exported from ~/.zshenv is set only after the
# first shell has read that file, so both get the line when they differ.
# ~/.profile is created if missing, and the zsh and fish files when that
# shell is installed. Each file gets nova-nix's line and then the profile's,
# so a new shell puts the profile's bin/ first.
add_path_lines() {
  set -- "${HOME}/.profile"
  for name in .bash_profile .bash_login .bashrc; do
    if [ -f "${HOME}/${name}" ]; then set -- "$@" "${HOME}/${name}"; fi
  done
  if command -v zsh >/dev/null 2>&1; then
    set -- "$@" "${HOME}/.zshenv"
    if [ "$(zsh_env)" != "${HOME}/.zshenv" ]; then set -- "$@" "$(zsh_env)"; fi
  fi
  for rc in "$@"; do
    add_path_line "${rc}" "${path_line}" "${root}/bin" nova-nix
    add_path_line "${rc}" "${profile_path_line}" "${HOME}/${profile_bin}" "nova-nix's profile"
  done
  covered='sh bash dash ksh zsh'
  if command -v fish >/dev/null 2>&1; then
    mkdir -p "$(fish_conf_dir)" || die "could not create $(fish_conf_dir)"
    add_path_line "$(fish_conf)" "${fish_line}" "${root}/bin" nova-nix
    add_path_line "$(fish_conf)" "${profile_fish_line}" "${HOME}/${profile_bin}" "nova-nix's profile"
    covered="${covered} fish"
  fi
  shell_name=${SHELL:-}
  shell_name=${shell_name##*/}
  if [ -n "${shell_name}" ]; then
    case " ${covered} " in
      *" ${shell_name} "*) ;;
      *) say "Your shell, ${shell_name}, reads none of those files: add ${HOME}/${profile_bin} and then ${root}/bin to the front of its PATH" ;;
    esac
  fi
}

# Adds line $2 to file $1 unless it is there, the line that puts directory
# $3, which $4 names, on PATH.
add_path_line() {
  if [ -f "$1" ] && grep -qxF -e "$2" "$1"; then
    return 0
  fi
  if [ -e "$1" ] && [ ! -w "$1" ]; then
    warn "cannot write to $1; add $3 to PATH there yourself"
    return 0
  fi
  if [ -s "$1" ] && [ -n "$(tail -c 1 "$1")" ]; then
    printf '\n' >>"$1" || die "could not write to $1"
  fi
  printf '%s\n' "$2" >>"$1" || die "could not write to $1"
  say "Added $4 to PATH in $1"
}

# Removes both lines wherever they are, whatever made them worth adding
# there, and the fish file, which holds nothing else.
remove_path_lines() {
  for rc in "${HOME}/.profile" "${HOME}/.bash_profile" "${HOME}/.bash_login" \
    "${HOME}/.bashrc" "${HOME}/.zshenv" "$(zsh_env)"; do
    remove_line "${rc}" "${path_line}" nova-nix
    remove_line "${rc}" "${profile_path_line}" "nova-nix's profile"
  done
  fish=$(fish_conf)
  remove_line "${fish}" "${fish_line}" nova-nix
  remove_line "${fish}" "${profile_fish_line}" "nova-nix's profile"
  if [ -f "${fish}" ] && [ ! -s "${fish}" ]; then
    rm "${fish}" || warn "could not remove the empty ${fish}"
  fi
}

# Removes every line equal to $2, the line that puts what $3 names on PATH,
# from file $1, rewriting it in place so a symbolic link stays a link and the
# file keeps its owner and mode. The lines kept are written beside it first,
# outside the scratch directory, so that a rewrite cut short leaves them
# there to be named. A file it cannot write is named and left as it is.
remove_line() {
  if ! { [ -f "$1" ] && grep -qxF -e "$2" "$1"; }; then
    return 0
  fi
  if [ ! -w "$1" ]; then
    warn "cannot write to $1; remove the line ending '# added by the nova-nix installer' there yourself"
    return 0
  fi
  kept=$(mktemp "$1.nova-nix.XXXXXX") || die "could not create a file beside $1"
  grep -vxF -e "$2" "$1" >"${kept}" || [ "$?" -eq 1 ] || die "could not read $1"
  cat "${kept}" >"$1" || die "could not rewrite $1; its other lines are in ${kept}"
  rm -f "${kept}"
  say "Removed $3 from PATH in $1"
}

# ---------------------------------------------------------------------------
# Whose the store is
# ---------------------------------------------------------------------------
#
# An install, and an uninstall that removes the store, establishes before it
# changes anything that the store is this user's: the directory holding it is
# this user's, or root's while it holds no store yet, which this user may then
# claim, and that directory and everything in its store can be changed by
# no other account. Anything else, including anything whose owner cannot be
# read, is refused with nothing changed, on this run and on every run after.

# The numeric owner of $1, or of the directory a link there leads to.
owner_of() { "${stat}" "${stat_flag}" %u "$1/"; }

# Prints the first entry of the tree at $1 that an account other than this
# user can write, without following links, whose own mode says nothing; the
# arguments after $1 go to find before the test. A group-writable entry is
# refused unless its group is this user's own private group. Fails when
# part of the tree cannot be read.
writable_by_others() {
  path=$1
  shift
  if [ -n "${private_group}" ]; then
    find "${path}" "$@" ! -type l \( -perm -0002 -o \( -perm -0020 ! -group "${private_group}" \) \) -print -quit
  else
    find "${path}" "$@" ! -type l \( -perm -0002 -o -perm -0020 \) -print -quit
  fi
}

# Prints the first entry of the tree at $1, links included and not followed,
# that this user does not own. Fails when part of the tree cannot be read.
not_mine() { find "$1" ! -user "$(id -u)" -print -quit; }

# Prints the first entry inside system directory $1 that is a link or that
# neither root nor this user owns. What macOS keeps there may be this
# user's own, as the per-user trash .Trashes/501 is, or root's. Root lists
# it, since these directories' modes let no one else. Fails when it cannot
# be read.
foreign_system_entry() {
  as_root "${find}" "$1" -mindepth 1 \( -type l -o \( ! -user "${root_uid}" ! -user "$(id -u)" \) \) -print -quit
}

# Dies unless directory $1, root's, holds nothing anyone put there, so it is
# no one's yet: on Linux nothing at all, and on macOS, a volume's root, only
# entries the system makes there itself, each a directory of root's, not a
# link and writable by no group or other, holding only what is root's or
# this user's, which are left as they are. Those are .fseventsd, the File
# System Events log Apple's File System Events Programming Guide places at
# a volume's root, and .Trashes, .Spotlight-V100 and .TemporaryItems, which
# Finder, Spotlight and the system make on volumes as they are used
# (observed, not documented). Fails when $1 cannot be read, since what it
# holds, and whose, cannot then be told.
check_root_unclaimed() {
  shown=${2:-$1}
  case ${os} in
    macos)
      held=$(find "$1/" -mindepth 1 -maxdepth 1 ! \( -user "${root_uid}" -type d ! -perm -0020 ! -perm -0002 \
        \( -name .fseventsd -o -name .Trashes -o -name .Spotlight-V100 -o -name .TemporaryItems \) \) -print -quit) \
        || die "${shown} is root's and cannot be read, so what it holds cannot be told; leaving it in place"
      [ -z "${held}" ] || die "${shown} belongs to uid ${root_uid} and is not empty, so it is not $(id -un)'s to take; leaving it in place"
      for entry in .fseventsd .Trashes .Spotlight-V100 .TemporaryItems; do
        if [ -d "$1/${entry}" ]; then
          inside=$(foreign_system_entry "$1/${entry}") \
            || die "cannot read ${entry} in ${shown}, so what it holds cannot be told; leaving it in place"
          [ -z "${inside}" ] || die "${entry} in ${shown} holds an entry that is a link or another account's, so it is not $(id -un)'s to take; leaving it in place"
        fi
      done
      ;;
    linux)
      held=$(find "$1/" -mindepth 1 -maxdepth 1 -print -quit) \
        || die "${shown} is root's and cannot be read, so what it holds cannot be told; leaving it in place"
      [ -z "${held}" ] || die "${shown} belongs to uid ${root_uid} and is not empty, so it is not $(id -un)'s to take; leaving it in place"
      ;;
  esac
}

# Sets root_shown and store_shown to how a message names the directory $1 that
# holds a store, and the store in it, or the volume $2, when one is given, that a
# mount point made only to look at it stands for.
name_store() {
  if [ -n "$2" ]; then
    root_shown="the root of the volume $2"
    store_shown="the store on the volume $2"
  else
    root_shown=$1
    store_shown=$1/store
  fi
}

# Dies unless the store in directory $1 is this user's, as above. Sets
# claim=yes when $1 is root's and holds no one's entries, for the caller to
# give to this user, and claim=no when it is this user's already. A
# directory of root's is taken over only when $2 is "recorded", meaning the
# caller knows it to be this installer's (/nix itself on Linux, a volume of
# its record on macOS), so a volume it has no record of is never taken. $3,
# when given, is the volume whose root $1 is, which messages name in place
# of a mount point made only to look.
check_store_owner() {
  claim=no
  name_store "$1" "${3:-}"
  [ -d "$1" ] || die "${root_shown} is not a directory; leaving it in place"
  owner=$(owner_of "$1") || die "cannot read the owner of ${root_shown}, so whose store it holds cannot be told; leaving it in place"
  if [ "${owner}" = "$(id -u)" ]; then
    :
  elif [ "${owner}" = "${root_uid}" ] && [ "${2:-}" = recorded ]; then
    check_root_unclaimed "$1" "${root_shown}"
    claim=yes
  elif [ "${owner}" = "${root_uid}" ]; then
    die "${root_shown} belongs to uid ${root_uid}, and this installer has no record of it, so it is not taken over; leaving it in place"
  else
    die "${root_shown} belongs to uid ${owner}, not to $(id -un), so the store in it is another account's; leaving it in place"
  fi
  found=$(writable_by_others "$1/" -prune) || die "cannot read ${root_shown}; leaving it in place"
  [ -z "${found}" ] || die "accounts other than $(id -un) can change ${root_shown}; leaving it in place"
  if [ -L "$1/store" ]; then
    die "${store_shown} is a symbolic link; leaving it in place"
  fi
  if [ -e "$1/store" ]; then
    found=$(not_mine "$1/store") \
      || die "cannot read all of ${store_shown}, so whose it is cannot be told; leaving it in place"
    [ -z "${found}" ] || die "${store_shown}${found#"$1/store"} belongs to another account, so the store is not $(id -un)'s alone; leaving it in place"
    found=$(writable_by_others "$1/store") \
      || die "cannot read all of ${store_shown}, so whose it is cannot be told; leaving it in place"
    [ -z "${found}" ] || die "accounts other than $(id -un) can change ${store_shown}${found#"$1/store"}; leaving the store in place"
  fi
}

# ---------------------------------------------------------------------------
# The store on Linux: /nix, owned by this user
# ---------------------------------------------------------------------------

upstream_present() { [ -e "${upstream_db}" ]; }

upstream_warning() {
  warn "upstream Nix manages ${store} on this machine, and nova-nix does not build in a store it manages; give nova-nix a store of its own with --store DIR"
}

check_store_writable() {
  for path in "${nix_root}" "${store}"; do
    if [ -e "${path}" ] && [ ! -w "${path}" ]; then
      die "${path} exists, but $(id -un) cannot write to it; leaving it in place"
    fi
  done
}

setup_store_linux() {
  if [ -L "${nix_root}" ]; then
    die "${nix_root} is a symbolic link; leaving it in place"
  fi
  if [ ! -e "${nix_root}" ]; then
    say "Creating ${nix_root} for the store, owned by $(id -un); this needs root"
    as_root "${mkdir}" -m 0755 "${nix_root}" || die "could not create ${nix_root}"
    as_root "${chown}" "$(id -u)" "${nix_root}" || die "could not give ${nix_root} to $(id -un)"
  fi
  check_store_owner "${nix_root}" recorded
  if [ "${claim}" = yes ]; then
    say "Giving ${nix_root}, which is root's and empty, to $(id -un); this needs root"
    as_root "${chown}" "$(id -u)" "${nix_root}" || die "could not give ${nix_root} to $(id -un)"
  fi
  check_store_writable
}

# What --remove-store removes on Linux is /nix/store, and /nix once nothing
# else is in it. A link is refused rather than followed: chmod -R would
# change what it leads to and rm would remove only the link.
check_store_removable_linux() {
  for path in "${nix_root}" "${store}"; do
    if [ -L "${path}" ]; then
      die "${path} is a symbolic link; leaving everything in place"
    fi
  done
  if [ -e "${nix_root}" ]; then
    check_store_owner "${nix_root}" recorded
  fi
}

remove_store_linux() {
  if [ -d "${store}" ]; then
    # Store paths are read-only, and an entry cannot be unlinked from a
    # read-only directory. chmod -R follows no symbolic link below the store.
    chmod -R u+w "${store}" || die "could not make ${store} writable to remove it"
    rm -rf "${store}" || die "could not remove ${store}"
    say "Removed ${store}"
  fi
  if [ -d "${nix_root}" ]; then
    if [ -n "$(find "${nix_root}/" -mindepth 1 -maxdepth 1 -print -quit)" ] || [ "$(owner_of "${nix_root}")" != "$(id -u)" ]; then
      say "Left ${nix_root} in place: it holds more than the store, or is not $(id -un)'s"
    else
      as_root "${rmdir}" "${nix_root}" || die "could not remove ${nix_root}"
      say "Removed ${nix_root}"
    fi
  fi
}

# ---------------------------------------------------------------------------
# The store on macOS: /nix on an APFS volume of its own
# ---------------------------------------------------------------------------
#
# The root volume is read-only, so /nix exists only as a mount point that
# /etc/synthetic.conf asks for. The volume is mounted there at boot by a
# LaunchDaemon, with the mount options /etc/fstab gives it, as upstream Nix's
# installer does (scripts/create-darwin-volume.sh). It is always in the APFS
# container that / is in, as upstream requires of its own volume: a volume
# with the same name on another disk, such as a cloned backup, is never
# adopted or deleted.

# One field of `diskutil info` for a device, a mount point or a volume UUID.
# Fails when diskutil knows no such volume.
volume_field() {
  "${diskutil}" info -plist "$1" 2>/dev/null | "${plutil}" -extract "$2" raw -o - - 2>/dev/null
}

# Whether volume $1 is this installer's: it has the installer's label and is
# in the container that / is in.
is_store_volume() {
  [ "$(volume_field "$1" VolumeName)" = "${volume_label}" ] \
    && [ "$(volume_field "$1" APFSContainerReference)" = "${container}" ]
}

# Dies unless volume $1, which $2 names, is this installer's.
check_store_volume() {
  label=$(volume_field "$1" VolumeName) \
    || die "$2 volume $1, which does not exist; remove that line with sudo vifs"
  if ! is_store_volume "$1"; then
    die "$2 the volume '${label}' ($1), which this installer did not create in ${container}; leaving it in place"
  fi
}

# The UUIDs of the volumes with this installer's label in /'s container, one
# per line.
labeled_volumes() {
  list=$("${diskutil}" apfs list -plist "${container}") || die "could not list the volumes in ${container}"
  index=0
  while name=$(printf '%s\n' "${list}" | "${plutil}" -extract "Containers.0.Volumes.${index}.Name" raw -o - - 2>/dev/null); do
    if [ "${name}" = "${volume_label}" ]; then
      printf '%s\n' "${list}" | "${plutil}" -extract "Containers.0.Volumes.${index}.APFSVolumeUUID" raw -o - - \
        || die "could not read the volumes in ${container}"
    fi
    index=$((index + 1))
  done
}

check_uuid() {
  case $1 in
    '' | *[!0-9A-Fa-f-]*) die "'$1' is not a volume UUID" ;;
  esac
}

# The device fstab mounts at /nix, such as UUID=..., or nothing.
fstab_nix_spec() {
  if [ -f "${fstab}" ]; then
    awk -v mount="${nix_root}" '$1 !~ /^#/ && $2 == mount { print $1; exit }' "${fstab}" \
      || die "could not read ${fstab}"
  fi
}

fstab_line() { printf 'UUID=%s %s apfs %s\n' "$1" "${nix_root}" "${fstab_options}"; }

# Adds or removes line $2 of fstab through vifs, which holds the file's lock
# while its editor runs. The editor is ed, which reads its commands from
# stdin and no startup file, so root runs nothing the user can change. ed
# cannot open a file that does not exist, so an empty fstab is made first.
edit_fstab() {
  if [ ! -e "${fstab}" ]; then
    as_root "${touch}" "${fstab}" || die "could not create ${fstab}"
  fi
  case $1 in
    add)
      # shellcheck disable=SC2016 # $a is ed's command to append after the last line.
      commands=$(printf '%s\n' '$a' "$2" . w q)
      ;;
    remove)
      pattern=$(printf '%s\n' "$2" | sed 's/[][\.*^$|]/\\&/g')
      commands=$(printf '%s\n' "g|^${pattern}\$|d" w q)
      ;;
  esac
  printf '%s\n' "${commands}" | as_root "${env}" EDITOR="${ed}" "${vifs}" >/dev/null \
    || die "could not edit ${fstab}"
  case $1 in
    add) grep -qxF -e "$2" "${fstab}" ;;
    remove) ! grep -qxF -e "$2" "${fstab}" ;;
  esac || die "editing ${fstab} did not $1 the line for ${nix_root}"
}

append_line_as_root() {
  {
    if [ -s "$1" ] && [ -n "$(tail -c 1 "$1")" ]; then printf '\n'; fi
    printf '%s\n' "$2"
  } | as_root "${tee}" -a "$1" >/dev/null || die "could not add '$2' to $1"
}

# Removes every line equal to $2 from root's file $1, keeping the rest of it as
# it is, a last line without a newline apart, and its owner and mode. The lines
# kept are written to a copy of the file made beside it, which is renamed over
# it once the copy is checked, so a write cut short leaves the file as it was.
# The copy is in the file's own directory, which only root can change, and not
# in one a user can put a link in. A link is refused, as is a file that
# is not there.
drop_line_as_root() {
  if [ -L "$1" ] || [ ! -f "$1" ]; then
    die "$1 is not a file, or is a link; leaving it in place"
  fi
  # The x after the lines keeps the newlines at their end through the command
  # substitution, which strips them.
  kept=$(grep -vxF -e "$2" "$1" || [ "$?" -eq 1 ] || exit 2; printf x) || die "could not read $1"
  kept=${kept%x}
  edit_tmp=$(as_root "${mktemp}" "${1%/*}/.${1##*/}.nova-nix.XXXXXX") || die "could not create a file beside $1"
  if ! { as_root "${cp}" -p "$1" "${edit_tmp}" \
    && printf '%s' "${kept}" | as_root "${tee}" "${edit_tmp}" >/dev/null \
    && printf '%s' "${kept}" | as_root "${cmp}" -s - "${edit_tmp}" \
    && as_root "${mv}" -f "${edit_tmp}" "$1"; }; then
    as_root "${rm}" -f "${edit_tmp}" || :
    edit_tmp=
    die "could not rewrite $1; it is as it was"
  fi
  edit_tmp=
}

# Removes the line from a root-owned file, and the file once nothing else is
# left in it.
remove_line_as_root() {
  if ! { [ -f "$1" ] && grep -qxF -e "$2" "$1"; }; then
    return 0
  fi
  drop_line_as_root "$1" "$2"
  if [ ! -s "$1" ]; then
    as_root "${rm}" "$1" || die "could not remove $1"
  fi
}

setup_synthetic() {
  tab=$(printf '\t')
  if [ -f "${synthetic_conf}" ] && grep -q "^${synthetic_line}${tab}" "${synthetic_conf}"; then
    die "${synthetic_conf} makes ${nix_root} a symbolic link; remove that line, restart, then run this again"
  fi
  if ! { [ -f "${synthetic_conf}" ] && grep -qxF -e "${synthetic_line}" "${synthetic_conf}"; }; then
    say "Adding ${nix_root} to ${synthetic_conf}"
    append_line_as_root "${synthetic_conf}" "${synthetic_line}"
  fi
  if [ ! -d "${nix_root}" ]; then
    # apfs.util -t creates what synthetic.conf names without a restart. Its
    # exit status does not say whether it did (upstream's installer ignores
    # it too), so the directory is what is checked.
    as_root "${apfs_util}" -t || :
    [ -d "${nix_root}" ] || die "macOS did not create ${nix_root}; restart, then run this again"
  fi
}

# Sets uuid to the volume for /nix, changing nothing: the one fstab names,
# which must be this installer's, or the one in /'s container with this
# installer's label, or nothing when one is to be made.
choose_volume() {
  uuid=
  spec=$(fstab_nix_spec)
  case ${spec} in
    '')
      uuid=$(labeled_volumes) || exit 1
      case ${uuid} in
        *"
"*) die "${container} holds more than one volume named '${volume_label}'; delete the ones not in use with diskutil apfs deleteVolume, then run this again" ;;
      esac
      ;;
    UUID=*)
      uuid=${spec#UUID=}
      check_store_volume "${uuid}" "${fstab} mounts at ${nix_root}"
      ;;
    *) die "${fstab} mounts ${spec} at ${nix_root}, which this installer did not create" ;;
  esac
}

# Makes the chosen volume, or the one to be made, the one fstab mounts at
# /nix. created says whether this run made it.
setup_volume() {
  created=no
  if [ -z "${uuid}" ]; then
    create_volume
  fi
  check_uuid "${uuid}"
  if [ -z "${spec}" ]; then
    say "Adding ${nix_root} to ${fstab}"
    edit_fstab add "$(fstab_line "${uuid}")"
  fi
}

# The new volume is the one addVolume reports, as upstream's installer reads
# it, since another volume with the same name may exist elsewhere.
create_volume() {
  say "Creating the ${volume_fs} volume '${volume_label}' in ${container}"
  output=$(as_root "${diskutil}" apfs addVolume "${container}" "${volume_fs}" "${volume_label}" -nomount) \
    || die "could not create the volume '${volume_label}'"
  printf '%s\n' "${output}" >&2
  device=$(printf '%s\n' "${output}" | awk '/^Created new APFS Volume / { print $5; exit }')
  case ${device} in
    disk[0-9]*s[0-9]*) ;;
    *) die "diskutil did not say which volume it created" ;;
  esac
  uuid=$(volume_field "${device}" VolumeUUID) || die "could not find the volume ${device} just created"
  made_uuid=${uuid}
  is_store_volume "${uuid}" || die "the volume ${device} just created is not '${volume_label}' in ${container}"
  created=yes
  # Upstream's installer encrypts its volume when FileVault is on.
  if "${fdesetup}" isactive >/dev/null 2>&1; then
    warn "FileVault is on, but the volume '${volume_label}' is not encrypted"
  fi
}

# Dies unless volume $1 is this user's store, or, when $2 is "recorded",
# root's and holding no one's entries, setting claim as check_store_owner
# does. A volume not mounted is mounted for a moment on a mount point of
# root's to look. Ownership must be on for its owner to be known.
check_volume_owner() {
  mounted=$(volume_field "$1" MountPoint) || mounted=
  if [ -z "${mounted}" ]; then
    look=$(as_root "${mktemp}" -d "${look_parent}/nova-nix-volume.XXXXXX") \
      || die "could not make a mount point to look at the volume $1"
    as_root "${diskutil}" mount -mountPoint "${look}" "$1" >&2 \
      || die "could not mount the volume $1 to see whose it is"
    mounted=${look}
  fi
  if [ "$(volume_field "$1" GlobalPermissionsEnabled)" != true ]; then
    die "ownership is off on the volume $1, so whose store it holds cannot be told; leaving it in place"
  fi
  if [ "${daemon}" = yes ]; then
    check_daemon_store "${mounted}" "${2:-}" "$1"
  else
    check_store_owner "${mounted}" "${2:-}" "$1"
  fi
  if [ -n "${look}" ]; then
    as_root "${diskutil}" unmount "${look}" >&2 || die "could not unmount ${look}"
    as_root "${rmdir}" "${look}" || warn "could not remove ${look}"
    look=
  fi
}

# Mounts the volume at /nix and gives its root to store_owner, this user or root
# for the daemon, when this run made it or check_volume_owner found it
# unclaimed.
mount_volume() {
  if [ "$(volume_field "${nix_root}" VolumeUUID)" != "${uuid}" ]; then
    elsewhere=$(volume_field "${uuid}" MountPoint) || elsewhere=
    if [ -n "${elsewhere}" ]; then
      as_root "${diskutil}" unmount "${uuid}" >&2 || die "could not unmount '${volume_label}' from ${elsewhere}"
    fi
    say "Mounting '${volume_label}' at ${nix_root}"
    as_root "${diskutil}" mount -mountPoint "${nix_root}" "${uuid}" >&2 || die "could not mount '${volume_label}' at ${nix_root}"
  fi
  if [ "${created}" = yes ] && [ "$(volume_field "${nix_root}" GlobalPermissionsEnabled)" = false ]; then
    as_root "${diskutil}" enableOwnership "${nix_root}" >&2 || die "could not turn on ownership for ${nix_root}"
  fi
  if [ "${created}" = yes ] || [ "${claim}" = yes ]; then
    as_root "${chown}" "${store_owner}" "${nix_root}" || die "could not give ${nix_root} to ${store_owner_name}"
  fi
}

mount_loaded() { "${launchctl}" print "system/${mount_label}" >/dev/null 2>&1; }

# The LaunchDaemon that mounts volume $uuid at /nix at boot.
mount_content() {
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${mount_label}</string>
  <key>RunAtLoad</key>
  <true/>
  <key>ProgramArguments</key>
  <array>
    <string>${diskutil}</string>
    <string>mount</string>
    <string>-mountPoint</string>
    <string>${nix_root}</string>
    <string>${uuid}</string>
  </array>
</dict>
</plist>
EOF
}

# Whether the installed LaunchDaemon is the one mount_content writes for
# $uuid, so one left naming a volume since replaced is rewritten.
mount_current() {
  [ -f "${mount_plist}" ] && mount_content | cmp -s - "${mount_plist}"
}

# The volume UUID the installed LaunchDaemon mounts.
mount_plist_volume() {
  "${plutil}" -extract ProgramArguments.4 raw -o - "${mount_plist}"
}

# Written after the first mount, which this script makes itself, so the
# LaunchDaemon's own mount at load finds the volume mounted rather than
# racing it. The plist goes to root through stdin, as upstream's does.
setup_mount() {
  if ! mount_current; then
    if mount_loaded; then
      as_root "${launchctl}" bootout "system/${mount_label}" || die "could not unload ${mount_label}"
    fi
    say "Writing the LaunchDaemon ${mount_plist}, which mounts ${nix_root} at boot"
    mount_content | as_root "${tee}" "${mount_plist}" >/dev/null || die "could not write ${mount_plist}"
    as_root "${chmod}" 0644 "${mount_plist}" || die "could not set the mode of ${mount_plist}"
    as_root "${chown}" root:wheel "${mount_plist}" || die "could not give ${mount_plist} to root"
    mount_current || die "${mount_plist} does not hold what was written to it"
  fi
  if ! mount_loaded; then
    as_root "${launchctl}" bootstrap system "${mount_plist}" || die "could not load ${mount_plist}"
  fi
}

# Whether the store's volume is recorded in fstab, mounted at /nix, and mounted
# there again at boot. Sets uuid to the volume's.
macos_volume_in_place() {
  case ${spec} in
    UUID=*) uuid=${spec#UUID=} ;;
    *) return 1 ;;
  esac
  is_store_volume "${uuid}" && [ "$(volume_field "${nix_root}" VolumeUUID)" = "${uuid}" ] \
    && mount_current && mount_loaded
}

# Whether /nix is as an earlier run set it up for this user: writable by them, on
# this installer's volume, mounted there, with the LaunchDaemon that mounts it
# at boot naming it. A run that stopped partway, or a volume made again since,
# leaves something the setup steps finish, each skipping what is done.
macos_store_ready() {
  if [ ! -d "${nix_root}" ] || [ ! -w "${nix_root}" ]; then
    return 1
  fi
  macos_volume_in_place
}

# Prints "recorded" when this installer's fstab line or LaunchDaemon names
# volume $1, and nothing otherwise.
volume_record() {
  if [ "${spec}" = "UUID=$1" ]; then
    echo recorded
  elif [ -f "${mount_plist}" ] && [ "$(mount_plist_volume)" = "$1" ]; then
    echo recorded
  fi
}

# Dies when another volume than the chosen one, which is empty when one is
# to be made, is mounted at /nix or named by the LaunchDaemon, so that
# neither is mounted over or rewritten. A LaunchDaemon naming a volume that
# no longer exists is left for setup_mount to write again.
check_nix_mounts_nothing_else() {
  at_nix=$(volume_field "${nix_root}" VolumeUUID) || at_nix=
  if [ -n "${at_nix}" ] && [ "${at_nix}" != "${uuid}" ]; then
    die "the volume ${at_nix} is mounted at ${nix_root}, and it is not this installer's store; leaving it in place"
  fi
  if [ -f "${mount_plist}" ]; then
    named=$(mount_plist_volume) || die "could not read ${mount_plist}"
    if [ "${named}" != "${uuid}" ] && volume_field "${named}" VolumeName >/dev/null; then
      die "${mount_plist} mounts the volume ${named} at ${nix_root}, not this installer's store; leaving it in place"
    fi
  fi
}

# Decides what the store needs on macOS and refuses what cannot go on, changing
# nothing but a mount for a moment to look at a volume. Sets store_plan to
# "kept" when /nix is set up and is used as it is, and to "setup" when the
# steps of apply_store_macos are to run, each skipping what is done.
plan_store_macos() {
  if [ -L "${nix_root}" ]; then
    die "${nix_root} is a symbolic link; remove it, and any line for it in ${synthetic_conf}, restart, then run this again"
  fi
  if [ "${daemon}" = yes ]; then
    store_owner=${root_uid}:${root_uid}
    store_owner_name=root
  else
    store_owner=$(id -u):$(id -g)
    store_owner_name=$(id -un)
  fi
  container=$(volume_field / APFSContainerReference) || die "could not find the APFS container of /"
  spec=$(fstab_nix_spec)
  store_plan=kept
  if [ "${daemon}" = yes ]; then
    # The daemon's store is always on the volume this installer records, so a
    # /nix set up some other way is not taken for it.
    if macos_volume_in_place; then
      check_volume_owner "${uuid}" recorded
      return 0
    fi
  else
    # A /nix set up some other way, with no line in fstab, is used as it is.
    if [ -z "${spec}" ] && [ -d "${nix_root}" ] && [ -w "${nix_root}" ]; then
      check_store_owner "${nix_root}"
      check_store_writable
      return 0
    fi
    if macos_store_ready; then
      check_store_owner "${nix_root}"
      check_store_writable
      return 0
    fi
  fi
  store_plan=setup
  say "Setting up ${nix_root} on an APFS volume of its own; this needs root"
  choose_volume
  check_nix_mounts_nothing_else
  claim=no
  if [ -n "${uuid}" ]; then
    check_volume_owner "${uuid}" "$(volume_record "${uuid}")"
  fi
}

apply_store_macos() {
  if [ "${store_plan}" != setup ]; then
    return 0
  fi
  setup_synthetic
  setup_volume
  mount_volume
  setup_mount
  if [ "${daemon}" != yes ]; then
    check_store_owner "${nix_root}"
    check_store_writable
  fi
}

setup_store_macos() {
  plan_store_macos
  apply_store_macos
}

# Sets uuids to the volumes this installer recorded for /nix, in its fstab
# line and its LaunchDaemon, that still exist, and dies unless each is one it
# created that holds this user's store or none. No volume is found by its
# name: one this installer has no record of may be a copy on another disk,
# or hold someone's data. Each is deleted by its UUID, which names one
# volume for good, where a device name such as disk3s7 is given again to
# another volume once this one is gone.
find_store_volume_macos() {
  container=$(volume_field / APFSContainerReference) || die "could not find the APFS container of /"
  recorded=
  spec=$(fstab_nix_spec)
  case ${spec} in
    '') ;;
    UUID=*) recorded=${spec#UUID=} ;;
    *) die "${fstab} mounts ${spec} at ${nix_root}, which this installer did not create; leaving everything in place" ;;
  esac
  if [ -f "${mount_plist}" ]; then
    mount_uuid=$(mount_plist_volume) || die "could not read ${mount_plist}"
    if [ "${mount_uuid}" != "${recorded}" ]; then
      recorded="${recorded} ${mount_uuid}"
    fi
  fi
  uuids=
  for recorded_uuid in ${recorded}; do
    check_uuid "${recorded_uuid}"
    if volume_field "${recorded_uuid}" VolumeName >/dev/null; then
      check_store_volume "${recorded_uuid}" "the record for ${nix_root} names"
      check_volume_owner "${recorded_uuid}" recorded
      uuids="${uuids} ${recorded_uuid}"
    fi
  done
}

remove_store_macos() {
  found=no
  if mount_loaded; then
    as_root "${launchctl}" bootout "system/${mount_label}" || die "could not unload ${mount_label}"
  fi
  if [ -f "${mount_plist}" ]; then
    as_root "${rm}" "${mount_plist}" || die "could not remove ${mount_plist}"
    say "Removed ${mount_plist}"
    found=yes
  fi
  for volume in ${uuids}; do
    mounted=$(volume_field "${volume}" MountPoint) || mounted=
    if [ -n "${mounted}" ]; then
      as_root "${diskutil}" unmount force "${mounted}" >&2 || die "could not unmount ${mounted}"
    fi
    as_root "${diskutil}" apfs deleteVolume "${volume}" >&2 || die "could not delete the volume ${volume}"
    say "Deleted the volume '${volume_label}' (${volume}), and the store in it"
    found=yes
  done
  case ${spec} in
    UUID=*)
      line=$(fstab_line "${spec#UUID=}")
      if grep -qxF -e "${line}" "${fstab}"; then
        edit_fstab remove "${line}"
        if [ ! -s "${fstab}" ]; then
          as_root "${rm}" "${fstab}" || die "could not remove the empty ${fstab}"
        fi
        found=yes
      fi
      ;;
  esac
  if [ "${found}" = yes ]; then
    remove_line_as_root "${synthetic_conf}" "${synthetic_line}"
    say "macOS removes the empty ${nix_root} at the next restart"
  else
    say "Found no store this installer set up"
  fi
  unrecorded=$(labeled_volumes) || exit 1
  if [ -n "${unrecorded}" ]; then
    say "A volume named '${volume_label}' in ${container} has no record from this installer, so it is left in place: ${unrecorded}"
    store_kept=yes
  fi
}

# ---------------------------------------------------------------------------
# What nova-nix keeps for this user
# ---------------------------------------------------------------------------
#
# Besides the store, nova-nix keeps its profiles in a state directory and the
# fetches and downloads it recorded in cache directories, in the places
# upstream Nix uses, so a real Nix install can hold the same places.
# --remove-store removes what it recorded and each profile link and generation
# that leads into the store, which are dead once it is gone. A link that leads
# anywhere else is left, and named.

# Prints a directory nova-nix finds as upstream Nix does: the value $2 of a
# NIX_ variable, else nix in the value $4 of an XDG_ one, else nix in $5 in the
# home directory. $1 and $3 are empty when their variable is not set, and a
# variable is taken as it is set, an empty one included. Prints nothing when
# that variable is not an absolute path, which names no one place. Trailing
# slashes are cut, since a path that ends in one names what a link there leads
# to, and not the link, to a test for a link and to rmdir alike.
nix_dir() {
  if [ -n "$1" ]; then
    nix_base=$2
    nix_nested=
  elif [ -n "$3" ]; then
    nix_base=$4
    nix_nested=/nix
  else
    nix_base=${HOME}
    nix_nested=/$5/nix
  fi
  case ${nix_base} in
    /*) ;;
    *) return 0 ;;
  esac
  while [ "${nix_base}" != "${nix_base%/}" ]; do
    nix_base=${nix_base%/}
  done
  nix_path=${nix_base}${nix_nested}
  printf '%s\n' "${nix_path:-/}"
}

# Prints the directory nova-nix keeps this user's profiles in: NIX_STATE_HOME,
# else XDG_STATE_HOME/nix, else ~/.local/state/nix.
state_dir() {
  nix_dir "${NIX_STATE_HOME+set}" "${NIX_STATE_HOME:-}" "${XDG_STATE_HOME+set}" "${XDG_STATE_HOME:-}" .local/state
}

# Prints the directory upstream Nix keeps its caches in, which holds the
# downloads nova-nix recorded: NIX_CACHE_HOME, else XDG_CACHE_HOME/nix, else
# ~/.cache/nix.
nix_cache_dir() {
  nix_dir "${NIX_CACHE_HOME+set}" "${NIX_CACHE_HOME:-}" "${XDG_CACHE_HOME+set}" "${XDG_CACHE_HOME:-}" .cache
}

# Prints the directory nova-nix keeps its recorded fetches in: nova-nix in the
# user cache directory, which is XDG_CACHE_HOME when that is an absolute path
# and ~/.cache otherwise.
cache_dir() {
  case ${XDG_CACHE_HOME:-} in
    /*) printf '%s\n' "${XDG_CACHE_HOME}/${cache_dir_name}" ;;
    *) printf '%s\n' "${HOME}/.cache/${cache_dir_name}" ;;
  esac
}

# Prints where the chain of links from $1 ends: the first path on it that is
# not a link, which need not exist. A relative target is taken from the
# directory of the link that holds it. Fails for a chain of more than
# max_link_hops links, or a link that cannot be read.
link_chain_end() {
  chain_at=$1
  hops=0
  while [ -L "${chain_at}" ]; do
    hops=$((hops + 1))
    [ "${hops}" -le "${max_link_hops}" ] || return 1
    hop_target=$(readlink "${chain_at}") || return 1
    case ${hop_target} in
      /*) chain_at=${hop_target} ;;
      *) chain_at=${chain_at%/*}/${hop_target} ;;
    esac
  done
  printf '%s\n' "${chain_at}"
}

# Whether path $1 is inside the store, spelled as nova-nix writes a store path
# in a link: the store, then a name. A path with a . or .. component is not,
# since it could lead out of it.
inside_store() {
  case $1 in
    */. | */.. | */./* | */../*) return 1 ;;
    "${store}"/?*) return 0 ;;
  esac
  return 1
}

# Whether $1 is a link whose chain of links ends inside the store.
leads_into_store() {
  [ -L "$1" ] || return 1
  link_end=$(link_chain_end "$1") || return 1
  inside_store "${link_end}"
}

# Removes each of the links $@ whose chain of links ends inside the store,
# never what one leads to, and says of each of the others that is there that it
# is left. Every chain is read before any link is removed, so that removing one
# does not cut the chain another follows: the links to remove are collected by
# taking each from the front of $@ and putting it back at the end when it goes.
# The lock file nova-nix leaves beside a profile goes with its link.
remove_links_into_store() {
  pending=$#
  while [ "${pending}" -gt 0 ]; do
    if leads_into_store "$1"; then
      set -- "$@" "$1"
    elif [ -e "$1" ] || [ -L "$1" ]; then
      say "Left $1 in place: it is not a link into ${store}"
    fi
    shift
    pending=$((pending - 1))
  done
  for link in "$@"; do
    rm -f "${link}" || die "could not remove ${link}"
    say "Removed ${link}"
    if [ -f "${link}.lock" ]; then
      rm -f "${link}.lock" || die "could not remove ${link}.lock"
      say "Removed ${link}.lock"
    fi
  done
}

# Removes the cache $1, when it is there. One that is a link is removed as the
# link, and what it leads to is left.
remove_cache() {
  if [ -e "$1" ] || [ -L "$1" ]; then
    rm -rf "$1" || die "could not remove $1"
    say "Removed $1"
  fi
}

# Removes each of the directories $@ once nothing is in it, each once and after
# the directories inside it, which have longer paths.
remove_empty_dirs() {
  [ "$#" -gt 0 ] || return 0
  tab=$(printf '\t')
  ordered=$(for dir in "$@"; do printf '%s\t%s\n' "${#dir}" "${dir}"; done | sort -u -t "${tab}" -k1,1nr -k2 | cut -f2-)
  while IFS= read -r dir; do
    remove_empty_dir "${dir}"
  done <<EOF
${ordered}
EOF
}

# Removes directory $1 once nothing is in it, and says when something is.
remove_empty_dir() {
  if [ ! -d "$1" ] || [ -L "$1" ]; then
    return 0
  fi
  if [ -n "$(find "$1/" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
    say "Left $1 in place: it holds more than nova-nix keeps there"
  else
    rmdir "$1" || die "could not remove $1"
    say "Removed $1"
  fi
}

# Removes the caches and the profiles nova-nix keeps for this user once the
# store is gone. Links into a store that is kept are not dead, and are the
# roots that keep what is in it: the path of the store is there, or, on macOS,
# a volume this installer has no record of was left and may hold a store that
# is not mounted, which no path shows (store_kept). The links are the default
# profile's, in the home directory and in the state directory, and each link in
# the profiles directory, dot entries included since nova-nix stages a new link
# under a dot name. That directory is not entered when it is itself a link.
remove_user_state() {
  if [ "${store_kept}" = yes ] || [ -e "${store}" ]; then
    say "Left nova-nix's profiles and caches in place: the store is kept"
    return 0
  fi
  remove_cache "$(cache_dir)"
  nix_cache=$(nix_cache_dir)
  if [ -z "${nix_cache}" ]; then
    say "Left the downloads nova-nix recorded in place: where it keeps them is not an absolute path"
  else
    remove_cache "${nix_cache}/${download_dir_name}"
  fi
  state=$(state_dir)
  if [ -z "${state}" ]; then
    say "Left nova-nix's profiles in place: where it keeps them is not an absolute path"
    set --
  else
    profiles=${state}/${profiles_dir}
    set -- "${HOME}/${profile_link}" "${state}/${default_profile}"
    if [ -d "${profiles}" ] && [ ! -L "${profiles}" ]; then
      for profile_entry in "${profiles}"/* "${profiles}"/.[!.]* "${profiles}"/..?*; do
        # A pattern that matches nothing stays as written, and is not a link.
        if [ -L "${profile_entry}" ]; then set -- "$@" "${profile_entry}"; fi
      done
    fi
    remove_links_into_store "$@"
    set -- "${profiles}" "${state}"
  fi
  remove_empty_dirs ${nix_cache:+"${nix_cache}"} "$@"
}

# ---------------------------------------------------------------------------
# The daemon: nova-nix for every user
# ---------------------------------------------------------------------------
#
# --daemon puts nova-nix in /nix/var/nova-nix, where only root can change it,
# and runs `nova-nix daemon` from there as a service of the machine. The store
# is the daemon's: /nix/store is root's, in the group nixbld whose members are
# the build users, which may add to it and remove only what is theirs. Every
# other user reaches the store through the daemon's socket, and a build the
# daemon runs for them runs as one of the build users, never as them or as
# root.
#
# What the machine holds is looked at first, and what that shows to be refused
# is refused before the first change. What this user could change until /nix is
# root's can only be judged once it is: where /nix, a directory the daemon keeps
# its state in or anything else in /nix outside the store is this user's, root
# takes it next, before anything is read from it to decide or given to anyone,
# and looks again at what only root can change. A refusal then leaves /nix
# root's with its record, and a run again, or the uninstall, goes on from there.
# Each change is one that a later run makes again or finds made, so a run that
# stops after the record is written is finished by running it again; one that is
# killed between giving /nix to root and writing the record is refused by the
# next, which says how to write the record. A failure does not undo the build
# users, the store's owner or the startup file lines, which are harmless and
# which a run again completes. It does undo the program: the previous one is put
# back with its service definition, and started if it was running, and disabled
# again if it was, when the record says this installer installed it; a program of
# no such record is removed. A daemon that does not answer a client, or does not
# stay up, is a failure, so a program that cannot run does not replace one that
# can. With the release, the service definition and the daemon as they should be,
# running it again leaves the program and the service as they are and does not
# start the daemon again.

# The path of the system tool $1, found in the directories root's tools are in,
# some of which a user's PATH leaves out. Root is given a tool by this path, so
# it never runs one that a user put on PATH.
tool_path() {
  for tool_dir in /usr/sbin /sbin /usr/bin /bin; do
    if [ -x "${tool_dir}/$1" ]; then
      printf '%s\n' "${tool_dir}/$1"
      return 0
    fi
  done
  return 1
}

# Sets the paths of the tools that make and remove accounts, run the service and
# check the archive root unpacks, or dies naming those this machine lacks.
# setfacl and getfacl are empty when the machine has none, which check_acl_tools
# says matters only when part of /nix could carry an entry this user put there.
find_linux_tools() {
  missing=
  groupadd=$(tool_path groupadd) || missing="${missing} groupadd"
  useradd=$(tool_path useradd) || missing="${missing} useradd"
  usermod=$(tool_path usermod) || missing="${missing} usermod"
  userdel=$(tool_path userdel) || missing="${missing} userdel"
  groupdel=$(tool_path groupdel) || missing="${missing} groupdel"
  systemctl=$(tool_path systemctl) || missing="${missing} systemctl"
  sha256sum=$(tool_path sha256sum) || missing="${missing} sha256sum"
  setfacl=$(tool_path setfacl) || setfacl=
  getfacl=$(tool_path getfacl) || getfacl=
  root_curl=$(tool_path curl) || root_curl=
  command -v getent >/dev/null 2>&1 || missing="${missing} getent"
  [ -z "${missing}" ] || die "the install needs${missing}, which this machine does not have"
}

# Dies unless the tools that make and remove the accounts and run the service
# are here.
check_daemon_tools() {
  case ${os} in
    linux) find_linux_tools ;;
    macos)
      [ -x "${dscl}" ] && [ -x "${dseditgroup}" ] \
        || die "the install needs ${dscl} and ${dseditgroup}, which this machine does not have"
      ;;
  esac
}

# Dies unless root has a curl to download nova-nix with, when the release is not
# in a folder --from names.
check_root_curl() {
  if [ -z "${from}" ] && [ ! -x "${root_curl}" ]; then
    die "the install has root download nova-nix, which needs curl in /usr/bin or /bin; install it, or give the release's folder with --from"
  fi
}

# Dies unless this machine can run the daemon.
check_daemon_platform() {
  case ${os} in
    linux)
      if [ ! -d /run/systemd/system ]; then
        die "the daemon runs as a systemd service, and this machine was not booted with systemd"
      fi
      check_daemon_tools
      if [ -r /sys/fs/selinux/enforce ] && [ "$(cat /sys/fs/selinux/enforce)" = 1 ]; then
        die "SELinux is enforcing on this machine, and the install writes no policy for the daemon; set it to permissive, or install nova-nix for one user"
      fi
      ;;
    macos) check_daemon_tools ;;
  esac
}

# Asks for the password once, before anything is downloaded, and dies when root
# is not to be had.
check_root_access() {
  as_root "${root_probe}" || die "the install needs root, and ${sudo} would not run a command as root"
  root_checked=yes
}

# ---------------------------------------------------------------------------
# The build users
# ---------------------------------------------------------------------------
#
# The group nixbld and the users nixbld1 to nixbld32 in it, as upstream's
# installer makes them. nova-nix takes a build user from the members the
# group lists, so each user is a member as well as having the group as its
# primary group. An account is this installer's when its name, its id, its group
# and the note it carries are the ones made here, and an account or a group of
# these names or ids that is anything else is refused, since a build would run
# as it.

build_user_name() { printf '%s%s\n' "${build_user_prefix}" "$1"; }
build_user_uid() { printf '%s\n' "$((build_first_uid + $1 - 1))"; }
build_user_note() { printf 'nova-nix build user %s\n' "$1"; }

# Whether $1 names one of the build users.
is_build_user_name() {
  case $1 in
    "${build_user_prefix}"*) ;;
    *) return 1 ;;
  esac
  build_number=${1#"${build_user_prefix}"}
  case ${build_number} in
    '' | 0* | *[!0-9]*) return 1 ;;
  esac
  [ "${build_number}" -le "${build_user_count}" ]
}

# Prints attribute $3 of the record $2 of kind $1, Users or Groups, in macOS's
# local directory, or fails when there is none.
dscl_value() {
  "${dscl}" -plist . -read "/$1/$2" "$3" 2>/dev/null | "${plutil}" -extract "dsAttrTypeStandard:$3.0" raw -o - - 2>/dev/null
}

# Prints the name of the record of kind $1 whose attribute $2 is $3, or nothing.
dscl_search() {
  "${dscl}" . -search "/$1" "$2" "$3" 2>/dev/null | awk -F'\t' 'NF >= 2 { print $1; exit }'
}

# Sets account_name, account_uid, account_gid and account_note to what the user
# database holds for the account named or numbered $1, and leaves account_name
# empty when it holds none. On macOS the note is the real name, and an account
# whose record is partly made has no id or no group.
read_account() {
  account_name=
  account_uid=
  account_gid=
  account_note=
  case ${os} in
    linux)
      entry=$(getent passwd "$1") || return 0
      IFS=: read -r account_name _ account_uid account_gid account_note _ <<EOF
${entry}
EOF
      ;;
    macos)
      case $1 in
        '' | *[!0-9]*)
          if "${dscl}" . -read "/Users/$1" RecordName >/dev/null 2>&1; then
            account_name=$1
            account_uid=$(dscl_value Users "$1" UniqueID) || account_uid=
            account_gid=$(dscl_value Users "$1" PrimaryGroupID) || account_gid=
            account_note=$(dscl_value Users "$1" RealName) || account_note=
          fi
          ;;
        *) account_name=$(dscl_search Users UniqueID "$1") || account_name= ;;
      esac
      ;;
  esac
}

# Sets group_name, group_gid and group_members, the members as words, to what
# the group database holds for the group named or numbered $1, and leaves
# group_name empty when it holds none.
read_group() {
  group_name=
  group_gid=
  group_members=
  case ${os} in
    linux)
      entry=$(getent group "$1") || return 0
      IFS=: read -r group_name _ group_gid members <<EOF
${entry}
EOF
      group_members=$(printf '%s' "${members}" | tr ',' ' ')
      ;;
    macos)
      case $1 in
        '' | *[!0-9]*)
          if "${dscl}" . -read "/Groups/$1" RecordName >/dev/null 2>&1; then
            group_name=$1
            group_gid=$(dscl_value Groups "$1" PrimaryGroupID) || group_gid=
            group_members=$("${dscl}" . -read "/Groups/$1" GroupMembership 2>/dev/null | sed -n 's/^GroupMembership: *//p') || group_members=
          fi
          ;;
        *) group_name=$(dscl_search Groups PrimaryGroupID "$1") || group_name= ;;
      esac
      ;;
  esac
}

# Dies unless the group nixbld is absent or this installer's, and sets
# group_name to its name when it is there.
check_build_group() {
  read_group "${build_group}"
  if [ -n "${group_name}" ]; then
    if [ "${group_gid}" != "${build_gid}" ]; then
      die "the group ${build_group} exists with gid ${group_gid}, and this installer makes it gid ${build_gid}; leaving everything in place"
    fi
    for member in ${group_members}; do
      is_build_user_name "${member}" \
        || die "the group ${build_group} lists ${member}, which this installer did not add to it; leaving everything in place"
    done
  else
    read_group "${build_gid}"
    if [ -n "${group_name}" ]; then
      die "gid ${build_gid} belongs to ${group_name}, so the group ${build_group} cannot have it; leaving everything in place"
    fi
  fi
}

# Whether the account read last is the build user numbered $1 as this installer
# makes it. On macOS the record is made an attribute at a time, the note first,
# so one that holds the note and lacks an id or a group is this installer's,
# unfinished.
account_is_ours() {
  case ${os} in
    linux)
      [ "${account_note}" = "$(build_user_note "$1")" ] \
        && [ "${account_uid}" = "$(build_user_uid "$1")" ] \
        && [ "${account_gid}" = "${build_gid}" ]
      ;;
    macos)
      [ "${account_note}" = "$(build_user_note "$1")" ] \
        && { [ -z "${account_uid}" ] || [ "${account_uid}" = "$(build_user_uid "$1")" ]; } \
        && { [ -z "${account_gid}" ] || [ "${account_gid}" = "${build_gid}" ]; }
      ;;
  esac
}

# Whether the account read last lacks an id or a group, as a record left
# unfinished does.
account_incomplete() { [ -z "${account_uid}" ] || [ -z "${account_gid}" ]; }

# Dies unless the build user numbered $1 is absent, with its uid free, or this
# installer's, and sets account_name to its name when it is there.
check_build_user() {
  build_name=$(build_user_name "$1")
  build_uid=$(build_user_uid "$1")
  read_account "${build_name}"
  if [ -n "${account_name}" ]; then
    account_is_ours "$1" \
      || die "the user ${build_name} exists, and this installer did not make it: it is not uid ${build_uid} in the group ${build_group} noted '$(build_user_note "$1")'; leaving everything in place"
  else
    read_account "${build_uid}"
    if [ -n "${account_name}" ]; then
      die "uid ${build_uid} belongs to ${account_name}, so the build user ${build_name} cannot have it; leaving everything in place"
    fi
  fi
}

check_build_accounts() {
  check_build_group
  number=1
  while [ "${number}" -le "${build_user_count}" ]; do
    check_build_user "${number}"
    number=$((number + 1))
  done
}

create_build_group() {
  case ${os} in
    linux)
      as_root "${groupadd}" --system --gid "${build_gid}" "${build_group}" \
        || die "could not make the group ${build_group}"
      ;;
    macos)
      as_root "${dseditgroup}" -o create -r 'nova-nix build users' -i "${build_gid}" "${build_group}" \
        || die "could not make the group ${build_group}"
      ;;
  esac
}

# Makes build user $1, with no home, no shell to log in with and no password.
# On Linux it is made a member of the group, as the group lists it, and
# listed says so. On macOS its record is made an attribute at a time: the note
# first, which marks it as this installer's if the run stops before the rest, and
# the ids last, so that a record that has them is whole. Making it again sets
# each attribute again.
create_build_user() {
  case ${os} in
    linux)
      as_root "${useradd}" --system --no-user-group --uid "$(build_user_uid "$1")" \
        --gid "${build_group}" --groups "${build_group}" --home-dir /var/empty \
        --shell /sbin/nologin --comment "$(build_user_note "$1")" --password '!' \
        "$(build_user_name "$1")" \
        || die "could not make the build user $(build_user_name "$1")"
      listed="${listed} $(build_user_name "$1")"
      ;;
    macos)
      record=/Users/$(build_user_name "$1")
      for attribute_value in "RealName:$(build_user_note "$1")" IsHidden:1 NFSHomeDirectory:/var/empty \
        UserShell:/sbin/nologin "PrimaryGroupID:${build_gid}" "UniqueID:$(build_user_uid "$1")"; do
        as_root "${dscl}" . -create "${record}" "${attribute_value%%:*}" "${attribute_value#*:}" \
          || die "could not make the build user $(build_user_name "$1")"
      done
      ;;
  esac
}

# Makes the user $1 a member of the group, which it lists.
add_to_build_group() {
  case ${os} in
    linux)
      as_root "${usermod}" --append --groups "${build_group}" "$1" \
        || die "could not add $1 to the group ${build_group}"
      ;;
    macos)
      as_root "${dseditgroup}" -o edit -t user -a "$1" "${build_group}" \
        || die "could not add $1 to the group ${build_group}"
      ;;
  esac
}

# Makes the group and the users that are missing, and adds to the group the
# users of this installer's that it does not list. The checks run again, since
# they are what tell what is missing.
make_build_accounts() {
  say "Making the group ${build_group} and the build users $(build_user_name 1) to $(build_user_name "${build_user_count}"); this needs root"
  check_build_group
  if [ -z "${group_name}" ]; then
    create_build_group
  fi
  read_group "${build_group}"
  listed=${group_members}
  number=1
  while [ "${number}" -le "${build_user_count}" ]; do
    check_build_user "${number}"
    if [ -z "${account_name}" ] || account_incomplete; then
      create_build_user "${number}"
    fi
    case " ${listed} " in
      *" $(build_user_name "${number}") "*) ;;
      *) add_to_build_group "$(build_user_name "${number}")" ;;
    esac
    number=$((number + 1))
  done
}

# ---------------------------------------------------------------------------
# The system's configuration
# ---------------------------------------------------------------------------
#
# nova-nix's daemon reads /etc/nix/nix.conf, then /etc/xdg/nix/nix.conf and
# nix/nix.conf in root's own .config, each overriding what the one before sets,
# and as root defaults the build users' group to nixbld and the trusted users to
# root, so the install writes no file there. A file that is there is read as
# root's, as is each file it includes, so each must be a plain file that root
# alone can change, in directories that root alone can change, and none may name
# another group of build users, which the accounts made here would not be in.

# Runs "$@" as root once root access has been checked, and as this user before.
# A directory of root's can be closed to this user, as root's home is, and root
# sees all of it; before root access is checked, only what any user can see is
# looked at.
root_view() {
  if [ "${root_checked}" = yes ]; then
    as_root "$@"
  else
    "$@"
  fi
}

# Whether the path $1 is of the find type $2 (f, d or l), not following a link.
view_is() {
  [ -n "$(root_view "${find}" "$1" -maxdepth 0 -type "$2" -print 2>/dev/null)" ]
}

# Whether the path $1 is a directory, or a link to one.
view_is_dir() {
  [ -n "$(root_view "${find}" -L "$1" -maxdepth 0 -type d -print 2>/dev/null)" ]
}

# Whether anything is at the path $1, a link to nothing included.
view_exists() {
  [ -n "$(root_view "${find}" "$1" -maxdepth 0 -print 2>/dev/null)" ]
}

# Prints $1 when an account other than root can change it, following a link
# there, and nothing when only root can.
changeable_by_others() {
  root_view "${find}" -L "$1" -prune \( ! -user "${root_uid}" -o -perm -0020 -o -perm -0002 \) -print
}

# Whether the file $1 is one that root alone can change and that root alone can
# change the way to: it is not a link, it is root's and no one else's to write,
# and no directory on the way to it, as it is spelled and as it resolves, is
# anyone else's to change.
root_alone_conf() {
  root_alone_file "$1" || return 1
  others=$(changeable_by_others "$1") || return 1
  [ -z "${others}" ]
}

# Prints the path of the file that the include of $2 names in the file in
# directory $1: a name that does not start with a slash is under $1, and a . and
# a .. in the path are collapsed in the name alone, without looking at the
# links, as nova-nix does.
conf_include_path() {
  case $2 in
    /*) joined=$2 ;;
    *) joined=$1/$2 ;;
  esac
  printf '%s\n' "${joined}" | awk '{
    count = split($0, parts, "/")
    depth = 0
    for (at = 1; at <= count; at++) {
      if (parts[at] == "" || parts[at] == ".") continue
      if (parts[at] == "..") { if (depth > 0) depth--; continue }
      kept[++depth] = parts[at]
    }
    out = ""
    for (at = 1; at <= depth; at++) out = out "/" kept[at]
    print (out == "" ? "/" : out)
  }'
}

# Prints what the daemon reads from the settings file $1, in the order it reads
# it, one item to a line, its fields separated by tabs: "set", a setting's name
# and its value; or "error" and why the daemon would refuse the file, or why it
# cannot be trusted. The words of a line are separated by spaces, tabs and
# returns, a # ends a line, and a setting is "name = value". A file that
# "include FILE" or "!include FILE" names is read at that line, a name that does
# not start with a slash being under the directory of the file that names it;
# "include" fails when the file cannot be read, "!include" goes on without it,
# and a file that includes one being read is refused. $2 lists the files being
# read, one to a line, the outermost first. A file read for the daemon must be
# a plain file that root alone can change, in directories that root alone can
# change, and so must the nearest directory there is where a "!include" names a
# file that is not there, which could be made. A setting's item is "set", its
# name, the file it is in and its value, which may be empty and so comes last.
conf_stream() {
  conf_file=$1
  conf_chain=$2
  conf_dir=${conf_file%/*}
  if ! root_alone_conf "${conf_file}"; then
    printf 'error\t%s is not root'\''s alone (it is a link, or an account other than root can change it or a directory on the way to it), so accounts other than root can change what the daemon reads\t\n' "${conf_file}"
    return 0
  fi
  if ! conf_text=$(root_view "${cat}" "${conf_file}"); then
    printf 'error\tcannot read %s\t\n' "${conf_file}"
    return 0
  fi
  conf_items=$(printf '%s\n' "${conf_text}" | awk '{
    sub(/#.*/, "")
    gsub(/[\t\r]/, " ")
    if (NF == 0) next
    if ($1 == "include" || $1 == "!include") {
      if (NF == 2) { print ($1 == "include" ? "include" : "optional") "\t" $2 "\t"; next }
      print "error\tsyntax error in a configuration line\t"; next
    }
    if (NF >= 2 && $2 == "=") {
      value = $3
      for (field = 4; field <= NF; field++) value = value " " $field
      print "set\t" $1 "\t" value; next
    }
    print "error\tsyntax error in a configuration line\t"
  }') || {
    printf 'error\tcannot read %s\t\n' "${conf_file}"
    return 0
  }
  tab=$(printf '\t')
  while IFS="${tab}" read -r item_kind item_a item_b; do
    case ${item_kind} in
      set) printf 'set\t%s\t%s\t%s\n' "${item_a}" "${conf_file}" "${item_b}" ;;
      error) printf 'error\t%s: %s\t\n' "${conf_file}" "${item_a}" ;;
      include | optional)
        target=$(conf_include_path "${conf_dir:-/}" "${item_a}")
        case "
${conf_chain}
" in
          *"
${target}
"*)
            printf 'error\t%s includes %s, which is being read already\t\n' "${conf_file}" "${target}"
            continue
            ;;
        esac
        if view_exists "${target}"; then
          (conf_stream "${target}" "${conf_chain}
${target}")
        elif [ "${item_kind}" = include ]; then
          printf 'error\t%s includes %s, which cannot be read\t\n' "${conf_file}" "${target}"
        elif ! conf_absent_alone "${target}"; then
          printf 'error\t%s may include %s, which an account other than root can make\t\n' "${conf_file}" "${target}"
        fi
        ;;
    esac
  done <<EOF
${conf_items}
EOF
}

# Whether root alone could make the file $1, which is not there: the nearest
# thing there is on the way to it, a dangling link included, is a directory, and
# one that root alone can change, as is each above it. A link there that leads to
# nothing is not passed over, since whoever can make what it names makes the
# place the file would be in.
conf_absent_alone() {
  absent_dir=${1%/*}
  while [ -n "${absent_dir}" ] && ! view_exists "${absent_dir}"; do
    absent_dir=${absent_dir%/*}
  done
  view_is_dir "${absent_dir:-/}" && root_alone_dir "${absent_dir:-/}"
}

# Prints what the daemon reads from the file $1 as conf_stream does, or an error
# item when the file is not there and an account other than root could make it.
conf_location() {
  if view_exists "$1"; then
    conf_stream "$1" "$1"
  elif ! conf_absent_alone "$1"; then
    printf 'error\t%s is not there, and an account other than root could make it, which the daemon would then read\t\n' "$1"
  fi
}

# Dies when what the daemon reads is not root's alone, or sets build-users-group
# to another group than the one the build users are in. The files are those the
# daemon reads with no environment set: the system's, the machine-wide one under
# /etc/xdg and root's own, the last of which wins, as it does there.
check_system_config() {
  root_home=~root
  conf_settings=$(
    for conf in /etc/nix/nix.conf /etc/xdg/nix/nix.conf "${root_home}/.config/nix/nix.conf"; do
      conf_location "${conf}"
    done
  )
  conf_group_set=no
  conf_group=
  conf_group_file=
  tab=$(printf '\t')
  while IFS="${tab}" read -r item_kind item_a item_b item_c; do
    case ${item_kind} in
      error) die "${item_a}; leaving it in place" ;;
      set)
        if [ "${item_a}" = build-users-group ]; then
          conf_group_set=yes
          conf_group_file=${item_b}
          conf_group=${item_c}
        fi
        ;;
    esac
  done <<EOF
${conf_settings}
EOF
  if [ "${conf_group_set}" = yes ] && [ "${conf_group}" != "${build_group}" ]; then
    die "${conf_group_file} sets build-users-group to '${conf_group}', and the build users here are in ${build_group}; set it to ${build_group} or remove it, then run this again"
  fi
}

# ---------------------------------------------------------------------------
# The store, for the daemon
# ---------------------------------------------------------------------------
#
# The store is the daemon's when /nix is root's, /nix/store is root's in the
# build users' group, and everything in it is root's or a build user's, and,
# outside a build's own directories, none of it can be written by everyone. The
# build users can add to the store and remove from it only what they added. A
# store that is this user's, as a single-user
# install leaves it, is given to root, and so is one that a run of this
# installer stopped partway through giving, which its record says. One that is
# root's and empty, or none, is made. A root's /nix that holds more is taken over
# only when it is shown to be this installer's: it holds its record, or the
# machine holds the service, the program or a build user that only this
# installer makes. Another account's is refused, as it is for a single-user
# install. Whatever the store is, the directories the daemon keeps its socket and
# its pool of build users in must be root's, since a user who could change them
# could stand in for the daemon.
#
# The same holds for everything else in /nix outside the store, the state the
# daemon reads and runs as root: it is root's and closed afterwards, and a link,
# a socket or a pipe of this user's, another account's entry or a mount that
# another account made in /nix is refused. In a store that is not root's yet, a
# file that sets a user or group id and is not this user's is refused, and so, in
# the first look at it, is a root's file that has another name, a hard link,
# which the take would otherwise serve to every account. The take gives to root
# what this user owns, and then closes the modes of what root owns, but not those
# of a file with more than one name, which may be a file of the system's. Its
# ACL entries are cleared like any other file's, since an ACL belongs to the
# file and not to a name.
#
# Until /nix and those directories are root's, this user can replace what is in
# them with a link or a program of their own, so /nix and the directories are
# looked at twice: once to refuse what cannot be taken, which changes nothing,
# and again once freeze_nix has made them root's, which is the look that counts.
# What is given to root loses its ACL entries, which stay when the owner changes
# and, on a directory this user owned, can let this user go on changing what root
# keeps in it, and is looked at again afterwards for anything that came into it in
# the meantime. The store is given to root after that second look, and looked at
# once more afterwards.

# Dies unless the store in directory $1, which holds a store, is the daemon's or
# is on its way to being. The owner of $1 is in owner. A build's own directories,
# in the store's state directory, are not looked into for who can change them: a
# build that ended badly leaves them for the next build of its derivation to
# clear, and the sandbox's /tmp in one is open to everyone.
check_daemon_store_tree() {
  case ${owner} in
    "${root_uid}" | "$(id -u)") ;;
    *) die "${root_shown} belongs to uid ${owner}, not to root or $(id -un), so the store in it is another account's; leaving it in place" ;;
  esac
  [ -d "$1/store" ] || die "${store_shown} is not a directory; leaving it in place"
  found=$(find "$1/" -prune \( -perm -0020 -o -perm -0002 \) -print) \
    || die "cannot read ${root_shown}; leaving it in place"
  [ -z "${found}" ] || die "accounts other than its owner can change ${root_shown}; leaving it in place"
  found=$(find "$1/store/" -prune -perm -0002 -print) || die "cannot read ${store_shown}; leaving it in place"
  [ -z "${found}" ] || die "everyone can change ${store_shown}; leaving it in place"
  found=$(first_store_offender "$1/store" "$(id -u)") \
    || die "cannot read all of ${store_shown}, so whose it is and who can change it cannot be told; leaving it in place"
  [ -z "${found}" ] || die "${store_shown}${found#"$1/store"} belongs to an account that is neither root, $(id -un) nor a build user, or everyone can change it, so the store is not the daemon's alone; leaving it in place"
}

# Prints the first entry of the store $1 that is neither root's, nor the user
# $2's, nor a build user's, or that everyone can change and is not a link, and
# nothing when there is none. Fails when part of the store cannot be read. What a
# build is running in, under the store's state directory, is left out, as it is
# for check_daemon_store_tree.
first_store_offender() {
  as_root "${find}" "$1" -path "$1/.nova-nix/builds/*" -prune -o \
    \( \( ! -user "${root_uid}" ! -user "$2" ! \( -uid +"${uid_above}" -uid -"${uid_below}" \) \) \
    -o \( ! -type l -perm -0002 \) \) -print -quit
}

# Prints the first entry in directory $1, the store and the state outside it, that
# is a way for this user to put a file of the system's in what root is given, and
# nothing when there is none: a file that sets a user or group id and is not the
# user $2's, which is a hard link to a program such as sudo, and, when $3 is yes,
# a file that root owns and has another name, as a hard link makes it. Only the
# first look takes the second, since a store that was given to root and has gone
# through a run that stopped holds hard links that builds made, which root owns.
# The take changes the owner and the mode of no file that has more than one name
# but the user's own, so a hard link to a file of the system's keeps both; it
# does clear the ACL entries of every file it passes, that one's included, since
# an ACL belongs to the file and not to a name. This refuses what is there when
# it looks, since a hard link to a file only root can read would be served to
# every account as store content. The builds under the store's state directory
# are looked into. Fails when part of it cannot be read.
first_hazard() {
  if [ "$3" = yes ]; then
    find_nix "$1" \( \( \( -perm -4000 -o -perm -2000 \) ! -user "$2" \) \
      -o \( ! -type d -links +1 -user "${root_uid}" \) \) -print -quit
  else
    find_nix "$1" \( \( -perm -4000 -o -perm -2000 \) ! -user "$2" \) -print -quit
  fi
}

# Runs find as root over what is in directory $1 with the arguments after it, as
# an expression that follows its own prunes: on macOS it does not look into the
# directories the system keeps in a volume for itself, when they are root's. The
# arguments print what they find.
find_nix() {
  search_root=$1
  shift
  case ${os} in
    macos)
      as_root "${find}" "${search_root}" -mindepth 1 \
        \( -type d -user "${root_uid}" \( -path "${search_root}/.fseventsd" -o -path "${search_root}/.Trashes" \
        -o -path "${search_root}/.Spotlight-V100" -o -path "${search_root}/.TemporaryItems" \) \) -prune -o "$@"
      ;;
    *) as_root "${find}" "${search_root}" -mindepth 1 "$@" ;;
  esac
}

# Runs find as root over what is in directory $1 but the store, as find_nix does.
# The state is what the daemon reads and runs as root, outside the store.
state_find() {
  state_root=$1
  shift
  find_nix "${state_root}" -path "${state_root}/store" -prune -o "$@"
}

# Prints the first entry of the state in directory $1 that neither root nor the
# user $2 owns, or that is not a file or a directory and is not root's, which
# are the only kinds the take gives to root: a link, a socket or a pipe of this
# user's is somewhere root would be led to or could be answered from. Nothing
# when there is none. What is in the directories of the daemon's socket and its
# pool of build users is left out, since a single-user daemon of this user's
# leaves a socket there, and the install removes what is not root's in them.
# Fails when part of it cannot be read.
first_state_foreign() {
  state_find "$1" \( -path "$1/${socket_rel}/*" -o -path "$1/${pool_rel}/*" \) -prune -o \
    \( \( ! -user "${root_uid}" ! -user "$2" \) \
    -o \( ! -user "${root_uid}" ! -type f ! -type d \) \) -print -quit
}

# Prints the first mount point that is directory $1 or is inside it and that an
# account other than root can make, and nothing when there is none. Such a mount
# shows what its maker chooses, so one over the store or the daemon's
# directories could show root's tools files of its own, and its maker can detach
# it and attach it again after the install looked. On Linux those are the FUSE
# mounts, of type fuse or fuse.NAME in the mount table. On macOS the mount table
# names the account that mounted a filesystem, as "mounted by NAME" among its
# options, unless root did, so those are the mounts of any account but root and
# the macfuse and osxfuse mounts. A mount of another filesystem that root made,
# for the store or for /nix/var, is the machine's own and is left. Fails when
# the table cannot be read.
first_other_mount() {
  case ${os} in
    linux)
      awk -v root="$1" '$5 == root || index($5, root "/") == 1 {
        for (field = 7; field <= NF && $field != "-"; field++) { }
        if ($(field + 1) == "fuse" || $(field + 1) ~ /^fuse\./) { print $5; exit }
      }' /proc/self/mountinfo
      ;;
    macos)
      /sbin/mount | awk -v root="$1" '{
        if (!match($0, / \([^(]*\)$/)) next
        head = substr($0, 1, RSTART - 1)
        listed = substr($0, RSTART + 2, RLENGTH - 3)
        at = index(head, " on " root "/")
        if (at > 0) mounted = substr(head, at + 4)
        else if (substr(head, length(head) - length(root) - 3) == " on " root) mounted = root
        else next
        count = split(listed, options, ",")
        user = ""
        for (item = 2; item <= count; item++) {
          sub(/^ +/, "", options[item])
          if (index(options[item], "mounted by ") == 1) user = substr(options[item], 12)
        }
        if (options[1] == "macfuse" || options[1] == "osxfuse" || (user != "" && user != "root")) {
          print mounted
          exit
        }
      }'
      ;;
  esac
}

# Dies when directory $1, or a directory inside it, is a mount that an account
# other than root can make.
check_mounts() {
  mounted=$(first_other_mount "$1") || die "cannot read the table of mounts"
  [ -z "${mounted}" ] || die "${mounted} is a mount that an account other than root made or can make (a FUSE mount, or on macOS one mounted by another account), so it shows what that account chooses, not what ${root_shown} holds, and that account can detach it and attach it again; unmount it, then run this again"
}

# Dies when something in directory $1, which holds the store and the state the
# daemon reads and runs as root, is a mount another account made, or is a link, another account's
# or a hard link to a file of the system's, which the take would not make the
# daemon's to serve. The state is what is in /nix outside the store.
check_state_tree() {
  check_mounts "$1"
  found=$(first_state_foreign "$1" "$(id -u)") \
    || die "cannot read all of ${root_shown}, so whose it is cannot be told; leaving it in place"
  [ -z "${found}" ] || die "${root_shown}${found#"$1"} is neither root's nor $(id -un)'s, or is $(id -un)'s and is a link or another kind that is not a file or a directory, so it is not this installer's to take over; leaving it in place"
  if [ "$(record_state_in "$1")" != "${state_installed}" ]; then
    found=$(first_hazard "$1" "$(id -u)" "${hazard_links}") \
      || die "cannot read all of ${root_shown}, so what is in it cannot be told; leaving it in place"
    [ -z "${found}" ] || die "${root_shown}${found#"$1"} sets a user or group id and is not $(id -un)'s, or is root's and has more than one name, as a hard link to a file of the system's has, so the daemon could serve what is not the store's; remove it, then run this again"
  fi
}

# Dies when a directory the daemon keeps its state in, under directory $1, is a
# link or is not a directory, can be changed by an account other than its owner,
# or has an owner that is neither root nor this user. A directory of this user's
# is left from a single-user install's daemon, or from a run that stopped before
# giving it to root, and is given to root with the store; user_owned says so.
check_daemon_dirs() {
  for rel in ${daemon_dirs}; do
    dir=$1/${rel}
    if [ -L "${dir}" ]; then
      die "${nix_root}/${rel} is a symbolic link; leaving it in place"
    fi
    [ -e "${dir}" ] || continue
    [ -d "${dir}" ] || die "${nix_root}/${rel} is not a directory; leaving it in place"
    found=$(find "${dir}/" -prune \( -perm -0020 -o -perm -0002 \) -print) \
      || die "cannot read ${nix_root}/${rel}; leaving it in place"
    [ -z "${found}" ] || die "accounts other than its owner can change ${nix_root}/${rel}; leaving it in place"
    dir_owner=$(owner_of "${dir}") || die "cannot read the owner of ${nix_root}/${rel}; leaving it in place"
    case ${dir_owner} in
      "${root_uid}") ;;
      "$(id -u)") user_owned=yes ;;
      *) die "${nix_root}/${rel} belongs to uid ${dir_owner}, not to root or $(id -un); leaving it in place" ;;
    esac
  done
}

# Whether the machine holds something only this installer makes: the service
# definition, the program under directory $1 as a nova-nix install of root's, or
# a build user with this installer's note. An empty group of build users is not
# enough, since upstream Nix's installer makes it too, and neither is a line in a
# startup file or a PATH file.
own_install_trace() {
  if [ -f "${service_file}" ] && [ ! -L "${service_file}" ]; then
    return 0
  fi
  if [ -d "$1/var/nova-nix" ] && [ ! -L "$1/var/nova-nix" ] \
    && [ "$(owner_of "$1/var/nova-nix")" = "${root_uid}" ] && [ -f "$1/var/nova-nix/bin/nova-nix" ]; then
    return 0
  fi
  number=1
  while [ "${number}" -le "${build_user_count}" ]; do
    read_account "$(build_user_name "${number}")"
    if [ -n "${account_name}" ] && account_is_ours "${number}"; then
      return 0
    fi
    number=$((number + 1))
  done
  return 1
}

# Whether directory $1, which is root's, is this installer's to take over: it
# holds the record, or it holds nothing (on a volume, nothing but what the system
# puts at a volume's root), or $3 names the volume the installer's fstab line or
# LaunchDaemon records and $2 says so, or own_install_trace finds something only
# this installer makes. A root's directory that is none of these may be another
# tool's store, and is left as it is.
nix_is_ours() {
  if daemon_recorded_in "$1"; then
    return 0
  fi
  if [ -n "${3:-}" ] && [ "${2:-}" = recorded ]; then
    return 0
  fi
  if (check_root_unclaimed "$1") >/dev/null 2>&1; then
    return 0
  fi
  own_install_trace "$1"
}

# Sets acl_scan to yes when an ACL entry could be on what is given to root in
# directory $1: part of it is this user's, or an earlier run that took it did not
# finish, which its record says, or it holds a store its record does not say is
# the daemon's.
note_acl_scan() {
  acl_scan=no
  if [ "${user_owned}" = yes ]; then
    acl_scan=yes
  elif [ "$(record_state_in "$1")" != "${state_installed}" ] && { [ -e "$1/store" ] || daemon_recorded_in "$1"; }; then
    acl_scan=yes
  fi
}

# Dies when directory $1, which is root's, is not this installer's to take over,
# as nix_is_ours says, unless this user is root, whose own directory it is. $2 and
# $3 are those of nix_is_ours, and root_shown names the directory. The message
# says what to do about each way a directory can come to be root's.
check_nix_adopted() {
  if [ "$(id -u)" != "${root_uid}" ] && ! nix_is_ours "$1" "$2" "$3"; then
    if [ -n "$3" ]; then
      remedy="if it is not another tool's, remove the volume, then run this again"
    else
      remedy="if another tool made it, leave it as it is; if an earlier run of this installer made it root's and stopped before it wrote its record, write the record with: sudo sh -c 'rm -rf $1/${daemon_record_name}; echo state=converting > $1/${daemon_record_name}', which replaces whatever is at that name, then run this again"
    fi
    die "${root_shown} belongs to uid ${root_uid} and holds more than an empty directory, and this installer has no record of it, so it is not taken over; leaving it in place; ${remedy}"
  fi
}

# Dies when what is at the record's name in directory $1 is neither a file nor a
# link, a directory for one. write_daemon_record would remove it as root, so it
# is looked for before /nix is given to root, while the name is still this user's
# to fill, and the refusal gives the command that removes it.
check_record_path() {
  if { [ -e "$1/${daemon_record_name}" ] || [ -L "$1/${daemon_record_name}" ]; } \
    && [ ! -f "$1/${daemon_record_name}" ] && [ ! -L "$1/${daemon_record_name}" ]; then
    die "$1/${daemon_record_name} is not a file, so the installer cannot record in it that it made $1 root's; remove it with: sudo rm -rf '$1/${daemon_record_name}', then run this again"
  fi
}

# Dies unless the store in directory $1 can be the daemon's, and sets convert=yes
# when the store is not recorded as the daemon's, so that what is in it is given
# to root and cleared of ACL entries again, and user_owned=yes when this user
# owns $1 or a directory the daemon keeps its state in, which are given to root
# too. $2 and $3 are those of check_store_owner, which decides a directory that
# holds no store.
check_daemon_store() {
  convert=no
  user_owned=no
  name_store "$1" "${3:-}"
  [ -d "$1" ] || die "${root_shown} is not a directory; leaving it in place"
  check_record_path "$1"
  owner=$(owner_of "$1") || die "cannot read the owner of ${root_shown}, so whose store it holds cannot be told; leaving it in place"
  recorded_state=$(record_state_in "$1")
  if [ -z "${hazard_links}" ]; then
    if [ -z "${recorded_state}" ]; then hazard_links=yes; else hazard_links=no; fi
  fi
  if [ "${owner}" != "${root_uid}" ]; then
    user_owned=yes
  else
    check_nix_adopted "$1" "${2:-}" "${3:-}"
  fi
  if [ -L "$1/store" ]; then
    die "${store_shown} is a symbolic link; leaving it in place"
  fi
  if [ -e "$1/store" ]; then
    check_daemon_store_tree "$1"
    if [ "${recorded_state}" != "${state_installed}" ]; then
      convert=yes
    fi
  elif [ "${owner}" != "${root_uid}" ] || [ -z "${recorded_state}" ]; then
    check_store_owner "$1" "${2:-}" "${3:-}"
  fi
  check_daemon_dirs "$1"
  check_state_tree "$1"
  note_acl_scan "$1"
}

# Dies when ACL entries are to be looked for and this machine has no tool to find
# and clear them. On Linux they are getfacl and setfacl, from the acl package;
# macOS has its own.
check_acl_tools() {
  if [ "${os}" = linux ] && [ "${acl_scan}" = yes ] && { [ -z "${setfacl}" ] || [ -z "${getfacl}" ]; }; then
    die "part of ${nix_root} may carry an ACL entry that $(id -un) put there, which would stay once the install gives it to root; finding and clearing one needs getfacl and setfacl, which this machine does not have; install the acl package, then run this again"
  fi
}

plan_store_linux() {
  convert=no
  user_owned=no
  acl_scan=no
  if [ -L "${nix_root}" ]; then
    die "${nix_root} is a symbolic link; leaving it in place"
  fi
  if [ -e "${nix_root}" ]; then
    check_daemon_store "${nix_root}" recorded
  fi
}

# Dies when $1 is a link or is not a directory. Only a directory of root's is
# looked at this way: nobody else can replace what it holds after the look.
check_plain_dir() {
  if [ -L "$1" ] || { [ -e "$1" ] && [ ! -d "$1" ]; }; then
    die "$1 is a link or is not a directory; leaving it in place"
  fi
}

# Prints the first path at $1, or below it when $2 is tree, that carries an ACL
# entry beyond the modes, and nothing when none does. Dies when the entries
# cannot be read, so that a tree that cannot be read is not taken for a clear one.
first_acl() {
  case ${os} in
    linux)
      if [ "${2:-}" = tree ]; then
        acl_listing=$(as_root "${getfacl}" -R -P --skip-base --absolute-names "$1") || die "could not read the ACL entries of $1"
      else
        acl_listing=$(as_root "${getfacl}" --skip-base --absolute-names "$1") || die "could not read the ACL entries of $1"
      fi
      printf '%s\n' "${acl_listing}" | sed -n 's/^# file: //p' | head -n 1
      ;;
    macos)
      if [ "${2:-}" = tree ]; then
        acl_listing=$(as_root "${find}" "$1" -acl -print -quit) || die "could not read the ACL entries of $1"
      else
        acl_listing=$(as_root "${find}" "$1" -prune -acl -print -quit) || die "could not read the ACL entries of $1"
      fi
      printf '%s\n' "${acl_listing}"
      ;;
  esac
}

# Removes the ACL entries of $1, which is not a link. They stay when a file is
# given to root, so one this user put on a directory of theirs, to go on adding
# to it and removing from it, would stay with it, and would take effect again
# when the directory's group mode is widened.
clear_acls() {
  case ${os} in
    linux) as_root "${setfacl}" -b "$1" ;;
    macos) as_root "${chmod}" -N "$1" ;;
  esac
}

# Removes the ACL entries of $1 and of everything below it, without following a
# link, as clear_acls does.
clear_acls_below() {
  case ${os} in
    linux) as_root "${setfacl}" -R -P -b "$1" ;;
    macos) as_root "${chmod}" -R -P -N "$1" ;;
  esac
}

# Gives directory $1, which is not a link, to root, closed to everyone else to
# change. The owner goes first: until then this user could put an ACL entry back
# after it was cleared.
take_dir() {
  as_root "${chown}" -h 0:0 "$1" || die "could not give $1 to root"
  as_root "${chmod}" 0755 "$1" || die "could not set the mode of $1"
  clear_acls "$1" || die "could not clear the ACL entries of $1"
}

# Gives what this user owns in the tree at $1, which is not a link, to root, and
# closes it: no write bit for group or other, no set-user-id or set-group-id bit,
# which a file this user made would keep once it was root's, and no ACL entry.
# The owner goes first, since changing it clears the set-user-id bit of a file,
# and its set-group-id bit when the group may execute it, which is all of it on
# macOS and the usual case on Linux, so a file is root's before the mode pass
# removes what is left. The modes then go on what root owns: directories, and
# files with one name, since a file with more, a hard link, may be a file of the
# system's, whose mode is not changed through this name. Its ACL entries are
# cleared with the rest, since an ACL belongs to the file and not to a name. What
# an interrupted run gave to root and did not close is closed by the next.
# find hands chown and chmod absolute paths in batches, which cannot be read as
# options, whatever a file is named. A directory that a process of this user's
# swaps for a link while this runs is not defended against, as the installer's
# threat model says. A file left that is not root's is found by check_tree_taken.
take_tree() {
  taker=$(id -u)
  as_root "${find}" "$1" -user "${taker}" -exec "${chown}" -h 0:0 {} + \
    || die "could not give $1 to root"
  as_root "${find}" "$1" -user "${root_uid}" \( -type d -o \( -type f -links 1 \) \) \
    -exec "${chmod}" go-w,u-s,g-s {} + \
    || die "could not close $1 to everyone but root"
  clear_acls_below "$1" || die "could not clear the ACL entries in $1"
}

# Dies when something in the tree at $1, which was taken for root, is not root's
# or carries an ACL entry: this user changed it while it was taken, and running
# this again takes it. What is root's and closed cannot be changed by anyone
# else, so a tree that passes stays as it is.
check_tree_taken() {
  found=$(as_root "${find}" "$1" ! -user "${root_uid}" -print -quit) || die "cannot read all of $1"
  [ -z "${found}" ] || die "${found} is not root's, since it was made while $1 was given to root or belongs to an account other than $(id -un); run this again, or remove it"
  found=$(first_acl "$1" tree)
  [ -z "${found}" ] || die "${found} was given an ACL entry while $1 was given to root; run this again"
}

# Dies unless the store is the daemon's alone now: everything in it, the builds
# under its state directory included, root's or a build user's, and, outside the
# builds, not writable by everyone, setting no user or group id, and free of ACL
# entries. A build's own directories are left at who owns them, as
# first_store_offender leaves them: a build that ended badly leaves them, and the
# sandbox's /tmp in one is open to everyone and is a build user's. The group of
# an entry and a directory's set-id bits are not looked at.
check_store_taken() {
  found=$(as_root "${find}" "${store}" -mindepth 1 \
    \( ! -user "${root_uid}" ! \( -uid +"${uid_above}" -uid -"${uid_below}" \) \) -print -quit) \
    || die "cannot read all of ${store}"
  [ -z "${found}" ] || die "${found} is not root's or a build user's, since it changed while ${store} was given to root; run this again"
  found=$(as_root "${find}" "${store}" -path "${store}/.nova-nix/builds/*" -prune -o \
    \( \( ! -type l -perm -0002 \) -o \( ! -type d \( -perm -4000 -o -perm -2000 \) \) \) -print -quit) \
    || die "cannot read all of ${store}"
  [ -z "${found}" ] || die "${found} can be changed by everyone or sets a user or group id, since it changed while ${store} was given to root, or it has more than one name and so was not closed; close it or remove it, then run this again"
  found=$(first_acl "${store}" tree)
  [ -z "${found}" ] || die "${found} was given an ACL entry while ${store} was given to root; run this again"
}

# Makes directory $1, in a directory that is root's already, root's and open to
# everyone to enter, as it must be for the daemon to keep its socket in it where
# every user can reach it. A directory that is there was taken by freeze_nix,
# which emptied the daemon's own of what is not root's.
make_root_dir() {
  check_plain_dir "$1"
  if [ ! -e "$1" ]; then
    as_root "${mkdir}" -m 0755 "$1" || die "could not create $1"
  fi
}

# Removes what is in directory $1, which is root's, that root does not own: the
# socket a single-user daemon of this user's left in the daemon's socket
# directory, or the locks in its pool, which nothing of root's is to be answered
# by or to take a lock from, or what this user put there to pass for them.
clear_unowned_entries() {
  as_root "${find}" "$1" -mindepth 1 -maxdepth 1 ! -user "${root_uid}" -exec "${rm}" -rf {} + \
    || die "could not clear $1"
}

# Whether directory $1 holds this installer's record: a file, not a link, that
# root owns and that has no other name, which no one else could have written or
# be changing through another.
daemon_recorded_in() {
  [ -n "$("${find}" "$1/${daemon_record_name}" -maxdepth 0 -type f -user "${root_uid}" -links 1 -print 2>/dev/null)" ]
}

daemon_recorded() { daemon_recorded_in "${nix_root}"; }

# Prints how far the install recorded in directory $1 got, or nothing when it
# holds no record.
record_state_in() {
  if daemon_recorded_in "$1"; then
    sed -n 's/^state=//p' "$1/${daemon_record_name}"
  fi
}

record_state() { record_state_in "${nix_root}"; }

# Records in /nix, which is root's by now, that this installer made it so and how
# far it got, which is the state $1. Whatever is at the name that is not a record
# root wrote, a link, a file of this user's, one with another name, or a
# directory, is removed first, since root writes through a link.
write_daemon_record() {
  if ! daemon_recorded; then
    as_root "${rm}" -rf "${daemon_record}" || die "could not replace ${daemon_record}"
  fi
  printf '%s\nstate=%s\n' "${daemon_record_note}" "$1" | as_root "${tee}" "${daemon_record}" >/dev/null \
    || die "could not write ${daemon_record}"
  as_root "${chown}" 0:0 "${daemon_record}" || die "could not give ${daemon_record} to root"
  as_root "${chmod}" 0644 "${daemon_record}" || die "could not set the mode of ${daemon_record}"
}

# Gives directory $1, which is in a directory that is root's, to root when it is
# this user's, and clears its ACL entries when any could be there. A link or
# another account's directory is refused.
freeze_dir() {
  if [ -L "$1" ] || [ ! -d "$1" ]; then
    die "$1 is a link or is not a directory; leaving it in place"
  fi
  dir_owner=$(owner_of "$1") || die "cannot read the owner of $1; leaving it in place"
  case ${dir_owner} in
    "${root_uid}")
      if [ "${acl_scan}" = yes ]; then
        found=$(first_acl "$1")
        if [ -n "${found}" ]; then
          clear_acls "$1" || die "could not clear the ACL entries of $1"
        fi
      fi
      ;;
    "$(id -u)") take_dir "$1" ;;
    *) die "$1 belongs to uid ${dir_owner}, not to root or $(id -un); leaving it in place" ;;
  esac
}

# Takes the program's directory, and what an earlier run left beside it, when
# anything in it is not root's or could carry an ACL entry. The directories are
# in /nix/var, which is root's by now, so none of them can be swapped for a link.
freeze_program() {
  for path in "${daemon_root}" "${daemon_root}".new.* "${daemon_root}".previous.*; do
    if [ ! -e "${path}" ] && [ ! -L "${path}" ]; then
      continue
    fi
    if [ -L "${path}" ] || [ ! -d "${path}" ]; then
      die "${path} is a link or is not a directory; leaving it in place"
    fi
    found=$(as_root "${find}" "${path}" ! -user "${root_uid}" -print -quit) || die "cannot read ${path}; leaving it in place"
    if [ -z "${found}" ] && [ "${acl_scan}" = yes ]; then
      found=$(first_acl "${path}" tree)
    fi
    if [ -n "${found}" ]; then
      take_tree "${path}"
      check_tree_taken "${path}"
    fi
  done
}

# Prints the first entry of the state in directory $1 that is not root's, can be
# changed by group or other, or sets a user or group id, and nothing when there is
# none. A socket's mode and a link's are not looked at, nor a directory's set-id
# bits, which do not decide who can change it. Fails when part of it cannot be
# read.
first_state_open() {
  state_find "$1" \( ! -user "${root_uid}" \
    -o \( ! -type l ! -type s \( -perm -0020 -o -perm -0002 \) \) \
    -o \( ! -type l ! -type s ! -type d \( -perm -4000 -o -perm -2000 \) \) \) -print -quit
}

# Prints the first entry of the state in directory $1 that first_state_open
# names or that has an ACL entry, and nothing when there is none.
first_state_untaken() {
  found=$(first_state_open "$1") || die "cannot read all of $1"
  if [ -z "${found}" ] && [ "${acl_scan}" = yes ]; then
    found=$(first_state_acl "$1")
  fi
  printf '%s\n' "${found}"
}

# Prints the first entry of the state in directory $1 that has an ACL entry, and
# nothing when there is none. One entry at a time is listed, so that the store,
# which is looked into on its own, is not.
first_state_acl() {
  case ${os} in
    linux)
      acl_listing=$(state_find "$1" ! -type l -exec "${getfacl}" --skip-base --absolute-names {} +) \
        || die "could not read the ACL entries of what $1 holds outside the store"
      printf '%s\n' "${acl_listing}" | sed -n 's/^# file: //p' | head -n 1
      ;;
    macos)
      acl_listing=$(state_find "$1" -acl -print -quit) \
        || die "could not read the ACL entries of what $1 holds outside the store"
      printf '%s\n' "${acl_listing}"
      ;;
  esac
}

# Gives what this user owns of the state in directory $1 to root, and closes it,
# in the order take_tree does for the store: the owner first, then the modes of
# what root owns, then the ACL entries, with absolute paths as take_tree has them.
# Files and directories only, since a link, a socket or a pipe this user made is
# not something root is to be led to or answered from, and one left is found by
# check_state_taken.
take_state() {
  taker=$(id -u)
  state_find "$1" -user "${taker}" \( -type f -o -type d \) -exec "${chown}" -h 0:0 {} + \
    || die "could not give what $1 holds outside the store to root"
  state_find "$1" -user "${root_uid}" \( -type d -o \( -type f -links 1 \) \) -exec "${chmod}" go-w,u-s,g-s {} + \
    || die "could not close what $1 holds outside the store to everyone but root"
  if [ "${acl_scan}" = yes ]; then
    case ${os} in
      linux) state_find "$1" ! -type l -exec "${setfacl}" -b {} + ;;
      macos) state_find "$1" ! -type l -exec "${chmod}" -N {} + ;;
    esac || die "could not clear the ACL entries of what $1 holds outside the store"
  fi
}

# Dies unless what the state in directory $1 holds is root's alone now: root's,
# closed to group and other, setting no user or group id, and free of ACL
# entries. A link is looked at for its owner alone: one that is root's is
# accepted, as the first look accepts it, and one that is not is another
# account's entry.
check_state_taken() {
  found=$(first_state_open "$1") || die "cannot read all of $1"
  [ -z "${found}" ] || die "${found} is not root's, or can be changed by group or other, or sets a user or group id, so what root reads or runs from ${nix_root} is not root's alone; correct or remove it, then run this again"
  if [ "${acl_scan}" = yes ]; then
    found=$(first_state_acl "$1")
    [ -z "${found}" ] || die "${found} has an ACL entry, so what root reads or runs from ${nix_root} is not root's alone; clear it, then run this again"
  fi
}

# Gives what is in /nix outside the store to root, once /nix is root's and its
# directories are taken, and dies unless all of it is root's and closed after,
# whether this run took any of it or not: the files the daemon reads and runs as
# root are all in it, and an entry another account owns could be changed by that
# account. A run again does not accept what a run refused.
freeze_state() {
  found=$(first_state_untaken "${nix_root}") || exit 1
  if [ -n "${found}" ]; then
    take_state "${nix_root}"
  fi
  check_state_taken "${nix_root}"
}

# Gives /nix, the directories the daemon keeps its state in and the program's
# directory to root, and records that /nix is root's, before anything is read
# from them to decide or is given to anyone: until they are root's, this user can
# put a link or a program where root is about to look or to run. Each is looked
# at, and taken, only once the one it is in is root's, so a link this user left in
# the place of one is found, not followed. $1 is the state the record is to hold
# when it holds none. A /nix that is root's already is taken as it is found.
#
# What the installer protects: other accounts, which cannot change what root
# reads or runs once this has run; the integrity of the finished install, in
# which /nix outside the store is root's alone and the store is root's, in the
# group of the build users, with entries that are root's or a build user's; and
# recovery from a run that was interrupted. It does not defend against processes
# running as the user who runs it while it runs: such a process already controls
# that user's shell, PATH and startup files, and so what that user's sudo runs. A
# check that exists only to beat such a race is kept where it is cheap, and is
# not a promise.
freeze_nix() {
  if [ -L "${nix_root}" ]; then
    die "${nix_root} is a symbolic link; leaving it in place"
  fi
  if [ ! -e "${nix_root}" ]; then
    return 0
  fi
  check_record_path "${nix_root}"
  freeze_dir "${nix_root}"
  if [ -z "$(record_state)" ]; then
    write_daemon_record "$1"
  fi
  for rel in ${daemon_dirs}; do
    if [ -e "${nix_root}/${rel}" ] || [ -L "${nix_root}/${rel}" ]; then
      freeze_dir "${nix_root}/${rel}"
    fi
  done
  for rel in "${socket_rel}" "${pool_rel}"; do
    if [ -d "${nix_root}/${rel}" ]; then
      clear_unowned_entries "${nix_root}/${rel}"
    fi
  done
  freeze_program
  freeze_state
}

# Gives the store to the daemon: the store and everything in it to root, and the
# store itself to root's group of build users, in which they may add to it and
# remove only what is theirs. /nix is root's already, and what is in the store
# is looked at again afterwards, since this user could change it until it was
# given away.
make_daemon_store() {
  if [ ! -e "${nix_root}" ]; then
    say "Creating ${nix_root} for the store, owned by root; this needs root"
    as_root "${mkdir}" -m 0755 "${nix_root}" || die "could not create ${nix_root}"
    write_daemon_record "${state_converting}"
  fi
  check_plain_dir "${store}"
  if [ ! -e "${store}" ]; then
    as_root "${mkdir}" -m 0755 "${store}" || die "could not create ${store}"
  elif [ "${convert}" = yes ]; then
    say "Giving ${store}, and what is in it, to root; it is $(id -un)'s now"
    take_tree "${store}"
  fi
  as_root "${chown}" -h "0:${build_gid}" "${store}" || die "could not give ${store} to the group ${build_group}"
  as_root "${chmod}" 1775 "${store}" || die "could not set the mode of ${store}"
  if [ "${convert}" = yes ]; then
    check_store_taken
  fi
  check_mounts "${nix_root}"
  for rel in ${daemon_dirs}; do
    make_root_dir "${nix_root}/${rel}"
  done
}

# ---------------------------------------------------------------------------
# The program and the service
# ---------------------------------------------------------------------------

# Whether this machine has an install for every user: its service, its program
# or the record it keeps in /nix.
daemon_present() {
  [ -e "${service_file}" ] || [ -e "${daemon_root}" ] || [ -L "${daemon_root}" ] || daemon_recorded
}

# Dies when this machine has an install for every user, which a plain install
# would leave unserved or take the store from.
refuse_when_daemon_present() {
  if daemon_present; then
    die "nova-nix is installed for every user on this machine; run this with --daemon to upgrade it, or --uninstall --daemon to remove it"
  fi
}

# Whether directory $1 is a nova-nix install that only root can change.
program_dir_ok() {
  view_is "$1" d && view_is "$1/bin/nova-nix" f || return 1
  others=$(changeable_by_others "$1") || return 1
  [ -z "${others}" ]
}

# Dies when the program's directory is there and is not a nova-nix install that
# only root can change, which the new install replaces, and sets previous_ours to
# yes when the record says this installer installed it. Whatever else is there,
# a program of no record, which this user could have put there, is replaced and
# never run, restored or started again. Runs only once freeze_nix has made the
# directory root's.
check_daemon_root() {
  previous_ours=no
  if [ ! -e "${daemon_root}" ] && [ ! -L "${daemon_root}" ]; then
    return 0
  fi
  if [ -L "${daemon_root}" ] || [ ! -d "${daemon_root}" ]; then
    die "${daemon_root} is not a directory; leaving it in place"
  fi
  found=$(changeable_by_others "${daemon_root}") || die "cannot read ${daemon_root}; leaving it in place"
  [ -z "${found}" ] || die "${daemon_root} is not root's alone; leaving it in place"
  [ -f "${daemon_root}/bin/nova-nix" ] || die "${daemon_root} exists and does not hold a nova-nix install; leaving it in place"
  if [ "$(record_state)" = "${state_installed}" ]; then
    previous_ours=yes
  fi
}

# Clears what an earlier run left beside the program, in a directory that is
# root's by now. A staged copy is removed. The previous install an earlier run
# moved aside takes the program's place only when the record says this installer
# installed it and it is still an install only root can change, since the
# program in place may be one that run never saw start; otherwise it is removed.
settle_program_leftovers() {
  for path in "${daemon_root}".new.*; do
    if [ -e "${path}" ] || [ -L "${path}" ]; then
      as_root "${rm}" -rf "${path}" || die "could not remove ${path}"
    fi
  done
  for path in "${daemon_root}".previous.*; do
    if [ ! -e "${path}" ] && [ ! -L "${path}" ]; then
      continue
    fi
    if [ "$(record_state)" = "${state_installed}" ] && program_dir_ok "${path}/install"; then
      as_root "${rm}" -rf "${daemon_root}" || die "could not remove ${daemon_root}"
      as_root "${mv}" "${path}/install" "${daemon_root}" || die "could not put the previous install back in ${daemon_root}"
      say "Put the previous install back in ${daemon_root}"
    fi
    as_root "${rm}" -rf "${path}" || die "could not remove ${path}"
  done
}

# Whether release $1 is at least release $2, comparing the numbers between the
# dots from the first.
version_at_least() {
  have=$1
  need=$2
  while [ -n "${have}${need}" ]; do
    have_part=${have%%.*}
    need_part=${need%%.*}
    if [ "${have_part:-0}" -gt "${need_part:-0}" ]; then
      return 0
    elif [ "${have_part:-0}" -lt "${need_part:-0}" ]; then
      return 1
    fi
    case ${have} in
      *.*) have=${have#*.} ;;
      *) have= ;;
    esac
    case ${need} in
      *.*) need=${need#*.} ;;
      *) need= ;;
    esac
  done
}

# Dies unless release $1 is one that serves a store to every user.
check_release_floor() {
  version_at_least "$1" "${daemon_min_version}" \
    || die "nova-nix $1 does not serve a store to every user; --daemon needs ${daemon_min_version} or newer"
}

# Dies unless this user may install for every user, before anything is
# downloaded or changed. The user's own install is a dead end for the PATH
# lines it keeps and the store it holds, so it goes first. What this looks at
# under /nix this user can still change, so it refuses what is plain to see and
# decides nothing: check_frozen_install looks again once it is root's.
check_daemon_install() {
  check_daemon_platform
  check_root_access
  if upstream_present; then
    die "upstream Nix manages ${store} on this machine; leaving everything in place"
  fi
  if is_install "${root}"; then
    die "nova-nix is installed for $(id -un) alone in ${root}; remove it with install.sh --uninstall, which keeps the store, then run this again to give the store to every user"
  fi
  check_root_curl
  check_system_config
  check_build_accounts
  case ${os} in
    linux) plan_store_linux ;;
    macos) plan_store_macos ;;
  esac
  check_acl_tools
}

# Looks again at the program, the store and the directories the daemon keeps its
# state in, which only root can change now, as check_daemon_install did before.
check_frozen_install() {
  check_daemon_root
  case ${os} in
    linux) plan_store_linux ;;
    macos) check_daemon_store "${nix_root}" recorded "${uuid}" ;;
  esac
  check_acl_tools
}

# Prints the SHA-256 of root's file $1, which root computes with a tool of the
# system's.
root_sha256() {
  case ${os} in
    linux) sum=$(as_root "${sha256sum}" -b "$1") ;;
    macos) sum=$(as_root "${shasum}" -a 256 -b "$1") ;;
  esac || die "could not compute the SHA-256 of $1"
  printf '%s\n' "${sum%% *}" | tr 'A-F' 'a-f'
}

# Runs curl as root to save the URL $2 in the file $1. -q comes first so that
# curl reads no .curlrc, and root's HOME is passed so that nothing else it reads
# from the home directory is this user's: sudo on macOS keeps the caller's HOME.
# Root's environment holds no proxy settings, so the ones curl reads are passed
# on by name.
root_download() {
  download_file=$1
  download_url=$2
  root_home=~root
  set -- "${env}" "HOME=${root_home}"
  for proxy_variable in https_proxy HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY; do
    eval "proxy_value=\${${proxy_variable}:-}"
    if [ -n "${proxy_value}" ]; then
      set -- "$@" "${proxy_variable}=${proxy_value}"
    fi
  done
  as_root "$@" "${root_curl}" -q --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
    --retry "${download_retries}" --output "${download_file}" "${download_url}" \
    || die "downloading ${download_url} as root failed"
}

# Puts the archive and its SHA256SUMS in the staging directory, which only root
# can enter: root downloads them, or copies them from the folder --from names,
# which is trusted as the user's own choice: what it holds is installed when it
# agrees with itself. The checksum the archive is then checked against is the
# staged copy's, not one that code running as this user could swap with the
# archive after the check in the directory they were first fetched into.
fetch_staged_release() {
  if [ -n "${from}" ]; then
    as_root "${tee}" "${staged_archive}" <"${from}/${archive}" >/dev/null \
      || die "could not copy ${from}/${archive} into ${daemon_stage}"
    as_root "${tee}" "${staged_sums}" <"${from}/SHA256SUMS" >/dev/null \
      || die "could not copy ${from}/SHA256SUMS into ${daemon_stage}"
  else
    root_download "${staged_archive}" "${base}/${archive}"
    root_download "${staged_sums}" "${base}/SHA256SUMS"
  fi
}

# Puts the release in a directory beside where the program goes, which only root
# can enter, checks the archive there against the checksum that the SHA256SUMS
# there lists, unpacks it there as root, and runs the nova-nix in it. What the
# earlier run of verify checked is in this user's directory, where code running
# as this user could replace it, so nothing of it is used but the version it
# reported, which the program here must report too. Root's tar reads root's file,
# and a file of this user's reaches root through stdin, so no path this user
# names reaches root.
stage_program() {
  daemon_stage=$(as_root "${mktemp}" -d "${daemon_root}.new.XXXXXX") \
    || die "could not create a directory beside ${daemon_root}"
  staged_archive=${daemon_stage}/.${archive}
  staged_sums=${daemon_stage}/.SHA256SUMS
  fetch_staged_release
  staged_listing=$(as_root "${cat}" "${staged_sums}") || die "could not read ${staged_sums}"
  staged_expected=$(checksum_listed "${staged_listing}") || exit 1
  copied=$(root_sha256 "${staged_archive}") || exit 1
  if [ "${copied}" != "${staged_expected}" ]; then
    die "${archive} in ${daemon_stage} does not match its checksum in SHA256SUMS (expected ${staged_expected}, got ${copied}); refusing to install it"
  fi
  as_root "${tar}" -xzf "${staged_archive}" -C "${daemon_stage}" --strip-components=1 --no-same-owner \
    || die "could not unpack ${archive} into ${daemon_stage}"
  as_root "${rm}" -f "${staged_archive}" "${staged_sums}" || die "could not remove ${staged_archive}"
  as_root "${chown}" -R -h 0:0 "${daemon_stage}" || die "could not give ${daemon_stage} to root"
  as_root "${chmod}" -R go-w "${daemon_stage}" || die "could not remove the write bits of ${daemon_stage}"
  as_root "${chmod}" 0755 "${daemon_stage}" || die "could not set the mode of ${daemon_stage}"
  staged_reported=$(as_root "${daemon_stage}/bin/nova-nix" --version) \
    || die "the nova-nix unpacked into ${daemon_stage} does not run"
  [ "${staged_reported}" = "${reported}" ] \
    || die "the nova-nix unpacked into ${daemon_stage} reports '${staged_reported}', not '${reported}'"
}

# Whether the install in place holds the files of the staged one.
program_current() {
  [ -d "${daemon_root}" ] && diff -r "${daemon_root}" "${daemon_stage}" >/dev/null 2>&1
}

# Removes what stage_program unpacked.
discard_staged_program() {
  if [ -n "${daemon_stage}" ]; then
    as_root "${rm}" -rf "${daemon_stage}" || warn "could not remove the staged program in ${daemon_stage}"
    daemon_stage=
  fi
}

# Whether the LaunchDaemon that runs the daemon is loaded. launchd answers a
# question about a service of the system domain to any user.
daemon_loaded() { "${launchctl}" print "system/${daemon_label}" >/dev/null 2>&1; }

service_running() {
  case ${os} in
    linux) "${systemctl}" is-active --quiet "${daemon_unit_name}" ;;
    macos) "${launchctl}" print "system/${daemon_label}" 2>/dev/null | grep -q 'state = running' ;;
  esac
}

# Whether the service is enabled, so that it starts at boot, which `launchctl
# disable` and `systemctl disable` both undo.
service_enabled() {
  case ${os} in
    linux) "${systemctl}" is-enabled --quiet "${daemon_unit_name}" ;;
    macos) ! "${launchctl}" print-disabled system | grep -q "\"${daemon_label}\" => disabled" ;;
  esac
}

# Whether the service has failed, as it has when it died too often to be started
# again: systemd keeps such a unit loaded, and refuses further starts of it,
# until its failed state is cleared.
service_failed() {
  case ${os} in
    linux) "${systemctl}" is-failed --quiet "${daemon_unit_name}" ;;
    macos) return 1 ;;
  esac
}

# Prints what tells the process the service runs as from another: its id, and
# how many times the service has been started again, since a daemon that died
# can be given the id it had.
service_process() {
  case ${os} in
    linux) "${systemctl}" show --property=MainPID --property=NRestarts "${daemon_unit_name}" | tr '\n' ' ' ;;
    macos) "${launchctl}" print "system/${daemon_label}" 2>/dev/null | awk '$1 == "pid" || $1 == "runs" { print $1 $3 }' | tr '\n' ' ' ;;
  esac
}

# Stops process $1 after daemon_probe_seconds, unless this is stopped first,
# which it is by a TERM that ends the sleep it waits on. It runs in the
# background, as a subshell, where a trap of the installer's own is not kept.
watch_probe() {
  sleeper=
  trap 'if [ -n "${sleeper}" ]; then kill "${sleeper}" 2>/dev/null; fi; exit 0' TERM
  sleep "${daemon_probe_seconds}" &
  sleeper=$!
  wait "${sleeper}" || :
  kill "$1" 2>/dev/null || :
}

# Whether the daemon answers a client: nova-nix is told to use the daemon at its
# socket, whatever this user's environment and settings say, and asks it to add a
# derivation that does nothing to the store, and is told where it is. The socket
# names the store, so the derivation is the daemon's to add, and /nix/store is
# written by root and the build users alone. The client waits for as long as the
# daemon is silent, so it is stopped after daemon_probe_seconds, which is no
# answer; macOS has no timeout(1), so a watch in the background does it, and
# ends with the question on every path.
daemon_answers() {
  answer_file=${scratch}/probe-answer
  "${env}" -i HOME="${HOME}" PATH="${probe_path}" NIX_USER_CONF_FILES= \
    "${daemon_bin}/nova-nix" instantiate --store "unix://${socket}" --expr "${daemon_probe_expression}" \
    >"${answer_file}" 2>/dev/null &
  probe_pid=$!
  watch_probe "${probe_pid}" >/dev/null 2>&1 &
  watchdog_pid=$!
  probe_status=0
  { wait "${probe_pid}"; } 2>/dev/null || probe_status=$?
  probe_pid=
  kill "${watchdog_pid}" 2>/dev/null || :
  wait "${watchdog_pid}" 2>/dev/null || :
  watchdog_pid=
  [ "${probe_status}" -eq 0 ] || return 1
  answer=$(cat "${answer_file}")
  case ${answer} in
    "${store}"/*.drv) ;;
    *) return 1 ;;
  esac
}

# Waits for the LaunchDaemon to be gone from launchd, which unloads it after
# bootout has answered, and a bootstrap before that fails.
wait_until_unloaded() {
  waited=0
  while daemon_loaded; do
    [ "${waited}" -lt "${daemon_wait_seconds}" ] || die "${daemon_label} is still loaded after ${daemon_wait_seconds} seconds"
    sleep "${poll_seconds}"
    waited=$((waited + poll_seconds))
  done
}

# Stops the service, so that the program under it can be replaced, and removes
# the socket it left, which would pass for a new daemon's.
stop_service() {
  case ${os} in
    linux)
      if [ -f "${service_file}" ]; then
        as_root "${systemctl}" stop "${daemon_unit_name}" || die "could not stop ${daemon_unit_name}"
      fi
      ;;
    macos)
      if daemon_loaded; then
        as_root "${launchctl}" bootout "system/${daemon_label}" || die "could not unload ${daemon_label}"
        wait_until_unloaded
      fi
      ;;
  esac
}

stop_daemon() {
  if service_running; then
    say "Stopping the daemon; the builds it is running end"
    if [ "${previous_ours}" = yes ]; then
      daemon_stopped=yes
    fi
  fi
  if [ "${previous_ours}" = yes ] && [ -f "${service_file}" ] && ! service_enabled; then
    daemon_service_disabled=yes
  fi
  stop_service
  as_root "${rm}" -f "${socket}" || die "could not remove ${socket}"
}

# Moves the install in place aside and the staged one into its place. The
# previous install is kept beside it until the new one is shown to run, when the
# record says it is this installer's; a program of no such record is removed.
swap_program() {
  if [ -e "${daemon_root}" ] && [ "${previous_ours}" = yes ]; then
    daemon_previous=$(as_root "${mktemp}" -d "${daemon_root}.previous.XXXXXX") \
      || die "could not create a directory beside ${daemon_root}"
    as_root "${mv}" "${daemon_root}" "${daemon_previous}/install" \
      || die "could not move the install in ${daemon_root} aside"
    daemon_aside=yes
  elif [ -e "${daemon_root}" ]; then
    as_root "${rm}" -rf "${daemon_root}" || die "could not remove the program in ${daemon_root}, which this installer did not install"
  fi
  as_root "${mv}" "${daemon_stage}" "${daemon_root}" || die "could not move nova-nix into ${daemon_root}"
  daemon_stage=
  daemon_swapped=yes
}

unit_content() {
  cat <<EOF
[Unit]
Description=nova-nix daemon
RequiresMountsFor=${store} ${system_state} ${daemon_root}
StartLimitIntervalSec=${daemon_start_window_seconds}
StartLimitBurst=${daemon_start_burst}

[Service]
ExecStart=${daemon_bin}/nova-nix daemon
Restart=on-failure
RestartSec=${daemon_restart_seconds}
LimitNOFILE=${daemon_limit}
TasksMax=${daemon_limit}

[Install]
WantedBy=multi-user.target
EOF
}

# The LaunchDaemon that runs the daemon, once the volume is there to run it
# from, and logs what it writes to its standard error.
plist_content() {
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${daemon_label}</string>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/sh</string>
    <string>-c</string>
    <string>/bin/wait4path ${daemon_bin}/nova-nix &amp;&amp; exec ${daemon_bin}/nova-nix daemon</string>
  </array>
  <key>StandardErrorPath</key>
  <string>${daemon_log}</string>
  <key>SoftResourceLimits</key>
  <dict>
    <key>NumberOfFiles</key>
    <integer>${daemon_limit}</integer>
  </dict>
</dict>
</plist>
EOF
}

# What the service's definition holds on this system.
service_content() {
  case ${os} in
    linux) unit_content ;;
    macos) plist_content ;;
  esac
}

# Whether the service's definition is the one this installer writes.
service_current() {
  [ -f "${service_file}" ] && service_content | cmp -s - "${service_file}"
}

# Writes the service's definition when it is not the one already there, keeping
# the one it replaces beside the previous install, for a run that ends early to
# put back. It goes to root through stdin, as upstream's installer writes its
# files.
write_service() {
  if service_current; then
    return 0
  fi
  if [ -f "${service_file}" ] && [ "${daemon_aside}" = yes ]; then
    as_root "${cp}" -p "${service_file}" "${daemon_previous}/service" || die "could not keep the service ${service_file}"
    daemon_service_kept=yes
  fi
  say "Writing the service ${service_file}"
  service_content | as_root "${tee}" "${service_file}" >/dev/null || die "could not write ${service_file}"
  as_root "${chown}" 0:0 "${service_file}" || die "could not give ${service_file} to root"
  as_root "${chmod}" 0644 "${service_file}" || die "could not set the mode of ${service_file}"
  case ${os} in
    macos) "${plutil}" -lint "${service_file}" >/dev/null || die "${service_file} is not a property list launchd can read" ;;
  esac
}

# Enables the service, so that it starts at boot.
enable_service() {
  case ${os} in
    linux) as_root "${systemctl}" enable "${daemon_unit_name}" || die "could not enable ${daemon_unit_name}" ;;
    macos) as_root "${launchctl}" enable "system/${daemon_label}" || die "could not enable ${daemon_label}" ;;
  esac
}

# Disables the service, so that it does not start at boot, and leaves it running
# if it is.
disable_service() {
  case ${os} in
    linux) as_root "${systemctl}" disable "${daemon_unit_name}" ;;
    macos) as_root "${launchctl}" disable "system/${daemon_label}" ;;
  esac
}

# Clears what systemd holds against the service: the failed state of one that died
# too often, which stays in its list of failed units once the definition is
# gone, and the count of its starts, which refuses a start once enough have come
# within a minute, whether or not the unit failed. Every start the installer
# asks for follows this, since a daemon that is stopped and started a few times
# in one run, as a rollback does, would otherwise be refused. It is for a unit
# that systemd has loaded, as one is that was enabled just before a start: it
# refuses a unit it has dropped, which it does with one that stopped without
# failing.
clear_service_failure() {
  as_root "${systemctl}" reset-failed "${daemon_unit_name}"
}

# Starts the service now and at boot.
start_service() {
  case ${os} in
    linux)
      as_root "${systemctl}" daemon-reload || die "could not reload systemd"
      enable_service
      clear_service_failure || die "could not clear the failures of ${daemon_unit_name}"
      as_root "${systemctl}" restart "${daemon_unit_name}" || die "could not start ${daemon_unit_name}"
      ;;
    macos)
      # A service that was disabled is not loaded until it is enabled.
      if ! service_enabled; then
        enable_service
      fi
      as_root "${launchctl}" bootstrap system "${service_file}" || die "could not load ${service_file}"
      ;;
  esac
}

# Where to look when the daemon does not come up.
daemon_log_hint() {
  case ${os} in
    linux) printf 'journalctl -u %s\n' "${daemon_unit_name}" ;;
    macos) printf '%s\n' "${daemon_log}" ;;
  esac
}

# Waits for the new daemon to answer a client, and then to stay the one process
# for a few seconds. A daemon that starts and dies is started again, and can be
# running when looked at, with the socket it left in place, which neither shows.
# The time is the clock's, since a question to a daemon that does not answer
# takes daemon_probe_seconds.
wait_for_daemon() {
  deadline=$(($(date +%s) + daemon_wait_seconds))
  until [ -S "${socket}" ] && service_running && daemon_answers; do
    if service_failed; then
      die "the service ${daemon_unit_name} failed; $(daemon_log_hint) says why"
    fi
    [ "$(date +%s)" -lt "${deadline}" ] \
      || die "the daemon does not answer on ${socket} after ${daemon_wait_seconds} seconds; $(daemon_log_hint) says why"
    sleep "${poll_seconds}"
  done
  settled=$(service_process)
  sleep "${daemon_settle_seconds}"
  if [ "$(service_process)" != "${settled}" ] || ! service_running || ! daemon_answers; then
    die "the daemon answered and then stopped; $(daemon_log_hint) says why"
  fi
}

# Removes the previous install, once the new one runs.
commit_program() {
  daemon_swapped=no
  daemon_stopped=no
  daemon_service_kept=no
  daemon_service_disabled=no
  if [ "${daemon_aside}" = yes ]; then
    daemon_aside=no
    as_root "${rm}" -rf "${daemon_previous}" || warn "could not remove the previous install in ${daemon_previous}"
  fi
  daemon_previous=
}

# Puts back the service definition that write_service kept.
restore_service() {
  as_root "${mv}" -f "${daemon_previous}/service" "${service_file}" || return 1
  case ${os} in
    linux) as_root "${systemctl}" daemon-reload || return 1 ;;
  esac
}

# Undoes the program's part of a run that ended before it was committed: what
# was staged is removed, and the install in place and its service definition go
# back to the previous ones, which are started if they were running, and
# disabled again if they were disabled. A first install leaves no service behind.
roll_back_program() {
  discard_staged_program
  if [ "${daemon_swapped}" = yes ]; then
    (stop_service) || :
    as_root "${rm}" -rf "${daemon_root}" || warn "could not remove the new install in ${daemon_root}"
    daemon_swapped=no
    if [ "${daemon_aside}" != yes ]; then
      (remove_service) || warn "could not remove the service ${service_file}"
    fi
  fi
  if [ "${daemon_service_kept}" = yes ]; then
    (restore_service) || warn "could not put the previous service ${service_file} back; it is in ${daemon_previous}/service"
    daemon_service_kept=no
  fi
  if [ "${daemon_aside}" = yes ]; then
    if as_root "${mv}" "${daemon_previous}/install" "${daemon_root}"; then
      as_root "${rmdir}" "${daemon_previous}" || :
      say "Put the previous install back in ${daemon_root}"
    else
      warn "the previous install is in ${daemon_previous}/install; move it back to ${daemon_root}"
    fi
    daemon_aside=no
  elif [ -n "${daemon_previous}" ]; then
    as_root "${rmdir}" "${daemon_previous}" || :
  fi
  daemon_previous=
  if [ "${daemon_stopped}" = yes ]; then
    (start_service) || warn "could not start the previous daemon again"
    daemon_stopped=no
  fi
  if [ "${daemon_service_disabled}" = yes ]; then
    (disable_service) || warn "could not disable the previous service again"
    daemon_service_disabled=no
  fi
}

# Stops the service, so it does not run at boot, and removes its definition. A
# service that crashed is cleared from systemd's list of failed units, where it
# would stay once its definition is gone. On macOS it waits for launchd to unload
# the service, which follows bootout, as stop_service does.
remove_service() {
  case ${os} in
    linux)
      if [ -f "${service_file}" ]; then
        as_root "${systemctl}" disable --now "${daemon_unit_name}" || return 1
        # systemd keeps a failed unit loaded, in its list of failed units, until
        # it is cleared; one that stopped without failing is dropped and has
        # nothing to clear. Either way the removal goes on.
        if service_failed; then
          clear_service_failure || warn "could not clear the failed state of ${daemon_unit_name}"
        fi
      fi
      as_root "${rm}" -f "${service_file}" || return 1
      as_root "${systemctl}" daemon-reload || return 1
      ;;
    macos)
      if daemon_loaded; then
        as_root "${launchctl}" bootout "system/${daemon_label}" || return 1
        (wait_until_unloaded) || return 1
      fi
      as_root "${rm}" -f "${service_file}" || return 1
      ;;
  esac
}

# ---------------------------------------------------------------------------
# PATH for every user
# ---------------------------------------------------------------------------
#
# The system's startup files put the program's bin/, and the bin/ of each
# user's profile ahead of it, on every user's PATH: the files of the shells
# that exist, and a file of this installer's own where a directory for them is.
# A line goes in once, as in a user's files, and these files are root's.

shared_rc_files='/etc/bash.bashrc /etc/bashrc /etc/zsh/zshrc /etc/zshrc'
fish_prefixes='/etc/fish /usr/local/etc/fish /opt/homebrew/etc/fish /opt/local/etc/fish'
own_rc_dir=/etc/profile.d
own_rc_file=${own_rc_dir}/nova-nix.sh

# Whether root alone can change directory $1 and each directory above it, a link
# to such a directory counting as one.
root_alone_path() {
  walked=
  rest=${1#/}
  while [ -n "${rest}" ]; do
    walked=${walked}/${rest%%/*}
    case ${rest} in
      */*) rest=${rest#*/} ;;
      *) rest= ;;
    esac
    view_is_dir "${walked}" || return 1
    found=$(changeable_by_others "${walked}") || return 1
    [ -z "${found}" ] || return 1
  done
}

# Whether root alone can change each directory on the way to directory $1 as it
# is spelled, and each on the way to the directory it is, which are not the same
# when a link is on the way: an account that can change the directory a link is
# in replaces the link, and one that can change the directory above where the
# link leads replaces that.
root_alone_dir() {
  root_alone_path "$1" || return 1
  # shellcheck disable=SC2016 # The $1 is the script's, which is the path after sh.
  real_dir=$(root_view "${sh}" -c 'cd -- "$1" && pwd -P' sh "$1") || return 1
  [ "${real_dir}" = "$1" ] || root_alone_path "${real_dir}"
}

# Whether root may write the file $1, or make it: it is not a link, and neither
# its directory nor any above it can be changed by an account other than root,
# so what root writes lands in the file this names, and no one else could have
# steered it elsewhere.
root_alone_file() {
  ! view_is "$1" l && root_alone_dir "${1%/*}"
}

# Makes the conf.d directory $1 of a fish prefix when it is missing, and fails
# unless root alone can change it. The prefix of a package manager that runs as
# a user, as Homebrew's is, is that user's, and root makes nothing in it.
make_fish_dir() {
  if [ ! -e "$1" ] && [ ! -L "$1" ]; then
    root_alone_dir "${1%/*}" || return 1
    as_root "${mkdir}" -m 0755 "$1" || die "could not create $1"
  fi
  root_alone_dir "$1"
}

# Says that root writes nothing to the file $1, which is a link or has a
# directory on the way to it that an account other than root can change, and
# names the lines $2 and $3 that put nova-nix on the PATH there.
leave_startup_file() {
  warn "root does not write $1: it is a link, or an account other than root can change a directory on the way to it; to put nova-nix on PATH there, add these lines to it"
  printf '%s\n' "$2" "$3" >&2
}

# Prints each startup file that takes the lines on this machine, a kind and the
# file to a line: "sh" for a file the system owns, which holds more than these
# lines, "sh-own" for a file of this installer's in a directory of startup
# files, and "fish-own" for its fish file, which holds only these lines.
system_startup_files() {
  for rc in ${shared_rc_files}; do
    if [ -f "${rc}" ]; then
      printf 'sh %s\n' "${rc}"
    fi
  done
  if [ -d "${own_rc_dir}" ]; then
    printf 'sh-own %s\n' "${own_rc_file}"
  fi
  for prefix in ${fish_prefixes}; do
    if [ -d "${prefix}" ]; then
      printf 'fish-own %s/conf.d/nova-nix.fish\n' "${prefix}"
    fi
  done
}

# Sets startup_daemon_line and startup_profile_line to the two lines a startup
# file of kind $1 takes.
set_startup_lines() {
  case $1 in
    fish-own)
      startup_daemon_line=${daemon_fish_line}
      startup_profile_line=${profile_fish_line}
      ;;
    *)
      startup_daemon_line=${daemon_path_line}
      startup_profile_line=${profile_path_line}
      ;;
  esac
}

# Whether root may write the startup file $2 of kind $1. A fish file's conf.d
# directory is made first when the prefix it goes in is root's alone.
startup_file_ready() {
  if [ "$1" = fish-own ]; then
    make_fish_dir "${2%/*}" || return 1
  fi
  root_alone_file "$2"
}

# Adds line $2 to root's file $1, which $3 names the use of, unless it is there.
add_system_line() {
  if [ -f "$1" ] && grep -qxF -e "$2" "$1"; then
    return 0
  fi
  append_line_as_root "$1" "$2"
  say "Added $3 to PATH in $1"
}

# Puts the program's bin/ on the PATH that macOS's login shells build from the
# files in /etc/paths.d, which holds a path to a line and no comment. A file of
# that name that holds anything else is not this installer's, and is left, and so
# is one root does not write, as it is for the startup files.
add_paths_file() {
  if ! root_alone_file "${paths_file}"; then
    warn "root does not write ${paths_file}: it is a link, or an account other than root can change a directory on the way to it; to put nova-nix on PATH, add the line ${daemon_bin} to a file in ${paths_dir}"
    return 0
  fi
  if [ -f "${paths_file}" ]; then
    if [ "$(cat "${paths_file}")" != "${daemon_bin}" ]; then
      warn "${paths_file} holds more than this installer writes, so it is left in place; to put nova-nix on PATH, add the line ${daemon_bin} to a file in ${paths_dir}"
    fi
    return 0
  fi
  printf '%s\n' "${daemon_bin}" | as_root "${tee}" "${paths_file}" >/dev/null || die "could not write ${paths_file}"
  as_root "${chown}" 0:0 "${paths_file}" || die "could not give ${paths_file} to root"
  as_root "${chmod}" 0644 "${paths_file}" || die "could not set the mode of ${paths_file}"
  say "Added nova-nix to PATH in ${paths_file}"
}

add_system_lines() {
  case ${os} in
    macos) add_paths_file ;;
  esac
  while read -r kind file; do
    [ -n "${file}" ] || continue
    set_startup_lines "${kind}"
    if startup_file_ready "${kind}" "${file}"; then
      add_system_line "${file}" "${startup_daemon_line}" nova-nix
      add_system_line "${file}" "${startup_profile_line}" "nova-nix's profile"
    else
      leave_startup_file "${file}" "${startup_daemon_line}" "${startup_profile_line}"
    fi
  done <<EOF
$(system_startup_files)
EOF
}

# ---------------------------------------------------------------------------
# The install for every user
# ---------------------------------------------------------------------------

install_daemon() {
  if [ -n "${version}" ]; then
    check_release_floor "${version}"
  fi
  check_daemon_install
  make_scratch
  fetch_release
  verify
  unpack
  check_release_floor "${reported#nova-nix }"
  case ${os} in
    macos) apply_store_macos ;;
  esac
  freeze_nix "${state_converting}"
  settle_program_leftovers
  check_frozen_install
  make_build_accounts
  make_daemon_store
  stage_program
  if [ "${previous_ours}" = yes ] && program_current && service_current && service_running && daemon_answers; then
    discard_staged_program
    if ! service_enabled; then
      enable_service
    fi
  else
    stop_daemon
    swap_program
    write_service
    start_service
    wait_for_daemon
    commit_program
    write_daemon_record "${state_installed}"
  fi
  add_system_lines
  say "${reported} is installed for every user, in ${daemon_root}, and its daemon serves ${store}."
  say "Open a new shell to use it, or run: export PATH=\"${HOME}/${profile_bin}:${daemon_bin}:\${PATH}\""
}

# ---------------------------------------------------------------------------
# Removing the install for every user
# ---------------------------------------------------------------------------
#
# What the install made is removed, and the store is handed back to the user
# who runs this, who may then install nova-nix for one user, or removed with
# --remove-store. Each step finds what an earlier run did and goes on, so a run
# that stops partway, once the record is written, is finished by running it
# again. An
# account, a startup file line or a directory that this installer did not make
# is left, and named; so is what /nix holds outside the store that the daemon does
# not keep, which stays root's.

# Whether this machine holds anything an install for every user makes: its
# service, program or record, what an install that stopped partway left, a build
# user it made or the group of build users with no one in it, or a line it added
# to a startup file.
daemon_traces() {
  if daemon_present; then
    return 0
  fi
  for leftover in "${daemon_root}".new.* "${daemon_root}".previous.*; do
    if [ -e "${leftover}" ]; then
      return 0
    fi
  done
  number=1
  while [ "${number}" -le "${build_user_count}" ]; do
    read_account "$(build_user_name "${number}")"
    if [ -n "${account_name}" ] && account_is_ours "${number}"; then
      return 0
    fi
    number=$((number + 1))
  done
  read_group "${build_group}"
  if [ -n "${group_name}" ] && [ "${group_gid}" = "${build_gid}" ] && [ -z "${group_members}" ]; then
    return 0
  fi
  if [ "${os}" = macos ] && [ -f "${paths_file}" ]; then
    return 0
  fi
  while read -r kind file; do
    if [ -n "${file}" ] && [ -f "${file}" ] && root_alone_file "${file}" \
      && { grep -qxF -e "${daemon_path_line}" "${file}" || grep -qxF -e "${daemon_fish_line}" "${file}"; }; then
      return 0
    fi
  done <<EOT
$(system_startup_files)
EOT
  return 1
}

# Removes every line equal to $2 from root's file $1, which $3 names the use of.
remove_system_line() {
  if ! { [ -f "$1" ] && grep -qxF -e "$2" "$1"; }; then
    return 0
  fi
  drop_line_as_root "$1" "$2"
  say "Removed $3 from PATH in $1"
}

# Removes the lines the install added to the startup files, and the files it made
# once nothing else is in them. A file root does not write is left as it is.
remove_system_lines() {
  while read -r kind file; do
    [ -n "${file}" ] || continue
    set_startup_lines "${kind}"
    if ! root_alone_file "${file}"; then
      if [ -f "${file}" ] && grep -qxF -e "${startup_daemon_line}" "${file}"; then
        warn "root does not write ${file}: it is a link, or an account other than root can change a directory on the way to it; the lines nova-nix added to it are left"
      fi
      continue
    fi
    remove_system_line "${file}" "${startup_daemon_line}" nova-nix
    remove_system_line "${file}" "${startup_profile_line}" "nova-nix's profile"
    case ${kind} in
      *-own)
        if [ -f "${file}" ] && [ ! -s "${file}" ]; then
          as_root "${rm}" "${file}" || die "could not remove the empty ${file}"
        fi
        ;;
    esac
  done <<EOT
$(system_startup_files)
EOT
  if [ "${os}" = macos ] && [ -f "${paths_file}" ]; then
    if ! root_alone_file "${paths_file}"; then
      warn "root does not write ${paths_file}: it is a link, or an account other than root can change a directory on the way to it; it is left in place"
    elif [ "$(cat "${paths_file}")" = "${daemon_bin}" ]; then
      as_root "${rm}" "${paths_file}" || die "could not remove ${paths_file}"
      say "Removed nova-nix from PATH in ${paths_file}"
    else
      warn "${paths_file} holds more than this installer wrote; left in place"
    fi
  fi
}

delete_build_user() {
  case ${os} in
    linux) as_root "${userdel}" "$1" || die "could not remove the user $1" ;;
    macos) as_root "${dscl}" . -delete "/Users/$1" || die "could not remove the user $1" ;;
  esac
}

delete_build_group() {
  case ${os} in
    linux) as_root "${groupdel}" "${build_group}" || die "could not remove the group ${build_group}" ;;
    macos) as_root "${dseditgroup}" -o delete "${build_group}" || die "could not remove the group ${build_group}" ;;
  esac
}

# Removes the build users this installer made, and the group once it holds no
# one else. A user or a group of these names that it did not make is left.
remove_build_accounts() {
  others=no
  number=1
  while [ "${number}" -le "${build_user_count}" ]; do
    build_name=$(build_user_name "${number}")
    read_account "${build_name}"
    if [ -z "${account_name}" ]; then
      :
    elif account_is_ours "${number}"; then
      delete_build_user "${build_name}"
      say "Removed the user ${build_name}"
    else
      warn "left the user ${build_name} in place: this installer did not make it"
      others=yes
    fi
    number=$((number + 1))
  done
  read_group "${build_group}"
  if [ -z "${group_name}" ]; then
    return 0
  fi
  if [ "${group_gid}" != "${build_gid}" ]; then
    warn "left the group ${build_group} in place: it is gid ${group_gid}, and this installer makes it gid ${build_gid}"
    return 0
  fi
  for member in ${group_members}; do
    if ! is_build_user_name "${member}"; then
      others=yes
    fi
  done
  if [ "${others}" = yes ]; then
    warn "left the group ${build_group} in place: it holds accounts this installer did not make"
  else
    delete_build_group
    say "Removed the group ${build_group}"
  fi
}

# Removes the program of the install and what a run that stopped left beside it.
remove_daemon_program() {
  for path in "${daemon_root}" "${daemon_root}".new.* "${daemon_root}".previous.*; do
    if [ -e "${path}" ] || [ -L "${path}" ]; then
      as_root "${rm}" -rf "${path}" || die "could not remove ${path}"
      say "Removed ${path}"
    fi
  done
}

# Removes directory $1, root's, once nothing is in it, and says when something is.
remove_root_dir_if_empty() {
  if [ ! -d "$1" ] || [ -L "$1" ]; then
    return 0
  fi
  if [ -n "$(find "$1/" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
    say "Left $1 in place: it holds more than the daemon keeps there"
  else
    as_root "${rmdir}" "$1" || die "could not remove $1"
    say "Removed $1"
  fi
}

# Removes what the daemon keeps in /nix/var/nix, and the directories above it
# once nothing else is in them.
remove_daemon_state() {
  for dir in "${socket_dir}" "${pool_dir}"; do
    if [ -d "${dir}" ] && [ ! -L "${dir}" ]; then
      as_root "${rm}" -rf "${dir}" || die "could not remove ${dir}"
      say "Removed ${dir}"
    fi
  done
  remove_root_dir_if_empty "${system_state}"
  remove_root_dir_if_empty "${nix_root}/var"
}

# Dies unless /nix, which holds no store, is root's and this installer's or this
# user's, and the directories the daemon keeps its state in are as
# check_daemon_dirs wants them. Sets user_owned and acl_scan as check_daemon_store
# does.
check_nix_without_store() {
  user_owned=no
  name_store "${nix_root}" ""
  check_record_path "${nix_root}"
  owner=$(owner_of "${nix_root}") || die "cannot read the owner of ${nix_root}; leaving it in place"
  case ${owner} in
    "${root_uid}") check_nix_adopted "${nix_root}" "" "" ;;
    "$(id -u)") user_owned=yes ;;
    *) die "${nix_root} belongs to uid ${owner}, not to root or $(id -un); leaving it in place" ;;
  esac
  check_daemon_dirs "${nix_root}"
  check_state_tree "${nix_root}"
  note_acl_scan "${nix_root}"
}

# Dies when /nix or the store is a link, or the store is neither the daemon's
# nor this user's, or /nix is another account's, before anything is removed. On
# macOS the volume is what --remove-store removes.
check_daemon_store_removable() {
  for path in "${nix_root}" "${store}"; do
    if [ -L "${path}" ]; then
      die "${path} is a symbolic link; leaving everything in place"
    fi
  done
  case ${os}-${remove_store} in
    macos-yes) find_store_volume_macos ;;
    *)
      if [ -d "${store}" ]; then
        check_daemon_store "${nix_root}" recorded
      elif [ -d "${nix_root}" ]; then
        check_nix_without_store
      fi
      ;;
  esac
}

# Gives what is in the store to the user who runs this, who may remove it, or
# install nova-nix for one user with it, as a single-user install keeps it. Its
# group's and everyone's write bits go too, since the store is given to the
# user's own group, which others may be in. All of it is done while /nix is
# still root's, so that this user cannot put a link in the place of the store
# for root's chmod and chown to follow; /nix is given last.
hand_back_store() {
  if [ ! -d "${store}" ]; then
    return 0
  fi
  check_plain_dir "${store}"
  as_root "${chmod}" -R go-w "${store}" || die "could not remove the write bits of ${store}"
  as_root "${chmod}" 0755 "${store}" || die "could not set the mode of ${store}"
  as_root "${chown}" -R -h "$(id -u):$(id -g)" "${store}" || die "could not give ${store} to $(id -un)"
}

# Removes the record in /nix that /nix is root's for the daemon, the last thing
# an install for every user leaves, so that a run that stops before it is found
# by it, and finished by running this again.
remove_daemon_record() {
  as_root "${rm}" -f "${daemon_record}" || die "could not remove ${daemon_record}"
}

# Gives /nix to the user who runs this, once the store in it and the rest of the
# install are done with, and then removes the record. A run that stops between
# leaves the record, in a /nix that is root's or this user's, and running it again
# takes /nix back and finishes.
hand_back_nix_root() {
  if [ -d "${store}" ]; then
    as_root "${chown}" -h "$(id -u):$(id -g)" "${nix_root}" || die "could not give ${nix_root} to $(id -un)"
    say "The store in ${store} is $(id -un)'s now; --uninstall --remove-store removes it"
  fi
  remove_daemon_record
}

# Removes the store. /nix and the directories the daemon kept its state in go
# with the rest of the install.
remove_daemon_store_linux() {
  if [ -d "${store}" ]; then
    as_root "${rm}" -rf "${store}" || die "could not remove ${store}"
    say "Removed ${store}"
  fi
}

# The order is the checks, which refuse before anything changes what they can
# tell, then /nix, the directories the daemon keeps its state in and the rest of
# /nix outside the store, taken for root and recorded, and the checks again on
# what only root can change; then the service, the store, the startup file lines,
# the build users, the program and the daemon's state. The record is the last to
# go, after /nix is given back to this user, or before it is removed with the
# store, so that a run that stops before it, once it is written, is found by it
# and finished by running this again. Where upstream Nix manages the store this
# refuses before anything changes: upstream makes the same build users and group,
# which are traces of an install for every user though they are not this
# installer's, and the store is not this installer's to hand back or remove. A
# store on a macOS volume that --remove-store deletes is not taken first, since
# nothing under it is read or changed before the volume goes.
uninstall_daemon() {
  if ! daemon_traces; then
    say "nova-nix is not installed for every user on this machine"
    return 0
  fi
  if upstream_present; then
    die "upstream Nix manages ${store} on this machine; leaving everything in place"
  fi
  check_daemon_tools
  check_root_access
  check_daemon_store_removable
  check_acl_tools
  case ${os}-${remove_store} in
    macos-yes) ;;
    *)
      freeze_nix "${state_removing}"
      check_daemon_root
      check_daemon_store_removable
      if [ -d "${nix_root}" ]; then
        write_daemon_record "${state_removing}"
      fi
      ;;
  esac
  if [ -f "${service_file}" ]; then
    remove_service || die "could not remove the service ${service_file}"
    say "Removed the service ${service_file}"
  fi
  case ${os} in
    macos)
      as_root "${rm}" -f "${daemon_log}" || die "could not remove ${daemon_log}"
      ;;
  esac
  case ${os}-${remove_store} in
    macos-yes) ;;
    *) as_root "${rm}" -f "${socket}" || die "could not remove ${socket}" ;;
  esac
  case ${remove_store}-${os} in
    yes-linux) remove_daemon_store_linux ;;
    yes-macos) remove_store_macos ;;
    *) hand_back_store ;;
  esac
  remove_system_lines
  remove_build_accounts
  remove_daemon_program
  remove_daemon_state
  case ${remove_store}-${os} in
    yes-linux)
      remove_daemon_record
      remove_root_dir_if_empty "${nix_root}"
      ;;
    yes-macos) ;;
    *) hand_back_nix_root ;;
  esac
  if [ "${remove_store}" = yes ]; then
    remove_user_state
  fi
  say "nova-nix is removed for every user."
}

# ---------------------------------------------------------------------------
# Install and uninstall
# ---------------------------------------------------------------------------

make_scratch() {
  scratch=$(mktemp -d "${HOME}/${install_dir}.XXXXXX") || die "could not create a directory in ${HOME}"
}

# Sets up the store where nova-nix looks for it, unless upstream Nix manages
# it there, which is left alone.
setup_store() {
  if upstream_present; then
    upstream_warning
    return 0
  fi
  case ${os} in
    linux) setup_store_linux ;;
    macos) setup_store_macos ;;
  esac
}

install_nova_nix() {
  check_root
  make_scratch
  fetch_release
  verify
  unpack
  setup_store
  place
  add_path_lines
  say "${reported} is installed in ${root}."
  say "Open a new shell to use it, or run: export PATH=\"${HOME}/${profile_bin}:${root}/bin:\${PATH}\""
}

# Everything that can refuse runs before anything is removed, so a refusal
# leaves the install as it was.
uninstall_nova_nix() {
  if { [ -e "${root}" ] || [ -L "${root}" ]; } && ! is_install "${root}"; then
    die "${root} does not hold a nova-nix install; leaving it in place"
  fi
  if [ "${remove_store}" = yes ]; then
    if daemon_present; then
      die "the store in ${store} is the daemon's; remove it with --uninstall --daemon --remove-store"
    fi
    if upstream_present; then
      die "upstream Nix manages ${store} on this machine; leaving everything in place"
    fi
    case ${os} in
      linux) check_store_removable_linux ;;
      macos) find_store_volume_macos ;;
    esac
  fi
  make_scratch
  remove_path_lines
  if [ -e "${root}" ]; then
    rm -rf "${root}" || die "could not remove ${root}"
    say "Removed ${root}"
  else
    say "nova-nix is not installed in ${root}"
  fi
  case ${remove_store}-${os} in
    yes-linux) remove_store_linux ;;
    yes-macos) remove_store_macos ;;
    *)
      if daemon_present; then
        say "nova-nix is installed for every user on this machine; --uninstall --daemon removes that"
      elif [ -d "${store}" ]; then
        say "The store in ${store} is kept; --uninstall --remove-store removes it"
      fi
      ;;
  esac
  if [ "${remove_store}" = yes ]; then
    remove_user_state
  fi
}

main() {
  scratch=
  previous=
  look=
  made_uuid=
  # What an install for every user has done to the program, which a run that
  # ends early undoes: the staged copy, the previous install moved aside, the
  # new one in place, the service definition it replaced kept, and the daemon
  # stopped to make way for it.
  daemon_stage=
  daemon_previous=
  daemon_aside=no
  daemon_swapped=no
  daemon_stopped=no
  daemon_service_kept=no
  # Whether the previous service was disabled, which the rollback leaves it.
  daemon_service_disabled=no
  # The copy of a root-owned file drop_line_as_root is rewriting.
  edit_tmp=
  # Whether the store is to be given to root, and whether any of what is is
  # this user's, whether an ACL entry could be on it, and whether the program in
  # place is one this installer installed.
  convert=no
  user_owned=no
  acl_scan=no
  previous_ours=no
  # Whether a root's file with another name, a hard link, is refused in what is
  # given to root: set by the first look at /nix, which finds it empty only when
  # no run has given anything to root yet.
  hazard_links=
  # Whether root access has been checked, after which root looks at paths that
  # are closed to this user.
  root_checked=no
  # The question to the daemon in the background, and the watch that stops it.
  probe_pid=
  watchdog_pid=
  # From the start, so that what a run sets up, a mount to look at a volume
  # among it, is undone when the run exits or is stopped by HUP, INT, QUIT
  # or TERM. A KILL runs no trap.
  trap cleanup EXIT
  trap 'exit 1' HUP INT QUIT TERM
  version=
  from=
  mode=install
  daemon=no
  remove_store=no
  # Whether a store is left that no path shows: set by a macOS removal that
  # leaves a volume it has no record of.
  store_kept=no
  while [ "$#" -gt 0 ]; do
    case $1 in
      --version | --version=*)
        if [ "$1" = --version ]; then
          [ "$#" -ge 2 ] || usage_error "--version needs a release, such as 0.10.0.0"
          version=$2
          shift
        else
          version=${1#--version=}
        fi
        shift
        [ -n "${version}" ] || usage_error "--version needs a release, such as 0.10.0.0"
        ;;
      --from | --from=*)
        if [ "$1" = --from ]; then
          [ "$#" -ge 2 ] || usage_error "--from needs a directory"
          from=$2
          shift
        else
          from=${1#--from=}
        fi
        shift
        [ -n "${from}" ] || usage_error "--from needs a directory"
        ;;
      --uninstall)
        [ "${mode}" != store ] || usage_error "--store-only and --uninstall cannot be used together"
        mode=uninstall
        shift
        ;;
      --store-only)
        [ "${mode}" != uninstall ] || usage_error "--store-only and --uninstall cannot be used together"
        [ "${daemon}" != yes ] || usage_error "--store-only and --daemon cannot be used together"
        mode=store
        shift
        ;;
      --daemon)
        [ "${mode}" != store ] || usage_error "--store-only and --daemon cannot be used together"
        daemon=yes
        shift
        ;;
      --remove-store)
        remove_store=yes
        shift
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      *) usage_error "unknown argument: $1" ;;
    esac
  done
  if [ "${version}" = latest ]; then
    version=
  fi
  if [ -n "${version}" ]; then
    is_release "${version}" || usage_error "--version must name a release, such as 0.10.0.0, or be latest"
    version=${version#v}
  fi
  if [ -n "${from}" ] && [ -n "${version}" ]; then
    usage_error "--from and --version cannot be used together"
  fi
  if [ "${mode}" = uninstall ] && { [ -n "${from}" ] || [ -n "${version}" ]; }; then
    usage_error "--uninstall takes no --version or --from"
  fi
  if [ "${mode}" = store ] && { [ -n "${from}" ] || [ -n "${version}" ]; }; then
    usage_error "--store-only takes no --version or --from"
  fi
  if [ "${remove_store}" = yes ] && [ "${mode}" != uninstall ]; then
    usage_error "--remove-store goes with --uninstall"
  fi
  if [ -z "${HOME:-}" ] || [ ! -d "${HOME}" ]; then
    die "HOME is not set to a directory"
  fi
  root=${HOME}/${install_dir}

  detect_platform
  # Run through sudo with the caller's HOME, the install, its PATH lines and
  # /nix would all be root's, in a home that is not.
  if [ "$(owner_of "${HOME}")" != "$(id -u)" ]; then
    die "$(id -un) does not own HOME, ${HOME}; run the installer as the user it is for, without sudo"
  fi
  case ${mode}-${daemon} in
    install-yes) install_daemon ;;
    install-no)
      refuse_when_daemon_present
      install_nova_nix
      ;;
    store-no)
      refuse_when_daemon_present
      setup_store
      ;;
    uninstall-yes) uninstall_daemon ;;
    uninstall-no) uninstall_nova_nix ;;
  esac
}

main "$@"
