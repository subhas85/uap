# Memory cap and compressed swap

Applied 2026-11-24 on a 16 GiB VM running many idle Claude Code sessions.

## User slice cap

Keeps SSH/RDP services responsive if user processes run away. Scale to the VM's RAM;
the previous 10G/13G cap made the box swap heavily while ~5 GiB was still available.

```bash
sudo systemctl set-property user-1000.slice MemoryHigh=12.5G MemoryMax=14G
```

Persists in `/etc/systemd/system.control/user-1000.slice.d/`, which overrides
`/etc/systemd/system/user-1000.slice.d/mem.conf`. Keep both in step.
Rollback: same command with `MemoryHigh=10G MemoryMax=13G`.

Verify: `cat /sys/fs/cgroup/user.slice/user-1000.slice/memory.high`
(13421772800), and that `high` in `memory.events` is not climbing.

## zswap (runtime only, lost on reboot)

```bash
echo zstd     | sudo tee /sys/module/zswap/parameters/compressor
echo zsmalloc | sudo tee /sys/module/zswap/parameters/zpool
echo Y        | sudo tee /sys/module/zswap/parameters/enabled
```

Rollback: `echo N | sudo tee /sys/module/zswap/parameters/enabled`.
To persist, once proven: add `zswap.enabled=1 zswap.compressor=zstd zswap.zpool=zsmalloc`
to the kernel command line (GRUB), `sudo update-grub`, and reboot.
