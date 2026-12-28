#!/bin/sh
# Transfers with a client that is slow to read, or does not read at all
# for a while, in passive and active mode.  The session must answer on
# the control connection meanwhile, and what arrives in the end must be
# complete: every byte of the file and every line of the listing.
#
# The send buffer is made small, where the kernel lets us, so that it
# fills up quickly.

if [ x"${srcdir}" = x ]; then
    srcdir=.
fi
. ${srcdir}/lib.sh

check_dep python3

sysctl -qw net.ipv4.tcp_wmem="4096 4096 4096" 2>/dev/null

dd if=/dev/urandom of="$DIR/big.bin" bs=1M count=4 2>/dev/null
mkdir "$DIR/many"
(cd "$DIR/many" && seq -f "file-with-a-rather-long-name-%05g" 1 2000 | xargs touch)

print "Slow client, in passive and active mode ..."
python3 - "$DIR" <<'PY' || FAIL
import ftplib, hashlib, io, os, sys, time

root = sys.argv[1]
with open(root + "/big.bin", "rb") as fp:
    big = fp.read()
fail = 0

def check(name, ok, detail=""):
    global fail
    print(f"  {name:<34} {'ok' if ok else 'FAIL'} {detail}")
    if not ok:
        fail = 1

def noop(f):
    try:
        return f.voidcmd("NOOP")
    except ftplib.all_errors as e:
        return repr(e)

def slurp(sock, pause):
    data = b""
    sock.settimeout(10)
    while True:
        buf = sock.recv(1500)
        if not buf:
            return data
        data += buf
        if pause and len(data) < 200000:
            time.sleep(0.0005)

for pasv in (True, False):
    mode = "passive" if pasv else "active"
    f = ftplib.FTP()
    f.connect("127.0.0.1", 21, timeout=10)
    f.login()
    f.voidcmd("TYPE I")
    f.set_pasv(pasv)

    # Not reading at all, the session must still answer
    data = f.transfercmd("RETR big.bin")
    time.sleep(0.3)
    rsp = noop(f)
    check(f"{mode}, NOOP during RETR", rsp.startswith("200"), rsp)

    got = slurp(data, True)
    data.close()
    check(f"{mode}, RETR", got == big, f"{len(got)} of {len(big)} bytes")
    f.voidresp()

    data = f.transfercmd("NLST many")
    time.sleep(0.3)
    rsp = noop(f)
    check(f"{mode}, NOOP during NLST", rsp.startswith("200"), rsp)

    names = slurp(data, True).split()
    data.close()
    check(f"{mode}, NLST", len(names) == 2000 and len(set(names)) == 2000,
          f"{len(names)} of 2000 names")
    f.voidresp()

    f.storbinary(f"STOR up-{mode}.bin", io.BytesIO(big))
    with open(f"{root}/up-{mode}.bin", "rb") as fp:
        check(f"{mode}, STOR", fp.read() == big)
    f.quit()

sys.exit(fail)
PY

OK
