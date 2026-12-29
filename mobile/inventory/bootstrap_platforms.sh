#!/usr/bin/env bash
# Generate platform shells in an isolated temporary project then copy only
# requested platform directories. Never regenerate actual app source or tests.
set -euo pipefail
cd "$(dirname "$0")"
platforms="${1:-android,ios}"
case "$platforms" in
  android|ios|android,ios|ios,android) ;;
  *) echo "Expected android, ios, or android,ios"; exit 1 ;;
esac
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
flutter create --platforms="$platforms" --org com.digitaldive   --project-name digital_dive_inventory_mobile --no-pub "$tmp/app"
IFS=, read -r -a requested <<< "$platforms"
for platform in "${requested[@]}"; do
  if [[ ! -d "$platform" ]]; then
    cp -R "$tmp/app/$platform" "$platform"
  fi
done
if [[ ! -f .metadata ]]; then
  cp "$tmp/app/.metadata" .metadata
fi
if [[ "$platforms" == *android* ]]; then
  python3 - <<'PY'
from pathlib import Path
import re
path = Path('android/app/src/main/AndroidManifest.xml')
text = path.read_text()
if 'android.permission.INTERNET' not in text:
    text = text.replace('<application', '<uses-permission android:name="android.permission.INTERNET" />\n    <application', 1)
for attr, value in [('usesCleartextTraffic','false'), ('allowBackup','false')]:
    pattern = rf'android:{attr}="[^"]*"'
    if re.search(pattern, text):
        text = re.sub(pattern, f'android:{attr}="{value}"', text, count=1)
    else:
        text = text.replace('<application', f'<application android:{attr}="{value}"', 1)
text = re.sub(r'android:label="[^"]*"', 'android:label="Digital Dive Inventory"', text, count=1)
path.write_text(text)
PY
fi
printf '\nPlatform shells created. Run flutter pub get, flutter analyze, flutter test.\n'
