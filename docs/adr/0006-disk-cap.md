# ADR-0006: The container's disk is a sparse ext4 image with a cap, 150 GB by default

- Status: accepted

## Context

Up to 0.3.0 the container's files were a directory, `/var/lib/node-runner/rootfs`, on the machine's own filesystem.
The owner gave jobs a number of CPUs and an amount of memory, but no amount of disk: a job that wrote enough (build
output, caches in the runner's home, a runaway log) could fill the machine's disk, and with it break the owner's own
programs, apt and the journal. The first owner gave a virtual machine with a 150 GB disk, and the person who runs
the repositories asked for a 150 GB disk for the runner by default.

A cap on a directory tree, as root, on someone else's machine:

- systemd limits a service's I/O bandwidth, not the space it takes.
- Project quotas (ext4 `prjquota`, XFS `pquota`) need the machine's filesystem mounted with quota options, and for
  ext4 a feature that can only be turned on while it is unmounted: not something an installer can do to the root
  filesystem of a machine it does not own.
- A btrfs subvolume with a qgroup works only where the machine uses btrfs; Ubuntu installs ext4.
- A filesystem in a file of its own, mounted where the directory was, works on any filesystem that has sparse files
  and can punch holes (ext4, XFS, btrfs). Its size is the cap. Sparse, it takes only what it holds; mounted with
  `discard`, a file deleted inside gives its space back to the machine within seconds.

## Decision

- The container's files live in `/var/lib/node-runner/rootfs.img`, a sparse file with an ext4 filesystem (no blocks
  reserved for root), mounted on `/var/lib/node-runner/rootfs` with `loop,discard,noatime` by the mount unit
  `var-lib-node\x2drunner-rootfs.mount`. The service has `RequiresMountsFor=` that path, so systemd mounts it before
  the container starts, also at boot; the mount unit has no `[Install]` of its own.
- `--disk GB|none` on `install` and `set`. `install` without it gives 150 GB, or less where the machine's disk cannot
  give that while 10 GB stay free: the cap is at most what is free plus what the image already holds, less 10 GB.
  Below 8 GB the install refuses and says so (`--disk none` installs without a cap).
- A larger cap applies while the container runs: the file grows, the loop device reads its new size
  (`losetup -c`), and `resize2fs` grows the mounted filesystem. Jobs see the new size at once.
- A smaller cap stops the container: ext4 shrinks only while unmounted (`e2fsck -f`, `resize2fs`, then the file is
  cut to size). It must leave the container 2 GB more than it holds. Like less memory, it waits for a running job
  (ADR-0005).
- A node without a cap gets one with `set --disk GB`: the container stops (waiting for a running job), its files
  are copied into a new image with `cp -a`, and the directory is removed. Should the copy fail, the image goes and
  the directory stays as it was. `--disk none` is refused once there is a cap.
- Nodes installed before 0.4.0 keep their directory: `upgrade` and `update` move nothing by themselves, because a
  move stops the runner and needs, for a moment, as much free space as the container's files take. The owner moves
  them with `set --disk GB`.
- `status` shows the disk ("12 GB used of 150 GB", or how much a node without a cap takes); `uninstall` stops the mount and removes
  its unit and the image.

## Consequences

- A job that fills its disk gets "No space left on device", as on GitHub's hosted runners, and the machine keeps the
  rest. The runner itself shares that disk; its job-completed hook empties each job's checkout (ADR-0002).
- The machine gives only what the container holds, plus the filesystem's own: an empty 150 GB image takes 1 GB (its
  journal), 4 GB about 70 MB. Deleting files inside gives the space back (online discard, punched holes).
- The cap is checked against the free space when it is set; nothing reserves that space, since the file is sparse.
  If the machine's disk later fills from outside the container, the container gets less than its cap, and its
  writes fail with I/O errors once the machine's disk is full (ext4 may then remount the container's disk
  read-only). The 10 GB that stay free when a cap is set are a margin, not a guarantee.
- On a machine whose whole disk is 150 GB, the default is about 130 GB (the system and the 10 GB margin come off).
  A 150 GB cap needs a disk of about 170 GB.
- Moving a node into an image stops its runner for as long as the copy takes (minutes for tens of GB).
- systemd-nspawn runs the container from the mounted directory as before; the idmapped ownership (ADR-0002) works
  on ext4. The disk is a mount of the machine's, so the container cannot change its size or its mount options.
- The end-to-end test covers an install with a cap, the move of a node without one, a full disk in a job, the space
  coming back after a delete, a live grow, a shrink that waits for a job, a start with the disk unmounted (as at
  boot) and uninstall. It needs 24 GB free; CI makes room on GitHub's machines when they have less than 30.
