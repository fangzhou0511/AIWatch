#!/bin/zsh
set -eu
cd "${0:A:h:h}"
dir=$(mktemp -d)
trap 'rm -f "$dir/main.swift" "$dir/test"; rmdir "$dir"' EXIT
sed '/^let app = NSApplication.shared/,$d' main.swift > "$dir/main.swift"
cat >> "$dir/main.swift" <<'SWIFT'
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
try integration()
SWIFT
swiftc -j 4 Tests/integration.swift MenuPanelHints.swift PanelSession.swift Actions.swift Compact.swift Motion.swift QuickPreview.swift Quiet.swift LoginItem.swift Reminders.swift Projects.swift ProjectList.swift Health.swift Insights.swift Checks.swift Data.swift MenuStatus.swift Trends.swift "$dir/main.swift" -o "$dir/test"
"$dir/test" "$@"
