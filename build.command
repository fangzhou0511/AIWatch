#!/bin/zsh
set -eu
cd "${0:A:h}"
dir=AIWatch.app/Contents
mkdir -p "$dir/MacOS"
cat > "$dir/Info.plist" <<'PLIST'
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.jeochen.AIWatch</string>
<key>CFBundleExecutable</key><string>AIWatch</string>
<key>CFBundleName</key><string>AI Watch</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>MenuPanelPrewarmVersion</key><integer>1</integer>
<key>MenuPanelAnchorVersion</key><integer>1</integer>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
swiftc -O Signal.swift -o "$dir/MacOS/AIWatchSignal"
codesign --force --sign - "$dir/MacOS/AIWatchSignal"
swiftc -j 4 -O Checks.swift MenuPanelHints.swift PanelSession.swift Actions.swift Compact.swift Motion.swift QuickPreview.swift Quiet.swift LoginItem.swift Reminders.swift Projects.swift ProjectList.swift Health.swift Insights.swift Trends.swift Data.swift MenuStatus.swift main.swift -o "$dir/MacOS/AIWatch"
codesign --force --sign - AIWatch.app
