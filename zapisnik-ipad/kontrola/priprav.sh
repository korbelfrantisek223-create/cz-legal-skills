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
# Dočasný záznam pro hledání chyby s psaním po zavření listu.
python3 - "$2/App/EditorViewController.swift" "${VARIANTA:-A}" <<'PY'
import sys
p, v = sys.argv[1:]
s = open(p).read()
def za(kotva, radek):
    global s
    assert s.count(kotva) == 1, kotva
    s = s.replace(kotva, kotva + radek)
info = 'fr=\\(isFirstResponder) cfr=\\(pageView.canvas.isFirstResponder) nastroj=\\(pageView.canvas.tool) tahu=\\(pageView.canvas.drawing.strokes.count) gesto=\\(pageView.canvas.drawingGestureRecognizer.isEnabled)'
za("func pageViewDidBeginTool(_ pageView: PageView) {\n", f'        NSLog("ZAZNAM zacatek \\(meta.name) {info}")\n')
za("func pageViewDidEndTool(_ pageView: PageView) {\n", f'        NSLog("ZAZNAM konec \\(meta.name) {info}")\n')
za("func pageViewDrawingDidChange(_ pageView: PageView) {\n", f'        NSLog("ZAZNAM zmena \\(meta.name) wt=\\(pageView.wasTouched) {info}")\n')
za("func showTools() {\n", '        NSLog("ZAZNAM ukaz \\(meta.name) fr=\\(isFirstResponder)")\n')
za("func hideTools() {\n", '        NSLog("ZAZNAM schovej \\(meta.name) fr=\\(isFirstResponder)")\n')
za("private func relayout(for size: CGSize) {\n", '        NSLog("ZAZNAM rozlozeni \\(meta.name) \\(size)")\n')
if v == "B":
    i = s.index("        for pageView in live.values where pageView.canvas.isFirstResponder {")
    j = s.index("    private func attachToTools(")
    s = s[:i] + """        toolPicker.setVisible(false, forFirstResponder: self)
        for pageView in live.values {
            toolPicker.setVisible(false, forFirstResponder: pageView.canvas)
        }
    }

""" + s[j:]
if v == "C":
    i = s.index("        for pageView in live.values where pageView.canvas.isFirstResponder {")
    j = s.index("    private func attachToTools(")
    s = s[:i] + "    }\n\n" + s[j:]
open(p, "w").write(s)
PY
cd "$2" && xcodegen generate --quiet
