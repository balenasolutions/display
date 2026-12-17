#!/bin/bash
set -e

# ==============================================================================
# ENVIRONMENT VARIABLES & DEFAULTS
# ==============================================================================
# Define the Runtime Directory
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/0}"
SOCKET_NAME="${SOCKET_NAME:-wayland-0}"
WESTON_DEBUG="${WESTON_DEBUG:-false}"
# User Weston runs as after setup. "root" keeps Weston as root. A privileged
# container always runs Weston as root (see LAUNCH WESTON).
COMPOSITOR_USER="${COMPOSITOR_USER:-weston}"

# Docker mounts /sys read-only unless the container is privileged.
if [ -w /sys ]; then
    PRIVILEGED=true
else
    PRIVILEGED=false
fi

# Load Weston configuration defaults from weston-env-defaults.sh
source /etc/weston/weston-env-defaults.sh

# ==============================================================================
# DEFAULT OUTPUT DETECTION
# ==============================================================================
# Weston's [output] section keys on the connector name (e.g. HDMI-A-1, DSI-1),
# which differs per platform/GPU. To keep the public DISPLAY_* geometry vars
# generic, we auto-detect the connected connector(s) and apply the config to the
# FIRST connected one. Multi-display targeting is intentionally out of scope for
# now (see docs/todo-multi-display.md).
detect_connected_outputs() {            # echoes Weston output names, one per line
    for status in /sys/class/drm/card*-*/status; do
        [ -e "$status" ] || continue
        [ "$(cat "$status")" = "connected" ] || continue
        conn=$(basename "$(dirname "$status")")   # e.g. card0-HDMI-A-1
        name="${conn#card*-}"                       # -> HDMI-A-1 (Weston output name)
        case "$name" in Writeback-*) continue ;; esac  # skip virtual connectors
        echo "$name"
    done
}

CONNECTED_OUTPUTS=$(detect_connected_outputs)
if [ -n "$CONNECTED_OUTPUTS" ]; then
    echo "Connected display outputs detected:"
    echo "$CONNECTED_OUTPUTS" | sed 's/^/  - /'
    export WESTON_INI_OUTPUT_NAME=$(echo "$CONNECTED_OUTPUTS" | head -n1)
    echo "Applying display geometry (rotation/resolution/scale) to: $WESTON_INI_OUTPUT_NAME"
    if [ "$(echo "$CONNECTED_OUTPUTS" | wc -l)" -gt 1 ]; then
        echo "[NOTE] Multiple displays connected. Only '$WESTON_INI_OUTPUT_NAME' is configured;"
        echo "       For custom multi-output layouts, provide your own weston.ini via WESTON_INI_PATH."
    fi
else
    echo "[WARN] No connected display outputs detected; skipping [output] configuration."
    export WESTON_INI_OUTPUT_NAME=""
fi

# ==============================================================================
# STOP PLYMOUTH (Release DRM Master)
# ==============================================================================
# Plymouth holds the DRM lock on boot (balenaOS removes plymouth-quit.service
# from boot), so Weston can't become DRM master until Plymouth lets go.
#
# Switch the active VT away from Plymouth's tty1. Plymouth runs tty1 in
# VT_PROCESS mode; when the kernel switches away it signals plymouthd, which
# acks with VT_RELDISP and drops DRM master (ply-terminal.c,
# renderers/drm/plugin.c on_active_vt_changed). Needs /dev/tty0, the target tty
# and CAP_SYS_TTY_CONFIG. No host D-Bus.
#
# On Raspberry Pi, balenaOS builds Plymouth without its DRM renderer, so it
# never holds DRM master and the switch isn't strictly needed there.

# Target VT. Not 2-6: on development images systemd-logind starts a getty
# (autovt@ttyN) on unused VTs 1-6 when they are switched to (NAutoVTs=6), and
# that getty would vhangup() the VT under seatd.
PLYMOUTH_TARGET_VT=7
# Upper bound for the switch: VT_WAITACTIVE blocks until Plymouth acks.
PLYMOUTH_SWITCH_TIMEOUT=10
# Plymouth acks the switch first and calls drmDropMaster() right after, so give
# it a moment before Weston opens card0.
PLYMOUTH_SWITCH_SETTLE=1

release_plymouth_vt() {
    local vt="$PLYMOUTH_TARGET_VT" err current rc=0
    if [ ! -c /dev/tty0 ] || [ ! -c "/dev/tty$vt" ]; then
        echo "[WARN] /dev/tty0 or /dev/tty$vt not available; can't release Plymouth by VT switch."
        return 1
    fi
    if ! command -v chvt >/dev/null 2>&1; then
        echo "[WARN] chvt not found; can't release Plymouth by VT switch."
        return 1
    fi

    # stdin is redirected because kbd tools try /proc/self/fd/0 first. Ttys are
    # only opened in child processes: PID 1 is a session leader with no
    # controlling tty, and opening a tty there without O_NOCTTY would make it
    # our controlling tty.
    current=$(fgconsole </dev/tty0 2>/dev/null || echo "?")
    echo "Releasing Plymouth: switching from VT $current to VT $vt..."

    # chvt = VT_ACTIVATE + VT_WAITACTIVE; both need CAP_SYS_TTY_CONFIG here.
    err=$(timeout "$PLYMOUTH_SWITCH_TIMEOUT" chvt "$vt" </dev/tty0 2>&1) || rc=$?
    if [ "$rc" -ne 0 ]; then
        if [ "$rc" -eq 124 ]; then
            echo "[WARN] VT switch timed out after ${PLYMOUTH_SWITCH_TIMEOUT}s."
        else
            echo "[WARN] VT switch failed (exit $rc): $err"
        fi
        return 1
    fi

    current=$(fgconsole </dev/tty0 2>/dev/null || echo "?")
    if [ "$current" != "$vt" ]; then
        echo "[WARN] Active VT is '$current' after switching, expected $vt."
        return 1
    fi
    sleep "$PLYMOUTH_SWITCH_SETTLE"
}

if release_plymouth_vt; then
    # libseat's embedded seatd binds the VT we switched to: it sets KD_GRAPHICS
    # and turns the VT keyboard off, so keystrokes don't reach the console.
    export SEATD_VTBOUND=1
    echo "Plymouth released (active VT $PLYMOUTH_TARGET_VT)."
else
    # Without a usable VT, a VT-bound seat never becomes active and Weston
    # can't open the DRM device, so run the seat without a VT.
    export SEATD_VTBOUND=0
    echo "[WARN] Could not release Plymouth. Add 'cap_add: [SYS_TTY_CONFIG]' and the"
    echo "       devices /dev/tty0 and /dev/tty$PLYMOUTH_TARGET_VT to the display service."
    echo "       If Plymouth holds DRM master (x86), Weston will fail to open the display."
fi

# ==============================================================================
# CLEANUP & SETUP
# ==============================================================================

# source: https://github.com/jakogut/balena-steam/blob/5b5205cf49912dff267385a13af1520559eb16f0/display/entry.sh#L2
cleanup () {
	rm -rf "${XDG_RUNTIME_DIR}" /tmp/.X11-unix/* /tmp/.X?-lock
}
cleanup

# ==============================================================================
# UDEV 
# ==============================================================================
# Weston's input library, libinput, only uses input devices that udev has
# described in /run/udev/data.
#
# Privileged: run our own udev on a fresh devtmpfs, so devices plugged in later
# are picked up too.
#
# Not privileged: /sys is read-only and the devtmpfs mount isn't allowed, so
# udev can't run. Write the udev entries for the input devices we were given
# instead. `udevadm test-builtin input_id` only reads /sys and prints the same
# ID_INPUT* properties udev would set. Devices plugged in later need a restart.
setup_devtmpfs() {
	newdev=/tmp/dev
	mkdir -p "$newdev"
	mount -t devtmpfs none "$newdev"
	mount --move /dev/console "$newdev/console"
	mount --move /dev/mqueue "$newdev/mqueue"
	mount --move /dev/pts "$newdev/pts"
	mount --move /dev/shm "$newdev/shm"
	umount /dev
	mount --move "$newdev" /dev
	ln -sf /dev/pts/ptmx /dev/ptmx
}

write_udev_input_entries() {
	local db=/run/udev/data node sys devnum props
	mkdir -p "$db"
	rm -f "$db"/c13:*    # entries from a previous start (13 = input devices)
	for node in /dev/input/event*; do
		[ -c "$node" ] || continue
		sys=/sys/class/input/$(basename "$node")
		devnum=$(cat "$sys/dev")    # major:minor
		props=$(udevadm test-builtin input_id "$sys" 2>/dev/null | grep '^ID_INPUT' || true)
		[ -n "$props" ] || continue
		# udev database format: I = when udev processed the device (usec),
		# E = a property, G/Q = tags (seat), V = format version.
		{
			echo "I:$(date +%s)000000"
			echo "$props" | sed 's/^/E:/'
			echo "G:seat"
			echo "Q:seat"
			echo "V:1"
		} >"$db/c$devnum"
		echo "INFO: registered input device $node: $(echo "$props" | tr '\n' ' ')"
	done
}

if [ "$PRIVILEGED" = true ]; then
	setup_devtmpfs
	unshare --net /lib/systemd/systemd-udevd --daemon
	udevadm control --reload-rules
	udevadm trigger
	udevadm settle
else
	echo "INFO: Not privileged; registering input devices without udev."
	write_udev_input_entries
fi

# Set up the directory structure and permissions
echo "Setting up XDG_RUNTIME_DIR at $XDG_RUNTIME_DIR..."
mkdir -p "$XDG_RUNTIME_DIR"
chmod 0700 "$XDG_RUNTIME_DIR"

# ==============================================================================
# weson configuration
# ==============================================================================
if [ -n "$WESTON_INI_PATH" ] && [ -f "$WESTON_INI_PATH" ]; then
    echo "INFO: WESTON_INI_PATH is set. Bypassing dynamic template generation."
    echo "INFO: Using static configuration file at: $WESTON_INI_PATH"
    
    CONFIG_FILE="$WESTON_INI_PATH"
else
    echo "INFO: Generating dynamic weston.ini from template fragments..."
    
    # Target configuration file
    CONFIG_DIR="${XDG_CONFIG_HOME:-$XDG_RUNTIME_DIR}/weston"
    mkdir -p "$CONFIG_DIR"
    CONFIG_FILE="$CONFIG_DIR/weston.ini"

    # Substitute env vars in .ini.template files via envsubst.
    # We iterate explicitly to ensure a trailing newline separates each fragment,
    # preventing syntax errors if a template file lacks an EOF newline.
    for template in /etc/weston/templates/*.ini.template; do
        # The [output] fragment requires a connector name; skip it when no display
        # was detected (headless) so Weston doesn't reject an empty 'name='.
        if [ "$(basename "$template")" = "04-output.ini.template" ] && [ -z "$WESTON_INI_OUTPUT_NAME" ]; then
            continue
        fi
        cat "$template"
        echo ""
    done | envsubst > "$CONFIG_FILE"
fi

# ==============================================================================
# LAUNCH WESTON
# ==============================================================================
ARGS="--socket=$SOCKET_NAME --config=$CONFIG_FILE"

# Conditionally enable Debug Mode and Export Version
if [ "$WESTON_DEBUG" == "true" ]; then
    echo "[INFO] Enabling Weston Debug Mode"
    ARGS="$ARGS --debug"

    echo "Exporting Weston version to shared volume..."
    weston --version > "$XDG_RUNTIME_DIR/weston_version.txt" 2>&1
fi

# ==============================================================================
# LAUNCH WESTON
# ==============================================================================
# Everything above needs root (VT switch, udev data). Weston only needs to open
# the DRM, input and VT devices, plus CAP_SYS_TTY_CONFIG so libseat's embedded
# seatd can manage the VT it is bound to (the kernel requires it for VT ioctls
# on a tty that isn't the caller's controlling tty).
#
# A privileged container runs Weston as root: there /dev is the host's devtmpfs
# (see UDEV), and handing devices to another user would change the host's.
if [ "$PRIVILEGED" = true ] || [ "$COMPOSITOR_USER" = root ]; then
    echo "--- LAUNCHING WESTON as root ---"
    echo "Command: exec weston $ARGS"
    exec weston $ARGS
fi

uid=$(id -u "$COMPOSITOR_USER")
gid=$(id -g "$COMPOSITOR_USER")

# Hand the container's copies of the devices to the compositor user.
for node in /dev/dri/* /dev/input/event* /dev/tty0 "/dev/tty$PLYMOUTH_TARGET_VT"; do
    if [ -c "$node" ]; then
        chown "$uid:$gid" "$node"
    fi
done
chown -R "$uid:$gid" "$XDG_RUNTIME_DIR"

if ! setpriv --reuid "$uid" --regid "$gid" --clear-groups test -r "$CONFIG_FILE"; then
    echo "[WARN] $CONFIG_FILE isn't readable by $COMPOSITOR_USER. Make it world-readable or set COMPOSITOR_USER=root."
fi

# Keep CAP_SYS_TTY_CONFIG only when seatd is bound to a VT. It must be in the
# bounding, inheritable and ambient sets to survive the switch to a non-root
# user; --no-new-privs stops Weston from gaining anything back.
if [ "$SEATD_VTBOUND" = 1 ]; then
    caps="-all,+sys_tty_config"
else
    caps="-all"
fi

echo "--- LAUNCHING WESTON as $COMPOSITOR_USER (capabilities: $caps) ---"
exec setpriv --reuid "$uid" --regid "$gid" --clear-groups --no-new-privs \
    --bounding-set "$caps" --inh-caps "$caps" --ambient-caps "$caps" \
    env HOME="$XDG_RUNTIME_DIR" weston $ARGS
