# Zola blog on minlin

This app is a blog whose source lives on the VM's disk. At each boot,
[Zola](https://www.getzola.org) turns the Markdown in `/blog` into HTML in
`/var/www`, and lighttpd serves the result on port 80. OpenSSH runs too, so
you can write posts on the VM and publish them without rebuilding the disk.

## Requirements

On the host:

- lighttpd (`sudo apt install lighttpd`), curl, tar and coreutils, plus what
  minlin itself needs (see the top-level README).
- OpenSSH (`sudo apt install openssh-server openssh-client`), which
  `apps/sshd` copies onto the disk along with bash and busybox. Not needed
  with `ZOLA_SSH=0`.
- Internet access for the first build of each Zola version, to download it
  from GitHub.

## Build and boot

    SSH_AUTHORIZED_KEYS=~/.ssh/id_ed25519.pub ./build-disk.sh zola
    HOSTFWD=8080 SSHFWD=2222 ./boot-qemu.sh

Then open http://localhost:8080/, and log in with:

    ssh -p 2222 root@localhost

Build settings, all optional:

| Variable | Meaning |
|---|---|
| `SSH_AUTHORIZED_KEYS` | public key file (a `.pub` or an `authorized_keys`) allowed to log in as root. Without it `/root/.ssh/authorized_keys` is empty, for a platform that adds the key at deploy time |
| `ZOLA_SSH=0` | leave out OpenSSH and the shell, for a serve-only blog on a 128M disk instead of 256M. The site then changes only when the disk is rebuilt |
| `ZOLA_BASE_URL` | the address the blog is reached at, default `http://localhost:8080`. Only the Atom feed and sitemap use it: pages link by path, so they work at any address |
| `ZOLA_VERSION`, `ZOLA_SHA256` | use another Zola release. See [Updating Zola](#updating-zola) |

The SSH host key is shared with `apps/sshd`, in
`linux-src/ssh_host_ed25519_key`, so it stays the same across rebuilds.

Under Firecracker the guest has its own address on the bridge, so use that in
place of `localhost` with ports 80 and 22. This is untested with this app.

## Writing a post

Posts are Markdown files in `/blog/content/posts/`. Each starts with TOML
front matter between `+++` lines:

    +++
    title = "My second post"
    date = 2026-12-06
    +++

    The post, in Markdown.

The file name becomes the URL: `second.md` is served at `/posts/second/`.
The index lists posts newest first, by `date`. Add `draft = true` to keep a
post out of the site until it's ready.

Write it on the VM with `nano`, or write it on the host and copy it in:

    scp -P 2222 second.md root@localhost:/blog/content/posts/

Then publish by rebuilding the site, from a session or from the host:

    ssh -p 2222 root@localhost zola -r /blog build -o /var/www --force

The build takes about 0.3 seconds. Zola deletes the old `/var/www` first,
so requests made during the build can fail. lighttpd caches file lookups
briefly, so the index can take a second or two to show a new post.

If a post's front matter doesn't parse, Zola prints the error, exits with
status 1 and leaves `/var/www` as it was. Fix the file and run it again. An
error in a template hasn't been tested and may leave the site empty, so check
template changes on the host first (see [Changing the look](#changing-the-look)). A failed
build at boot doesn't stop lighttpd, which serves the last good build.

## Changing the look

| File on the VM | Controls |
|---|---|
| `/blog/config.toml` | the blog's title, description and feed |
| `/blog/templates/base.html` | the layout and CSS that every page shares |
| `/blog/templates/index.html` | the front page with its list of posts |
| `/blog/templates/page.html` | a single post |
| `/blog/templates/404.html` | the page for missing URLs |
| `/blog/static/` | files copied to the site as-is, such as images: `static/img/cat.jpg` is served at `/img/cat.jpg`. Create it with `mkdir` first: the disk doesn't have it |

The templates use [Tera](https://keats.github.io/tera/docs/). See Zola's
[documentation](https://www.getzola.org/documentation/) for what they can
use. Rebuild after each change, as for a post.

To change what every new disk starts with, edit the same files under
`apps/zola/rootfs/blog/` and rebuild the disk. You can check that the site
builds on the host first, with the Zola binary the disk build downloaded:

    linux-src/zola/0.23.6/zola -r apps/zola/rootfs/blog check

## Keeping your posts

The posts are kept on the disk image `sys/diskimage` and persist across
reboots. The next `build-disk.sh` replaces the image, and `/blog` returns to
what's in `apps/zola/rootfs/blog/`. Copy your work off the VM first:

    scp -P 2222 -r root@localhost:/blog/content root@localhost:/blog/templates .

To keep posts across rebuilds, put them in `apps/zola/rootfs/blog/content/posts/`
in the repo.

## Shutting down

From a session:

    kill 1

init sends every program SIGTERM, syncs the disk and reboots, which ends the
VM. Unlike `apps/sshd`, the VM doesn't end when the last session logs out,
because lighttpd and sshd are `respawn` entries. That also means a stopped
sshd starts again a second later, so it can't lock you out.

Avoid killing the VM instead (Ctrl-A x in QEMU). Writes that weren't synced
yet, such as a post saved a moment ago, can be lost. Run `sync` first if you
must.

## Updating Zola

The build pins Zola 0.23.6, because Zola is pre-1.0 and its config format
still changes between releases. For example, 0.23 rejects the
`[markdown] highlight_code` setting that older releases accepted. To try
another version, get the SHA-256 of its `x86_64-unknown-linux-musl` tarball
from the
[release page](https://github.com/getzola/zola/releases), or with:

    gh api repos/getzola/zola/releases/tags/v0.23.6 \
        --jq '.assets[] | select(.name | endswith("x86_64-unknown-linux-musl.tar.gz")) | .digest'

Then build with it:

    ZOLA_VERSION=0.23.6 ZOLA_SHA256=sha256:7d77a422... ./build-disk.sh zola

The `sha256:` prefix is optional. A download that doesn't match fails the
build. Each version is kept in `linux-src/zola/<version>/`, so a version
that's already there builds offline. Run `zola check` with the new version
as above, and fix `config.toml` or the templates if it complains. To make a
new version the default, change `zola_version` and `zola_sha256` in
`install.sh`.

## Memory

The default `MEM=32` is enough. Measured under QEMU with KVM and Zola 0.23.6:
the banner reported 24,012 KiB free at boot. With one ssh session open,
`free` reported about 15MB available, both before and after a rebuild. The
first request was answered about a second after QEMU started. Smaller `MEM`
values are untested.

Zola's binary is 47MB, but the build pages in only a small part of it.
On the host the build peaks at 12MB resident.

## What's on the disk

| Path | From |
|---|---|
| `/usr/bin/zola` | Zola's official static musl build (47MB), checked against its SHA-256 |
| `/blog/` | `rootfs/blog`: config, templates and the sample post |
| `/var/www/` | created empty. Zola builds the site into it at each boot |
| `/etc/ssl/certs/ca-certificates.crt` | the host. Zola sets up an HTTPS client on every build, and panics with `No CA certificates were loaded from the system` without it |
| `/usr/sbin/lighttpd`, `mod_h2`, `mod_accesslog` | the host, with their libraries |
| `/etc/lighttpd/lighttpd.conf` | `rootfs/`. Serves `/var/www`, logs requests to the console, and serves Zola's `404.html` with a 404 status |
| `/usr/sbin/sshd`, `ssh`, bash, busybox, curl, wget, nano | the host, through `apps/sshd/install.sh` (left out by `ZOLA_SSH=0`) |
| `/etc/passwd`, `group`, `resolv.conf`, `ssh/sshd_config` | `apps/sshd/rootfs/` |

With SSH, the files come to 78MB of the 256M disk, which leaves about 128MB
free for posts and images.

## Kernel support

Nothing beyond the minimal kernel. Zola's worker threads all run on the one
CPU. Zola never needs its network client here, but it still needs the
CA certificates (see above).

## Log messages you can ignore

- `Postponed publickey for root ... [preauth]`: OpenSSH logs this while it
  checks a key, before `Accepted publickey`.
- `mm_reap: child terminated by signal 15` at shutdown: sshd's session
  process was stopped by init's SIGTERM.
