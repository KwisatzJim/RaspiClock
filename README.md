# RaspiClock

RaspiClock is a full-screen clock and information dashboard for Raspberry Pi, written in Rust using the Iced GUI framework.

It is designed for small displays and runs directly under Wayland without requiring a full desktop environment.

<img width="960" alt="RaspiClock dashboard showing the time, date, weather, sunrise and sunset, CPU temperature, and network status" src="assets/screenshots/raspiclock.png" />


## Current Features

- Large 12-hour clock with AM/PM
- Day of the week and date
- Current outdoor temperature and weather conditions
- Sunrise and sunset times
- Raspberry Pi CPU temperature
- Default-route connection status (IPv4 and IPv6)
- Automatic weather updates using Open-Meteo
- High-contrast dark interface designed for readability

## Current Hardware

RaspiClock is currently developed and tested on:

- Raspberry Pi 4 Model B
- Raspberry Pi Touch Display 2, 7-inch, rotated to landscape at 1280×720
- Raspberry Pi OS Lite / Debian 13
- Cage Wayland kiosk compositor

## Display layout

The dashboard is designed around the current 1280×720 landscape display and scales proportionally with the window size:

- A 60/40 split places the large clock on the left and weather on the right.
- Time digits are 170 px at native resolution, with 40 px AM/PM and 64 px weekday and 56 px date text.
- The weather icon sits beside the temperature. The condition appears below in 88 px text, with room for two lines. Sunrise and sunset use 50 px text and 64 px icons, yellow for sunrise and orange for sunset.
- A 56 px footer shows CPU temperature beside a 64 px board SVG and wired connection status beside a 64 px Ethernet SVG. Wi-Fi and other connection types retain their text labels.
- Loading, configuration errors, failed weather updates, and stale-data notices use a reserved area below the weather. Successful updates show no message, and warnings do not move the surrounding content.

The panels share an uninterrupted dark background. A small periodic position shift remains enabled.

## Configuration

RaspiClock reads its configuration from:

```text
~/.config/raspiclock/config.toml
```

Create the configuration directory:

```bash
mkdir -p ~/.config/raspiclock
```

Copy the example configuration:

```bash
cp config.example.toml ~/.config/raspiclock/config.toml
```

Then edit the configuration for your location:

```toml
latitude = 30.27
longitude = -97.74
timezone = "America/Chicago"
```

Set `latitude` and `longitude` to your location and use the appropriate IANA timezone name. Coordinates and timezone names are validated at startup using `/usr/share/zoneinfo` (install `tzdata`). Configuration errors appear on the dashboard; details go to stderr. Restart after changing configuration.

`timezone` controls **weather, sunrise, and sunset only**. The clock and date use the Raspberry Pi's operating-system timezone. To keep both aligned, set the OS timezone too:

```bash
sudo timedatectl set-timezone America/Chicago
```

Weather refreshes every 15 minutes. Failed requests retain the last successful reading and retry after 30 seconds, doubling up to 15 minutes. Requests have a 5-second connection timeout and a 15-second overall timeout. The display distinguishes loading and weather-service errors; weather older than 30 minutes includes its age.

System temperature and default routes are sampled in the background every 30 seconds. “Connected” means a default route exists; it does not prove internet access. Weather-service status reflects the last weather request. The `ip` command (`iproute2`) is required for route detection.

### Scheduled backlight dimming

Add this section to `config.toml` and restart RaspiClock to enable dimming:

```toml
[brightness]
device = "panel_backlight@1"
day_start = "07:00"
night_start = "22:00"
day_percent = 50
night_percent = 15
```

This example uses 50% from 07:00 until 22:00 and 15% overnight. Times use the Pi's operating-system timezone, the same as the dashboard clock. Enter times in 24-hour `HH:MM` format and levels from 1 to 100, with the nighttime level at or below the daytime level. Percentages are rounded to the panel's supported brightness steps, with a minimum of one step.

During a daylight saving time change, a repeated time triggers on its first occurrence and a skipped time triggers at the first valid minute after the jump. Invalid brightness settings disable brightness controls, log an error to stderr, and allow weather updates to continue.

Use `ls /sys/class/backlight` to find the device name. The user running RaspiClock needs write access to `/sys/class/backlight/<device>/brightness`. If the backlight is unavailable or a write fails, the dashboard keeps running and RaspiClock logs the error. Scheduled changes retry after one minute.

With a backlight device configured, tap the left half of the touchscreen to lower brightness by one hardware step or the right half to raise it by one step. Touch adjustments keep the backlight at least one step above off. When automatic dimming is enabled, the next scheduled transition or app restart restores the scheduled level.

For touchscreen control only, add this section to `config.toml` and restart RaspiClock. Use your panel’s device name.

```toml
[brightness]
device = "panel_backlight@1"
```

If taps on one side of a Raspberry Pi Touch Display 2 change brightness in both directions, check that the Goodix touchscreen is calibrated for Cage's rotation. For the default `DSI-1` transform of `90`, create `/etc/udev/rules.d/99-raspiclock-goodix.rules` as root:

```udev
SUBSYSTEM=="input", KERNEL=="event*", ATTRS{name}=="10-005d Goodix Capacitive TouchScreen", ENV{LIBINPUT_CALIBRATION_MATRIX}="0 -1 1 1 0 0"
```

Use `/proc/bus/input/devices` to check the Goodix device name and adjust the rule if the I²C bus prefix differs. Apply this matrix only for the 90° setup when touch coordinates need correction. Reboot to load the rule and restart Cage, then test both corners on each side.

## Building

RaspiClock requires a working Rust toolchain.

Clone the repository:

```bash
git clone https://github.com/KwisatzJim/RaspiClock.git
cd RaspiClock
```

For a native build on the target system:

```bash
cargo build --release
```

The compiled executable will be located at:

```text
target/release/raspiclock
```

### Make Raspberry Pi the default target on macOS

These scripts update an existing Raspberry Pi installation. In the local Git
checkout, replace the example SSH alias and hostname below with your SSH
alias and the exact output of `hostname` on the Pi. Git keeps these values in
this checkout only. Repeat this setup for each new clone.
The Mac needs stable Rust, Homebrew, CMake and Python 3. Set up once on the Mac:

```bash
rustup target add aarch64-unknown-linux-gnu
brew install zig cargo-zigbuild cmake
git config --local raspiclock.sshTarget clock-pi
git config --local raspiclock.hostname raspberrypi
./scripts/setup-pi.sh
```

The setup script creates an ignored `.cargo/config.toml` in this checkout.
It refuses to overwrite an existing Cargo configuration. Other projects,
fresh clones and GitHub Actions keep their normal targets. To undo the
setup, move the generated file outside this checkout.

Run these commands from the project root. A plain `cargo build` now creates
an ARM64 Linux debug executable. Use a release build for deployment:

```bash
cargo build --release --locked &&
cargo test --locked &&
./scripts/deploy-pi.sh --check
```

The Mac compiles everything, targeting Linux ARM64 with glibc 2.36. The
release executable is `target/aarch64-unknown-linux-gnu/release/raspiclock`.
The original `./scripts/build-pi.sh` and `./scripts/build-pi.sh --test`
commands remain available for explicit release builds and tests.

**Running tests connects to the Pi over SSH.** Cargo uploads a temporary
unit test executable, checks its SHA-256 digest, runs it and removes it.
The Pi needs SSH key access, Python 3.11 or newer and its usual runtime
libraries. No compiler or source checkout is required there. The runner
rejects `cargo run` to avoid starting another dashboard. The deployment
check validates the release binary without installing it.

For an offline compile check, use `cargo test --locked --no-run`. To run
native Mac tests explicitly, use `cargo test --locked --target host-tuple`.
Native builds may still report a future compatibility warning for the
Apple graphics dependency `block`.

To install the last successful build, run the following on the Mac:

```bash
./scripts/deploy-pi.sh --install
```

The installer verifies the transfer checksum, architecture and dynamic
libraries before swapping the executable at
`~/RaspiClock/target/release/raspiclock`. It keeps the previous
executable as `raspiclock.previous`. The launcher and configuration stay in
place. The running clock continues until the next launch. Reboot the Pi
when convenient to activate the update, then verify the screen and touch
controls. To restore the previous executable, run
`./scripts/deploy-pi.sh --rollback` on the Mac and relaunch the clock.
Rollback is available after the first installation of a different build.

## Running

RaspiClock is designed to run full-screen using the Cage Wayland kiosk compositor.

From the RaspiClock directory, run:

```bash
./launch-raspiclock.sh
```

The launcher locates the binary relative to itself, waits up to approximately 10 seconds for Cage's Wayland output, then rotates `DSI-1` by 90 degrees. It requires `cage`, `wlr-randr`, and the standard `timeout` command (coreutils). Override settings as needed:

```bash
RASPICLOCK_OUTPUT=HDMI-A-1 RASPICLOCK_TRANSFORM=normal ./launch-raspiclock.sh
RASPICLOCK_TRANSFORM=none ./launch-raspiclock.sh # no rotation; wlr-randr not required
```

`RASPICLOCK_BINARY` overrides the executable path. `RASPICLOCK_WAYLAND_DISPLAY` explicitly selects a Cage socket when automatic discovery is unsuitable. Weather icons are embedded, so the executable can run from any working directory.

During development, the debug build can be launched with:

```bash
cage -- ./target/debug/raspiclock
```

To stop Cage from another terminal or SSH session:

```bash
pkill cage
```

## Automatic Startup

RaspiClock can start automatically on the Raspberry Pi's physical console using Raspberry Pi OS Console Autologin and Fish.

This method has an important advantage: Cage starts from a real `seat0`/`tty1` login session, giving it access to the display and input devices while SSH remains available for remote administration.

### 1. Enable Console Autologin

Run:

```bash
sudo raspi-config
```

Enable console autologin for the user that will run RaspiClock.

After rebooting, the Raspberry Pi should automatically log that user in on `tty1`.

### 2. Configure Fish to launch RaspiClock

Add the following inside the `if status is-interactive` block in:

```text
~/.config/fish/config.fish
```

```fish
if test (tty) = /dev/tty1
    ~/RaspiClock/launch-raspiclock.sh
end
```

Replace `~/RaspiClock` with the location where you cloned RaspiClock.

The `tty` check restricts automatic launch to the physical `tty1` session. SSH sessions will not launch another copy.

### 3. Reboot

Build the release executable before rebooting:

```bash
cargo build --release
```

Then reboot:

```bash
sudo reboot
```

After console autologin, Fish should automatically start Cage and RaspiClock.

### Remote Recovery

SSH remains available while RaspiClock is running.

To stop Cage and return to the console:

```bash
pkill cage
```

Because Fish launches RaspiClock whenever a new interactive `tty1` Fish session starts, starting another Fish shell on that console will launch RaspiClock again.

To temporarily disable automatic startup, comment out or remove the RaspiClock block from:

```text
~/.config/fish/config.fish
```

## Supervised console startup

For automatic recovery, replace the single launcher invocation in the Fish block with a small supervisor loop. Keep this inside the `tty1` condition so Cage retains the real login session and display permissions:

```fish
while not test -e ~/.config/raspiclock/stop
    ~/RaspiClock/launch-raspiclock.sh >> ~/.config/raspiclock/raspiclock.log 2>&1
    sleep 5
end
```

Create the configuration directory first. The five-second delay prevents a tight restart loop if startup fails. The log contains configuration and weather errors; periodically rotate or truncate it. Stop recovery remotely with:

```bash
touch ~/.config/raspiclock/stop
pkill -x cage
```

Remove the stop file and log in again on `tty1` to resume. With this supervised setup, `pkill cage` alone causes a restart. Disable Console Autologin or remove the Fish block to disable automatic startup permanently.

## Development checks

Run the following checks on Linux. On a configured Mac the Cargo commands
target the Pi. The Python launcher tests use Linux shell utilities and run
in the Linux CI job.

```bash
cargo fmt --check
cargo clippy --locked --all-targets -- -D warnings
cargo test --locked
bash -n launch-raspiclock.sh
python3 -m unittest discover -s tests -v
```

Tests cover configuration validation, response decoding (including polar null sun times), stale-weather boundaries, retry delays, route parsing, and fallback icons. GitHub Actions runs these checks on pushes and pull requests. Display layout and Cage rotation still require a Raspberry Pi hardware check.
