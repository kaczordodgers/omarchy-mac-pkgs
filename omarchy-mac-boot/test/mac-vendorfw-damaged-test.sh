#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/base-test.sh"

# A firmware.cpio that cannot be unpacked must not leave the ESP mounted
# read-only: /run moves into the new root with it, and /boot/efi then comes up
# read-only too.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

initcpio=$ROOT/files/usr/lib/omarchy/initcpio
# GNU cpio, or libarchive's bsdcpio, which CI's container ships.
cpio_bin=$(command -v cpio || command -v bsdcpio || true)
[[ -n $cpio_bin ]] || fail 'cpio or bsdcpio is available to build the firmware.cpio fixture'

mkdir -p "$work/bin" "$work/src/vendorfw/brcm"
ln -s "$cpio_bin" "$work/bin/cpio"
head -c 65536 /dev/zero >"$work/src/vendorfw/brcm/brcmfmac.bin"
(cd "$work/src" && find . -print | "$cpio_bin" -o -H newc --quiet) >"$work/whole.cpio"

# mount and umount keep a mount table; mounting the ESP copies it in place.
cat >"$work/bin/mount" <<'SH'
#!/bin/sh
for target; do :; done
printf 'fixture %s\n' "$target" >>"$fixture_run/mounts"
case " $* " in
  *' -o ro '*) cp -a "${fixture_esp:?}"/. "$target"/ ;;
esac
SH
cat >"$work/bin/umount" <<'SH'
#!/bin/sh
for target; do :; done
grep -Fqx "fixture $target" "$fixture_run/mounts" || exit 32
grep -Fvx "fixture $target" "$fixture_run/mounts" >"$fixture_run/mounts.new" || true
mv "$fixture_run/mounts.new" "$fixture_run/mounts"
rm -rf "${target:?}"/*
SH
printf '#!/bin/sh\nexit 0\n' >"$work/bin/udevadm"
chmod +x "$work/bin"/{mount,umount,udevadm}
touch "$work/esp-device"

# Runs the early helper on an archive. Both helpers are copies whose fixed paths
# point into the fixture.
boot_early_helper() {
  local archive=$1 script
  fixture_run=$work/$archive/run fixture_esp=$work/$archive/esp
  mkdir -p "$fixture_run" "$fixture_esp/vendorfw" "$work/$archive/firmware/vendor"
  : >"$fixture_run/mounts"
  cp "$work/$archive.cpio" "$fixture_esp/vendorfw/firmware.cpio"
  for script in omarchy-vendorfw-initrd.sh omarchy-vendorfw.sh; do
    sed -e "s#/run/omarchy#$fixture_run/omarchy#g" -e "s#/dev/disk/by-uuid/\$image_esp_uuid#$work/esp-device#g" \
      -e "s#/lib/firmware#$work/$archive/firmware#g" -e "s#/proc/mounts#$fixture_run/mounts#g" \
      -e "s#(cd / #(cd $work/$archive #" "$initcpio/$script" >"$work/$archive/$script"
  done
  export fixture_run fixture_esp
  PATH="$work/bin:$PATH" OMARCHY_VENDORFW_DEVICE_TREE_ESP=$work/no-device-tree \
    sh "$work/$archive/omarchy-vendorfw-initrd.sh" >/dev/null 2>"$fixture_run/early.err" ||
    fail "$archive archive: the early helper exits 0" "$(cat "$fixture_run/early.err" "$fixture_run/mounts")"
}

boot_late_helper() {
  printf '5e1f0c2a-0d6b-4c3e-9a7f-1b2c3d4e5f60\0' >"$work/device-tree"
  PATH="$work/bin:$PATH" OMARCHY_VENDORFW_DEVICE_TREE_ESP=$work/device-tree \
    OMARCHY_VENDORFW_DIR=$work/$1/vendorfw OMARCHY_VENDORFW_SYSROOT_DEST=$work/$1/sysroot \
    sh "$work/$1/omarchy-vendorfw.sh" >/dev/null 2>"$fixture_run/late.err" ||
    fail "$1 archive: the late helper exits 0" "$(cat "$fixture_run/late.err" "$fixture_run/mounts")"
}

boot_early_helper whole
[[ -s $fixture_run/omarchy-vendorfw-initrd.staged && ! -e $fixture_run/omarchy-vendorfw-initrd.status ]] ||
  fail 'a whole archive is staged' "$(cat "$fixture_run/early.err")"
[[ -s $fixture_run/omarchy-vendorfw-extract/brcm/brcmfmac.bin ]] || fail 'a whole archive is unpacked'
if grep -q 'omarchy-vendorfw-esp' "$fixture_run/mounts"; then
  fail 'a whole archive leaves no ESP mount' "$(cat "$fixture_run/mounts")"
fi
pass 'a whole firmware.cpio is staged and the ESP unmounted'

# What a write that never finished leaves: the front of the file, or its full
# length in clusters nothing was written to.
size=$(stat -c %s "$work/whole.cpio")
head -c $((size / 2)) "$work/whole.cpio" >"$work/truncated.cpio"
head -c "$size" /dev/zero | tr '\0' '\377' >"$work/unwritten.cpio"
for archive in truncated unwritten; do
  boot_early_helper "$archive"
  [[ ! -s $fixture_run/mounts ]] || fail "$archive archive: the early helper leaves nothing mounted" "$(cat "$fixture_run/mounts")"
  [[ $(cat "$fixture_run/omarchy-vendorfw-initrd.status") == damaged && ! -e $fixture_run/omarchy-vendorfw-initrd.staged ]] ||
    fail "$archive archive: it is recorded as damaged, not as staged"
  grep -Fq 'firmware.cpio on ESP' "$fixture_run/early.err" ||
    fail "$archive archive: the journal names the file" "$(cat "$fixture_run/early.err")"
  boot_late_helper "$archive"
  [[ ! -s $fixture_run/mounts ]] || fail "$archive archive: the late helper leaves nothing mounted" "$(cat "$fixture_run/mounts")"
  pass "a firmware.cpio that is $archive leaves the ESP unmounted and the boot going on"
done
