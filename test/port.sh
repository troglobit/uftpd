#!/bin/sh
# The address in PORT and EPRT must be the client's own, the one the
# control connection comes from, and the port an unprivileged one.
# Anything else is refused, and active mode to the client still works.

if [ x"${srcdir}" = x ]; then
    srcdir=.
fi
. ${srcdir}/lib.sh

check_dep python3

print "PORT and EPRT with other addresses and ports than the client's ..."
python3 - <<'PY' || FAIL
import ftplib, io, socket, sys

fail = 0

def check(name, ok, detail=""):
    global fail
    print(f"  {name:<34} {'ok' if ok else 'FAIL'} {detail}")
    if not ok:
        fail = 1

def refused(f, cmd):
    try:
        rsp = f.sendcmd(cmd)
    except ftplib.error_perm as e:
        return True, str(e)
    return False, rsp

f = ftplib.FTP()
f.connect("127.0.0.1", 21, timeout=5)
f.login()

# A listener on another address, the server must not connect to it
other = socket.socket()
other.bind(("127.0.0.2", 0))
other.listen(1)
other.settimeout(1)
port = other.getsockname()[1]
hi, lo = port >> 8, port & 255

for cmd in (f"PORT 127,0,0,2,{hi},{lo}",
            f"EPRT |1|127.0.0.2|{port}|",
            f"EPRT |2|::1|{port}|",
            "PORT 127,0,0,1,0,25",
            "EPRT |1|127.0.0.1|25|",
            "PORT 127,0,0,1",
            "PORT 127,0,0,1,256,0"):
    ok, rsp = refused(f, cmd)
    check(cmd, ok, rsp)

# Had it been accepted, this is where the connection comes
refused(f, f"PORT 127,0,0,2,{hi},{lo}")
f.putcmd("NLST")
try:
    other.accept()
    check("no connection to 127.0.0.2", False)
except socket.timeout:
    check("no connection to 127.0.0.2", True)
f.close()

# Control, active mode to the client itself still works
f = ftplib.FTP()
f.connect("127.0.0.1", 21, timeout=5)
f.login()
f.set_pasv(False)
buf = io.BytesIO()
f.retrbinary("RETR testfile.txt", buf.write)
check("active mode RETR", len(buf.getvalue()) > 0)
f.quit()

sys.exit(fail)
PY

OK
