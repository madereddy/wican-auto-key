#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail

REPO_NAME="${1:-wican-auto-key}"
VISIBILITY="${2:---public}" # Pass --private to create a private repository instead

if [[ "${VISIBILITY}" != "--public" && "${VISIBILITY}" != "--private" ]]; then
  echo "Usage: $0 [repo-name] [--public|--private]" >&2
  exit 1
fi

echo "==> Running Berry script & Home Assistant YAML verification..."
python3 tools/verify_berry_scripts.py
python3 tools/verify_ha_yaml.py
python3 tools/parse_techstream_log.py --self-test

# Optionally fetch canonical MPL-2.0 full text into LICENSE if curl is available
if command -v curl >/dev/null 2>&1 && grep -q "Official full license text:" LICENSE; then
  echo "==> Downloading canonical MPL-2.0 text into LICENSE..."
  if curl -fsSL "https://www.mozilla.org/media/MPL/2.0/index.f75d2927d3c1.txt" -o LICENSE.tmp; then
    mv LICENSE.tmp LICENSE
    echo "    Canonical MPL-2.0 LICENSE downloaded."
  else
    rm -f LICENSE.tmp
    echo "    Network download skipped; keeping SPDX MPL-2.0 LICENSE notice."
  fi
fi

echo "==> Initializing Git repository for ${REPO_NAME} (${VISIBILITY#--})..."
if [ ! -d ".git" ]; then
  git init -b main
fi

# Generate missing Android/iOS platform wrappers while preserving our custom Manifest & Swift files
if command -v flutter >/dev/null 2>&1 && [ ! -f "flutter_app/android/build.gradle" ] && [ ! -f "flutter_app/android/build.gradle.kts" ]; then
  echo "==> Generating Flutter Android/iOS scaffolds (preserving Manifest & Swift files)..."
  BACKUP_DIR="$(mktemp -d)"
  cp flutter_app/android/app/src/main/AndroidManifest.xml "${BACKUP_DIR}/AndroidManifest.xml"
  mkdir -p "${BACKUP_DIR}/ios_Runner" "${BACKUP_DIR}/ios_RunnerTests"
  cp flutter_app/ios/Runner/*.swift "${BACKUP_DIR}/ios_Runner/"
  cp flutter_app/ios/Runner/Info.plist.snippet.xml "${BACKUP_DIR}/ios_Runner/"
  cp flutter_app/ios/RunnerTests/*.swift "${BACKUP_DIR}/ios_RunnerTests/"

  (cd flutter_app && flutter create . --platforms=android,ios --org com.local.wican --project-name wican_auto_key)

  cp "${BACKUP_DIR}/AndroidManifest.xml" flutter_app/android/app/src/main/AndroidManifest.xml
  cp "${BACKUP_DIR}/ios_Runner/"* flutter_app/ios/Runner/
  cp "${BACKUP_DIR}/ios_RunnerTests/"* flutter_app/ios/RunnerTests/
  rm -rf "${BACKUP_DIR}"

  (cd flutter_app && flutter pub get && flutter analyze && flutter test)
fi

git add .
git commit -m "Initial commit: WiCAN Auto-Key cross-platform BLE remote, driving cockpit & Berry templates (MPL-2.0)"

if command -v gh >/dev/null 2>&1; then
  echo "==> Creating ${VISIBILITY#--} GitHub repository '${REPO_NAME}' and pushing main..."
  gh repo create "${REPO_NAME}" "${VISIBILITY}" --source=. --remote=origin --push
  echo "==> Done! Repository pushed."
else
  echo "==> GitHub CLI (gh) not found."
  echo "    Create a ${VISIBILITY#--} repo at https://github.com/new named '${REPO_NAME}', then run:"
  echo "    git remote add origin git@github.com:<YOUR_USER>/${REPO_NAME}.git"
  echo "    git push -u origin main"
fi
