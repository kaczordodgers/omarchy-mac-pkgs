#!/bin/bash
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/runtime-test.sh"

(( EUID != 0 )) || { pass "fixture roots are ignored as root; Steam's removal skipped"; exit 0; }

# The runtime's remover, dispatcher and omarchy-pkg-drop with omarchy-mac's
# pre-remove: the games of Aurora's Steam go with Steam, and never without it.
tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
stage=$tmpdir/root
bin=$tmpdir/bin
export HOME=$tmpdir/home
"$MAC/install" "$stage" >/dev/null
chmod -R go-w "$stage"
mkdir -p "$bin"

# The dispatcher clears the environment and sets a fixed PATH. The copy puts the
# stand-ins first, and they keep their state in files.
cp "$ROOT/bin/omarchy-pkg-drop" "$bin/"
sed "s|^fixed_path=.*|fixed_path=$bin:/usr/bin|" "$ROOT/bin/omarchy-lifecycle-dispatch" >"$bin/omarchy-lifecycle-dispatch"
grep -qxF "fixed_path=$bin:/usr/bin" "$bin/omarchy-lifecycle-dispatch" || fail "the dispatcher's PATH is the fixture's"
printf '#!/bin/bash\necho %s\n' "$(runtime_platform aarch64-apple)" >"$bin/omarchy-hw-platform"
stub_apple_predicate "$bin"
printf '#!/bin/bash\nexit 1\n' | tee "$bin/pgrep" >"$bin/pkill"
cat >"$bin/sudo" <<STUB
#!/bin/bash
read -r answers <"$tmpdir/answers"
(( answers > 0 )) || { echo "sudo: a password is required" >&2; exit 1; }
echo \$((answers - 1)) >"$tmpdir/answers"
exec "\$@"
STUB
cat >"$bin/pacman" <<STUB
#!/bin/bash
packages=$tmpdir/packages
[[ \$1 != -Qq ]] || exec cat "\$packages"
[[ " \$* " != *" steam "* || ! -e $tmpdir/needed ]] || { echo "removing steam breaks dependency" >&2; exit 1; }
for package in "\${@:3}"; do sed -i "/^\$package\$/d" "\$packages"; done
STUB
chmod +x "$bin/"*

save=$HOME/.local/share/Steam-ARM64/userdata/save
# remove <sudo answers> <packages...>
remove() {
  echo "$1" >"$tmpdir/answers"
  printf '%s\n' "${@:2}" >"$tmpdir/packages"
  mkdir -p "${save%/*}"
  : >"$save"
  OMARCHY_LIFECYCLE_ROOT=$stage PATH="$bin:$PATH" bash "$ROOT/bin/omarchy-remove-gaming-steam" >"$tmpdir/output" 2>&1
}
kept() {
  grep -qx steam "$tmpdir/packages" || fail "$1: Steam stays installed" "$(cat "$tmpdir/output")"
  [[ -e $save ]] || fail "$1: the games stay with Steam" "$(cat "$tmpdir/output")"
}

! remove 0 steam || fail 'a refused password fails the removal'
kept 'a refused password without the launcher'
! remove 0 steam omarchy-steam-fex || fail 'a refused password fails the removal'
kept 'a refused password with the launcher'
touch "$tmpdir/needed"
! remove 9 steam omarchy-steam-fex || fail 'a package that needs Steam fails the removal'
kept 'another package needs Steam'
rm "$tmpdir/needed"
pass "the games of Aurora's Steam stay when Steam is not removed"

for packages in steam 'steam omarchy-steam-fex'; do
  # shellcheck disable=SC2086
  remove 1 $packages || fail "Steam is removed with one password: $packages" "$(cat "$tmpdir/output")"
  [[ ! -s $tmpdir/packages && ! -e $HOME/.local/share/Steam-ARM64 ]] ||
    fail "Steam's packages and games are gone: $packages" "$(cat "$tmpdir/output")"
done
pass "the games of Aurora's Steam go with Steam"
