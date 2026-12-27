#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

echo "PrivateAgent: build and install helper"

command_exists() { command -v "$1" >/dev/null 2>&1; }

# 1) Check flutter: try common locations and allow a custom path
FLUTTER_CANDIDATES=("$(command -v flutter 2>/dev/null || true)" "/snap/bin/flutter" "$HOME/flutter/bin/flutter" "/opt/flutter/bin/flutter" "/usr/local/flutter/bin/flutter")
FLUTTER_CMD=""
for candidate in "${FLUTTER_CANDIDATES[@]}"; do
  if [[ -x "$candidate" ]]; then
    FLUTTER_CMD="$candidate"
    break
  fi
done

if [[ -z "$FLUTTER_CMD" ]]; then
  echo "flutter not found in PATH or common locations." >&2
  read -p "Enter full path to flutter binary (or press Enter to try snap install)? " custom_path
  if [[ -n "$custom_path" && -x "$custom_path" ]]; then
    FLUTTER_CMD="$custom_path"
  else
    read -p "Try to install flutter via snap (requires sudo)? [y/N]: " resp
    if [[ "$resp" =~ ^[Yy]$ ]]; then
      if command_exists sudo; then
        sudo apt update
        sudo apt install -y snapd
        sudo systemctl enable --now snapd.socket snapd.service || true
        sudo snap install flutter --classic || true
        # try again
        if [[ -x "/snap/bin/flutter" ]]; then
          FLUTTER_CMD="/snap/bin/flutter"
        fi
      else
        echo "sudo not available; can't install. Please install Flutter manually: https://flutter.dev/docs/get-started/install" >&2
        exit 1
      fi
    fi
  fi
fi

if [[ -n "$FLUTTER_CMD" ]]; then
  echo "Using flutter at: $FLUTTER_CMD"
  echo "flutter version: $($FLUTTER_CMD --version | head -n1)"
else
  echo "Please install Flutter and ensure 'flutter' is on PATH or provide the path to the flutter binary." >&2
  exit 1
fi

# make helper wrapper to call flutter
function flutter_cmd() { "$FLUTTER_CMD" "$@"; }

# 2) Check adb
if command_exists adb; then
  echo "adb found: $(adb version | head -n1)"
else
  echo "adb not found." >&2
  read -p "Install adb via apt? (sudo required) [y/N]: " resp
  if [[ "$resp" =~ ^[Yy]$ ]]; then
    if command_exists sudo; then
      sudo apt update && sudo apt install -y adb
    else
      echo "sudo not available; please install adb manually." >&2
      exit 1
    fi
  else
    echo "Please install adb and enable USB debugging on your device." >&2
    exit 1
  fi
fi

# 3) Get Flutter packages
echo "Running flutter pub get..."
flutter_cmd pub get

# 4) Build APK (debug)
echo "Building debug APK (this can take a while)..."
flutter_cmd build apk --debug

APK_PATH="build/app/outputs/flutter-apk/app-debug.apk"
if [[ ! -f "$APK_PATH" ]]; then
  echo "APK not found at $APK_PATH" >&2
  exit 1
fi

# 5) List devices
echo "Checking connected adb devices..."
adb devices

# Wait for device
DEVCOUNT=$(adb devices | sed '1d' | awk '{print $2}' | grep -c device || true)
if [[ "$DEVCOUNT" -eq 0 ]]; then
  echo "No device detected. Please connect your Android device with USB debugging enabled." >&2
  exit 1
fi

# 6) Install APK
echo "Installing APK to first device..."
DEVICE_ID=$(adb devices | sed '1d' | awk '{print $1}' | head -n1)
adb -s "$DEVICE_ID" install -r "$APK_PATH"

# 7) Launch app
PACKAGE_NAME="com.orailnoor.privateagent"
echo "Attempting to start the app on device ($DEVICE_ID)..."
adb -s "$DEVICE_ID" shell monkey -p "$PACKAGE_NAME" -c android.intent.category.LAUNCHER 1 || true

echo "Done. If the app did not open, launch it manually on the device."

echo "Useful debug command: tail logs (press Ctrl+C to stop)"
echo "  adb -s $DEVICE_ID logcat | sed -n '1,200p'"

exit 0
