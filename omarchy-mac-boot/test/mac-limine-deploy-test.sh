#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

test_tmp=$(mktemp -d)
trap 'rm -rf "$test_tmp"' EXIT
stub_bin="$test_tmp/bin"
calls="$test_tmp/calls"
slot="$test_tmp/esp/EFI/BOOT"
mkdir -p "$stub_bin" "$slot"
printf 'new\n' >"$test_tmp/limine.efi"
printf '#!/bin/bash\nexit 0\n' | tee "$stub_bin/omarchy-mac-limine-active" >"$stub_bin/findmnt"

# Stands in for sync and mv: logs the call, and whether the script still holds
# the replaced loader open.
cat >"$stub_bin/sync" <<'STUB'
#!/bin/bash
name=${0##*/} held=no
for fd in /proc/$PPID/fd/*; do
  [[ $(stat -Lc %i "$fd" 2>/dev/null) != $TEST_OLD_INODE ]] || held=yes
done
call="$name ${*//"$TEST_SLOT"/BOOT}"
echo "$call held=$held" >>"$TEST_CALLS"
[[ $call != $TEST_FAIL ]] || exit 1
[[ $name != "mv" ]] || exec "$TEST_REAL_MV" "$@"
STUB
cp "$stub_bin/sync" "$stub_bin/mv"
chmod +x "$stub_bin"/*
real_mv=$(command -v mv)

# deploy OLD [FAILING-CALL]: runs the script over a slot that holds OLD, or an
# empty one.
deploy() {
  rm -f "$slot"/*
  : >"$calls"
  local inode=none
  if [[ -n $1 ]]; then
    printf '%s\n' "$1" >"$slot/BOOTAA64.EFI"
    inode=$(stat -c %i "$slot/BOOTAA64.EFI")
  fi
  TEST_OLD_INODE=$inode TEST_SLOT=$slot TEST_CALLS=$calls TEST_FAIL=${2:-} TEST_REAL_MV=$real_mv \
    OMARCHY_ESP="$test_tmp/esp" OMARCHY_LIMINE_EFI="$test_tmp/limine.efi" PATH="$stub_bin:$PATH" \
    bash "$ROOT/bin/omarchy-mac-limine-deploy" >"$test_tmp/out" 2>&1
}

slot_is() {
  [[ $(cat "$slot/BOOTAA64.EFI") == $1 && $(ls "$slot") == "BOOTAA64.EFI" ]]
}

deploy old || fail "a new Limine is deployed" "$(cat "$test_tmp/out")"
slot_is new || fail "the slot holds the new Limine alone" "$(ls "$slot")"
expected='sync BOOT/BOOTAA64.EFI.new held=no
mv -f BOOT/BOOTAA64.EFI.new BOOT/BOOTAA64.EFI held=yes
sync BOOT held=yes
sync BOOT/BOOTAA64.EFI held=yes'
[[ $(cat "$calls") == "$expected" ]] ||
  fail "the old loader is held open until the slot's new entry is synced" "$(cat "$calls")"
pass "the old loader is held open until the slot's new entry is synced"

deploy "" && slot_is new || fail "an empty slot is filled" "$(cat "$test_tmp/out")"
pass "an empty slot is filled"

deploy new && slot_is new && [[ ! -s $calls ]] || fail "the installed Limine is not written again" "$(cat "$calls")"
pass "the installed Limine is not written again"

if deploy old 'sync BOOT/BOOTAA64.EFI.new'; then fail "a failed sync of the staged file is reported"; fi
slot_is old || fail "a failed sync of the staged file keeps the old loader alone" "$(ls "$slot")"
for call in 'sync BOOT' 'sync BOOT/BOOTAA64.EFI'; do
  if deploy old "$call"; then fail "a failed '$call' after the rename is reported"; fi
  slot_is new || fail "a failed '$call' leaves the new loader in the slot" "$(ls "$slot")"
done
pass "a failed sync is reported"
