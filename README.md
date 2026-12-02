# Fedora for the Lenovo Yoga Tab Plus (lapis)

Fedora 44 image builder for the Lenovo Yoga Tab Plus (TB520FU, codename lapis). Katsu builds a disk image, then the post-process step splits it into the fastboot images this tablet already uses.

Device packages come from the sibling `lapis-pkgs` repository.

| Image | Partition | Size on the tablet |
| --- | --- | --- |
| `silicium.img` | `boot_a` | 96 MB |
| `fedora_esp.raw` | `pstoredump` | 128 MB, FAT16, 4096-byte sectors |
| `fedora_boot.raw` | `linuxboot` | 1 GiB, label `boot` |
| `fedora_rootfs.raw` | `arch` | label `fedora-lapis` |

`flash.sh` writes those four partitions and leaves slot B, `userdata`, and `vbmeta` alone. Linux is slot A. Android is slot B. `pstoredump` and `linuxboot` are shared with the EndeavourOS install, so flashing this image replaces that boot chain.

GRUB loads `/Image` and `/dtbs/qcom/sm8650-lenovo-tb520fu.dtb` from the boot filesystem. The kernel command line is:

```
root=LABEL=fedora-lapis rw rootwait boot=LABEL=boot console=tty0 clk_ignore_unused pd_ignore_unused regulator_ignore_unused
```

The Silicium image in `assets/silicium.img` is the RELEASE build that boots this tablet.

## Package repo

Katsu installs the lapis RPMs from:

```
https://lenovo-yoga-tab-plus.github.io/lapis-pkgs/repo/ultramarine/
```

`lapis-pkgs` publishes the device RPMs there (`kernel-lapis`, `lenovo-lapis-firmware`, `lapis-configs`, `hexagonrpc`, and the rest of `lapis.yaml`). Point a local repo at the builder with `LAPIS_REPO_URL`.

## Build

```bash
make builder
make gnome
make plasma
make image
```

`make image` builds both desktops. The builder container is Fedora 44 and installs Katsu from Terra.

## First boot

GNOME runs `gnome-initial-setup`. Plasma uses the login screen and a create-user dialog. Root password is `root`. Hostname is `lapis`. After the first successful boot, `mark-boot-successful.service` marks slot A successful.

## Status

The panel, touch, pen, and folio cover work. Wi-Fi, Bluetooth, and USB networking work. Both cameras work. The speakers, the internal microphones, and the light sensor work. Closing the folio blanks the screen and does not suspend.

The accelerometer does not report an orientation. The proximity sensor does not send a reading. The compass is not enabled. The headset microphone is configured and has not been tested with a plug. A very short sound right after boot can clip. Suspend does not stay down while the tablet is plugged into a computer. After that wake the light sensor has stuck at a dark reading.
