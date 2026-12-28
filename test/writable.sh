#!/bin/sh
# Started as root, with an ftp user to drop privileges to, uftpd must
# refuse sessions when that user can write to the FTP root, unless told
# otherwise with '-o writable'.  The check is done after the chroot, so
# the root is / by then.
#
# The same when it cannot drop privileges at all.  Here the ftp user
# gets a UID that is not mapped in the user namespace of the test, so
# changing to it fails.
#
# The ftp user comes from a passwd file of our own, bind mounted in the
# mount namespace of the test.

if [ x"${srcdir}" = x ]; then
    srcdir=.
fi
. ${srcdir}/lib.sh

check_dep python3

mkdir "$DIR/ro" "$DIR/rw"
chown 1:1 "$DIR/rw" || SKIP "Cannot change owner of the FTP root."
cp /etc/passwd "$DIR/testfile.txt" "$DIR/ro/"
cp "$DIR/testfile.txt" "$DIR/rw/"

start()
{
	grep -v '^ftp:' "$DIR/ro/passwd" > "$DIR/passwd"
	echo "ftp:x:$1:1::$2:/bin/false" >> "$DIR/passwd"
	mount --bind "$DIR/passwd" /etc/passwd || SKIP "Cannot replace /etc/passwd."

	shift 2
	"${bindir}/uftpd" -n "$@" >>"$DIR/log2" 2>&1 &
	echo $! >> "$DIR/PIDs"

	# It reads passwd when it starts, give it time to
	sleep 1
	umount /etc/passwd
}

# Greeting if we get a session, nothing if it was refused
greeting()
{
	python3 - "$1" <<-'PY'
	import socket, sys
	s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=5)
	try:
	    print(s.recv(128).decode().strip())
	except OSError:
	    pass
	PY
}

start 1 "$DIR/ro" -o ftp=2121,tftp=0
start 1 "$DIR/rw" -o ftp=2122,tftp=0
start 1 "$DIR/rw" -o ftp=2123,tftp=0,writable
start 100000 "$DIR/ro" -o ftp=2124,tftp=0

print "Session in an FTP root the ftp user cannot write to ..."
rsp=$(greeting 2121)
echo "  $rsp"
[ "${rsp%% *}" = "220" ] || FAIL "Expected a session"

print "Session in a writable FTP root ..."
rsp=$(greeting 2122)
echo "  $rsp"
[ -z "$rsp" ] || FAIL "Expected no session"

print "Session in a writable FTP root, with -o writable ..."
rsp=$(greeting 2123)
echo "  $rsp"
[ "${rsp%% *}" = "220" ] || FAIL "Expected a session"

print "Session when dropping privileges fails ..."
rsp=$(greeting 2124)
echo "  $rsp"
[ -z "$rsp" ] || FAIL "Expected no session"

OK
