# MayonnaiOS

MayonnaiOS is firmware for the **Anbernic RG40XXV and RG SP handhelds**, built
with Elixir and [Nerves](https://nerves-project.org/). It provides a launcher, device tools,
sandboxed Lua apps called Pickles, and independently installed RetroArch cores
and native programs. Host and other Mix targets are development or dependency
scaffolding, not supported products.

| Handheld | `MIX_TARGET` | Board support |
|---|---|---|
| Anbernic RG40XXV | `rg40xxv` | [`nerves_system_rg40xxv`](https://github.com/kek/nerves_system_rg40xxv) |
| Anbernic RG SP | `rgsp` | [`nerves_system_rgsp`](https://github.com/kek/nerves_system_rgsp) |

## Status

On the RG40XXV:

- **Verified:** 640×480 display and GPU support, controls, audio, battery and
  thermal readings, WiFi settings, both SD slots, RetroArch/core/save behavior,
  Bluetooth scanning and bond management, and sleep/backlight wake.
- **Experimental:** Bluetooth controller mode (intermittent `hci0` bring-up) and
  additional low-power measures; total sleep savings remain unmeasured.
- **Untested on RG40XXV:** USB gadget cable enumeration and Moonlight streaming.
  Moonlight configuration is host-tested, but a successful handheld stream has
  not been claimed.
- **Unsupported:** outbound Bluetooth pairing and Bluetooth audio.

The RG SP is newer and less tested. The launcher, RetroArch, WiFi, networking
over the USB cable, restarts and updates over WiFi have run on one. Treat
everything else as untested there.

See the [complete hardware status matrix](https://kek.github.io/mayonnaios/hardware-status.html)
for RG40XXV evidence and limitations. These statuses describe current `trunk`; installed
firmware may differ.

## Documentation

The canonical documentation is <https://kek.github.io/mayonnaios/> (start at
[MayonnaiOS home](https://kek.github.io/mayonnaios/home.html)). Common tasks:

- [Connect to WiFi](https://kek.github.io/mayonnaios/wifi.html)
- [Upload games and install cores](https://kek.github.io/mayonnaios/games-and-cores.html)
- [Manage files and storage](https://kek.github.io/mayonnaios/files-and-storage.html)
- [Use Bluetooth features](https://kek.github.io/mayonnaios/bluetooth-controller.html)
- [Sleep and power](https://kek.github.io/mayonnaios/sleep-and-power.html)
- [Configure Moonlight](https://kek.github.io/mayonnaios/moonlight.html)
- [Use SSH and IEx](https://kek.github.io/mayonnaios/ssh-and-iex.html)
- [Build Pickles](https://kek.github.io/mayonnaios/pickles.html)

## Build and flash

There is **no supported prebuilt firmware image**. Source builds require Elixir
`~> 1.20` with compatible Erlang/OTP, Nerves host tools, an SSH public key in
`~/.ssh`, and the board support repository for your handheld checked out next to
this one: `../nerves_system_rg40xxv` or `../nerves_system_rgsp`.

WiFi is the only remote-access path verified on both. Set correct initial credentials
before building; bad credentials can leave the device unreachable and require
reflashing. Do not rely on USB recovery: gadget setup exists, but
RG40XXV cable enumeration has not been observed.

```sh
export MAYONNAIOS_WIFI_SSID="your-ssid"
export MAYONNAIOS_WIFI_PSK="your-psk"
export MIX_TARGET=rg40xxv   # or rgsp
mix deps.get
mix firmware
mix burn
```

**`mix burn` is destructive:** verify the selected SD card carefully. Read the
full [build and flash guide](https://kek.github.io/mayonnaios/build-and-flash.html)
before writing media or uploading later firmware.

## Repository map

| Repository | Responsibility |
|---|---|
| [`mayonnaios`](https://github.com/kek/mayonnaios) | This OTP application, launcher, firmware assembly, bundle/core catalogue, and documentation |
| [`nerves_system_rg40xxv`](https://github.com/kek/nerves_system_rg40xxv) | RG40XXV board support: kernel, device tree, U-Boot, Buildroot, fwup layout, and target sysroot |
| [`nerves_system_rgsp`](https://github.com/kek/nerves_system_rgsp) | The same for the RG SP |
| [`mayonnaios_bundles`](https://github.com/kek/mayonnaios_bundles) | Cross-built RetroArch, cores, Moonlight, and published native artifacts |

See [repository responsibilities](https://kek.github.io/mayonnaios/repositories.html)
before making a cross-repository change.

### Backing up user data

The System menu can create one checksum-verified user-data backup on the
second card. It includes settings, saves, Moonlight data, and Pickles—not
ROMs, software, WiFi credentials, or Bluetooth bonds. See
[`docs/backup.md`](docs/backup.md) for the format, cancellation and manual
recovery procedure.

### Recursive file operations

Files can copy directories and move them across filesystems without overwrite.
The launcher runs one recursive job at a time: it preflights links and free
space, writes a marked `.part` tree, fsyncs each file, and promotes only a
complete tree. B cancels cooperatively while navigation remains available.
After pulled power, a marked incomplete stage can be discarded; ordinary
`.part` directories and general non-empty directories are never recursively
deleted. Cross-filesystem move is copy-then-delete and is therefore not atomic.

## Contributing on the host

Install GTK 3, Cairo, and `pkgconf` (plus XQuartz on macOS). On Debian/Ubuntu,
install `build-essential`, `libcairo2-dev`, `libfreetype6-dev`, `libgtk-3-dev`,
`libmnl-dev`, `libsystemd-dev`, and `pkg-config`, then run:

```sh
MIX_TARGET=host mix test
MIX_TARGET=host iex -S mix
```

The host UI is a development aid, not hardware evidence. See
[development](https://kek.github.io/mayonnaios/development.html) and
[contributing](https://kek.github.io/mayonnaios/contributing.html) for the full
workflow.
