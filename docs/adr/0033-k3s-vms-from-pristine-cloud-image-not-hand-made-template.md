# ADR 0033: k3s VMs boot from a pristine cloud image managed by OpenTofu, not from the hand-made template 9000

## Status

Accepted (2026-12-02), implemented in `terraform/ubuntu-image.tf` + `k3s-{master,worker}.tf`
(image pinned to `release-20261017`). Supersedes the root-cause analysis of ADR 0022, though not its guard tasks.

## Context

### What happened

The S46 full rebuild test (2026-11-30 → 12-01: `tofu destroy` then `tofu apply`
on `k3s-master` and `k3s-worker`, pihole/vpn kept) recreated both VMs in 28 s.
Bootstrapping them then failed in a chain:

1. **cloud-init** ended in `status: error`. In `package_update_upgrade_install`,
   `apt-get install qemu-guest-agent` exited with code 100, and `runcmd` failed after it.
2. **`install_flux.yaml`** failed on `apt install python3-kubernetes` with
   `E: dpkg was interrupted, you must manually run 'sudo dpkg --configure -a'`.
3. **`qemu-guest-agent`** could not be started (`Unit ... is masked`).
   `systemctl unmask` and the removal of `/etc/systemd/system/...` changed nothing.
4. A `apt-get install --reinstall qemu-guest-agent` **hung** on an interactive
   conffile prompt about `/etc/init.d/qemu-guest-agent`. It held the dpkg lock
   indefinitely because the SSH session was non-interactive.
5. Once dpkg was repaired, the agent crashed on start with
   `liburing.so.2: file too short`.

### Root cause: template 9000 was frozen mid-`apt`

These facts were collected on the freshly cloned VMs:

| Evidence | Meaning |
|---|---|
| `/var/lib/dpkg/updates/0000`…`0008` + `tmp.i` dated **2026-09-20 23:51**, while the VM was created 2026-11-30 20:21 | An unfinished dpkg journal that **predates the VM**, so it came from the clone source |
| `journalctl --list-boots`: an earlier boot on **2026-09-20, 23:51:12 → 23:51:40 (28 s)** | Template 9000 was booted once while it was being prepared, then stopped 28 s later while cloud-init's `apt` was running |
| `/etc/init.d/qemu-guest-agent`: **0 bytes** (the package's `.dpkg-new` was 3117 bytes) | A file whose directory entry reached the disk before its data (page cache never flushed). This caused the "masked" state and the conffile prompt |
| `/usr/lib/x86_64-linux-gnu/liburing.so.2.5` and `liburing-ffi.so.2.5`: **0 bytes** | Same mechanism, on a shared library |
| `dpkg --verify` reported **nothing**, and `dpkg -S liburing.so.2` found no owner | The package's file list was lost too, so dpkg's own integrity check was blind. Only `find -type f -size 0` caught it |
| `/etc/machine-id` = `94e400b8d4e7490aaa72f3f05c786a0c` on **both** VMs, equal to template 9000's `smbios1 uuid` (`94e400b8-d4e7-490a-aa72-f3f05c786a0c`) | systemd derived the machine-id from the template's SMBIOS UUID during that 28 s boot, and it was baked into the image: the template was never sealed (`truncate -s0 /etc/machine-id`). Every clone shares it, so systemd-networkd derives the same DHCP client-id/DUID (IP collision for any clone on DHCP; masked here only by static IPs) |
| Same symptoms, byte for byte, on master **and** worker | Both were cloned from `vm_id = 9000` (`terraform/k3s-master.tf:20`, `k3s-worker.tf:20`) |

Template 9000 is the **only element of the VM chain that is not in Git and not
reproducible**. It was built by hand and never re-checked. Every VM cloned from
it since September inherits a broken dpkg state and truncated files.

### ADR 0022 diagnosed the symptom, not the cause

ADR 0022 attributed "dpkg broken on a fresh VM" to a race between Ansible and
`unattended-upgrades`, and added two guards: wait for cloud-init, and mask the
apt-daily timers. This rebuild shows that:

- `apt-daily` and `apt-daily-upgrade` ran **empty** on the new VMs: no
  unattended-upgrades log, and the services ended in under a second. Nothing raced.
- The broken state was **already present when the VM was created**. Its defining
  traits, "retries never recover" and "it comes back on every new VM", are
  exactly what an inherited corrupted image produces. A race would be intermittent.

The guards are harmless and stay. They did not fix the problem and could not
have fixed it.

## Decision

1. **k3s VMs are created directly from the official Ubuntu 24.04 (noble) cloud
   image, downloaded by OpenTofu.** No intermediate template, and no manual step:
   ```hcl
   resource "proxmox_download_file" "ubuntu_noble_cloudimg" {
     content_type       = "import"        # needs Proxmox VE ≥ 8.4 and the `import` content type on `local`
     datastore_id       = "local"
     node_name          = "proxmox-800g3"
     url                = "https://cloud-images.ubuntu.com/releases/noble/release-20261017/ubuntu-24.04-server-cloudimg-amd64.img"
     file_name          = "ubuntu-24.04-server-cloudimg-amd64-20261017.qcow2"
     checksum           = "04e8f2461a16a44e78a370284471f29616cdd9baf1893df25807b71f985b6c94"
     checksum_algorithm = "sha256"
   }

   # in each VM: drop `clone { vm_id = 9000 }`
   disk {
     datastore_id = "local-lvm"
     interface    = "scsi0"
     import_from  = proxmox_download_file.ubuntu_noble_cloudimg.id
     size         = 30
   }
   ```
   - The URL is **pinned to a dated release with its checksum**, never `current/`.
     A rebuild must produce the same disk, and the checksum is the integrity proof
     that dpkg's own metadata failed to provide. As with the LXC template
     (`cloud-init.tf`), take the date and the checksum from the publisher's
     `SHA256SUMS`, never from memory or a search result.
   - Host checked on 2026-12-02: `pve-manager/8.4.21`, so `import_from` is available. The `local`
     storage needed the `import` content type added once:
     `pvesm set local --content vztmpl,iso,backup,snippets,import`.
   - If the Proxmox host is older than 8.4, or `local` does not allow `import`:
     use `content_type = "iso"` with a `.img` file name and `disk.file_id` instead
     (same idea, older mechanism). Check `pveversion` before choosing.
   - Bumping the image means changing the date and the checksum in a reviewed
     commit. The image version becomes visible in `git log`.

2. **The image is never booted before it is used.** This removes the failure
   mode entirely: nothing ever runs `apt` on the base disk, so no transaction can
   be interrupted on it. It also means no SSH host key exists until each VM's
   first boot.

3. **Fail-fast checks after `apply`** (a `make rebuild` verification target,
   not an orchestration script), run before any playbook or Flux bootstrap:
   ```bash
   cloud-init status --wait          # must be "done", not "error"
   sudo dpkg --audit                 # must print nothing
   systemctl is-active qemu-guest-agent
   ```
   A broken base image then shows up in seconds, with a clear message, instead
   of three steps later in an unrelated playbook.

4. **Fix the `vendor_data_agent` snippet.** `qemu-guest-agent` is a *static*
   unit that udev starts when the virtio port appears, so `systemctl enable`
   has nothing to enable. Replace `runcmd: systemctl enable --now` with
   `systemctl start qemu-guest-agent`.

5. **Template 9000 is destroyed** once both VMs have been rebuilt from the cloud
   image and pass the checks above. A broken template that is still present
   ends up being cloned again.

## Consequences

- **Positive**: the whole VM chain (image → disk → cloud-init → VM) is
  declarative, versioned and verified by checksum. `destroy → apply` no longer
  depends on an artifact that only exists on the Proxmox host.
- **Positive**: S47 Phase B (Oracle) can follow the same pattern: the official
  image plus cloud-init, with no hand-made golden image to maintain on a second
  provider.
- **Positive**: it unblocks the next step, a cloud-init bootstrap of k3s + Flux
  with no SSH and no Ansible push (to be decided in ADR 0034). That approach
  assumes a base image that boots clean every time.
- **Negative**: the first `apply` downloads around 600 MB. The image then stays
  cached on `local` until the pinned date changes.
- **Negative**: each new VM runs `package_update` at first boot, because the
  image is only as recent as its pinned date. The ADR 0022 guards keep covering
  that window.
- **Lesson kept**: `dpkg --verify` only checks what dpkg still knows about.
  When an image is suspect, also run `find /usr -xdev -type f -size 0`, and
  trust a checksum stored **outside** the artifact (the publisher's `SHA256SUMS`)
  over metadata stored inside it.

## Repair runbook (VM already cloned from a broken template)

Applied on 2026-12-01 to `k3s-master` and `k3s-worker`:

```bash
# 1. kill any apt/dpkg stuck on a prompt. The [x] in the pattern stops pkill -f matching its own ssh command line
sudo pkill -f "[a]pt-get install" ; sudo pkill -f "[d]pkg --status-fd"
# 2. set aside the half-written dpkg journal
sudo mkdir -p /root/dpkg-updates.bak && sudo mv /var/lib/dpkg/updates/* /root/dpkg-updates.bak/
sudo apt-get clean && sudo apt-get update
# 3. finish pending transactions without interactive prompts
sudo rm -f /etc/init.d/qemu-guest-agent /etc/init.d/qemu-guest-agent.dpkg-new   # 0-byte conffile
sudo DEBIAN_FRONTEND=noninteractive dpkg --force-confnew --force-confmiss --configure -a
# 4. reinstall every package with truncated files
sudo find /usr/lib /usr/bin /usr/sbin -xdev -type f -size 0 | grep -v fdt.lst   # → liburing*.so.2.5
sudo DEBIAN_FRONTEND=noninteractive apt-get -y -o Dpkg::Options::=--force-confnew \
  -o Dpkg::Options::=--force-confmiss install --reinstall qemu-guest-agent liburing2
# 5. check
sudo dpkg --audit && systemctl reset-failed qemu-guest-agent && sudo systemctl start qemu-guest-agent
```

This runbook repairs a single VM. Only the Decision removes the cause.
