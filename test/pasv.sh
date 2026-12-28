#!/bin/sh
# The data connection in passive mode is for the client, the address
# the control connection comes from.  A connection from another address
# is closed, and the client can still connect after it.  With the
# pasv_promiscuous option any address will do.
#
# When the connection cannot be accepted at all, here because the
# session is out of file descriptors, the client is told, and the
# session is there for the next command.

if [ x"${srcdir}" = x ]; then
    srcdir=.
fi
. ${srcdir}/lib.sh

check_dep python3
check_dep pgrep

"${bindir}/uftpd" -n -o ftp=2121,tftp=0,writable,pasv_promiscuous "$DIR" >"$DIR/log2" 2>&1 &
echo $! >> "$DIR/PIDs"
sleep 1

print "Passive mode data connection from another address ..."
python3 - "$(cat "$DIR/pid")" <<'PY' || FAIL
import ftplib, os, resource, socket, subprocess, sys

fail = 0

def check(name, ok, detail=""):
    global fail
    print(f"  {name:<44} {'ok' if ok else 'FAIL'} {detail}")
    if not ok:
        fail = 1

def connect(port, src):
    s = socket.socket()
    s.settimeout(3)
    s.bind((src, 0))
    s.connect(("127.0.0.1", port))
    return s

def slurp(s):
    data = b""
    try:
        while True:
            buf = s.recv(4096)
            if not buf:
                break
            data += buf
    except OSError:
        pass
    return data

def session(port):
    f = ftplib.FTP()
    f.connect("127.0.0.1", port, timeout=5)
    f.login()
    _, dport = ftplib.parse227(f.sendcmd("PASV"))
    f.putcmd("NLST")
    f.voidcmd("NOOP")          # the reply says the NLST has been read
    return f, dport

# Default, the connection from 127.0.0.2 gets nothing, the client's does
f, dport = session(21)
other = connect(dport, "127.0.0.2")
check("other address, default", slurp(other) == b"")
mine = connect(dport, "127.0.0.1")
check("the client, after the other", b"testfile.txt" in slurp(mine))
f.close()

f, dport = session(2121)
other = connect(dport, "127.0.0.2")
check("other address, pasv_promiscuous", b"testfile.txt" in slurp(other))
f.close()

# No descriptor left for accept(), the pending NLST must get a 425
f, dport = session(21)
pid = int(subprocess.check_output(["pgrep", "-n", "-P", sys.argv[1]]))
limit = resource.prlimit(pid, resource.RLIMIT_NOFILE)
# The limit is on the number a descriptor gets, lowest free one first
fds = {int(fd) for fd in os.listdir(f"/proc/{pid}/fd")}
num = min(set(range(len(fds) + 1)) - fds)
resource.prlimit(pid, resource.RLIMIT_NOFILE, (num, limit[1]))
mine = connect(dport, "127.0.0.1")
try:
    rsp = f.getresp()
except ftplib.all_errors as e:
    rsp = str(e)
check("out of descriptors, reply", rsp.startswith("425"), rsp)

resource.prlimit(pid, resource.RLIMIT_NOFILE, limit)
try:
    names = f.nlst()
except ftplib.all_errors as e:
    names = [str(e)]
check("NLST afterwards", "testfile.txt" in names, repr(names[:3]))
f.close()

sys.exit(fail)
PY

OK
