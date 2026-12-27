#!/bin/bash
# Připraví projekt pro kontrolu: kopii appky, ve které jde místo tužky psát prstem.
# Použití: priprav.sh <složka appky> <cíl>
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$2"
cp -R "$here/project.yml" "$here/Testy" "$here/Obrazovky" "$2/"
cp -R "$1" "$2/App"
sed -i '' 's/drawingPolicy = .pencilOnly/drawingPolicy = .anyInput/' "$2/App/PageView.swift"
sed -i '' 's/TouchType.direct.rawValue/TouchType.pencil.rawValue/' "$2/App/EditorViewController.swift"
grep -q 'drawingPolicy = .anyInput' "$2/App/PageView.swift"
grep -q 'TouchType.pencil.rawValue' "$2/App/EditorViewController.swift"
cd "$2" && xcodegen generate --quiet
