#!/bin/bash
# Checks that bin/onedrive-odopen does not write through a link that stands
# where one of its files should be.
#
# The script writes a few files outside the plugin folder: the handler file
# for the browser's Sync button, its log, and a unit file per library. If
# another account on the machine can put files in one of those folders, it
# can put a link there that points at a private file of the user. These tests
# put such links in place, run the script, and check that the private file is
# still what it was.
#
#   bash test/odopen-files.test.sh
#
# Everything happens in a temporary folder. The desktop tools (xdg-mime,
# systemctl, the onedrive client and so on) are replaced by stand-ins that do
# nothing. The last test runs a whole Sync and needs jq and script(1); it is
# skipped without them.

set -u

here="$(cd "$(dirname "$0")" && pwd)"
tool="$here/../bin/onedrive-odopen"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
passed=0
failed=0

ok() { passed=$((passed + 1)); printf 'ok    %s\n' "$1"; }
bad() { failed=$((failed + 1)); printf 'FAIL  %s\n' "$1"; }
# check <what> <command...>: passes when the command succeeds.
check() {
  local what="$1"
  shift
  if "$@" >/dev/null 2>&1; then ok "$what"; else bad "$what"; fi
}

mkdir "$work/bin"
for name in xdg-mime update-desktop-database notify-send systemctl onedrive; do
  printf '#!/bin/sh\nexit 0\n' >"$work/bin/$name"
  chmod +x "$work/bin/$name"
done

# A fresh home folder per test, with one private file in it.
count=0
new_home() {
  count=$((count + 1))
  home="$work/home$count"
  data="$home/data"
  state="$home/state"
  config="$home/config"
  mkdir -p "$data/applications" "$state" "$config"
  desktop="$data/applications/omarchy-onedrive-odopen.desktop"
  logdir="$state/omarchy-onedrive"
  log="$logdir/odopen.log"
  private="$home/private.txt"
  printf 'private\n' >"$private"
}

run() {
  env -i HOME="$home" PATH="$work/bin:/usr/bin:/bin" XDG_DATA_HOME="$data" XDG_STATE_HOME="$state" XDG_CONFIG_HOME="$config" \
    bash "$tool" "$@" >/dev/null 2>&1
}

untouched() { [ "$(cat "$private")" = "private" ]; }
normal_file() { [ -f "$1" ] && [ ! -L "$1" ]; }
mode_is() { [ "$(stat -c %a "$1")" = "$2" ]; }
empty_folder() { [ -d "$1" ] && [ -z "$(ls -A "$1")" ]; }
handler_text() { grep -q '^MimeType=x-scheme-handler/odopen;$' "$1"; }

# ---------------------------------------------------------- the handler file

new_home
run install-handler
check "handler file: written as a normal file" normal_file "$desktop"
check "handler file: holds the odopen line" handler_text "$desktop"
check "handler file: nothing else left in the folder" [ "$(ls -A "$data/applications" | wc -l)" = 1 ]
before="$(stat -c %i "$desktop")"
run install-handler
check "handler file: left alone when it is already right" [ "$(stat -c %i "$desktop")" = "$before" ]

new_home
ln -s "$private" "$desktop"
run install-handler
check "handler file was a link to a private file: private file untouched" untouched
check "handler file was a link to a private file: now a normal file" normal_file "$desktop"
check "handler file was a link to a private file: holds the odopen line" handler_text "$desktop"

new_home
mkdir "$home/folder"
ln -s "$home/folder" "$desktop"
run install-handler
check "handler file was a link to a folder: nothing written in that folder" empty_folder "$home/folder"
check "handler file was a link to a folder: now a normal file" normal_file "$desktop"

new_home
ln -s "$home/missing" "$desktop"
run install-handler
check "handler file was a link to nothing: that file is not created" [ ! -e "$home/missing" ]
check "handler file was a link to nothing: now a normal file" normal_file "$desktop"

# ------------------------------------------------------------------ the log
# An unknown argument makes the script log one line and stop with status 2.

new_home
run not-a-command
check "log: an unknown argument still stops with status 2" [ $? = 2 ]
check "log: the line is written" grep -q 'Unknown argument: not-a-command' "$log"
check "log: the folder is for this user only" mode_is "$logdir" 700
check "log: the file is for this user only" mode_is "$log" 600

new_home
mkdir "$logdir"
chmod 755 "$logdir"
printf 'a line from an older version\n' >"$log"
chmod 644 "$log"
run not-a-command
check "log from an older version: kept and added to" [ "$(wc -l <"$log")" = 2 ]
check "log from an older version: the folder is now for this user only" mode_is "$logdir" 700
check "log from an older version: the file is now for this user only" mode_is "$log" 600

new_home
mkdir "$logdir"
chmod 777 "$logdir"
ln -s "$private" "$log"
run not-a-command
check "log was a link to a private file, in a folder open to all: private file untouched" untouched
check "log was a link to a private file, in a folder open to all: folder closed to others" mode_is "$logdir" 700

new_home
mkdir "$logdir"
ln -s "$home/missing" "$log"
run not-a-command
check "log was a link to nothing: that file is not created" [ ! -e "$home/missing" ]

new_home
mkdir "$logdir"
ln "$private" "$log"
run not-a-command
check "log was a second name of a private file: private file untouched" untouched

new_home
mkdir "$home/other"
ln -s "$home/other" "$logdir"
run not-a-command
check "log folder was a link to another folder: nothing written there" empty_folder "$home/other"

# ------------------------------------------------- a whole Sync, unit file

if command -v jq >/dev/null && command -v script >/dev/null; then
  # The runs see only the stand-ins, /usr/bin and /bin; jq may live elsewhere.
  ln -s "$(command -v jq)" "$work/bin/jq"
  new_home
  confdir="$config/onedrive-team-documents"
  unit="$config/systemd/user/onedrive-team-documents.service"
  mkdir -p "$config/systemd/user"
  ln -s "$private" "$unit"
  url='odopen://sync/?siteId=%7B11111111-1111-1111-1111-111111111111%7D&webId=%7B22222222-2222-2222-2222-222222222222%7D&listId=%7B33333333-3333-3333-3333-333333333333%7D&webUrl=https%3A%2F%2Fcontoso.sharepoint.com%2Fsites%2FTeam&webTitle=Team&listTitle=Documents'
  cat >"$home/run.sh" <<EOF
export HOME='$home' PATH='$work/bin:/usr/bin:/bin' XDG_DATA_HOME='$data' XDG_STATE_HOME='$state' XDG_CONFIG_HOME='$config'
exec bash '$tool' '$url'
EOF
  # script(1) gives the run a terminal; the two empty lines answer "Sync the
  # whole library?" and "Press Enter to close".
  printf '\n\n' | env -i PATH="/usr/bin:/bin" script -qec "bash '$home/run.sh'" /dev/null >/dev/null 2>&1
  check "Sync, unit file was a link to a private file: private file untouched" untouched
  check "Sync, unit file was a link to a private file: now a normal file" normal_file "$unit"
  check "Sync: the unit file starts the client for this library" grep -q "^ExecStart=/usr/bin/onedrive --monitor --confdir=$confdir\$" "$unit"
  check "Sync: the config folder is for this user only" mode_is "$confdir" 700
  check "Sync: the config names the library" grep -q '^drive_id = "b!' "$confdir/config"
  check "Sync: library.json is valid" jq -e '.name == "Team - Documents"' "$confdir/library.json"
  check "Sync: the log has the start line" grep -q 'started onedrive-team-documents' "$log"
else
  printf 'skip  a whole Sync (needs jq and script)\n'
fi

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" = 0 ]
