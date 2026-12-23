#!/usr/bin/env bash
set -euo pipefail
cd "$SRCROOT"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
mkdir -p build
python3 script/sync_version.py --sync
python3 script/check_menu_parity.py --allow-missing
python3 script/check_desktop_ui_parity.py --allow-missing
python3 -m unittest tests.test_desktop_ui_parity
if [[ ! -f build/engine/vidistudio-engine/.complete ]] || [[ -n "$(find engine -type f ! -path "*/__pycache__/*" -newer build/engine/vidistudio-engine/.complete -print -quit 2>/dev/null)" ]]; then
  ./script/prepare_engine.sh
fi
rm -rf "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Engine"
mkdir -p "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Engine"
ditto build/engine/vidistudio-engine "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Engine"
python3 script/prepare_license_notices.py "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Engine"
python3 script/check_macos_compatibility.py "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Engine"
ditto "$SRCROOT/VidiStudio/Assets/piper-voices.json" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/piper-voices.json"
"$SRCROOT/.venv/bin/python" script/package_assistant_plugin.py --prepare --payload
ditto "$SRCROOT/build/assistant-payload/VidiStudio-Plugin.zip" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/VidiStudio-Plugin.zip"
python3 script/package_browser_extension.py --local-resources "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/BrowserExtension"
python3 script/build_help.py
ditto build/help/VidiStudio.help "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/VidiStudio.help"

YOUTUBE_MODE=""
if [[ "$CONFIGURATION" == Debug ]]; then YOUTUBE_MODE=--debug; fi
python3 script/youtube_release.py $YOUTUBE_MODE --prepare "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/youtube-config.json"
