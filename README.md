# minlin

MINimal LINux

minlin builds small, single-purpose x86-64 Linux VMs around ordinary Linux programs. Package your application with its libraries and files, choose what starts at boot, and run it under QEMU microvm or Firecracker.

It is useful when you want a VM dedicated to one workload, with little memory spent on the operating system. Applications use normal Linux binaries and interpreters, including dynamically linked programs; they do not need to be rewritten for a specialized runtime.

minlin is the default Linux kernel used at [microVM Cloud](https://microvm.cloud).

This project started based on this [blog post](https://nick.zoic.org/art/boot-naked-linux/) and is very similar to other Linux "Unikernel" projects.


## What can I use it for?

| Use case | Examples in this repository |
| -------- | -------- |
| Run a small web service in its own VM | Static sites with [lighttpd](#lighttpd); [Python](#python) or [Node.js](#node) HTTP services |
| Run a database server in its own VM | [PostgreSQL](#postgres) |
| Give an AI agent a browser running in a dedicated VM | [Lightpanda](#lightpanda)'s browser MCP server |
| Build a network appliance | A [Tailscale](#tailscale) node or IPv4 exit node |
| Provide a small remote environment | Bash with [OpenSSH](#sshd) or [Dropbear](#dropbear) |
| Experiment with minimal Linux systems | Inspect boot, memory use, and the kernel features an application needs, using [bash](#bash) |

You can also package a one-off job: init ends the VM when its programs finish. There is no dedicated batch-job example yet. A single-purpose VM can run several cooperating processes, as the Lightpanda app does with its browser and lighttpd proxy.


## Is it a fit for my application?

minlin is intended for workloads whose dependencies can explicitly packaged. There is no package manager or general-purpose distribution environment by default. The kernel starts from tinyconfig plus virtio-mmio, with a custom `init.c` built into its initramfs and application files on an ext4 disk.

The minimal kernel omits features such as IPv6, namespaces, and POSIX shared memory (tmpfs), so application compatibility may need testing. Larger runtimes also need more than the default 32MB of RAM: the Node.js example uses 64MB and Lightpanda uses 128MB. See [Kernel limits in AGENTS.md](AGENTS.md#kernel-limits) for the missing features and how to check what an application needs.

The application disk is writable and persists between boots. Rebuild or replace the image when you want a fresh environment; shutting down the VM does not reset its disk. A killed VM can lose recent writes that were not synced yet.


## Measurements

| Linux 7.3.1 (booted with 64 MiB RAM) | minlin | Full |
| -------- | -------- | -------- |
| bzImage (bytes) | 1,754,112 | 15,303,680 |
| vmlinux (bytes) | 10,911,240 | 53,934,448 |
| Free Memory (KiB) | 51,188 | 10,780 |
| Kernel time to `/init` (seconds) | 0.010735 | 2.906956 |

Measured under QEMU microvm (`boot-qemu.sh`, `MEM=64`), median of five boots: free memory is `MemFree` from `/proc/meminfo` as the first program runs, and kernel time to `/init` is the kernel timestamp of "Run /init as init process". This measures kernel startup; application readiness takes additional time. Most of the full kernel's startup time is spent probing for an RTC, which microvm doesn't have.


## Build and boot

    ./build-linux.sh                 # sys/bzImage + sys/vmlinux, init built in
    ./build-disk.sh lighttpd         # sys/diskimage for apps/lighttpd
                                     # (or: python / top / bash / sshd /
                                     #  dropbear / tailscale / lightpanda /
                                     #  node / postgres / redis / caddy /
                                     #  zola / oci, or ./build-oci.sh <image>)
    HOSTFWD=8080 ./boot-qemu.sh      # then: curl http://localhost:8080/
                                     # (SSHFWD=2222 for ssh -p 2222 root@localhost,
                                     #  PGFWD=5432 for psql -h localhost,
                                     #  REDISFWD=6379 for redis-cli -h localhost,
                                     #  DNSFWD=5353 for dig -p 5353 @127.0.0.1;
                                     #  these listen on 127.0.0.1, BIND_ADDR=0.0.0.0
                                     #  opens them to the network)
    ./boot-firecracker.sh            # tap on br0; guest gets the next IP up
                                     # (both take MEM=<MB>, default 32,
                                     #  and GUEST_NAME=, default minlin)

`boot-firecracker.sh` also takes `HUGEPAGES=1` to back guest RAM with 2MB huge pages, which makes the kernel boot about three times faster (minlin reaches `/init` in ~0.007s instead of ~0.024s). Reserve MEM/2 pages per VM on the host first, e.g. `sudo sysctl vm.nr_hugepages=64` for `MEM=128`; the script checks there are enough free before it starts.

`build-disk.sh` needs e2fsprogs 1.47.1 or later and libarchive (`sudo apt install e2fsprogs libarchive13t64`, or `libarchive13` on older releases), because it builds the image with `mkfs.ext4 -d` from a tarball. It checks for both before it starts.

The kernel doesn't depend on the app, so switching apps only needs `build-disk.sh` re-run. The lighttpd app needs `lighttpd` installed on the host (`sudo apt install lighttpd`); the host's binary, its modules and shared libraries (found with `ldd`) are copied into the disk image.


## Boot sequence

1. The kernel runs `/init` from the built-in initramfs.
2. init brings up the loopback interface (`lo`, 127.0.0.1), then configures `eth0`, and the hostname if given, from the `ip=` kernel parameter.
3. init mounts `/dev/vda` (ext4), moves it over `/` and chroots into it, then mounts `/dev`, `/dev/pts`, `/proc` and `/tmp` there.
4. init turns on swap on every block device (whole disk or partition) that has a swap signature from `mkswap`.
5. init applies `/etc/sysctl.conf` if the disk has one (`key = value` lines, as for `sysctl -p`).
6. init runs the programs listed in `/etc/init.conf`, reaps children, and reboots (ending the VM) once nothing is left running.


## Swap

Both boot scripts take `SWAP=<file>` to attach a swap image as a second disk (`/dev/vdb`), which init finds and swaps onto:

    fallocate -l 256M sys/swapimage && chmod 600 sys/swapimage && mkswap sys/swapimage
    SWAP=sys/swapimage ./boot-qemu.sh

The root disk must stay a whole-disk ext4 image at `/dev/vda`, so swap goes on its own disk. The minlin kernel has no partition-table parsers, so it only sees swap on a whole disk; the full kernel also finds swap partitions.


## Apps

Each directory in `apps/` is something the VM can run. `build-disk.sh <app>` builds the disk from it:

- `rootfs/` is copied onto the disk as-is (everything owned by root). It should hold `etc/init.conf`, which says what init starts. Each line is `<wait|once|respawn> /absolute/path [args...]`.
- `install.sh` (optional) is sourced afterwards. It can call `install_binary /path/on/host` to copy a host program and the shared libraries it needs onto the disk, `require <cmd> [apt-package]` to check the host has something, copy anything else into `$ROOTFS`, and set `DISK_SIZE` if the default 128M is too small.


### lighttpd

`apps/lighttpd` serves `rootfs/var/www` on port 80 with its access log on the
console.


### caddy

`apps/caddy` serves `rootfs/var/www` on port 80 with
[Caddy](https://caddyserver.com), configured by `rootfs/etc/caddy/Caddyfile`.
By default automatic HTTPS and the admin API are off, and the access log goes
to the console. Its state (the autosaved config, and certificates when HTTPS
is on) is kept in `/var/lib/caddy`. The
build downloads the latest official static `linux_amd64` release from
GitHub and checks it against the release's SHA-512 checksums. It keeps each
version in `linux-src/caddy/<version>/`, so a rebuild doesn't download it
again. Set `CADDY_VERSION=2.11.9` to pin a version; one already kept there
builds offline.

Tested with 2.11.9, a 51MB binary; the disk holds 66MB. Give it `MEM=64`.

    ./build-disk.sh caddy
    MEM=64 HOSTFWD=8080 ./boot-qemu.sh

Set `CADDY_DOMAIN` to serve a domain over HTTPS instead. The build then writes
a Caddyfile for that name with automatic HTTPS on, and adds
`/etc/resolv.conf` and the host's CA bundle so Caddy can reach Let's Encrypt.
At boot Caddy gets a certificate with the HTTP-01 or TLS-ALPN-01 challenge,
serves the site on 443 and redirects port 80 to it. So the domain's DNS must
point at the VM, and public port 443 (for TLS-ALPN-01) or 80 (for HTTP-01)
must reach the guest's own port unchanged. A proxy that terminates TLS in
front of the VM breaks the TLS-ALPN-01 challenge. `CADDY_EMAIL` sets the ACME
account email. `CADDY_ACME_CA=staging` uses Let's Encrypt's staging CA, whose
certificates browsers don't trust but whose rate limits are looser.

The certificate is kept in `/var/lib/caddy` on the disk, so it survives
reboots, but each `build-disk.sh` starts without one. Let's Encrypt issues at
most 5 identical certificates a week and allows 5 failed validations per
hostname an hour. Caddy retries failures with growing delays (10 minutes
apart after half an hour in the test below).

    CADDY_DOMAIN=www.example.com CADDY_EMAIL=you@example.com ./build-disk.sh caddy

Tested on microVM Cloud with `MEM=64`, a TLS passthrough forward to guest port
443 and a custom domain CNAMEd to the VM's hostname. Once the platform marked
the domain active, Caddy passed TLS-ALPN-01 and got a trusted certificate, and
the site answered HTTP/2. While the domain was still pending, the platform
answered TLS for it with its own certificate, and every challenge failed.
Under QEMU, `boot-qemu.sh` forwards only port 80, so a certificate can't be
obtained there. A local boot did confirm that DNS, the CA bundle and ACME
account registration work on the minimal kernel.

Set `CADDY_SSH=1` to also run OpenSSH, set up as in [apps/sshd](apps/sshd/README.md),
so you can log in as root and update the site. It adds bash, busybox, curl, wget and
the ssh client, and grows the disk to 256M. `SSH_AUTHORIZED_KEYS` names the
public key file to log in with. Leave it unset when the platform adds the key at
deploy time, as microVM Cloud does: `/root/.ssh/authorized_keys` is then empty.
Caddy serves `/var/www` straight from the disk, so files copied there are live
at once. After editing the Caddyfile, run `kill $(pidof caddy)`, and init
restarts Caddy a second later. Changes stay on the disk across reboots, but
the next `build-disk.sh` replaces them with `rootfs/var/www`, so keep your
own copy of the site. Run `sync` before killing the VM, because otherwise the
last writes can be lost. It can be combined with `CADDY_DOMAIN`, though the
two haven't been tested together.

    CADDY_SSH=1 SSH_AUTHORIZED_KEYS=~/.ssh/id_ed25519.pub ./build-disk.sh caddy
    MEM=64 HOSTFWD=8080 SSHFWD=2222 ./boot-qemu.sh
    scp -P 2222 -r site/. root@localhost:/var/www/

Tested under QEMU with `MEM=64` and Caddy 2.11.9. An `scp` to
`/var/www/index.html` was served on the next request. With one ssh session
open, `free` reported 37MB available, and the disk had 113MB free.


### python

`apps/python` runs `rootfs/app/main.py` with the host's `python3` (so the host
needs Python 3): a small `http.server` on port 80 that reports the Python
version, kernel and boot parameters, memory (from `/proc/meminfo`) and disk
space, as HTML at `/` and as JSON at `/metrics.json`. Its standard library is
copied too, minus the test suite, GUI packages and the static libpython, along
with the shared libraries its extension modules (ssl, sqlite3, ...) link
against.


### node

`apps/node` runs `rootfs/app/server.js` with the host's `node`, a small web
server on port 80. It expects Debian/Ubuntu's `nodejs` package (tested with
22.22.1): that build keeps some of its JavaScript in `/usr/share/nodejs`,
loaded at startup, so `install.sh` copies those files too. The disk holds
127MB, so it is 256MB. Give the VM `MEM=64`: the first response takes about
0.5s, against 3.8s at 48MB, and at 40MB or less node hangs without logging an
error (no response in 45s at 40MB, or in 90s at the default 32MB).

    ./build-disk.sh node
    MEM=64 HOSTFWD=8080 ./boot-qemu.sh


### top

`apps/top` runs the host's `top` (procps) on the serial console, along with
the `linux` terminfo entry it draws with (the kernel starts init with
`TERM=linux`). Press `q` to quit top, which also ends the VM.


### bash

`apps/bash` runs an interactive `bash` on the serial console, with a
`user@host:dir` prompt (set in `/etc/bash.bashrc`) and the host's static
busybox for the everyday commands (`ls`, `cat`, `grep`, `sed`, `awk`, `ps`,
`free`, `df`, `vi`, ...), one link per applet, plus the host's `curl`, GNU `wget` and `nano`. init
starts programs with no controlling terminal, so it goes through util-linux
`setsid -c` to make the console bash's controlling tty; that gives job control
and a working Ctrl-C.
`exit` or Ctrl-D ends the VM. See
[apps/bash/README.md](apps/bash/README.md) for the details.


### sshd

`apps/sshd` runs the host's OpenSSH server (with the client too) and logs to
the console, with `bash` and the commands from `apps/bash` as root's login
shell, including `curl`. Root logs in with a key: `SSH_AUTHORIZED_KEYS` names
the public key file (a single `.pub` or a whole `authorized_keys` file) to put in
`/root/.ssh/authorized_keys`. If it isn't set, the disk gets an empty
`authorized_keys` instead, for a "public" image with no one's keys in it. The ed25519
host key is generated on the first build and kept in the work directory
(`linux-src/ssh_host_ed25519_key`), so it survives rebuilding the disk:

    SSH_AUTHORIZED_KEYS=~/.ssh/id_ed25519.pub ./build-disk.sh sshd
    SSHFWD=2222 ./boot-qemu.sh       # then: ssh -p 2222 root@localhost

To shut it down, run `kill $(cat /run/sshd.pid)` in a session and log out:
init reboots once the last session ends. Killing the VM instead can lose
recent writes that weren't synced to the disk yet. See
[apps/sshd/README.md](apps/sshd/README.md) for the details.


### dropbear

`apps/dropbear` is the same, with the host's Dropbear SSH server (and its
`dbclient`) in place of OpenSSH: a single process per connection, no
privilege separation user and a bit more free memory. It takes
`SSH_AUTHORIZED_KEYS` the same way, keeps its own host key in
`linux-src/dropbear_ed25519_host_key`, and uses OpenSSH's `sftp-server` for
`scp` and `sftp` if the host has it:

    SSH_AUTHORIZED_KEYS=~/.ssh/id_ed25519.pub ./build-disk.sh dropbear
    SSHFWD=2222 ./boot-qemu.sh       # then: ssh -p 2222 root@localhost

Shut it down with `kill $(cat /var/run/dropbear.pid)` and log out. See
[apps/dropbear/README.md](apps/dropbear/README.md) for the details.


### tailscale

`apps/tailscale` runs the host's `tailscaled` with kernel-mode networking (a
`tailscale0` TUN device and policy routing; IPv4 only), using 1.1.1.1 and
8.8.8.8 for DNS. Build it with an auth key, ideally an ephemeral one, and give
the VM more than the default 32MB, which thrashes paging in the ~30MB binary.
See [apps/tailscale/README.md](apps/tailscale/README.md) for the details:

    TS_AUTHKEY=tskey-auth-... ./build-disk.sh tailscale
    MEM=64 HOSTFWD=8080 ./boot-qemu.sh

With `TS_EXIT_NODE=1` it also advertises itself as an exit node (approve it in
the admin console), turning on IPv4 forwarding and NAT with nftables. Exit
traffic is IPv4 only, so tailscaled warns that IP forwarding is disabled: that
is IPv6 forwarding, which the guest doesn't have.


### lightpanda

`apps/lightpanda` runs [Lightpanda](https://lightpanda.io), a headless
browser with a JavaScript engine (V8), as an MCP server on port 80, so an AI
agent can browse the web from inside a dedicated VM. Rebuild or replace the
disk image between sessions when you want a fresh browser environment. Lightpanda isn't
packaged: install it from its site (the build looks for `lightpanda` on the
`PATH`, or set `LIGHTPANDA=/path/to/binary`). It is a single ~77MB binary
needing only libc, and it starts with telemetry turned off. lighttpd sits in
front of it and only lets in clients with a bearer token, which the build
generates and keeps in `linux-src/lightpanda_mcp_token` (or set
`MCP_TOKEN=`). Give it 128MB: heavy pages leave a 64MB guest short of
network buffers. See
[apps/lightpanda/README.md](apps/lightpanda/README.md) for the details:

    ./build-disk.sh lightpanda
    MEM=128 HOSTFWD=8080 ./boot-qemu.sh
    claude mcp add --transport http minlin-browser http://localhost:8080/mcp \
        --header "Authorization: Bearer $(cat linux-src/lightpanda_mcp_token)"


### postgres

`apps/postgres` runs the host's PostgreSQL server on port 5432, with a fresh
database cluster that the host's `initdb` creates on each build. Clients log
in over TCP as `postgres`, with a password the build generates and keeps in
`linux-src/postgres_password` (or set `PG_PASSWORD=`). It needs the
kernel's `SYSVIPC` and `SIGNALFD` options, so rebuild the kernel if yours
predates them. Give it `MEM=48`: with 8MB of shared buffers, it loads
`pgbench -i -s 2` and runs four clients at about 800 tps, while at 40MB a
backend is killed for want of memory during that load, and at 32MB four
concurrent queries were enough. See
[apps/postgres/README.md](apps/postgres/README.md) for the details:

    ./build-disk.sh postgres
    MEM=48 PGFWD=5432 ./boot-qemu.sh
    PGPASSWORD=$(cat linux-src/postgres_password) psql -h localhost -U postgres


### redis

`apps/redis` runs [Redis](https://redis.io) on port 6379, saving to an
append-only file on the disk that is fsynced every second. Redis publishes no
binaries, so the build downloads the latest release's source, checks it
against the SHA-256 in Redis's `redis-hashes` repository and compiles the
core server (no TLS or modules) in about 25 seconds. It keeps each version's
`redis-server` and a host `redis-cli` in `linux-src/redis/<version>/`, so a
rebuild doesn't download or compile it again. Set `REDIS_VERSION=8.12.0` to
pin a version. Clients log in with a password the build generates and keeps
in `linux-src/redis_password` (or set `REDIS_PASSWORD=`). The data is capped
at `REDIS_MAXMEMORY`, 8MB by default, and writes past it fail with an error.
Tested with 8.12.0, whose stripped server is 5.7MB. At the default `MEM=32`
a full 8MB database took writes and rewrote its AOF. See
[apps/redis/README.md](apps/redis/README.md) for the details:

    ./build-disk.sh redis
    REDISFWD=6379 ./boot-qemu.sh
    linux-src/redis/*/redis-cli -h localhost -a "$(cat linux-src/redis_password)"


### zola

`apps/zola` is a blog. Its Markdown source is in `/blog` on the disk (from
`rootfs/blog`: a config, four small templates and one post). At boot, a
`wait` entry runs [Zola](https://www.getzola.org) to build it into
`/var/www`, and then lighttpd serves the result on port 80, with an Atom feed
and a 404 page. If the build fails, lighttpd serves the last good build. The
build downloads Zola's official static musl binary from GitHub and checks its
SHA-256. Zola is pinned to 0.23.6 because its config format still changes
between releases. Set `ZOLA_VERSION` and `ZOLA_SHA256` to use another
version. Each version is kept in `linux-src/zola/<version>/`, so a rebuild
doesn't download it again. Zola panics at startup unless it finds CA
certificates, so the host's bundle goes on the disk too. `ZOLA_BASE_URL` sets
the address used by the feed and sitemap, which defaults to
`http://localhost:8080`. Pages link by path, so they work at any address.

The disk also runs OpenSSH, set up as in [apps/sshd](apps/sshd/README.md), so
you can write posts on the VM with `nano` or copy them in with `scp`.
`SSH_AUTHORIZED_KEYS` names the public key file for root. Without it,
`/root/.ssh/authorized_keys` is empty, for a platform that adds the key at
deploy time. Publish posts with
`zola -r /blog build -o /var/www --force`. While Zola rebuilds the site
(about 0.3 seconds), requests can fail. lighttpd's stat cache can serve the
old index for a second or two after that. Posts stay on the disk across
reboots, but the next `build-disk.sh` replaces `/blog` with `rootfs/blog`, so
keep your own copy. Run `sync` before killing the VM.

    SSH_AUTHORIZED_KEYS=~/.ssh/id_ed25519.pub ./build-disk.sh zola
    HOSTFWD=8080 SSHFWD=2222 ./boot-qemu.sh   # then open http://localhost:8080/
    scp -P 2222 post.md root@localhost:/blog/content/posts/
    ssh -p 2222 root@localhost zola -r /blog build -o /var/www --force

Tested with Zola 0.23.6, a 49MB binary, under QEMU at the default `MEM=32`.
Zola built the site in 0.3 seconds during boot, and the first request was
answered about a second after QEMU started. A post written over ssh and
rebuilt was listed on the index two seconds later. With the ssh session open,
`free` reported 15MB available both before and after the rebuild. The 256M
disk had 128MB free.

Set `ZOLA_SSH=0` to leave out OpenSSH, bash and the everyday commands, for a
serve-only blog on a 128M disk. The site then changes only when the disk is
rebuilt. See [apps/zola/README.md](apps/zola/README.md) for writing posts,
changing the templates, keeping your work and updating Zola.


### oci

`apps/oci` runs a container image from a registry, with no Docker on the
host. `./build-oci.sh <image>` downloads the image with `curl` and `jq`,
unpacks its layers as the disk, and writes `init.conf` from the image's
Entrypoint, Cmd, Env and WorkingDir. `OCI_ENV` adds variables, as
`docker run -e` does. Tested with `caddy:latest` and `pihole/pihole`. Pi-hole
needs `DNSMASQ_USER=root`, because the disk can't hold file capabilities.
At `MEM=32` it was blocking ads 3.1 seconds after the boot started, and its
web interface was up. See [apps/oci/README.md](apps/oci/README.md) for the
details and the limits:

    ./build-oci.sh caddy:latest
    MEM=48 HOSTFWD=8080 ./boot-qemu.sh

    OCI_ENV="DNSMASQ_USER=root" ./build-oci.sh pihole/pihole
    HOSTFWD=8080 DNSFWD=5353 ./boot-qemu.sh
    dig -p 5353 @127.0.0.1 doubleclick.net          # 0.0.0.0: blocked
    # The admin password is printed on the console; the UI is at
    # http://localhost:8080/admin/


### Adding an app

To add another app, create `apps/<name>/` with a `rootfs/etc/init.conf` and an
`install.sh` that installs whatever it needs (see [AGENTS.md](AGENTS.md)). The
kernel is still very small (for example no `CONFIG_SHMEM` or `CONFIG_IPV6`), so
some programs will need more kernel options enabled in `build-linux.sh`.
