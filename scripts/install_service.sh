#!/usr/bin/env bash
#
# Install pengbot99 as a systemd service so it starts automatically at boot.
#
# By default this installs a per-user service and enables lingering, which lets
# it run without the user logging in. Use --system for a system-wide service.
#
# Usage:
#   scripts/install_service.sh [options]
#
# Options:
#   --system             Install in /etc/systemd/system (requires root)
#   --user NAME          Account that runs the bot (default: current user)
#   --profile PROFILE    Pass --profile PROFILE to the bot
#   --name NAME          Service name (default: pengbot99)
#   --dry-run            Print the unit and commands without changing anything
#   --uninstall          Stop and remove the service
#   -h, --help           Show this help

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"

SERVICE_NAME="pengbot99"
INSTALL_MODE="user"
RUN_USER="$(id -un)"
PROFILE=""
DRY_RUN=0
UNINSTALL=0

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

usage() {
    sed -n '2,18p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --system) INSTALL_MODE="system" ;;
        --user) RUN_USER="${2:?--user needs a value}"; shift ;;
        --profile) PROFILE="${2:?--profile needs a value}"; shift ;;
        --name) SERVICE_NAME="${2:?--name needs a value}"; shift ;;
        --dry-run) DRY_RUN=1 ;;
        --uninstall) UNINSTALL=1 ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option '$1' (try --help)" ;;
    esac
    shift
done

[[ "$SERVICE_NAME" =~ ^[A-Za-z0-9_.@-]+$ ]] || die "invalid service name '$SERVICE_NAME'"
if [ -n "$PROFILE" ]; then
    [[ "$PROFILE" =~ ^[A-Za-z0-9_-]+$ ]] || die "invalid profile name '$PROFILE'"
fi
getent passwd "$RUN_USER" >/dev/null || die "unknown user '$RUN_USER'"
if [ "$INSTALL_MODE" = "user" ] && [ "$RUN_USER" != "$(id -un)" ]; then
    die "a user service must be installed by '$RUN_USER'; use --system --user $RUN_USER instead"
fi
# systemd path settings are parsed verbatim, so quotes and specifiers are unsafe.
case "$REPO_DIR" in
    *[[:space:]%\"\\]*) die "unsupported characters in repository path '$REPO_DIR'" ;;
esac

if [ "$INSTALL_MODE" = "system" ]; then
    UNIT_PATH="/etc/systemd/system/${SERVICE_NAME}.service"
    SYSTEMCTL=(systemctl)
else
    [ "$(id -u)" -eq 0 ] && die "refusing to install a user service as root; use --system"
    RUN_USER_HOME="$(getent passwd "$RUN_USER" | cut -d: -f6)"
    [ -n "$RUN_USER_HOME" ] || die "cannot find home directory for user '$RUN_USER'"
    UNIT_PATH="${RUN_USER_HOME}/.config/systemd/user/${SERVICE_NAME}.service"
    SYSTEMCTL=(systemctl --user)
fi

run_privileged() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    else
        sudo "$@"
    fi
}

run_as_user() {
    if [ "$(id -un)" = "$RUN_USER" ]; then
        "$@"
    elif [ "$(id -u)" -eq 0 ] && command -v runuser >/dev/null 2>&1; then
        runuser -u "$RUN_USER" -- "$@"
    else
        sudo -u "$RUN_USER" "$@"
    fi
}

if [ "$UNINSTALL" -eq 1 ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
        printf 'Would run: %s disable --now %s\n' "${SYSTEMCTL[*]}" "$SERVICE_NAME"
        printf 'Would remove: %s\n' "$UNIT_PATH"
        exit 0
    fi
    "${SYSTEMCTL[@]}" disable --now "$SERVICE_NAME" 2>/dev/null || true
    run_privileged rm -f "$UNIT_PATH"
    "${SYSTEMCTL[@]}" daemon-reload
    printf 'Removed %s\n' "$SERVICE_NAME"
    exit 0
fi

# The bot loads ./.env from its working directory, and expects a ready venv.
[ -f "$REPO_DIR/.env" ] || die "missing $REPO_DIR/.env; create it first (see README)"
if [ ! -x "$REPO_DIR/.venv/bin/python" ]; then
    command -v uv >/dev/null 2>&1 || die "missing .venv and 'uv'; run 'uv sync --locked' first"
    [ "$DRY_RUN" -eq 1 ] && printf 'Would create venv: cd %s && uv sync --locked\n' "$REPO_DIR"
    [ "$DRY_RUN" -eq 0 ] && run_as_user bash -c 'cd "$1" && uv sync --locked' _ "$REPO_DIR"
fi

EXEC_ARGS=(-m pengbot99.bot)
[ -n "$PROFILE" ] && EXEC_ARGS+=(--profile "$PROFILE")

UNIT="[Unit]
Description=pengbot99 Discord bot
"

if [ "$INSTALL_MODE" = "system" ]; then
    UNIT+="Wants=network-online.target
After=network-online.target
"
fi

UNIT+="
[Service]
Type=simple
WorkingDirectory=$REPO_DIR
ExecStart=$REPO_DIR/.venv/bin/python ${EXEC_ARGS[*]}
Restart=on-failure
RestartSec=10
Environment=PYTHONUNBUFFERED=1
"

if [ "$INSTALL_MODE" = "system" ]; then
    UNIT+="User=$RUN_USER
Group=$(id -gn "$RUN_USER")
"
fi

if [ "$INSTALL_MODE" = "system" ]; then
    UNIT+="
[Install]
WantedBy=multi-user.target
"
else
    UNIT+="
[Install]
WantedBy=default.target
"
fi

if [ "$DRY_RUN" -eq 1 ]; then
    printf 'Would write %s:\n\n%s\n' "$UNIT_PATH" "$UNIT"
    printf 'Would run: %s daemon-reload\n' "${SYSTEMCTL[*]}"
    printf 'Would run: %s enable --now %s\n' "${SYSTEMCTL[*]}" "$SERVICE_NAME"
    [ "$INSTALL_MODE" = "user" ] && printf 'Would run: loginctl enable-linger %s\n' "$RUN_USER"
    exit 0
fi

if [ "$INSTALL_MODE" = "system" ]; then
    run_privileged mkdir -p "$(dirname "$UNIT_PATH")"
    printf '%s\n' "$UNIT" | run_privileged tee "$UNIT_PATH" >/dev/null
else
    mkdir -p "$(dirname "$UNIT_PATH")"
    printf '%s\n' "$UNIT" > "$UNIT_PATH"
fi

"${SYSTEMCTL[@]}" daemon-reload
"${SYSTEMCTL[@]}" enable --now "$SERVICE_NAME"

if [ "$INSTALL_MODE" = "user" ]; then
    # Without lingering the user manager (and the bot) only starts at login.
    if ! loginctl enable-linger "$RUN_USER"; then
        printf 'warning: could not enable lingering; run: loginctl enable-linger %s\n' "$RUN_USER" >&2
    fi
fi

printf 'Installed and started %s\n' "$SERVICE_NAME"
printf 'Check status with: %s status %s\n' "${SYSTEMCTL[*]}" "$SERVICE_NAME"
printf 'View logs with:    %s -u %s -f\n' "${SYSTEMCTL[*]}" "$SERVICE_NAME"
