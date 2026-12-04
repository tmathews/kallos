# The updater: what it has to get right

Kallos has no updater yet; system packages come from `pacman -Syu` and
Flatpak apps from `flatpak update`, run by hand. This file collects the
things an updater must handle, each learned from a failure. Add to it when
another one turns up.

## A host NVIDIA driver update must bring the matching Flatpak runtime

**Rule: whenever the host NVIDIA driver changes version, the Flatpak GL
runtime of the same version must be installed before a Flatpak app next
starts on the new driver.**

### Why

A Flatpak app does not use the host's NVIDIA userspace libraries. It uses
its own copy, the runtime extension
`org.freedesktop.Platform.GL.nvidia-<version>` (dots written as dashes:
driver 620.85.02 is `GL.nvidia-620-85-02`), and NVIDIA's userspace only works
with a kernel module of exactly the same version. With no matching extension
the app has no usable GPU driver and renders on the CPU. Nothing reports
this to the user; the app just runs.

### What it looked like (2026-12-04)

- 06:19: `pacman -Syu` took `nvidia-utils` / `nvidia-open` from 620.70.06
  to 620.85.02, with a new kernel. Nothing changed yet: the old module was
  still loaded and still matched the installed Flatpak runtime.
- 08:27: reboot. The 620.85.02 module is loaded; Flatpak has only
  `GL.nvidia-620-70-06`.
- 09:09: Firefox (Flatpak) started. Its journal (`journalctl --user -t
  flatpak`):

      MESA-EGL: warning: pci id for fd 356: 10de:2204, driver (null)
      MESA-EGL: warning: egl: failed to create dri2 screen

  It fell back to software rendering and handed kosmos a full-window shm
  buffer every frame.
- On the eGPU's 3440x1440 @ 175 Hz monitor, kosmos uploaded 12-16 MB per
  Firefox frame over Thunderbolt, 2-3 ms each. Frames took about 8 ms of a
  5.7 ms budget, and switching between a cell with Firefox and one without
  stuttered. kosmos logged about 11 `hitch` lines a second and thousands of

      [Output] NVIDIA GeForce RTX 3090: a client buffer took 2.6 ms (shm upload: firefox-bin pid 35344, ... 3438x1438 ... 16.0 MB sent ...)

It read as a compositor regression, because a full install and kosmos
restart had happened three minutes before Firefox was started. It was not:
no code had changed in the frame path.

### The timing trap

Flatpak decides which NVIDIA extension it wants from the **loaded** kernel
module (`/sys/module/nvidia/version`; `FLATPAK_GL_DRIVERS` overrides it),
not from the installed host package. So:

- `flatpak update` run after the package upgrade but **before** the reboot
  still sees the old version and does not fetch the new extension.
- `flatpak update` run **after** the reboot does fetch it. Apps started
  before it finishes stay on the CPU until they are restarted.

No second reboot is needed either way: the extension is userspace, read
when an app starts.

### What the updater should do

1. When a transaction changes the host NVIDIA driver version, install the
   matching extension by name in the same run, before asking for a reboot:

       flatpak install --system flathub org.freedesktop.Platform.GL.nvidia-<version>//1.4

   Install it where the apps are (a system-installed app needs it in the
   system installation); the `GL32` variant too if 32-bit apps are
   installed. Take the branch (`1.4` today) from the extension already
   installed rather than hard-coding it.
2. Keep the old extension until the reboot: apps started before it still
   run on the old module. Remove it afterwards (`flatpak uninstall
   --unused`).
3. Flathub can trail the distribution by a day or more on a new driver
   version. If the matching extension is not published yet, hold the driver
   packages back, or tell the user plainly that Flatpak apps will render in
   software until it is. Do not update silently into the mismatch.
4. After the reboot, check that the loaded module version has an installed
   extension, and say so if it does not.

### Recognising it

- `cat /sys/module/nvidia/version` against
  `flatpak list --runtime | grep nvidia`: no entry for the loaded version.
- `journalctl --user -t flatpak`: `driver (null)`, `failed to create dri2
  screen`.
- `journalctl --user -t kosmos | grep "shm upload"`: a browser or other
  GPU app sending full-window shm buffers.

Only NVIDIA is affected. Mesa drivers (AMD, Intel) inside Flatpak do not
have to match the host's Mesa version.
