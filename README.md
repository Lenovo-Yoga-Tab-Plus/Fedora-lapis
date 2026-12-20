# Fedora for the Lenovo Yoga Tab Plus (lapis)

Fedora 45 image builder for the Lenovo Yoga Tab Plus (TB520FU, codename lapis). Katsu builds a disk image, then the post-process step splits it into the fastboot images this tablet already uses.

Device packages come from the sibling `lapis-pkgs` repository.

| Image | Partition | Size on the tablet |
| --- | --- | --- |
| `silicium.img` | `boot_a` | 96 MB |
| `fedora_esp.raw` | `pstoredump` | 128 MB, FAT16, 4096-byte sectors |
| `fedora_boot.raw` | `lenovocust` | 256 MiB, label `boot`. The stock volume is 300 MiB |
| `fedora_linuxboot.raw` | `linuxboot` | 1 GiB, label `linuxboot`. Multiboot only |
| `fedora_esp_multiboot.raw` | `pstoredump` | Same ESP, pointed at the `linuxboot` filesystem. Multiboot only |
| `fedora_rootfs.raw` | `userdata`, or `LINUX_NAME` for multiboot | label `fedora-lapis` |
| `vbmeta_stock.img` | `vbmeta_a` | signed stock vbmeta, the same bytes as `vbmeta_b`, written with verity and verification off |

`flash.sh` is the single-boot path. It writes `boot_a`, `pstoredump`, `lenovocust`, and `userdata`, erases `dtbo_a`, and writes `vbmeta_stock.img` to `vbmeta_a` with verity and verification disabled. `flash-multiboot.sh` writes `fedora_esp_multiboot.raw` to `pstoredump`, `fedora_linuxboot.raw` to `linuxboot`, asks for `LINUX_NAME`, and writes the root image there instead of `userdata`. Neither script writes `dtbo_b`, `vbmeta_b`, or slot B, and neither calls `set_active`. Single boot refuses to write `userdata` while the active slot is B. `pstoredump` is shared with the EndeavourOS install, so flashing this image replaces that EFI volume.

`lenovocust` is labeled `boot`. `linuxboot` is labeled `linuxboot`, with its own filesystem UUID. GRUB on each image searches for its own label, and the root filesystem mounts whichever label the booted command line names.

GRUB loads `/Image` and `/dtbs/qcom/sm8650-lenovo-tb520fu.dtb` from the boot filesystem. The kernel command line is:

```
root=LABEL=fedora-lapis rw rootwait boot=LABEL=boot console=tty0 quiet splash plymouth.force-scale=2 mem_sleep_default=s2idle qcom_scm.drop_uefi_rpmb_listener=1
```

Single boot uses that command line. Multiboot uses `boot=LABEL=linuxboot` on the `linuxboot` filesystem.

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

`make image` builds both desktops. The builder container is Fedora 45 and installs Katsu from Terra.

The build uses the Fedora 45 public key from [Fedora's key bundle](https://fedoraproject.org/fedora.gpg) in the checkout so DNF can verify packages before the target has installed its own keys. Run `bash tests/repository-keys.sh` to check the pinned fingerprints.

Terra's cache can serve different revisions of the repository index and its signature. For each build, `scripts/with-terra.py` fetches both with cache revalidation and verifies them together. It serves that pair on loopback for the lifetime of the command and redirects package and metadata requests to Terra over HTTPS. DNF still verifies the index and RPM signatures. Local builds require Python 3, `gpg` and `gpgv`. Run `python3 tests/terra.py` for the offline mismatch and retry tests.

## First boot

GNOME runs `gnome-initial-setup` with the root account locked. Plasma signs in as root once, password `root`, so the create-user dialog can run. That dialog locks root after the account exists. Cancelling it brings the dialog back instead of leaving the root desktop. Hostname is `lapis`. After the first successful boot, `mark-boot-successful.service` marks slot A successful.

## Status

The panel, touch, pen, and folio cover work. Wi-Fi, Bluetooth, and USB networking work. Both cameras work. The speakers, the internal microphones, and the light sensor work. Closing the folio blanks the screen and does not suspend.

Orientation, proximity, and the compass report through the sensor core. Fingerprint login is enabled in Settings; a new finger needs the QTEE RPMB listener. The headset microphone is configured and has not been tested with a plug. A very short sound right after boot can clip. Suspend does not stay down while the tablet is plugged into a computer.
