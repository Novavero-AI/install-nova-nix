#!/usr/bin/env bash
# Check what install.sh does itself, under the shell named, against releases
# made here: a stand-in that only prints what it is run with takes nova-nix's
# place, and one takes curl's, so nothing is installed and nothing downloaded.
#
# Usage: .github/check-install-sh.sh SHELL
#   SHELL   the shell install.sh is run with, such as sh, dash or bash
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "usage: $0 SHELL" >&2
  exit 2
fi
shell=$1
installer=$(cd "$(dirname "$0")/.." && pwd)/install.sh

fail() {
  echo "::error::$shell: $*"
  exit 1
}

case $(uname -s) in
  Linux) stem=nova-nix-linux-x64 ;;
  Darwin) stem=nova-nix-macos-arm64 ;;
  *) fail "install.sh serves Linux and macOS" ;;
esac
archive=$stem.tar.gz
# The oldest release install.sh runs, the newest one before it and one far
# past it.
oldest=$(sed -n 's/^self_version=\([0-9.]*\)$/\1/p' "$installer")
[ -n "$oldest" ] || fail "install.sh names no oldest release"
too_old=0.26.0.0
far=0.100.0.0
releases=https://github.com/Novavero-AI/nova-nix/releases
# How many tenths of a second the stand-in has to start in.
start_tenths=300

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# The folder install.sh is given for its scratch folder.  A backslash in a
# path changes what sha256sum prints for it.
tmp="$work/t\\mp"
mkdir "$work/home" "$work/bin" "$tmp"
export HOME="$work/home" ZDOTDIR="$work/home"
export CURL_LOG="$work/curl.log" RELEASE_DIR="$work/release" STARTED="$work/started"
export LATEST="302 $releases/tag/v$oldest"
export PATH="$work/bin:$PATH"

# curl, for the newest release's redirect and for the two downloads, which it
# takes from RELEASE_DIR.  It takes only HTTPS with TLS 1.2 or newer, and as
# curl does, ends with 0 on a page that is not there unless --fail is given.
cat >"$work/bin/curl" <<'CURL'
#!/bin/sh
proto= tls= fail=
while [ "$#" -gt 0 ]; do
  case $1 in
    --output) out=$2 ;;
    --proto) proto=$2 ;;
    --tlsv1.2) tls=1 ;;
    --fail) fail=1 ;;
    https://*) url=$1 ;;
  esac
  shift
done
[ "$proto" = =https ] && [ -n "$tls" ] || exit 2
printf '%s\n' "$url" >>"$CURL_LOG"
case $url in
  */releases/latest) printf '%s' "$LATEST" ;;
  *)
    if ! cp "$RELEASE_DIR/${url##*/}" "$out" 2>/dev/null; then
      [ -z "$fail" ] || exit 22
      echo 'Not Found' >"$out"
    fi
    ;;
esac
CURL
chmod +x "$work/bin/curl"

# Make a release in the folder $1 whose nova-nix says it is version $2.
make_release() {
  mkdir -p "$1/$stem/bin"
  cat >"$1/$stem/bin/nova-nix" <<PROGRAM
#!/bin/sh
if [ "\$1" = --version ]; then
  echo 'nova-nix $2'
  exit 0
fi
printf '%s\\n' "\$0" >'$work/program'
printf 'arguments:'
printf ' [%s]' "\$@"
echo
if [ -t 0 ]; then echo "input: \$(tty)"; else echo 'input: no terminal'; fi
if [ -n "\${WAIT:-}" ]; then
  trap 'exit 1' HUP INT QUIT TERM
  : >"\$STARTED"
  sleep 60
fi
exit "\${STATUS:-0}"
PROGRAM
  chmod +x "$1/$stem/bin/nova-nix"
  pack "$1"
}

# Make the archive and the SHA256SUMS of the release in the folder $1.
pack() {
  tar -C "$1" -czf "$1/$archive" "$stem"
  (cd "$1" && sha "$archive" >SHA256SUMS)
}

sha() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi
}

make_release "$RELEASE_DIR" "$oldest"

# Run a command in a session of its own, which has no terminal, or with a new
# terminal as its own.  With the signal named, send it to the whole session once
# the stand-in has started.  Exits as the command does.
cat >"$work/session.py" <<'PY'
import os, pty, signal, sys, time

mode, started, tenths = sys.argv[1], os.environ["STARTED"], int(sys.argv[2])
command = sys.argv[3:]
if mode == "terminal":
    pid, master = pty.fork()
else:
    pid = os.fork()
    if pid == 0:
        os.setsid()
if pid == 0:
    os.execvp(command[0], command)
if mode == "terminal":
    while True:
        try:
            said = os.read(master, 4096)
        except OSError:
            break
        if not said:
            break
        os.write(1, said.replace(b"\r\n", b"\n"))
elif mode != "none":
    for _ in range(tenths):
        if os.path.exists(started):
            break
        time.sleep(0.1)
    else:
        os.killpg(pid, signal.SIGKILL)
        sys.exit("the stand-in did not start")
    os.killpg(pid, getattr(signal, mode))
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
PY
session() {
  local mode=$1
  shift
  python3 -I "$work/session.py" "$mode" "$start_tenths" "$@"
}

# Run install.sh with the arguments given, keeping what it says and its status.
install_sh() {
  rm -f "$work/program" "$CURL_LOG" "$STARTED"
  status=0
  session none env TMPDIR="$tmp" "$shell" "$installer" "$@" >"$work/out" 2>"$work/err" </dev/null || status=$?
  tmp_is_empty
}

tmp_is_empty() {
  [ -z "$(ls -A "$tmp")" ] || fail "left in TMPDIR: $(ls -A "$tmp")"
}

scratch_is_gone() {
  local program
  program=$(cat "$work/program")
  [ "${program#"$tmp"/}" != "$program" ] || fail "$program is not under TMPDIR"
  [ ! -e "${program%/"$stem"/bin/nova-nix}" ] || fail "the scratch folder of $program is still there"
}

# The arguments after the first reach the program as $1 says.
runs() {
  local expected="arguments:$1"
  shift
  install_sh "$@"
  [ "$status" = 0 ] || fail "$* ended with $status: $(cat "$work/err")"
  grep -qxF -e "$expected" "$work/out" || fail "$* ran the program with: $(cat "$work/out"), not $expected"
  scratch_is_gone
}

# The arguments after the first two end with status $1 and an error that holds
# $2, and the program is not run.
refused() {
  local expected=$1 words=$2
  shift 2
  install_sh "$@"
  [ "$status" = "$expected" ] || fail "$* ended with $status, not $expected: $(cat "$work/err")"
  [ "$(grep -c '^error: ' "$work/err")" = 1 ] || fail "$* did not say one error: $(cat "$work/err")"
  grep -qF -e "$words" "$work/err" || fail "$* did not say '$words': $(cat "$work/err")"
  [ ! -e "$work/program" ] || fail "$* ran the program"
}

nothing_downloaded() {
  [ ! -e "$CURL_LOG" ] || fail "downloaded: $(cat "$CURL_LOG")"
}

# Options.
refused 2 'unknown option --nope' --nope
refused 2 'unknown option --dry-run' --yes --dry-run
refused 2 'unknown option --nope=1' --nope=1
refused 2 '--version needs a value' --version
refused 2 '--version needs a value' --version=
refused 2 '--from needs a value' --from ''
refused 2 '--version and --from cannot be used together' --from "$RELEASE_DIR" --version "$oldest"
nothing_downloaded
install_sh --help
[ "$status" = 0 ] || fail "--help ended with $status"
grep -q '^Usage: install.sh' "$work/out" || fail "--help printed: $(cat "$work/out")"
grep -qF "$oldest or later" "$work/out" || fail "--help does not name $oldest"
nothing_downloaded

# What is passed reaches the program.
runs ' [self] [install]' --from "$RELEASE_DIR"
nothing_downloaded
runs ' [self] [install] [--daemon] [--yes]' --daemon --yes --from="$RELEASE_DIR"
runs ' [self] [install] [--store-only] [--yes]' --store-only --yes --from "$RELEASE_DIR" --version latest
runs ' [self] [install] [--remove-store]' --remove-store --from "$RELEASE_DIR"
runs ' [self] [uninstall] [--daemon] [--remove-store] [--yes]' --uninstall --daemon --remove-store --yes --from "$RELEASE_DIR"
runs ' [self] [uninstall]' --uninstall --from "$RELEASE_DIR"
STATUS=3
export STATUS
install_sh --from "$RELEASE_DIR"
[ "$status" = 3 ] || fail "a program that ended with 3 left install.sh with $status"
scratch_is_gone
unset STATUS

# The download.
for version in '' latest "$oldest" "v$oldest"; do
  if [ -n "$version" ]; then
    runs ' [self] [install]' --version "$version"
  else
    runs ' [self] [install]'
  fi
  expected="$releases/download/v$oldest/$archive"$'\n'"$releases/download/v$oldest/SHA256SUMS"
  case $version in
    '' | latest) expected="$releases/latest"$'\n'"$expected" ;;
  esac
  [ "$(cat "$CURL_LOG")" = "$expected" ] || fail "--version '$version' downloaded: $(cat "$CURL_LOG")"
done
runs ' [self] [uninstall]' --version="$oldest" --uninstall
refused 1 "does not install itself on this system: install a release before $oldest with v1.9.2" --version "$too_old"
nothing_downloaded
for version in 1.2.3 1.2.3.4.5 1..3.4 ../../../../x vv1.2.3.4; do
  refused 1 'a release is named by four numbers' --version "$version"
  nothing_downloaded
done
LATEST='200 ' refused 1 'with HTTP 200'
LATEST="302 $releases" refused 1 'has no release to install'
RELEASE_DIR="$work/nothing" refused 1 "downloading $releases/download/v$oldest/$archive failed"

# A release that is not what it should be.
make_release "$work/old" "$too_old"
refused 1 "nova-nix $too_old does not install itself" --from "$work/old"
mkdir "$work/tampered"
cp "$RELEASE_DIR/$archive" "$RELEASE_DIR/SHA256SUMS" "$work/tampered/"
printf x >>"$work/tampered/$archive"
refused 1 "$archive does not match its checksum in SHA256SUMS" --from "$work/tampered"
RELEASE_DIR="$work/tampered" refused 1 "$archive does not match its checksum in SHA256SUMS"
cp "$RELEASE_DIR/$archive" "$work/tampered/$archive"
: >"$work/tampered/SHA256SUMS"
refused 1 "SHA256SUMS lists no checksum for $archive" --from "$work/tampered"
cat "$RELEASE_DIR/SHA256SUMS" "$RELEASE_DIR/SHA256SUMS" >"$work/tampered/SHA256SUMS"
refused 1 "does not list exactly one checksum for $archive" --from "$work/tampered"
rm "$work/tampered/SHA256SUMS"
refused 1 'holds no SHA256SUMS' --from "$work/tampered"
refused 1 "holds no $archive" --from "$work/nothing"
# A name is compared as a string, not as a pattern.
sed "s/$archive\$/${archive//./X}/" "$RELEASE_DIR/SHA256SUMS" >"$work/tampered/SHA256SUMS"
cp "$RELEASE_DIR/$archive" "$work/tampered/"
refused 1 "SHA256SUMS lists no checksum for $archive" --from "$work/tampered"
# The marker of a file read as binary.
sed "s/  */ */" "$RELEASE_DIR/SHA256SUMS" >"$work/tampered/SHA256SUMS"
runs ' [self] [install]' --from "$work/tampered"

# A release far past the oldest.
make_release "$work/far" "$far"
runs ' [self] [install]' --from "$work/far"
RELEASE_DIR="$work/far" runs ' [self] [install]' --version "$far"

# A program that cannot be run, and one that does not run.
make_release "$work/plain" "$oldest"
chmod -x "$work/plain/$stem/bin/nova-nix"
pack "$work/plain"
refused 1 'set TMPDIR to a folder that allows it' --from "$work/plain"
make_release "$work/broken" "$oldest"
printf '#!/bin/sh\nexit 1\n' >"$work/broken/$stem/bin/nova-nix"
pack "$work/broken"
refused 1 'does not run on this machine' --from "$work/broken"

# The terminal.  Piped into the shell, the program is given the terminal that
# standard error is, by its own name and not as /dev/tty.
# shellcheck disable=SC2016 # The shell in the session expands its arguments.
session terminal env TMPDIR="$tmp" sh -c '"$1" -s -- --from "$2" <"$3"' sh "$shell" "$RELEASE_DIR" "$installer" >"$work/out" ||
  fail "with a terminal: $(cat "$work/out")"
given=$(sed -n 's/^input: //p' "$work/out")
case $given in
  /dev/tty) fail "with a terminal, the program was given /dev/tty" ;;
  /dev/*) ;;
  *) fail "with a terminal: $(cat "$work/out")" ;;
esac
# Where standard error is no terminal, the program is given none.
# shellcheck disable=SC2016
session terminal env TMPDIR="$tmp" sh -c '"$1" -s -- --from "$2" <"$3" 2>"$4"' sh "$shell" "$RELEASE_DIR" "$installer" "$work/err" >"$work/out" ||
  fail "with standard error to a file: $(cat "$work/err")"
grep -qxF 'input: no terminal' "$work/out" || fail "with standard error to a file: $(cat "$work/out")"
session none env TMPDIR="$tmp" "$shell" -s -- --from "$RELEASE_DIR" <"$installer" >"$work/out" 2>"$work/err" || fail "with no terminal: $(cat "$work/err")"
grep -qxF 'input: no terminal' "$work/out" || fail "with no terminal: $(cat "$work/out")"
tmp_is_empty

# A download cut short does nothing: without the last line, and cut at each
# place in it.
last=$(tail -n 1 "$installer")
for ((length = 0; length < ${#last}; length++)); do
  rm -f "$CURL_LOG" "$work/program"
  { sed '$d' "$installer" && printf '%s' "${last:0:length}"; } >"$work/cut"
  session none env TMPDIR="$tmp" "$shell" -s -- --from "$RELEASE_DIR" <"$work/cut" >"$work/out" 2>&1 || true
  [ ! -e "$work/program" ] || fail "a script cut to '${last:0:length}' ran the program"
  ! grep -qF 'matches its checksum' "$work/out" || fail "a script cut to '${last:0:length}' ran: $(cat "$work/out")"
  nothing_downloaded
  tmp_is_empty
done

# An interrupt leaves no scratch folder.
export WAIT=1
for signal in HUP:129 INT:130 QUIT:131 TERM:143; do
  rm -f "$STARTED" "$work/program"
  status=0
  session "SIG${signal%:*}" env TMPDIR="$tmp" "$shell" "$installer" --from "$RELEASE_DIR" >"$work/out" 2>&1 </dev/null || status=$?
  [ "$status" = "${signal#*:}" ] || fail "SIG${signal%:*} ended with $status: $(cat "$work/out")"
  scratch_is_gone
  tmp_is_empty
done

echo "$shell: install.sh is as it should be"
