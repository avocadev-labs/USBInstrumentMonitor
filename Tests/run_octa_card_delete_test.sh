#!/bin/zsh
# Temp-folder regression for OctaCardStore.delete (no card, no hardware).
set -euo pipefail
src=${0:A:h:h}; work=$(mktemp -d)
cp "$src/Tests/octa_card_delete_test.swift" "$work/main.swift"
xcrun swiftc -O "$work/main.swift" "$src/OctaCardModel.swift" "$src/OctaCardStore.swift" -module-cache-path "$work/cache" -o "$work/t" 2>&1 | grep error: || true
"$work/t"
