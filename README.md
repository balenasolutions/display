# display

A reusable [balena block][block-ref-url] that provides a hardware-accelerated Weston Wayland compositor, enabling any containerised app to render graphics on embedded Linux devices.


## Supported Devices
- Raspberry Pi 4
- Raspberry Pi 5
- Generic x86_64 (GPT)

Pre-built images are published to the balena registry for each supported architecture:

| Image | Architecture | Devices |
|---|---|---|
| `bh.cr/balenasolutions/display-aarch64` | ARM 64-bit (`aarch64`) | Raspberry Pi 4, Raspberry Pi 5 |
| `bh.cr/balenasolutions/display-amd64` | x86-64 (`amd64`) | Generic x86_64 (GPT) |


## How to Use This Block

### Option 1 — Direct image in `docker-compose.yml`

Reference the architecture-specific image directly. Best when your fleet targets a single known architecture (e.g. `aarch64` for Raspberry Pi 4/5):

**`docker-compose.yml`**
```yaml
version: '2.1'

services:
  display:
    image: bh.cr/balenasolutions/display-aarch64
    restart: always
    cap_add:
      - SYS_TTY_CONFIG
    devices:
      - /dev/dri:/dev/dri
      - /dev/input:/dev/input
      - /dev/tty0:/dev/tty0
      - /dev/tty7:/dev/tty7
    volumes:
      - display-socket:/run

  your-app:
    build: ./your-app
    restart: always
    depends_on:
      - display
    volumes:
      - display-socket:/run
    devices:
      - /dev/dri:/dev/dri
    environment:
      - WAYLAND_DISPLAY=wayland-0
      - XDG_RUNTIME_DIR=/run/user/0

volumes:
  display-socket:
```

### Option 2 — `Dockerfile.template` (multi-arch)

Use a `Dockerfile.template` so balena substitutes the correct architecture at build time. Best for when you deploy your app to fleets of different architectures (e.g `aarch64` and `amd64`):

**`./display/Dockerfile.template`**
```dockerfile
FROM bh.cr/balenasolutions/display-%%BALENA_ARCH%%
```

**`docker-compose.yml`**
```yaml
version: '2.1'

services:
  display:
    build: ./display
    restart: always
    cap_add:
      - SYS_TTY_CONFIG
    devices:
      - /dev/dri:/dev/dri
      - /dev/input:/dev/input
      - /dev/tty0:/dev/tty0
      - /dev/tty7:/dev/tty7
    volumes:
      - display-socket:/run

  your-app:
    build: ./your-app
    restart: always
    depends_on:
      - display
    volumes:
      - display-socket:/run
    devices:
      - /dev/dri:/dev/dri
    environment:
      - WAYLAND_DISPLAY=wayland-0
      - XDG_RUNTIME_DIR=/run/user/0

volumes:
  display-socket:
```

In your app's entry script, wait for the socket before launching:
```bash
SOCKET="$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY"
while [ ! -e "$SOCKET" ]; do sleep 1; done
exec your-app
```
## Configuration

You can configure Weston sections and keys using the following environment variables: 
| Variable                        | Options                               | Default       | Description                                                                                                            |
|---------------------------------|---------------------------------------|---------------|------------------------------------------------------------------------------------------------------------------------|
| `XDG_RUNTIME_DIR`               | valid directory path                  | `/run/user/0` | Directory where the Wayland socket is created.                                                                         |
| `SOCKET_NAME`                   | [String] (e.g., `wayland-0`, `wayland-1`) | `wayland-0`   | Name of the Wayland socket                                                                                             |
| `WESTON_DEBUG`                  | true, false                           | `false`       | Enable debug mode                                                                                                      |
| `COMPOSITOR_USER` | user name in the image, or `root` | `weston` (uid 1000) | User Weston runs as after the block's setup. `root` keeps Weston as root. A privileged container always runs Weston as root (see [Docker Privileges](#docker-privileges)). |
| `WESTON_INI_PATH` |   Absolute path to a custom `weston.ini` file | - | When this variable is set and the file is present, Weston will be launched directly using the provided file. Consequently any other `DISPLAY_*` environment variables defined for the container will be ignored. |
| `DISPLAY_UX_MODE`           | `desktop`, `kiosk`       | `kiosk`         | Sets the user interface mode. Use `kiosk` for a single full-screen application(ideal for embedded use cases), or `desktop` for a multi-window environment. |
| `DISPLAY_IDLE_TIMEOUT`       | [Integer] (seconds)                   |             `0` | Time in seconds before the display enters an inactive mode and blanks the screen. 0 disables the idle timeout.  *Note: Only applicable when `DISPLAY_UX_MODE=desktop`.*  |
| `DISPLAY_REQUIRE_INPUT`   | `true`, `false`                           |     `false`     | Dictates whether an active input device is required to launch. false permits display-only deployments.             |
| `DISPLAY_ALLOW_LOCKING`        | `true`, `false`                           |     `false`     | Enables or disables screen locking functionality.                                             |
| `DISPLAY_PANEL_POSITION` | `top`, `bottom`, `left`, `right`, `none`        | `none `         | Sets the location of the desktop panel. none disables the panel entirely, ensuring an unobstructed viewport.           |
| `DISPLAY_ROTATION` | `0`, `90`, `180`, `270` | `0` | Rotates the displayed image **clockwise** by this many degrees (e.g. `90` turns the picture 90° clockwise; its top edge moves to the right). Applied to the first connected display (see [Display geometry & rotation](#display-geometry--rotation)). |
| `DISPLAY_RESOLUTION` | `WIDTHxHEIGHT` or `WIDTHxHEIGHT@REFRESH` | display's native mode | Output resolution, e.g. `1920x1080` or `1920x1080@60` (refresh rate in Hz). Leave unset to use the display's native (preferred) mode. |
| `DISPLAY_SCALE` | [Integer] ≥ 1 | `1` | Integer output scaling factor (e.g. `2` for HiDPI displays). |

### Display geometry & rotation

`DISPLAY_ROTATION`, `DISPLAY_RESOLUTION` and `DISPLAY_SCALE` configure the output and are applied to
the **first connected display detected** (the block auto-detects DRM connectors, so you do not need
to know the platform-specific connector name like `HDMI-A-1` or `DSI-1`). The detected connector
names are logged on startup.

Rotation rotates the **displayed content clockwise** by the given number of degrees — `DISPLAY_ROTATION=90`
turns the picture 90° clockwise (the top edge moves to the right), the same way the rotation setting
behaves on macOS/Windows and in the v2 block. It is expressed in degrees (not compositor-specific
terms like `left`/`right`) so the interface stays independent of the underlying compositor. Touch
input rotates automatically with the display — the compositor applies the matching transform to
libinput touch devices, so there is no separate touch-calibration setting to configure.

> When using `DISPLAY_ROTATION=90` or `270`, set `DISPLAY_RESOLUTION` to the panel's native
> (pre-rotation) mode explicitly (e.g. `1920x1080`) rather than leaving it unset, as the
> compositor positions the output using the post-rotation width.

Example — a portrait kiosk on a 1080p panel rotated 90° clockwise:

```yaml
services:
  display:
    image: bh.cr/balenasolutions/display-<arch>
    # cap_add, devices and volumes as in "How to Use This Block"
    environment:
      DISPLAY_ROTATION: 90
      DISPLAY_RESOLUTION: 1920x1080
```

> **Multiple displays are not yet supported.** Only the first connected display is configured by
> these variables; see [`docs/todo-multi-display.md`](docs/todo-multi-display.md) for the current
> status. For custom multi-output layouts today, provide your own `weston.ini` via `WESTON_INI_PATH`
> (see [Advanced Configuration](#advanced-configuration)).

### Desktop mode panel

In desktop mode with a panel (`DISPLAY_PANEL_POSITION` other than `none`), Weston shows a default
**Terminal** launcher. `weston-terminal` is not included in this block, so the launcher does nothing.

## Advanced Configuration

If the configurations provided does not suit your use case such as complex output management—such as requiring complex output management, multiple independent displays, or custom launchers—you must provide a custom `weston.ini` via a Dockerfile override.  

The following snippets demonstrate how to override the configuration by inheriting from the base image and copying a custom `weston.ini`. You must also configure `WESTON_INI_PATH` to the absolute path of your `weston.ini` file for it to take effect.

**`./display/Dockerfile.template`**
```dockerfile
FROM bh.cr/balenasolutions/display-%%BALENA_ARCH%%

# Inject your custom Weston configuration
COPY weston.ini /etc/weston/weston.ini
```

## Examples

### GLXGears (`examples/glxgears`)
Renders a hardware-accelerated OpenGL ES spinning gears demo using `eglgears_wayland` from Mesa utils. Demonstrates EGL/OpenGL rendering over Wayland with a live FPS/CPU overlay via `GALLIUM_HUD`.

### Touchscreen Demo (`examples/touchscreen-demo`)
Runs the GTK4 demo suite over Wayland, demonstrating interactive touch input. The specific demo can be configured via the `DEMO` environment variable (default: `drawingarea`).

## Architecture

This project uses a **block pattern**: a single `display` container runs the Weston compositor and exposes a Wayland socket via a shared Docker volume. Any number of client containers can connect to it.

### **Display Block** (Wayland Compositor)
- Runs the Weston compositor, managing graphics hardware directly via DRM
- Creates a Wayland socket at `/run/user/0/wayland-0` for client connections
- Handles GPU rendering through the DRM backend
- Releases the boot splash (Plymouth) on startup by switching to `tty7`, so Weston gets the GPU

### **Your App** (Wayland Client)
- Any Wayland-compatible application (GTK4, Qt, LVGL, OpenGL, etc.)
- Connects to the display block via the shared Wayland socket
- Renders UI through the Wayland protocol (hardware-accelerated)
- Polls for the socket before attempting connection

### Communication
Both containers share a Docker volume (`display-socket`) mounted at `/run`, making the Weston socket accessible to client containers.

## How It Works

```
┌─────────────────────────────────────────────────────────────┐
│                      Docker Compose                         │
├─────────────────────────────────────────────────────────────┤
│                                                             │
│  ┌──────────────────────┐      ┌────────────────────────┐   │
│  │   display (block)    │      │   your-app (client)    │   │
│  ├──────────────────────┤      ├────────────────────────┤   │
│  │ Weston Compositor    │      │ Wayland Client         │   │
│  │ DRM Backend (GPU)    │◄─────┤ (GTK4 / Qt / LVGL /    │   │
│  │                      │      │  OpenGL / anything)    │   │
│  │ /usr/bin/entry.sh    │      │                        │   │
│  └──────────┬───────────┘      └───────────┬────────────┘   │
│             │                              │                │
│             └──────────────────────────────┘                │
│                    Shared volume: /run                      │
│              (Wayland socket: wayland-0)                    │
└─────────────────────────────────────────────────────────────┘
```

## Hardware Acceleration

GPU acceleration is enabled through:

1. **DRM Backend** — Weston connects directly to the GPU via `/dev/dri`
2. **Mesa Graphics Libraries** — Provides OpenGL/Vulkan drivers

### Docker Privileges
The display container doesn't need `privileged: true`, host networking or the `io.balena.features.dbus` label. It needs:

| Setting | Why |
|---|---|
| `/dev/dri` | GPU access. Weston becomes DRM master without any extra capability. |
| `/dev/input` | Keyboard, mouse and touch. Leave it out for display-only devices. |
| `/dev/tty0`, `/dev/tty7` and `cap_add: [SYS_TTY_CONFIG]` | Releasing the boot splash (see below). |

**Boot splash.** balenaOS shows its logo with Plymouth on `tty1`, and on x86 Plymouth holds the GPU until something stops it. On startup the block switches the active virtual terminal to `tty7`. Plymouth gives up the GPU when its terminal goes inactive, and Weston runs on `tty7`. Switching terminals needs `CAP_SYS_TTY_CONFIG`. VT 7 is used because development images may start a login prompt on VTs 1–6.

**Weston runs as a normal user.** The block does its setup as root (switching terminals, detecting input devices), then gives the container's copies of the GPU, input and terminal devices to the `weston` user (uid 1000) and starts Weston as that user. Weston keeps only `CAP_SYS_TTY_CONFIG`, which it needs to manage `tty7`, and can't gain privileges back. Host devices aren't changed. A custom `WESTON_INI_PATH` file must be readable by that user. Set `COMPOSITOR_USER=root` to keep Weston as root. With `privileged: true` Weston always runs as root, because the block then uses the host's device filesystem.

**Input devices.** `privileged: true` is required if you need dynamic hotplugging. Without it, the input devices connected when the block starts are detected, and anything plugged in later needs a block restart to be picked up. `privileged: true` still works and needs none of the settings above.

## Debugging

### `wayland-0 socket not found`

Weston failed to start. Check the display service logs for the underlying error.

### `failed to load drm driver`

GPU drivers are not installed or the hardware is not supported.

### `[WARN] Could not release Plymouth`

The block couldn't switch to `tty7`, so on x86 the boot splash keeps the GPU and Weston can't open it. Add `cap_add: [SYS_TTY_CONFIG]` and the devices `/dev/tty0` and `/dev/tty7` to the display service (see [Docker Privileges](#docker-privileges)).

### `no drm device found`

Weston could not find a display-capable (KMS) GPU device on the host, so the GPU driver is not loaded. On Raspberry Pi, make sure the `vc4-kms-v3d` overlay is enabled. A custom `BALENA_HOST_CONFIG_dtoverlay` replaces the default overlay list, so it must still include `vc4-kms-v3d`.

To check from the **Host OS** terminal:

```bash
ls -l /dev/dri /sys/class/drm
grep -E '^(dtoverlay|gpu_mem)' /mnt/boot/config.txt
dmesg | grep -iE 'vc4|v3d|drm'
```

If `/dev/dri` has no `card*` entries, the GPU driver is not loaded.


[block-ref-url]:https://docs.balena.io/learn/develop/blocks/#getting-started-with-blocks
[weston-ini-ref-url]:https://manpages.debian.org/trixie/weston/weston.ini.5.en.html