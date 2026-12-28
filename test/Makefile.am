EXTRA_DIST         = README.md lib.sh unshare.sh ftp.sh tftp.sh oack.sh dupack.sh lockstep.sh malformed.sh rollover.sh wrq.sh zombies.sh ipv6.sh mlst.sh maxfiles.sh sigterm.sh datalost.sh sibling.sh port.sh leak.sh tftplog.sh writable.sh slow.sh pasv.sh privs.sh
CLEANFILES         = *~ *.trs *.log

TEST_EXTENSIONS    = .sh
TESTS_ENVIRONMENT  = $(srcdir)/unshare.sh

# Slowest tests first so they start early when 'make -j check' has fewer
# job slots than tests (e.g. on CI), minimizing total wall-clock time.
TESTS              = maxfiles.sh
TESTS             += rollover.sh
TESTS             += ftp.sh
TESTS             += tftp.sh
TESTS             += oack.sh
TESTS             += dupack.sh
TESTS             += lockstep.sh
TESTS             += malformed.sh
TESTS             += wrq.sh
TESTS             += zombies.sh
TESTS             += ipv6.sh
TESTS             += mlst.sh
TESTS             += sigterm.sh
TESTS             += datalost.sh
TESTS             += sibling.sh
TESTS             += port.sh
TESTS             += leak.sh
TESTS             += tftplog.sh
TESTS             += writable.sh
TESTS             += slow.sh
TESTS             += pasv.sh
TESTS             += privs.sh
