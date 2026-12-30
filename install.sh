#!/bin/sh
# Install, upgrade or remove nova-nix on Linux or macOS.
#
#   curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh
#
# Arguments go after `sh -s --`; --help lists them. The script downloads a
# release archive and the release's SHA256SUMS, refuses an archive that does not
# match, unpacks it in a folder of its own, runs that release's nova-nix self
# install or self uninstall, and removes the folder. nova-nix says what it will
# do and asks before it does it, and asks sudo for what takes root.
#
# Nothing happens until main, in braces on the last line, so a download cut
# short does nothing.

set -eu

repo=Novavero-AI/nova-nix
# The oldest release that has the self commands this script runs on Linux and
# macOS. action.yml reads it from this line.
self_version=0.27.0.0
download_retries=3
usage_status=2
scratch=

say() { printf '%s\n' "$*" >&2; }
die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<USAGE
Install, upgrade or remove nova-nix on Linux or macOS.

Usage: install.sh [--daemon] [--version VERSION | --from DIR] [--yes]
       install.sh --store-only [--version VERSION | --from DIR] [--yes]
       install.sh --uninstall [--daemon] [--remove-store] [--yes]

  --daemon           install for every user of this machine; with --uninstall,
                     remove that install
  --version VERSION  use this release, ${self_version} or later, not the latest
  --from DIR         use the archive in DIR, checked against DIR/SHA256SUMS
  --store-only       set up /nix for the store, and install nothing
  --uninstall        remove nova-nix, and keep the store
  --remove-store     with --uninstall, remove the store and what nova-nix keeps
                     for this user too
  --yes              go ahead without asking
  -h, --help         show this help

Run it again to upgrade. What nova-nix does is described at
https://novavero.ai/docs/nova-nix/cli#self-install
USAGE
}

usage_error() {
  printf 'error: %s (--help lists the options)\n' "$*" >&2
  exit "${usage_status}"
}

# ---------------------------------------------------------------------------
# The release
# ---------------------------------------------------------------------------

detect_platform() {
  case $(uname -s) in
    Linux)
      os=linux
      requirement='it needs glibc 2.38 or newer, libgmp.so.10 and libz.so.1'
      ;;
    Darwin)
      os=macos
      requirement='it needs macOS 26 or newer'
      ;;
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
}

# Whether $1 is four numbers between dots. It becomes a path segment of the
# download URL, so nothing else is let in.
is_release() {
  case $1 in
    *[!0-9.]* | .* | *. | *..* | *.*.*.*.*) return 1 ;;
    *.*.*.*) ;;
    *) return 1 ;;
  esac
}

# Refuses a release that does not install itself on Linux and macOS.
require_self_install() {
  awk -v have="$1" -v want="${self_version}" 'BEGIN {
    split(have, h, "."); split(want, w, ".")
    for (i = 1; i <= 4; i++) if (h[i] + 0 != w[i] + 0) exit !(h[i] + 0 > w[i] + 0)
  }' || die "nova-nix $1 does not install itself on this system: install a release before ${self_version} with v1.9.2 of Novavero-AI/install-nova-nix"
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
  case ${answer%% *} in
    3??) ;;
    *) die "GitHub answered ${url} with HTTP ${answer%% *}" ;;
  esac
  tag_prefix=https://github.com/${repo}/releases/tag/v
  case ${answer#* } in
    "${tag_prefix}"*) printf '%s\n' "${answer#* "${tag_prefix}"}" ;;
    *) die "${repo} has no release to install" ;;
  esac
}

download() {
  say "Downloading $1"
  curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
    --retry "${download_retries}" --output "$2" "$1" \
    || die "downloading $1 failed"
}

# Gets the archive and SHA256SUMS into the scratch folder, from the folder
# --from names or from the release's page.
fetch_release() {
  if [ -n "${from}" ]; then
    for file in "${archive}" SHA256SUMS; do
      [ -f "${from}/${file}" ] || die "${from} holds no ${file}"
      cp "${from}/${file}" "${scratch}/${file}" || die "could not copy ${from}/${file}"
    done
    return 0
  fi
  command -v curl >/dev/null 2>&1 || die "curl is needed to download nova-nix"
  if [ -z "${version}" ] || [ "${version}" = latest ]; then
    version=$(latest_version) || exit 1
  fi
  version=${version#v}
  is_release "${version}" || die "a release is named by four numbers between dots, such as ${self_version}, or latest"
  require_self_install "${version}"
  base=https://github.com/${repo}/releases/download/v${version}
  download "${base}/${archive}" "${scratch}/${archive}"
  download "${base}/SHA256SUMS" "${scratch}/SHA256SUMS"
}

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sum=$(sha256sum <"$1")
  elif command -v shasum >/dev/null 2>&1; then
    sum=$(shasum -a 256 <"$1")
  else
    die "no sha256sum or shasum to check the download with"
  fi || die "could not compute the SHA-256 of $1"
  printf '%s\n' "${sum%% *}"
}

# Checks the archive against the one line of SHA256SUMS that names it. The name
# is compared as a string, since it is full of dots a pattern would let match
# anything.
verify() {
  expected=$(awk -v name="${archive}" '{ file = $2; sub(/^\*/, "", file); if (file == name) print tolower($1) }' \
    "${scratch}/SHA256SUMS") || die "could not read SHA256SUMS"
  case ${expected} in
    '') die "SHA256SUMS lists no checksum for ${archive}" ;;
    *[!0-9a-f]*) die "SHA256SUMS does not list exactly one checksum for ${archive}" ;;
  esac
  actual=$(sha256_of "${scratch}/${archive}") || exit 1
  [ "${actual}" = "${expected}" ] \
    || die "${archive} does not match its checksum in SHA256SUMS (expected ${expected}, got ${actual}); refusing to run it"
  say "${archive} matches its checksum in SHA256SUMS"
}

# Unpacks the archive and shows that its nova-nix runs here and installs
# itself. A folder of --from can hold a release of any age.
unpack() {
  tar -xzf "${scratch}/${archive}" -C "${scratch}" || die "could not unpack ${archive}"
  program=${scratch}/${stem}/bin/nova-nix
  [ -x "${program}" ] || die "cannot run a program in ${scratch}; set TMPDIR to a folder that allows it"
  answer=$("${program}" --version) \
    || die "the nova-nix in ${archive} does not run on this machine: ${requirement}"
  require_self_install "${answer#nova-nix }"
}

# ---------------------------------------------------------------------------
# The run
# ---------------------------------------------------------------------------

# Runs the program where it can ask. Under `curl | sh` the shell's input is this
# script, so the program reads the terminal that standard error is, where it is
# one. /dev/tty is not used: on macOS, nova-nix does not see the first Ctrl-C
# while it waits on it.
run_program() {
  if [ ! -t 0 ] && [ -t 2 ]; then
    "${program}" "$@" <&2
  else
    "${program}" "$@"
  fi
}

cleanup() {
  if [ -n "${scratch}" ]; then
    rm -rf "${scratch}" || say "warning: could not remove ${scratch}"
  fi
}

main() {
  version=
  from=
  action=install
  daemon=
  store_only=
  remove_store=
  yes=
  while [ "$#" -gt 0 ]; do
    # --option=VALUE is read as --option VALUE.
    case $1 in
      --version=* | --from=*)
        option=${1%%=*} value=${1#*=}
        shift
        set -- "${option}" "${value}" "$@"
        ;;
    esac
    case $1 in
      --version | --from)
        [ "$#" -ge 2 ] && [ -n "$2" ] || usage_error "$1 needs a value"
        case $1 in
          --version) version=$2 ;;
          --from) from=$2 ;;
        esac
        shift
        ;;
      --uninstall) action=uninstall ;;
      --daemon) daemon=$1 ;;
      --store-only) store_only=$1 ;;
      --remove-store) remove_store=$1 ;;
      --yes) yes=$1 ;;
      -h | --help)
        usage
        return 0
        ;;
      *) usage_error "unknown option $1" ;;
    esac
    shift
  done
  if [ -n "${from}" ] && [ "${version:-latest}" != latest ]; then
    usage_error "--version and --from cannot be used together"
  fi
  detect_platform

  trap cleanup EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 131' QUIT
  trap 'exit 143' TERM
  # Without a template, macOS's mktemp ignores TMPDIR.
  scratch=$(mktemp -d "${TMPDIR:-/tmp}/nova-nix.XXXXXX") || die "could not create a temporary folder"
  fetch_release
  verify
  unpack
  # nova-nix refuses the options that do not go together.
  run_program self "${action}" ${daemon:+"${daemon}"} ${store_only:+"${store_only}"} \
    ${remove_store:+"${remove_store}"} ${yes:+"${yes}"}
}

{ main "$@"; }
