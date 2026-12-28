#!/bin/sh
# A LIST, RETR, or STOR must not leave anything behind in the session
# when the next one comes, also when it failed, or never completed
# because the client did not connect after PASV.  The session must be
# the same size, with as many open files, after many of them.

if [ x"${srcdir}" = x ]; then
    srcdir=.
fi
. ${srcdir}/lib.sh

check_dep python3
check_dep pgrep

print "Repeating LIST and RETR that never complete ..."
python3 - "$(cat "$DIR/pid")" <<'PY' || FAIL
import ftplib, os, re, subprocess, sys

daemon = sys.argv[1]
fail = 0

def session():
    f = ftplib.FTP()
    f.connect("127.0.0.1", 21, timeout=10)
    f.login()
    pid = subprocess.check_output(["pgrep", "-n", "-P", daemon]).decode().strip()
    return f, pid

def rss(pid):
    with open(f"/proc/{pid}/status") as fp:
        return int(re.search(r"VmRSS:\s+(\d+)", fp.read())[1])

def fds(pid):
    return len(os.listdir(f"/proc/{pid}/fd"))

# 2000 failed LIST with a 3000 byte argument is 6 MB if each is kept
f, pid = session()
f.sendcmd("PASV")
before = rss(pid)
for _ in range(2000):
    try:
        f.sendcmd("LIST " + "a" * 3000)
    except ftplib.error_perm:
        pass
grown = rss(pid) - before
print(f"  failed LIST, session grew {grown} kB")
if grown > 2000:
    fail = 1
f.quit()

# PASV with no connection leaves the next command pending, forever.
# The reply to the NOOP tells us the server has read the command.
for cmd in ("NLST foo", "RETR testfile.txt"):
    f, pid = session()
    f.sendcmd("PASV")
    f.putcmd(cmd)
    f.voidcmd("NOOP")
    mem, num = rss(pid), fds(pid)
    for _ in range(300):
        f.putcmd(cmd)
        f.voidcmd("NOOP")
    grown, more = rss(pid) - mem, fds(pid) - num
    print(f"  pending {cmd}, session grew {grown} kB and {more} descriptors")
    if grown > 1000 or more > 0:
        fail = 1
    f.close()

sys.exit(fail)
PY

OK
