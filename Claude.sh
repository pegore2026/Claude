#!/bin/bash
# IMPORTANT: This script bootstraps Claude Code AI proxy settings when missing.
set -e -u -o pipefail
prompt_yes_no() {
    local prompt="$1"
    local reply
    while true; do
        if [[ -r /dev/tty ]]; then
            read -r -p "$prompt [Y/n]: " reply < /dev/tty
        else
            echo "Interactive setup needs a tty." >&2
            return 1
        fi
        case "$reply" in
            ""|[Yy]|[Yy][Ee][Ss]) return 0 ;;
            [Nn]|[Nn][Oo]) return 1 ;;
            *) echo "Please answer y or n." >&2 ;;
        esac
    done
}
prompt_secret_with_mask() {
    local prompt="$1"
    python3 - "$prompt" <<'PY'
import os
import sys
import termios
prompt = sys.argv[1]
try:
    fd = os.open("/dev/tty", os.O_RDWR)
except OSError:
    sys.exit(1)
secret = bytearray()
old_attrs = termios.tcgetattr(fd)
new_attrs = termios.tcgetattr(fd)
new_attrs[3] &= ~(termios.ECHO | termios.ICANON)
new_attrs[6][termios.VMIN] = 1
new_attrs[6][termios.VTIME] = 0
exit_status = 0
try:
    os.write(fd, prompt.encode())
    termios.tcsetattr(fd, termios.TCSADRAIN, new_attrs)
    while True:
        char = os.read(fd, 1)
        if not char or char in (b"\n", b"\r"):
            os.write(fd, b"\n")
            break
        if char in (b"\x7f", b"\x08"):
            if secret:
                secret.pop()
                os.write(fd, b"\b \b")
            continue
        if char == b"\x15":
            while secret:
                secret.pop()
                os.write(fd, b"\b \b")
            continue
        secret.extend(char)
        os.write(fd, b"*")
except KeyboardInterrupt:
    os.write(fd, b"\n")
    exit_status = 130
finally:
    termios.tcsetattr(fd, termios.TCSADRAIN, old_attrs)
    os.close(fd)
if exit_status:
    sys.exit(exit_status)
sys.stdout.buffer.write(secret)
PY
}
ensure_ai_proxy_key() {
    local key_file=~/.ai-proxy-api-key
    local key_value
    if [[ -f "$key_file" ]] && grep -q '[^[:space:]]' "$key_file"; then
        return
    fi
    echo "No AI proxy key found in $key_file." >&2
    echo "Get your AI key from https://go/aikeys, then paste it below." >&2
    if [[ ! -r /dev/tty ]]; then
        echo "Cannot prompt for AI key without a tty." >&2
        exit 1
    fi
    if ! key_value=$(prompt_secret_with_mask "AI proxy key: "); then
        echo "AI key entry aborted." >&2
        exit 1
    fi
    if [[ -z "${key_value//[[:space:]]/}" ]]; then
        echo "AI key cannot be empty." >&2
        exit 1
    fi
    (
        umask 077
        printf '%s\n' "$key_value" > "$key_file"
    )
    chmod 600 "$key_file"
    echo "Saved AI proxy key to $key_file." >&2
}
ensure_api_key_helper() {
    local helper_file=~/.claude/api-key-helper.sh
    if [[ -x "$helper_file" ]]; then
        return
    fi
    if [[ -f "$helper_file" ]]; then
        echo "$helper_file exists but is not executable." >&2
        if prompt_yes_no "Make $helper_file executable?"; then
            chmod +x "$helper_file"
        fi
        return
    fi
    echo "$helper_file does not exist." >&2
    if prompt_yes_no "Create $helper_file and make it executable?"; then
        mkdir -p "$(dirname "$helper_file")"
        cat > "$helper_file" <<'EOF'
#!/bin/bash
cat ~/.ai-proxy-api-key
EOF
        chmod +x "$helper_file"
        echo "Created $helper_file." >&2
    fi
}
configure_claude_settings() {
    local settings_file=~/.claude/settings.json
    # shellcheck disable=SC2088  # Keep a literal "~" in settings.json so Claude resolves the helper path itself.
    local helper_value="~/.claude/api-key-helper.sh"
    local include_coauthored_by="false"
    local tmp_file
    local backup_file
    mkdir -p "$(dirname "$settings_file")"
    if ! command -v jq >/dev/null 2>&1; then
        echo "jq is required to manage $settings_file." >&2
        exit 1
    fi
    if [[ -f "$settings_file" ]]; then
        if ! jq -e . "$settings_file" >/dev/null 2>&1; then
            echo "$settings_file is not valid JSON." >&2
            exit 1
        fi
        if jq -e \
            --arg helper "$helper_value" \
            '.apiKeyHelper == $helper and .includeCoAuthoredBy == false' \
            "$settings_file" >/dev/null 2>&1; then
            return
        fi
    fi
    if ! prompt_yes_no "Configure Claude settings in $settings_file?"; then
        return
    fi
    tmp_file=$(mktemp "${settings_file}.tmp.XXXXXX")
    if [[ -f "$settings_file" ]]; then
        if ! jq \
            --arg helper "$helper_value" \
            --argjson include_coauthored_by "$include_coauthored_by" \
            '. + {"apiKeyHelper": $helper, "includeCoAuthoredBy": $include_coauthored_by}' \
            "$settings_file" > "$tmp_file"; then
            rm -f "$tmp_file"
            exit 1
        fi
        backup_file="${settings_file}.bak.$(date +%Y%m%d%H%M%S)"
        cp "$settings_file" "$backup_file"
        mv "$tmp_file" "$settings_file"
        echo "Updated $settings_file (backup: $backup_file)." >&2
    else
        if ! jq -n \
            --arg helper "$helper_value" \
            --argjson include_coauthored_by "$include_coauthored_by" \
            '{"apiKeyHelper": $helper, "includeCoAuthoredBy": $include_coauthored_by}' > "$tmp_file"; then
            rm -f "$tmp_file"
            exit 1
        fi
        mv "$tmp_file" "$settings_file"
        echo "Created $settings_file with Claude settings configured." >&2
    fi
}
get_native_install_channel() {
    local channel
    local settings_file
    for settings_file in ~/.claude/settings.json ~/.json/settings.json; do
        if [[ ! -f "$settings_file" ]]; then
            continue
        fi
        channel=$(jq -r '.autoUpdatesChannel // empty' "$settings_file")
        case "$channel" in
            latest|stable)
                echo "$channel"
                return
                ;;
            "")
                break
                ;;
            *)
                echo "Unknown autoUpdatesChannel '$channel' in $settings_file; defaulting to stable." >&2
                break
                ;;
        esac
    done
    echo "stable"
}
install_native_claude() {
    local channel
    channel=$(get_native_install_channel)
    echo "Installing Claude Code using native installer channel: $channel" >&2
    if [[ "$channel" = "latest" ]]; then
        curl -fsSL https://claude.ai/install.sh | bash
    else
        curl -fsSL https://claude.ai/install.sh | bash -s "$channel"
    fi
}
ensure_ai_proxy_key
ensure_api_key_helper
configure_claude_settings
# Parse --update / --no-update flags, strip them from args passed to claude
force_update=
no_update=
args=()
for arg in "$@"; do
    case "$arg" in
        --update) force_update=1 ;;
        --no-update) no_update=1 ;;
        *) args+=("$arg") ;;
    esac
done
set -- ${args[@]+"${args[@]}"}
# Determine if an update check is needed (default: once every 8 hours)
update_stamp=~/.claude-code-last-update-check
needs_update=
if [[ ${force_update} ]]; then
    needs_update=1
elif [[ ! ${no_update} ]]; then
    if [[ ! -f "$update_stamp" ]] || [[ -n $(find "$update_stamp" -mmin +480 2>/dev/null) ]]; then
        needs_update=1
    fi
fi
if [[ ${use_npm:-} ]]; then
    if ! which claude >/dev/null 2>&1; then
        echo "Claude not found, cleaning up and installing"
        rm -rf /opt/homebrew/lib/node_modules/@anthropic-ai/claude-code /opt/homebrew/lib/node_modules/@anthropic-ai/.claude-code-*
        npm install -g @anthropic-ai/claude-code
        touch "$update_stamp"
    elif [[ ${needs_update} ]]; then
        # Only update if there's a newer version available
        if npm outdated -g @anthropic-ai/claude-code 2>/dev/null | grep -q claude-code; then
            echo "Updating Claude Code to latest version"
            npm update -g @anthropic-ai/claude-code
        fi
        touch "$update_stamp"
    fi
else
    if ! which claude >/dev/null 2>&1; then
        echo "Claude code not found, installing native Claude Code"
        install_native_claude
        touch "$update_stamp"
    elif [[ $(which claude) = "/opt/homebrew/bin/claude" ]]; then
        echo "===== NPM installed claude detected!!?, uninstalling and installing local installer ======" >&2
        npm -g uninstall @anthropic-ai/claude-code
        install_native_claude
        touch "$update_stamp"
    elif [[ ${needs_update} ]]; then
        claude update || install_native_claude
        touch "$update_stamp"
    fi
fi
# Unset conflicting auth/env variables that may leak from shell rc files
unset CLAUDE_CODE_USE_VERTEX ANTHROPIC_VERTEX_PROJECT_ID ANTHROPIC_API_KEY
export ANTHROPIC_BASE_URL=https://ai-proxy.infra.corp.arista.io/
export ANTHROPIC_DEFAULT_OPUS_MODEL="${ANTHROPIC_DEFAULT_OPUS_MODEL:-claude-opus-4-6}"
export CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1
exec claude "$@"