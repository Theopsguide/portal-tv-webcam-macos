# Shared by the OBS launcher and the native preview.
find_adb() {
    local candidate
    if [[ -n "${PORTAL_ADB:-}" ]]; then
        [[ "$PORTAL_ADB" == /* && -f "$PORTAL_ADB" && -x "$PORTAL_ADB" ]] || return 1
        printf '%s\n' "$PORTAL_ADB"
        return
    fi

    for candidate in \
        "${ANDROID_SDK_ROOT:+$ANDROID_SDK_ROOT/platform-tools/adb}" \
        "${ANDROID_HOME:+$ANDROID_HOME/platform-tools/adb}" \
        "$HOME/Library/Android/sdk/platform-tools/adb" \
        /opt/homebrew/bin/adb /usr/local/bin/adb; do
        if [[ -n "$candidate" && -f "$candidate" && -x "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return
        fi
    done

    candidate="$(command -v adb 2>/dev/null)" || return 1
    [[ "$candidate" == /* && -f "$candidate" && -x "$candidate" ]] || return 1
    printf '%s\n' "$candidate"
}
