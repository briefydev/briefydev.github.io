#!/bin/sh
# briefy on this machine in one line (T13):
#
#     curl -fsSL https://briefy.sh/install.sh | sh
#
# The release's `latest.json` is read from where it is published, or else from the site, and its signature checked with
# `ssh-keygen -Y verify` against the release key below, or its backup — the ones the binary carries too
# (`src/core/release-sig.ts`) — then this platform's binary is fetched and its sha256 matched to the signed one. It is laid out as agent CLIs lay out their own (2026-10-13):
# `~/.local/share/briefy/versions/<v>/briefy`, and `~/.local/bin/briefy` a link to it; from then on the binary
# updates itself (`src/clients/self-update.ts`), which this script says, with what turns that off. Then
# `briefy doctor --brief` runs once — so the first thing you read is what is ready and what is missing. Nothing else
# is installed: no runtime, no package; the binary is both (D18).
# `BRIEFY_BIN_DIR` and `BRIEFY_DATA_DIR` say where; `BRIEFY_RELEASE` names another release folder or a `file://`
# one, and `BRIEFY_RELEASE_KEY` its key — how the eval proves this script without the network.
set -eu

# The release key's public half: `scripts/release-key.sh` writes it here and into `src/core/release-sig.ts`.
KEY='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIL7iVINoyELNjQi1QDo0Tb7LiyNqa/OJbtDyXSOwIGiq'
# The backup key's public half, '' until there is one: `scripts/release-key.sh --backup <file.pub>` writes it here and
# into `src/core/release-sig.ts`. A release that either key signed is believed, so the release key can be lost and
# a release still be made that every install takes.
BACKUP_KEY=''
NAMESPACE=briefy-release

os=$(uname -s | tr '[:upper:]' '[:lower:]')
arch=$(uname -m)
case "$os" in
  darwin | linux) ;;
  *) echo "briefy runs on macOS, Linux and WSL2; this is $os" >&2; exit 1 ;;
esac
case "$arch" in
  arm64 | aarch64) arch=arm64 ;;
  x86_64 | amd64) arch=x64 ;;
  *) echo "no briefy binary is built for $arch (arm64 and x64 are)" >&2; exit 1 ;;
esac

platform="$os-$arch"
base="${BRIEFY_RELEASE:-https://briefy.sh}"
base="${base%/}"
key="${BRIEFY_RELEASE_KEY:-$KEY}"
# The backup is this release's own: another release's key (`BRIEFY_RELEASE_KEY`) comes alone.
backup=''
[ -n "${BRIEFY_RELEASE_KEY:-}" ] || backup=$BACKUP_KEY
data="${BRIEFY_DATA_DIR:-$HOME/.local/share/briefy}"
dir="${BRIEFY_BIN_DIR:-$HOME/.local/bin}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

refuse() {
  echo "$1: nothing installed" >&2
  exit 1
}
fetch() {
  if command -v curl >/dev/null; then curl -fsSL "$1" -o "$2"; else wget -qO "$2" "$1"; fi
}
# The same signed files in the repository the site is published from. Asked first, since the site can hand out a copy ten
# minutes old: just after a release, that is the one before it. A release folder of your own is read alone.
PUBLISHED=https://api.github.com/repos/briefydev/briefydev.github.io/contents
fetch_published() {
  as_file='Accept: application/vnd.github.raw+json'
  if command -v curl >/dev/null; then curl -fsSL --max-time 10 -H "$as_file" "$PUBLISHED/$1" -o "$tmp/$1"
  else wget -q -T 10 --header "$as_file" -O "$tmp/$1" "$PUBLISHED/$1"; fi 2> /dev/null
}
signed() {
  ssh-keygen -Y verify -f "$tmp/signers" -I "$NAMESPACE" -n "$NAMESPACE" -s "$tmp/latest.json.sig" < "$tmp/latest.json" > /dev/null 2>&1
}
# The binary, over a line that is slow or breaks: no limit on the whole, a connection that brings nothing for a minute is
# dropped, and the next goes on from the byte the file ends at. Five in a row that bring nothing end it.
fetch_on() {
  bar=-s
  [ ! -t 2 ] || bar=--progress-bar
  empty=0
  while [ "$empty" -lt 5 ]; do
    had=$(wc -c 2> /dev/null < "$2" || echo 0)
    code=0
    if command -v curl >/dev/null; then
      curl -fSL "$bar" --connect-timeout 30 --speed-limit 1 --speed-time 60 -C - "$1" -o "$2" || code=$?
    else
      wget -q -c -T 60 -O "$2" "$1" || code=$?
    fi
    [ "$code" -ne 0 ] || return 0
    # 22: the server refused it; 33: it cannot go on from the middle; 37: no such file on this machine.
    case "$code" in
      22 | 37) return 1 ;;
      33) rm -f "$2" ;;
    esac
    now=$(wc -c 2> /dev/null < "$2" || echo 0)
    if [ "$now" -gt "$had" ]; then empty=0; else empty=$((empty + 1)); fi
    sleep 2
  done
  return 1
}
sum() {
  if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi
}
# One field of the line that holds it: `latest.json` is written one platform to a line (`scripts/publish-latest.sh`).
field() {
  printf '%s\n' "$1" | sed -n "s/.*\"$2\": *\"\\([^\"]*\\)\".*/\\1/p" | head -n 1
}

[ -n "$key" ] || refuse "this install script carries no release key yet"
command -v ssh-keygen >/dev/null || refuse "ssh-keygen (OpenSSH) checks the release's signature and is not on this machine — install openssh-client and run this again"
# OpenSSH before 8.1 has no `-Y`: asked for it, its `ssh-keygen` prints its usage, and that usage names no
# `-Y verify`. Said here, before anything is fetched: left to the check below, an old tool read as a release nobody
# signed, which is what tampering looks like. One that knows `-Y` says what this bare call lacks, and goes on.
case "$(ssh-keygen -Y verify < /dev/null 2>&1 || true)" in
  *'-Y verify'*) ;;
  *usage:*) refuse "ssh-keygen on this machine is too old to check the release's signature — that takes OpenSSH 8.1 or newer; update OpenSSH and run this again" ;;
esac

echo "$NAMESPACE $key" > "$tmp/signers"
[ -z "$backup" ] || echo "$NAMESPACE $backup" >> "$tmp/signers"
# A fetch that fails is said in a sentence of this script's: left to `set -e`, the last word was the fetcher's own
# bare line (a 404), which names no release and does not say that nothing was installed.
doubt=''
if [ -z "${BRIEFY_RELEASE:-}" ] && fetch_published latest.json && fetch_published latest.json.sig && signed; then
  echo "read the newest release from GitHub, where it is published"
else
  [ -n "${BRIEFY_RELEASE:-}" ] || doubt=yes
  echo "fetching $base/latest.json"
  fetch "$base/latest.json" "$tmp/latest.json" || refuse "$base/latest.json did not download — no release is published there yet, or the network is down"
  fetch "$base/latest.json.sig" "$tmp/latest.json.sig" || refuse "$base/latest.json.sig, the release's signature, did not download"
  signed || refuse "latest.json is not signed by Briefy's release key"
fi

version=$(field "$(cat "$tmp/latest.json")" version)
case "$version" in
  '' | *[!0-9A-Za-z.-]*) refuse "latest.json names no version" ;;
esac
[ -z "$doubt" ] || echo "$base names briefy $version, and its answer can be ten minutes old; GitHub, where it is published, could not be read, so a newer release may be out"
line=$(grep "\"$platform\":" "$tmp/latest.json" || true)
url=$(field "$line" url)
want=$(field "$line" sha256)
[ -n "$url" ] && [ -n "$want" ] || refuse "release $version has no binary for $platform"
# The gzipped copy where the release has one: under half the bytes.
packed=$(field "$line" gz)
packed_sum=$(field "$line" gzSha256)
# Where the same files are too, for when the first place does not answer.
second=$(field "$line" backup)
if [ -n "$packed" ] && [ -n "$packed_sum" ] && command -v gunzip >/dev/null; then
  url=$packed
  [ -z "$second" ] || second=$second.gz
else packed=''; fi
case "$url" in
  *://*) ;;
  *) url="$base/$url" ;;
esac

binary_into() {
  fetch_on "$url" "$1" && return 0
  [ -n "$second" ] || return 1
  echo "$url did not answer: fetching from $second"
  fetch_on "$second" "$1"
}
echo "fetching briefy $version for $platform"
if [ -n "$packed" ]; then
  binary_into "$tmp/briefy.gz" || refuse "briefy $version for $platform did not download from $url"
  got=$(sum "$tmp/briefy.gz" | cut -d ' ' -f 1)
  [ "$packed_sum" = "$got" ] || refuse "the checksum of briefy $version for $platform, gzipped, does not match the signed one (got $got, signed $packed_sum)"
  gunzip -c "$tmp/briefy.gz" > "$tmp/briefy" || refuse "briefy $version for $platform did not unpack"
else
  binary_into "$tmp/briefy" || refuse "briefy $version for $platform did not download from $url"
fi
got=$(sum "$tmp/briefy" | cut -d ' ' -f 1)
[ "$want" = "$got" ] || refuse "the checksum of briefy $version for $platform does not match the signed one (got $got, signed $want)"

home="$data/versions/$version"
staged="$data/versions/.$version.$$.partial"
mkdir -p "$staged" "$dir"
install -m 755 "$tmp/briefy" "$staged/briefy"
says=$("$staged/briefy" --version 2>/dev/null || true)
# A binary that says nothing on a Linux whose C library is musl (Alpine) did not start at all: the Linux builds are
# linked to glibc (`.github/workflows/release.yml` builds them on Ubuntu). Said, since the binary cannot say it.
why=''
[ -n "$says" ] || ! ls /lib/ld-musl-* > /dev/null 2>&1 || why=" — this Linux uses musl (Alpine), and the Linux build needs glibc"
[ "$says" = "$version" ] || { rm -rf "$staged"; refuse "the binary says ${says:-nothing} to --version, not $version$why"; }
# A copy of this version already here is kept only while it is the signed one. One that is not — cut short, written
# over — is replaced: running this line again is how an install is repaired, and it said "installed" over a damaged
# copy it had left as it was. The old folder is moved aside first, so `versions/<v>` is never half of each.
if [ -e "$home/briefy" ] && [ "$(sum "$home/briefy" | cut -d ' ' -f 1)" = "$want" ]; then
  rm -rf "$staged"
else
  [ ! -e "$home" ] || mv "$home" "$staged.old"
  mv "$staged" "$home"
  rm -rf "$staged.old"
fi
# The link moves in one step: a new one beside it, renamed over it.
ln -s "$home/briefy" "$dir/briefy.$$.next"
mv -f "$dir/briefy.$$.next" "$dir/briefy"
echo "installed $dir/briefy — briefy $("$dir/briefy" --version)"
# A daemon still on the old build moves to this one at its next safe moment, so no window keeps talking to it. The
# daemon answers the ask at once: a no ends the command, and is shown with the command that restarts now; a yes leaves
# it waiting on the agents, which it says as its first line (`stop.ts`). Any other word is its last, so its end is
# waited for. What it says after this script has gone is kept.
if [ -S "${BRIEFY_HOME:-$HOME/.briefy}/briefy.sock" ]; then
  said="$data/restart.log"
  : > "$said"
  nohup "$dir/briefy" restart --if-no-card > "$said" 2>&1 &
  asked=$!
  looks=0
  while kill -0 "$asked" 2> /dev/null && ! grep -q '^waiting for ' "$said" && [ "$looks" -lt 5 ]; do
    sleep 1
    looks=$((looks + 1))
  done
  if kill -0 "$asked" 2> /dev/null; then
    echo "asked the briefy already running to restart on $version once its agents are between turns and no card waits; briefy restart does it now"
    echo "what that restart says is kept in $said"
  elif wait "$asked"; then
    echo "restarted the briefy already running on $version"
  else
    why=$(tail -n 1 "$said")
    echo "the briefy already running did not restart on $version — ${why:-it gave no reason}; briefy restart does it now"
  fi
fi
case ":$PATH:" in
  *":$dir:"*)
    # On the PATH, and still not what a typed `briefy` runs where another copy comes first: a checkout's link, an
    # npm install. Unsaid, the person went on running the old one and read "installed" above it.
    first=$(command -v briefy 2> /dev/null || true)
    [ -z "$first" ] || [ "$first" = "$dir/briefy" ] || echo "typing briefy still runs $first, which comes before $dir on your PATH: remove that one, or put $dir first"
    ;;
  *) echo "$dir is not on your PATH yet: add  export PATH=\"$dir:\$PATH\"  to your shell's rc file" ;;
esac
# Folders named for this run are named for every later one too (`src/core/versions.ts layoutOf` reads the same two):
# without them a running briefy does not know this copy as an install of this script's, and only says a newer release.
[ -z "${BRIEFY_BIN_DIR:-}${BRIEFY_DATA_DIR:-}" ] || echo 'BRIEFY_BIN_DIR and BRIEFY_DATA_DIR placed this install: keep them set where briefy runs, or it only tells you of a newer release instead of installing it.'
# What this copy does from now on without being asked (`src/clients/update-notice.ts`), and the two settings that
# change it (`update` in `src/core/config.ts`). No command or switch sets them, so the file is what is named.
echo 'briefy checks for a newer release each time you open it and every hour, and installs it by itself: it restarts between agent turns, or after two minutes if they are still going.'
echo 'To get only a notice instead, put "update": { "auto": false } in ~/.briefy/config.json; "update": { "check": false } turns the check off.'
# The doctor, briefly: what is missing, or that it is ready and the one step after it. It exits 1 when something
# is missing; the install itself has succeeded. `briefy doctor` lists everything.
"$dir/briefy" doctor --brief || true
