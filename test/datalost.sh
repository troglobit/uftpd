#!/bin/sh
# Verifies that a data connection reset by the client, in the middle of
# a download, ends that transfer and nothing more: the client is told,
# and the session is still there for the next command.

if [ x"${srcdir}" = x ]; then
    srcdir=.
fi
. ${srcdir}/lib.sh

check_dep python3

dd if=/dev/urandom of="$DIR/big.bin" bs=1M count=16 2>/dev/null

print "Resetting the data connection in the middle of a download ..."
python3 - <<'PY' || FAIL
import ftplib, socket, struct, sys

f = ftplib.FTP()
f.connect("127.0.0.1", 21, timeout=10)
f.login()
f.voidcmd("TYPE I")

data = f.transfercmd("RETR big.bin")
data.recv(65536)
# Linger with zero timeout: close() sends a reset, not an orderly FIN
data.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
data.close()

try:
    rsp = f.getresp()
except ftplib.error_temp as e:
    rsp = str(e)
except Exception as e:
    sys.exit(f"No reply after the reset: {e!r}")
print(f"  reply: {rsp}")
if not rsp.startswith("426"):
    sys.exit("Expected 426")

rsp = f.voidcmd("NOOP")
print(f"  NOOP:  {rsp}")

lines = []
f.retrlines("NLST", lines.append)
print(f"  NLST:  {len(lines)} entries")
if "big.bin" not in lines:
    sys.exit("Listing after the reset is missing big.bin")
f.quit()
PY

OK
