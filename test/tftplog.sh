#!/bin/sh
# The name of the file in a TFTP transfer is logged with each DATA
# packet, at log level info.  It must still be the name from the WRQ by
# then, the session keeps it for as long as the transfer lasts.

if [ x"${srcdir}" = x ]; then
    srcdir=.
fi
. ${srcdir}/lib.sh

check_dep python3

"${bindir}/uftpd" -n -l info -o ftp=0,tftp=6969,writable "$DIR" >"$DIR/log2" 2>&1 &
echo $! >> "$DIR/PIDs"
sleep 1

print "Uploading a file, checking the name logged for its DATA ..."
python3 - <<'PY' || FAIL
import socket, struct, sys

s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.settimeout(3)
s.sendto(b"\x00\x02upload.bin\x00octet\x00", ("127.0.0.1", 6969))
rsp, peer = s.recvfrom(1024)
if rsp != struct.pack(">HH", 4, 0):
    sys.exit(f"Expected ACK 0, got {rsp!r}")
s.sendto(struct.pack(">HH", 3, 1) + b"hello\n", peer)
rsp, peer = s.recvfrom(1024)
if rsp != struct.pack(">HH", 4, 1):
    sys.exit(f"Expected ACK 1, got {rsp!r}")
PY

grep -a "tftp DATA" "$DIR/log2"
grep -aq "tftp DATA 'upload.bin'" "$DIR/log2" || FAIL "Wrong file name in log"

OK
