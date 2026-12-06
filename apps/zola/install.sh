# Sourced by build-disk.sh: installs Zola's official static musl build from
# its GitHub releases, lighttpd to serve the site Zola builds at boot, the
# blog's source in /blog (from rootfs/), and OpenSSH to write posts with.
#
# Zola is pinned, because its config format still changes between releases
# (0.23 rejects the [markdown] highlight_code that older ones took). Set
# ZOLA_VERSION and ZOLA_SHA256 (of zola-v<version>-x86_64-unknown-linux-musl
# .tar.gz, shown as its digest on the GitHub release page) to use another.
# Each version is kept in $WORKDIR/zola/<version>/, so a rebuild doesn't
# download it again and builds offline.
#
# Set ZOLA_BASE_URL to the address the blog is reached at (default
# http://localhost:8080). Only the Atom feed and sitemap use it: the pages
# link with paths, so they work at any address.
#
# OpenSSH runs as apps/sshd sets it up, so posts can be written on the VM
# (with nano) or copied in with scp, then published with
# "zola -r /blog build -o /var/www --force". Set ZOLA_SSH=0 to leave it out
# and serve only the posts in rootfs/blog, on a 128M disk.
# SSH_AUTHORIZED_KEYS names the public key file allowed to log in as root.
# Without it /root/.ssh/authorized_keys is left empty, for a platform that
# adds the key when it deploys the VM. The host key is shared with apps/sshd.

require curl
require sha256sum coreutils
require tar
require lighttpd

case "${ZOLA_SSH:-1}" in
    0) zola_ssh="" ;;
    1) zola_ssh=1 ;;
    *) echo "ZOLA_SSH must be unset, 0 or 1" >&2; exit 1 ;;
esac

if [ -n "${ZOLA_VERSION:-}" ]; then
    zola_version="${ZOLA_VERSION#v}"
    zola_sha256="${ZOLA_SHA256:-}"
    zola_sha256="${zola_sha256#sha256:}"
    [ -n "$zola_sha256" ] || {
        echo "Set ZOLA_SHA256 too: the SHA-256 of the musl tarball for Zola $zola_version." >&2
        exit 1
    }
else
    zola_version=0.23.6
    zola_sha256=7d77a4220a4f699cba2fc0e0c7859f780e887e269159ad4fab90e11ea16c906f
fi
# They become part of a URL, a path and a checksum line.
[[ "$zola_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.]+)?$ ]] || {
    echo "Not a Zola version: '$zola_version'" >&2
    exit 1
}
[[ "$zola_sha256" =~ ^[0-9a-f]{64}$ ]] || {
    echo "Not a SHA-256: '$zola_sha256'" >&2
    exit 1
}

zola_dir="$WORKDIR/zola/$zola_version"
if [ ! -x "$zola_dir/zola" ]; then
    log "Downloading Zola $zola_version from GitHub"
    tarball="zola-v${zola_version}-x86_64-unknown-linux-musl.tar.gz"
    # Left behind by a build that failed partway.
    rm -rf "$WORKDIR"/zola_download.*
    dl="$(mktemp -d "$WORKDIR/zola_download.XXXXXX")"
    curl -fsSL -m 300 -o "$dl/$tarball" \
        "https://github.com/getzola/zola/releases/download/v$zola_version/$tarball"
    echo "$zola_sha256  $tarball" | (cd "$dl" && sha256sum --check --quiet --strict)
    # Only the binary: the tarball also holds man pages and licences.
    tar -xzf "$dl/$tarball" -C "$dl" zola
    mkdir -p "$zola_dir"
    mv "$dl/zola" "$zola_dir/zola"
    rm -rf "$dl"
fi
log "Using Zola $zola_version"

mkdir -p "$ROOTFS/usr/bin"
cp "$zola_dir/zola" "$ROOTFS/usr/bin/zola"
# The musl build is static, so this finds nothing, unless that changes.
install_libs "$ROOTFS/usr/bin/zola"
# Zola sets up an HTTPS client (for templates' load_data) on every build,
# and panics with "No CA certificates were loaded from the system" without
# them, even though this blog never fetches anything.
cp --parents -L /etc/ssl/certs/ca-certificates.crt "$ROOTFS"

install_binary "$(command -v lighttpd)"
# lighttpd loads mod_h2 by default; mod_accesslog is the one the config adds.
moddir="$(dirname "$(find /usr/lib -name mod_h2.so -path '*lighttpd*' -print -quit)")"
for mod in h2 accesslog; do
    install_binary "$moddir/mod_$mod.so"
done
# lighttpd won't start without its document root, which Zola only creates
# once a build succeeds.
mkdir -p "$ROOTFS/var/www"

base_url="${ZOLA_BASE_URL:-http://localhost:8080}"
# It goes into a quoted TOML string.
[[ "$base_url" =~ ^https?://[A-Za-z0-9.:/_~-]+$ ]] || {
    echo "Not a URL: '$base_url'" >&2
    exit 1
}
sed -i "s|^base_url = .*|base_url = \"${base_url%/}\"|" "$ROOTFS/blog/config.toml"

if [ -n "$zola_ssh" ]; then
    log "Adding OpenSSH for root logins"
    # Warn here rather than leave it to apps/sshd, whose warning names its
    # own build command.
    if [ -z "${SSH_AUTHORIZED_KEYS:-}" ]; then
        echo "WARNING: no SSH_AUTHORIZED_KEYS given, so /root/.ssh/authorized_keys is empty." >&2
        echo "  Nobody can log in until a key is added, e.g. by the platform at deploy time." >&2
        echo "  To build one in: SSH_AUTHORIZED_KEYS=~/.ssh/id_ed25519.pub ./build-disk.sh zola" >&2
        SSH_AUTHORIZED_KEYS="$WORKDIR/blank.pub"
        : >"$SSH_AUTHORIZED_KEYS"
    fi
    # apps/sshd's install.sh doesn't bring its rootfs/: the sshd user and
    # nogroup it runs the pre-auth side as, root's login shell, the config and
    # DNS for ssh and curl out of the VM.
    for f in passwd group resolv.conf ssh/sshd_config; do
        install -D -m 644 "$SCRIPT_DIR/apps/sshd/rootfs/etc/$f" "$ROOTFS/etc/$f"
    done
    # shellcheck source=../sshd/install.sh
    source "$SCRIPT_DIR/apps/sshd/install.sh"
    # respawn, not once as in apps/sshd: lighttpd's respawn keeps the VM up
    # anyway, and a stopped sshd would otherwise lock everyone out.
    {
        echo
        echo "# Unless ZOLA_SSH=0. sshd stays in the foreground (-D) and logs to the console (-e)."
        echo "respawn /usr/sbin/sshd -D -e"
    } >>"$ROOTFS/etc/init.conf"
    # zola and the shell's commands leave too little of 128M to write in.
    DISK_SIZE=256M
fi
