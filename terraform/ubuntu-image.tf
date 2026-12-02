# ADR 0033: k3s VMs boot from the official Ubuntu cloud image, downloaded by
# OpenTofu and never booted before use. This replaces the hand-made template 9000,
# which was frozen mid-apt (dpkg broken, truncated files, shared machine-id).
#
# Pinned to a dated release + its sha256, never `current/`: a rebuild must
# produce the same disk. To bump the image, take the date and the hash from
# https://cloud-images.ubuntu.com/releases/noble/<release>/SHA256SUMS (from the
# publisher, never from memory) and change both in one reviewed commit.
# The .img is qcow2 inside: Proxmox's `import` content type wants a .qcow2 name.
# Prerequisite (one-time, on the Proxmox host):
#   pvesm set local --content vztmpl,iso,backup,snippets,import
resource "proxmox_download_file" "ubuntu_noble_cloudimg" {
  content_type       = "import"
  datastore_id       = "local"
  node_name          = "proxmox-800g3"
  url                = "https://cloud-images.ubuntu.com/releases/noble/release-20261017/ubuntu-24.04-server-cloudimg-amd64.img"
  file_name          = "ubuntu-24.04-server-cloudimg-amd64-20261017.qcow2"
  checksum           = "04e8f2461a16a44e78a370284471f29616cdd9baf1893df25807b71f985b6c94"
  checksum_algorithm = "sha256"
}
