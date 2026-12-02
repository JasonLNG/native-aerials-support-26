#!/bin/bash
set -euo pipefail

APP_PATH="${NATIVE_AERIALS_APP:-/Applications/Native Aerials.app}"
APP_BIN="$APP_PATH/Contents/MacOS/Native Aerials"
DAEMON_DIR="/Library/Application Support/Native Aerials"
DAEMON_BIN="$DAEMON_DIR/Native Aerials Prelogin"
LEGACY_DAEMON_BIN="$DAEMON_DIR/Native Aerials"
PLIST_DIR="/Library/LaunchDaemons"

resolve_bundle_id() {
	if [[ -f "$APP_PATH/Contents/Info.plist" ]]; then
		/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP_PATH/Contents/Info.plist" 2>/dev/null || echo "com.jasln.native-aerials"
	else
		echo "com.jasln.native-aerials"
	fi
}

BUNDLE_ID="$(resolve_bundle_id)"
LABEL="${BUNDLE_ID}.prelogin"
PLIST_PATH="${PLIST_DIR}/${LABEL}.plist"

usage() {
	cat <<EOF
Usage:
  sudo $0 install [username]   Install/update the boot-time pre-login wallpaper LaunchDaemon
  sudo $0 uninstall            Unload and remove the pre-login LaunchDaemon
  $0 status [username]         Show current LaunchDaemon, cache, and /var/db/Wallpapers status
EOF
}

resolve_user() {
	if [[ -n "${1:-}" ]]; then
		echo "$1"
	elif [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
		echo "$SUDO_USER"
	else
		id -un
	fi
}

resolve_uuid() {
	local user="$1"
	/usr/bin/dscl . -read "/Users/$user" GeneratedUID 2>/dev/null | awk '{print $2}'
}

cmd_status() {
	local target_user
	target_user="$(resolve_user "${1:-}")"
	local target_uuid
	target_uuid="$(resolve_uuid "$target_user")"
	local user_home
	user_home="$(/usr/bin/dscl . -read "/Users/$target_user" NFSHomeDirectory 2>/dev/null | awk '{print $2}')"
	local cache_dir="${user_home}/Library/Application Support/Native Aerials/prelogin-cache"

	echo "Target user:   $target_user ($target_uuid)"
	echo "FileVault:     $(/usr/bin/fdesetup status 2>&1 || true)"
	echo "Daemon plist:  $PLIST_PATH ($([[ -f "$PLIST_PATH" ]] && echo "installed" || echo "not installed"))"
	echo "Daemon binary: $DAEMON_BIN ($([[ -x "$DAEMON_BIN" ]] && echo "present" || echo "missing"))"
	if /bin/launchctl print "system/$LABEL" >/dev/null 2>&1; then
		echo "launchctl:     loaded"
		/bin/launchctl print "system/$LABEL" 2>&1 | grep -E "state =|runs =|last exit code =" || true
	else
		echo "launchctl:     not loaded"
	fi
	if [[ -d "$cache_dir" ]]; then
		echo "Cache dir:     $cache_dir"
		ls -lh "$cache_dir"/*.png 2>/dev/null || echo "  (no PNG snapshots yet)"
	else
		echo "Cache dir:     not created"
	fi
	if [[ -n "$target_uuid" && -d "/var/db/Wallpapers/$target_uuid" ]]; then
		echo "Login export:  /var/db/Wallpapers/$target_uuid"
		ls -lh "/var/db/Wallpapers/$target_uuid"
		if [[ -f "/var/db/Wallpapers/$target_uuid/Metadata.plist" ]]; then
			/usr/bin/python3 - "/var/db/Wallpapers/$target_uuid/Metadata.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    d = plistlib.load(f)
choices = d.get("Content", {}).get("Choices", [])
if choices and isinstance(choices[0].get("Configuration"), bytes):
    cfg = plistlib.loads(choices[0]["Configuration"])
    print("  Exported assetID:", cfg.get("assetID"))
PY
		fi
	fi
}

cmd_install() {
	if [[ $EUID -ne 0 ]]; then
		echo "Error: install must be run with sudo." >&2
		exit 1
	fi
	if [[ ! -x "$APP_BIN" ]]; then
		echo "Error: $APP_BIN not found. Install Native Aerials.app into /Applications first." >&2
		exit 1
	fi
	local target_user
	target_user="$(resolve_user "${1:-}")"
	if [[ "$target_user" == "root" ]]; then
		echo "Error: specify a non-root macOS user: sudo $0 install <username>" >&2
		exit 1
	fi
	local target_uuid
	target_uuid="$(resolve_uuid "$target_user")"
	if [[ -z "$target_uuid" ]]; then
		echo "Error: could not resolve GeneratedUID for $target_user" >&2
		exit 1
	fi

	local fv_status
	fv_status="$(/usr/bin/fdesetup status 2>&1 || true)"
	echo "FileVault status: $fv_status"
	if [[ "$fv_status" == *"FileVault is On"* ]]; then
		echo "Warning: FileVault is On — Preboot unlock screen uses the snapshot synced before shutdown, so boot-time pre-login replacement cannot take effect before FileVault unlock." >&2
	fi

	echo "1/4 Generating 4K pre-login PNG snapshots as $target_user..."
	/usr/bin/sudo -u "$target_user" "$APP_BIN" prelogin-cache

	echo "2/4 Installing root-owned helper binary to $DAEMON_BIN..."
	/bin/mkdir -p "$DAEMON_DIR"
	/usr/sbin/chown root:wheel "$DAEMON_DIR"
	/bin/chmod 0755 "$DAEMON_DIR"

	local staging="$DAEMON_DIR/.Native Aerials Prelogin.new"
	/bin/rm -f "$staging"
	/bin/cp "$APP_BIN" "$staging"
	/usr/sbin/chown root:wheel "$staging"
	/bin/chmod 0755 "$staging"
	/usr/bin/codesign --force --sign - --preserve-metadata=flags,entitlements --identifier "$LABEL" "$staging"
	/bin/mv -f "$staging" "$DAEMON_BIN"
	/bin/rm -f "$LEGACY_DAEMON_BIN"

	echo "3/4 Writing LaunchDaemon plist $PLIST_PATH..."
	local plist_staging="${PLIST_PATH}.new"
	/bin/cat > "$plist_staging" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>${LABEL}</string>
	<key>ProgramArguments</key>
	<array>
		<string>${DAEMON_BIN}</string>
		<string>--prelogin</string>
		<string>--user</string>
		<string>${target_user}</string>
		<string>--user-uuid</string>
		<string>${target_uuid}</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>ProcessType</key>
	<string>Standard</string>
</dict>
</plist>
EOF
	/usr/sbin/chown root:wheel "$plist_staging"
	/bin/chmod 0644 "$plist_staging"
	/bin/mv -f "$plist_staging" "$PLIST_PATH"

	echo "4/4 Loading LaunchDaemon via launchctl..."
	/bin/launchctl bootout "system/$LABEL" >/dev/null 2>&1 || true
	/bin/launchctl bootstrap system "$PLIST_PATH"
	echo "Installed $LABEL for $target_user ($target_uuid)."
	cmd_status "$target_user"
}

cmd_uninstall() {
	if [[ $EUID -ne 0 ]]; then
		echo "Error: uninstall must be run with sudo." >&2
		exit 1
	fi
	/bin/launchctl bootout "system/$LABEL" >/dev/null 2>&1 || true
	/bin/rm -f "$PLIST_PATH"
	/bin/rm -rf "$DAEMON_DIR"
	echo "Removed $LABEL and $DAEMON_DIR."
}

case "${1:-}" in
	install)   shift; cmd_install "$@" ;;
	uninstall) shift; cmd_uninstall "$@" ;;
	status)    shift; cmd_status "$@" ;;
	*)         usage; exit 2 ;;
esac
