#!/bin/sh
# Started as root, uftpd serves files as the ftp user, also when it is
# given a directory to serve, and as nobody when there is no ftp user.
# With neither of them in the system it does not start.
#
# The users come from a passwd file of our own, bind mounted in the
# mount namespace of the test, with an nsswitch.conf that says to look
# nowhere else.  An uploaded file shows who we are, and the session
# must have no way back to root: its real, effective, and saved IDs are
# all those of the user.

if [ x"${srcdir}" = x ]; then
    srcdir=.
fi
. ${srcdir}/lib.sh

check_dep python3
check_dep pgrep

grep -v -e '^ftp:' -e '^nobody:' /etc/passwd > "$DIR/passwd.none"
echo "passwd: files" > "$DIR/nsswitch.conf"

# Replace passwd with the one in $1
users()
{
	mount --bind "$1" /etc/passwd || SKIP "Cannot replace /etc/passwd."
	if [ -f /etc/nsswitch.conf ]; then
		mount --bind "$DIR/nsswitch.conf" /etc/nsswitch.conf
	fi
}

restore()
{
	umount /etc/passwd
	if [ -f /etc/nsswitch.conf ]; then
		umount /etc/nsswitch.conf
	fi
}

# Start uftpd on port $1 with the passwd lines in $2 added
start()
{
	cat "$DIR/passwd.none" > "$DIR/passwd"
	printf "$2" >> "$DIR/passwd"
	users "$DIR/passwd"

	mkdir -m 777 "$DIR/$1"
	"${bindir}/uftpd" -n -o ftp=$1,tftp=0,writable "$DIR/$1" >>"$DIR/log2" 2>&1 &
	pid=$!
	echo $pid >> "$DIR/PIDs"

	# It reads passwd when it starts, give it time to
	sleep 1
	restore
}

# Upload a file on port $1, print the UID of its owner.  Fails if any
# of the IDs of the session, a child of uftpd in $pid, is another.
owner()
{
	python3 - "$1" "$pid" <<-'PY' || FAIL "Upload failed, or the session has more than one UID or GID"
	import ftplib, io, subprocess, sys
	f = ftplib.FTP()
	f.connect("127.0.0.1", int(sys.argv[1]), timeout=5)
	f.login()
	f.storbinary("STOR upload.txt", io.BytesIO(b"hello\n"))
	session = subprocess.check_output(["pgrep", "-n", "-P", sys.argv[2]]).decode().strip()
	with open(f"/proc/{session}/status") as fp:
	    ids = [ln.split()[1:5] for ln in fp if ln.startswith(("Uid:", "Gid:"))]
	f.quit()
	sys.exit(any(len(set(i)) != 1 for i in ids))
	PY
	stat -c %u "$DIR/$1/upload.txt"
}

print "Serving a directory as root, with an ftp user ..."
start 2121 "ftp:x:1:1::/srv/ftp:/bin/false\nnobody:x:2:2::/nonexistent:/bin/false\n"
uid=$(owner 2121)
echo "  upload owned by UID $uid"
[ "$uid" = "1" ] || FAIL "Expected UID 1, the ftp user"

print "Serving a directory as root, without an ftp user ..."
start 2122 "nobody:x:2:2::/nonexistent:/bin/false\n"
uid=$(owner 2122)
echo "  upload owned by UID $uid"
[ "$uid" = "2" ] || FAIL "Expected UID 2, nobody"

users "$DIR/passwd.none"
if getent passwd nobody >/dev/null; then
	restore
	OK "Cannot hide nobody on this system, skipping the last check."
fi
restore

print "Starting as root, with neither ftp nor nobody ..."
start 2123 ""
if kill -0 $pid 2>/dev/null; then
	FAIL "Expected uftpd to exit"
fi
wait $pid
rc=$?
echo "  exit status $rc"
[ $rc -ne 0 ] || FAIL "Expected an error"

OK
