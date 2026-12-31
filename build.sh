#!/bin/zsh
# Builds the app into ~/Applications. Run ./build.sh after changing main.swift or widgets.html.
set -e
cd "${0:A:h}"
A="$HOME/Applications/Desk Widgets.app"
mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"
swiftc -O main.swift -o "$A/Contents/MacOS/DeskWidgets"
cp widgets.html "$A/Contents/Resources/"
cat > "$A/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.deskwidgets</string>
<key>CFBundleName</key><string>Desk Widgets</string>
<key>CFBundleExecutable</key><string>DeskWidgets</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
codesign --force -s - "$A"
echo "Built $A"
