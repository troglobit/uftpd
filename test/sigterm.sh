#!/bin/sh
# Verifies that uftpd stops its sessions, and nothing else, when it is
# told to exit:
#
#   foreground, from a script   uftpd then shares a process group with
#                               the script, which must survive
#   idle FTP session            must exit with the daemon
#   stalled TFTP session        the client stopped sending ACKs, without
#                               SIGTERM the session lingers until the
#                               inactivity timer, and the daemon with it
#   SIGINT to one session       ends that session, the daemon blocks
#                               the signal but its sessions must not
#   stopped session             never sees the signal, the daemon must
#                               give up waiting for it and kill it

if [ x"${srcdir}" = x ]; then
    srcdir=.
fi
. ${srcdir}/lib.sh

check_dep python3
check_dep setsid
check_dep pgrep

# Wait up to $2 seconds for process $1 to exit
gone()
{
    i=$(($2 * 10))
    while [ $i -gt 0 ]; do
	kill -0 "$1" 2>/dev/null || return 0
	sleep 0.1
	i=$((i - 1))
    done

    return 1
}

# Wait up to five seconds for uftpd, PID $1, to have $2 sessions
sessions()
{
    i=50
    while [ $i -gt 0 ]; do
	[ "$(pgrep -c -P "$1")" -eq "$2" ] && return 0
	sleep 0.1
	i=$((i - 1))
    done

    return 1
}

# Opens an FTP session, or a TFTP session that is never ACKed, and holds
# it open until killed.
hold()
{
    python3 -c '
import socket, sys, time
if sys.argv[1] == "ftp":
    s = socket.create_connection(("127.0.0.1", int(sys.argv[2])), timeout=5)
else:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(5)
    s.sendto(b"\x00\x01testfile.txt\x00octet\x00", ("127.0.0.1", int(sys.argv[2])))
s.recv(1024)
time.sleep(60)' "$@" &
    echo $! >> "$DIR/PIDs"
}

print "Stopping uftpd in the foreground, started from a script ..."
# A session of its own for the script, so a stray signal to its process
# group cannot reach the other tests, or make.
cat > "$DIR/run.sh" <<SCRIPT
"$bindir/uftpd" -n -o ftp=2121,tftp=0,writable -p "$DIR/fgpid" "$DIR" &
pid=\$!
# The PID file is written when the signal handlers are in place
i=50
while [ ! -s "$DIR/fgpid" ] && [ \$i -gt 0 ]; do
    sleep 0.1
    i=\$((i - 1))
done
kill -TERM \$pid
wait \$pid
echo \$? > "$DIR/survived"
SCRIPT
setsid sh "$DIR/run.sh"
[ -f "$DIR/survived" ] || FAIL "uftpd took the script that started it down with it"
rc=$(cat "$DIR/survived")
[ "$rc" -eq 0 ] || FAIL "uftpd exited with status $rc"

print "Interrupting a single FTP session ..."
pid=$(cat "$DIR/pid")
hold ftp 21
sessions "$pid" 1 || FAIL "Expected one session"
session=$(pgrep -P "$pid")
kill -INT "$session"
gone "$session" 2 || FAIL "Session $session still running, two seconds after SIGINT"
kill -0 "$pid" 2>/dev/null || FAIL "uftpd exited"

print "Stopping uftpd with an idle FTP and a stalled TFTP session ..."
[ "$(wc -c < "$DIR/testfile.txt")" -gt 512 ] || SKIP "testfile.txt fits in one TFTP block"
hold ftp 21
hold tftp 69
sessions "$pid" 2 || FAIL "Expected two sessions"
sessions=$(pgrep -P "$pid" | tr '\n' ' ')
dprint "uftpd PID $pid, sessions: $sessions"

kill -TERM "$pid"
gone "$pid" 5 || FAIL "uftpd still running, five seconds after SIGTERM"
for s in $sessions; do
    gone "$s" 2 || FAIL "Session $s still running"
done

print "Stopping uftpd with a session that does not respond ..."
"$bindir/uftpd" "$DIR" -o ftp=2121,tftp=0,writable -p "$DIR/pid2"
sleep 1
pid=$(cat "$DIR/pid2")
echo "$pid" >> "$DIR/PIDs"
hold ftp 2121
sessions "$pid" 1 || FAIL "Expected one session"
session=$(pgrep -P "$pid")
echo "$session" >> "$DIR/PIDs"
kill -STOP "$session"

kill -TERM "$pid"
gone "$pid" 10 || FAIL "uftpd still running, ten seconds after SIGTERM"
gone "$session" 2 || FAIL "Stopped session $session still there"

OK
