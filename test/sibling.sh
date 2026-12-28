#!/bin/sh
# Without root uftpd cannot chroot, and compose_path() is what keeps
# paths inside the FTP root.  A directory next to the root, with a name
# that starts with the name of the root, is not inside it:
# /srv/ftp-private is not below /srv/ftp.
#
# The tests run as root in their own user namespace, so this one starts
# a second uftpd as an unprivileged user, on unprivileged ports.

if [ x"${srcdir}" = x ]; then
    srcdir=.
fi
. ${srcdir}/lib.sh

check_dep python3
check_dep setpriv --reuid=1 --regid=1 --clear-groups true

mkdir -p "$DIR/ftp/sub" "$DIR/ftp-private"
echo "public" > "$DIR/ftp/pub.txt"
echo "secret" > "$DIR/ftp-private/secret.txt"

setpriv --reuid=1 --regid=1 --clear-groups \
	"${bindir}/uftpd" -n -o ftp=2121,tftp=6969 "$DIR/ftp" >"$DIR/log2" 2>&1 &
echo $! >> "$DIR/PIDs"
sleep 1

print "Paths to a sibling of the FTP root, without chroot ..."
python3 - <<'PY' || FAIL
import ftplib, socket, struct, sys

fail = 0

def check(name, ok, detail=""):
    global fail
    print(f"  {name:<40} {'ok' if ok else 'FAIL'} {detail}")
    if not ok:
        fail = 1

def retr(f, path):
    out = []
    try:
        f.retrbinary("RETR " + path, out.append)
    except ftplib.all_errors:
        return None
    return b"".join(out)

f = ftplib.FTP()
f.connect("127.0.0.1", 2121, timeout=5)
f.login()

# Control, the root and what is below it must still be served
check("RETR pub.txt", retr(f, "pub.txt") == b"public\n")
check("CWD sub", f.cwd("sub").startswith("250") and f.pwd() == "/sub")
check("RETR ../pub.txt", retr(f, "../pub.txt") == b"public\n")
check("CWD /", f.cwd("/").startswith("250") and f.pwd() == "/")

for path in ("../ftp-private/secret.txt", "/../ftp-private/secret.txt"):
    data = retr(f, path)
    check("RETR " + path, data is None, repr(data) if data else "")

try:
    f.cwd("../ftp-private")
    check("CWD ../ftp-private", False, f.pwd())
except ftplib.all_errors:
    check("CWD ../ftp-private", True)

try:
    names = f.nlst("../ftp-private")
except ftplib.all_errors:
    names = []
check("NLST ../ftp-private", not names, repr(names))
f.quit()

s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.settimeout(3)
s.sendto(b"\x00\x01../ftp-private/secret.txt\x00octet\x00", ("127.0.0.1", 6969))
try:
    rsp = s.recvfrom(1024)[0]
except socket.timeout:
    rsp = b""
check("TFTP RRQ ../ftp-private/secret.txt",
      rsp[:2] == struct.pack(">H", 5), repr(rsp[:24]))

sys.exit(fail)
PY

OK
