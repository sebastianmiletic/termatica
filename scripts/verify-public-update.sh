#!/bin/zsh
# Exercise the production updater without replacing a running installation.
set -euo pipefail
previous=${1:?Provide the previous signed Termatica.app}
expected=${2:?Provide the expected version without v}
work=$(mktemp -d /tmp/termatica-public-update.XXXXXX)
trap 'rm -rf -- "$work"' EXIT
unset TERMATICA_UPDATE_API
export TERMATICA_CONFIG_DIR="$work/config"
export TERMATICA_UPDATE_DESTINATION="$work/Termatica.app"
requirement='=certificate leaf = H"f95605c333732a3aa6c9fcd24e1170b03b19dce7" and identifier "com.termatica.Termatica"'
codesign --verify --deep --strict -R "$requirement" "$previous"
ditto "$previous" "$TERMATICA_UPDATE_DESTINATION"
cli="$TERMATICA_UPDATE_DESTINATION/Contents/MacOS/t"
"$cli" v
rc=0
"$cli" u check > "$work/check" || rc=$?
cat "$work/check"
[[ $rc == 10 ]]
grep -Fq -- "-> v$expected" "$work/check"
"$cli" u
codesign --verify --deep --strict -R "$requirement" "$TERMATICA_UPDATE_DESTINATION"
[[ $("$cli" v) == "Termatica $expected" ]]
archs=$(lipo -archs "$TERMATICA_UPDATE_DESTINATION/Contents/MacOS/Termatica")
[[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]]
"$cli" u check | grep -F "Termatica $expected is current."
"$cli" u | grep -F "Termatica $expected is current."
