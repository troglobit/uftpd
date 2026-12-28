/* TFTP Engine
 *
 * Copyright (c) 2014-2026  Joachim Wiberg <troglobit@gmail.com>
 *
 * Permission to use, copy, modify, and/or distribute this software for any
 * purpose with or without fee is hereby granted, provided that the above
 * copyright notice and this permission notice appear in all copies.
 *
 * THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
 * WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
 * MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
 * ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
 * WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
 * ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
 * OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
 */

#include "uftpd.h"
#include <poll.h>
#include <arpa/tftp.h>

/*
 * Theory of operation, from RFC1350:
 *
 * Client gets file, RRQ:
 *
 *      client                     server
 *        |----------- RRQ ---------->|
 *        |<--------- DATA -----------|
 *        |----------- ACK ---------->|
 *        |                           |
 *
 * Client puts file, WRQ:
 *
 *      client                     server
 *        |----------- WRQ ---------->|
 *        |<---------- ACK -----------|
 *        |---------- DATA ---------->|
 *        |<---------- ACK -----------|
 *        |                           |
 *
 */

/* Send @len bytes data in @ctrl->buf */
static int do_send(ctrl_t *ctrl, size_t len)
{
	int     result;
	size_t  hdrsz = ctrl->th->th_msg - ctrl->buf;
	size_t  salen = sizeof(struct sockaddr_in);

	if (ctrl->client_sa.ss_family == AF_INET6)
		salen = sizeof(struct sockaddr_in6);

	/* th_opcode is stored in network byte order, compare accordingly */
	if (ctrl->th->th_opcode == htons(OACK))
		hdrsz = ctrl->th->th_stuff - ctrl->buf;

	DBG("SND %c: header size: %zd, data len: %zd ...", ctrl->th->th_code, hdrsz, len);
	result = sendto(ctrl->sd, ctrl->buf, hdrsz + len, 0, (struct sockaddr *)&ctrl->client_sa, salen);
	if (-1 == result)
		return 1;

	return 0;
}

/* If @block is non-zero it is the absolute block number to (re)send.
 * Only the low 16 bits go on the wire, the number wraps after 65535. */
static int send_DATA(ctrl_t *ctrl, long block)
{
	size_t  len;

	memset(ctrl->buf, 0, ctrl->bufsz);

	/* Create message */
	ctrl->th->th_opcode = htons(DATA);
	if (block) {
		long pos = (block - 1) * (long)ctrl->segsize;

		ctrl->th->th_block = htons(block & 0xffff);
		if (-1 == fseek(ctrl->fp, pos, SEEK_SET)) {
			ERR(errno, "Failed resending block");
			return 1;
		}
	} else {
		block = (ftell(ctrl->fp) / ctrl->segsize) + 1;
		ctrl->th->th_block = htons(block & 0xffff);
	}

	DBG("tftp block %ld reading %zd bytes ...", block, ctrl->segsize);
	len = fread(ctrl->th->th_data, sizeof(char), ctrl->segsize, ctrl->fp);

	return do_send(ctrl, len);
}

static int send_ACK(ctrl_t *ctrl, int block)
{
	memset(ctrl->buf, 0, ctrl->bufsz);

	ctrl->th->th_opcode = htons(ACK);
	ctrl->th->th_block  = htons(block);
	DBG("ACK block %d", block);

	/* An ACK is just opcode + block, do_send() adds that header */
	return do_send(ctrl, 0);
}

/* Acknowledge options sent by client */
static int send_OACK(ctrl_t *ctrl)
{
	char *ptr;

	memset(ctrl->buf, 0, ctrl->bufsz);

	/* Create message */
	ctrl->th->th_opcode = htons(OACK);

	ptr = &ctrl->th->th_stuff[0];
	if (isset(&ctrl->tftp_options, 1)) {
		ptr += sprintf(ptr, "blksize");
		ptr ++;

		ptr += sprintf(ptr, "%zd", ctrl->segsize);
		ptr ++;
	}

	/*
	 * do_send() adds the OACK header size (th_stuff - buf) itself, so
	 * we must pass only the length of the option block here.  Passing
	 * ptr - buf double-counts the header and appends stray NUL bytes,
	 * which strict clients (e.g. Cisco, U-Boot) reject.  Issue #43.
	 */
	return do_send(ctrl, ptr - ctrl->th->th_stuff);
}

/* RFC 1350 error strings, the codes are not errno values */
static char *tftp_strerror(int code)
{
	switch (code) {
	case ENOTFOUND: return "File not found";
	case EACCESS:   return "Access violation";
	case ENOSPACE:  return "Disk full or allocation exceeded";
	case EBADOP:    return "Illegal TFTP operation";
	case EBADID:    return "Unknown transfer ID";
	case EEXISTS:   return "File already exists";
	case ENOUSER:   return "No such user";
	default:        return "Not defined";
	}
}

static int send_ERROR(ctrl_t *ctrl, int code, char *str)
{
	size_t hdrsz, avail, len;

	if (!str)
		str = tftp_strerror(code);

	memset(ctrl->buf, 0, ctrl->bufsz);

	/* Create error message */
	ctrl->th->th_opcode = htons(ERROR);
	ctrl->th->th_code   = htons(code);

	/* Copy through buf, th_msg is a [0] array that _FORTIFY_SOURCE
	 * sizes at one byte and aborts on. */
	hdrsz = (size_t)(ctrl->th->th_msg - ctrl->buf);
	avail = ctrl->bufsz - hdrsz;
	len   = strlen(str);
	if (len >= avail)
		len = avail - 1;
	memcpy(&ctrl->buf[hdrsz], str, len);
	ctrl->buf[hdrsz + len] = 0;
	DBG("ERR %d: %s", code, str);

	/* Error is ASCIIZ string, hence +1 */
	return do_send(ctrl, len + 1);
}

static int alloc_buf(ctrl_t *ctrl, size_t segsize)
{
	if (!ctrl) {
		errno = EINVAL;
		return 1;
	}

	ctrl->segsize = segsize;
	ctrl->bufsz   = sizeof(tftp_t) + ctrl->segsize;

	if (ctrl->buf)
		ctrl->buf = realloc(ctrl->buf, ctrl->bufsz);
	else
		ctrl->buf = malloc(ctrl->bufsz);

	if (!ctrl->buf)
		return 1;

	ctrl->th = (tftp_t *)ctrl->buf;

	return 0;
}

/*
 * Pop the next NUL terminated field off @buf, NULL when the remaining
 * bytes hold no complete one.  Keeps every read inside the packet we
 * were handed, however truncated or unterminated it is.
 */
static char *next_field(char **buf, size_t *len)
{
	char  *field = *buf;
	size_t field_len;

	field_len = strnlen(field, *len);
	if (field_len == *len)
		return NULL;	/* no NUL within the packet */

	*buf += field_len + 1;
	*len -= field_len + 1;

	return field;
}

/* Parse TFTP payload in WRQ/RRQ for filename and optional blksize+timeout */
static int parse_RWRQ(ctrl_t *ctrl, char *buf, size_t len)
{
	size_t segsize = 0;
	char *file, *opt;

	/* First opt is always filename */
	file = next_field(&buf, &len);
	if (!file || !file[0]) {
		send_ERROR(ctrl, EBADOP, "Malformed request");
		return 1;
	}

	/* Kept for the DATA log, until the next request or the session ends */
	free(ctrl->file);
	ctrl->file = strdup(file);
	if (!ctrl->file) {
		send_ERROR(ctrl, EUNDEF, NULL);
		return 1;
	}

	/* Then comes the mode, followed by any options */
	while ((opt = next_field(&buf, &len))) {
		char *val;

		if (strncasecmp(opt, "blksize", 7))
			continue;

		val = next_field(&buf, &len);
		if (!val)
			break;

		if (sscanf(val, "%zu", &segsize) != 1)
			segsize = 0;
		if (segsize < MIN_SEGSIZE)
			segsize = 0;	/* Ignore if too small for us. */
		else if (segsize > MAX_SEGSIZE)
			segsize = MAX_SEGSIZE;
	}

	/* alloc_buf() reallocates the buffer @buf points into, so it can
	 * only run once we are done walking the options. */
	if (segsize) {
		if (alloc_buf(ctrl, segsize)) {
			ERR(errno, "Failed reallocating TFTP buffer memory");
			send_ERROR(ctrl, EUNDEF, NULL);
			return 1;
		}

		DBG("Negotiated blksize %zd", segsize);
		setbit(&ctrl->tftp_options, 1);
	}

	if (!ctrl->tftp_options)
		return 0;

	return send_OACK(ctrl);
}

static int handle_RRQ(ctrl_t *ctrl)
{
	char *path;

	path = compose_path(ctrl, ctrl->file);
	if (!path) {
		ERR(errno, "%s: Invalid path to file %s", ctrl->clientaddr, ctrl->file);
		return send_ERROR(ctrl, ENOTFOUND, NULL);
	}

	ctrl->fp = fopen(path, "r");
	if (!ctrl->fp) {
		ERR(errno, "%s: Failed opening '%s'", ctrl->clientaddr, path);
		return send_ERROR(ctrl, ENOTFOUND, NULL);
	}

	/*
	 * With negotiated options the OACK has already been sent.  Per RFC
	 * 2347 we must wait for the client's ACK 0 before sending the first
	 * data block, otherwise the stream runs a block ahead of the ACKs.
	 */
	if (ctrl->tftp_options)
		return 1;

	return !send_DATA(ctrl, 0);
}

static int handle_WRQ(ctrl_t *ctrl)
{
	char *path;

	/*
	 * A WRQ while a transfer is already open is a retransmission: the
	 * client did not see our ACK/OACK.  Do NOT reopen the file, that
	 * leaks a descriptor (and truncates received data) on every retry,
	 * eventually exhausting file descriptors.  Issue #41.  The OACK was
	 * already resent by parse_RWRQ(), so only re-ACK plain transfers.
	 */
	if (ctrl->fp) {
		if (!ctrl->tftp_options)
			send_ACK(ctrl, 0);
		return 0;
	}

	path = compose_path(ctrl, ctrl->file);
	if (!path) {
		ERR(errno, "%s: Invalid path to file %s", ctrl->clientaddr, ctrl->file);
		return send_ERROR(ctrl, ENOTFOUND, NULL);
	}

	ctrl->offset = 1;	/* First expected block */
	ctrl->fp = fopen(path, "w");
	if (!ctrl->fp) {
		ERR(errno, "%s: Failed opening '%s'", ctrl->clientaddr, path);
		return send_ERROR(ctrl, ENOTFOUND, NULL);
	}

	if (ctrl->tftp_options)
		return 0;

	return send_ACK(ctrl, 0);
}

static int handle_DATA(ctrl_t *ctrl, size_t len)
{
	char errmsg[80];
	int block;

	if (!ctrl->fp)
		return !send_ERROR(ctrl, EBADOP, "No transfer in progress");

	block = ntohs(ctrl->th->th_block);
	if (block != ctrl->offset) {
		snprintf(errmsg, sizeof(errmsg), "Expected block %ld, "
			 "got DATA for block %d", ctrl->offset, block);
		return !send_ERROR(ctrl, EUNDEF, errmsg);
	}

	DBG("tftp block %d writing %zd bytes ...", ctrl->th->th_block, len);
	if (len != fwrite(ctrl->th->th_data, sizeof(char), len, ctrl->fp)) {
		snprintf(errmsg, sizeof(errmsg), "Failed writing file: %s",
			 strerror(errno));
		return !send_ERROR(ctrl, ENOSPACE, errmsg);
	}

	ctrl->offset++;
	if (send_ACK(ctrl, block) || len < ctrl->segsize)
		return 0;

	return 1;
}

/* TODO: Add support for ACK timeout and resend */
static int handle_ACK(ctrl_t *ctrl, int block)
{
	if (ctrl->fp) {
		long acked, last;

		if (feof(ctrl->fp)) {
			fclose(ctrl->fp);
			ctrl->fp = NULL;
			return 0;
		}

		/*
		 * Block numbers are only 16 bits and wrap after 65535, so map
		 * the acknowledged block back to its absolute position, using
		 * the last block we sent as reference.  If the client is behind
		 * the last block we sent, a DATA packet was lost; go back and
		 * resend from there instead of streaming past it.  Issues #44, #45.
		 */
		last  = ftell(ctrl->fp) / ctrl->segsize;
		acked = last - ((last - block) & 0xffff);
		DBG("ACK block %d (abs %ld), last sent %ld ...", block, acked, last);

		if (acked >= 1 && acked < last)
			return !send_DATA(ctrl, acked + 1);

		return !send_DATA(ctrl, 0);
	}

	return 0;
}

static void read_client_command(uev_t *w, void *arg, int events)
{
	int              active = 1;
	ctrl_t          *ctrl = (ctrl_t *)arg;
	ssize_t          len;
	size_t           hdrsz;
	uint16_t         port, op, block;
	struct sockaddr *addr = (struct sockaddr *)&ctrl->client_sa;
	socklen_t        addr_len = sizeof(ctrl->client_sa);

	/* Reset inactivity timer. */
	uev_timer_set(&ctrl->timeout_watcher, INACTIVITY_TIMER, 0);

	memset(ctrl->buf, 0, ctrl->bufsz);
	len = recvfrom(ctrl->sd, ctrl->buf, ctrl->bufsz, 0, addr, &addr_len);
	if (-1 == len) {
		if (errno != EINTR)
			ERR(errno, "Failed reading command/status from client");

		uev_exit(w->ctx);
		return;
	}

	convert_address(&ctrl->client_sa, ctrl->clientaddr, sizeof(ctrl->clientaddr));
	port   = ntohs(((struct sockaddr_in *)addr)->sin_port);
	op     = ntohs(ctrl->th->th_opcode);
	block  = ntohs(ctrl->th->th_block);

	/* The handlers measure their payload from the header, so a packet
	 * too short to hold one would underflow the subtractions below. */
	if (op == RRQ || op == WRQ)
		hdrsz = ctrl->th->th_stuff - ctrl->buf;
	else
		hdrsz = ctrl->th->th_data - ctrl->buf;

	if (len < (ssize_t)hdrsz) {
		DBG("tftp runt packet from %s:%d, %zd bytes, opcode %d",
		    ctrl->clientaddr, port, len, op);
		send_ERROR(ctrl, EBADOP, "Malformed packet");
		uev_exit(w->ctx);
		return;
	}

	switch (op) {
	case RRQ:
		len -= ctrl->th->th_stuff - ctrl->buf;
		if (parse_RWRQ(ctrl, ctrl->th->th_stuff, len)) {
			ERR(errno, "Failed parsing TFTP RRQ");
			active = 0;
			break;
		}
		LOG("tftp RRQ '%s' from %s:%d", ctrl->file, ctrl->clientaddr, port);
		active = handle_RRQ(ctrl);
		break;

	case WRQ:
		len -= ctrl->th->th_stuff - ctrl->buf;
		if (parse_RWRQ(ctrl, ctrl->th->th_stuff, len)) {
			ERR(errno, "Failed parsing TFTP WRQ");
			active = 0;
			break;
		}
		LOG("tftp WRQ '%s' from %s:%d", ctrl->file, ctrl->clientaddr, port);
		handle_WRQ(ctrl);
		break;

	case DATA:		/* Received data after WRQ */
		INFO("tftp DATA '%s' from %s:%d", ctrl->file, ctrl->clientaddr, port);
		len -= ctrl->th->th_data - ctrl->buf;
		active = handle_DATA(ctrl, len);
		break;

	case ERROR:
		DBG("tftp ERROR: %hd", ntohs(ctrl->th->th_code));
		active = 0;
		break;

	case ACK:		/* Sent for each DATA we send in a RRQ */
		DBG("tftp ACK, block # %hu", block);
		active = handle_ACK(ctrl, block);
		break;

	default:
		DBG("tftp opcode: %hd", op);
		DBG("tftp block#: %hu", block);
		break;
	}

	if (!active)
		uev_exit(w->ctx);
}

static void tftp_command(ctrl_t *ctrl)
{
	/* Default buffer and segment size */
	if (alloc_buf(ctrl, SEGSIZE)) {
		ERR(errno, "Failed allocating TFTP buffer memory");
		return;
	}

	uev_io_init(ctrl->ctx, &ctrl->io_watcher, read_client_command, ctrl, ctrl->sd, UEV_READ);
	uev_run(ctrl->ctx, 0);
}

int tftp_session(uev_ctx_t *ctx, int sd)
{
	int pid = 0;
	ctrl_t *ctrl;

	ctrl = new_session(ctx, sd, &pid);
	if (!ctrl)
		return pid;

	tftp_command(ctrl);

	exit(del_session(ctrl, 0));
}

/**
 * Local Variables:
 *  indent-tabs-mode: t
 *  c-file-style: "linux"
 * End:
 */

