/*
 * ipv6forwarder_sys.c - the utun and BPF sockets of the IPv6 forwarder.
 */

#include "ipv6forwarder_sys.h"

#include <errno.h>
#include <fcntl.h>
#include <net/bpf.h>
#include <net/if.h>
#include <net/if_utun.h>
#include <netinet/in.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/kern_control.h>
#include <sys/socket.h>
#include <sys/sys_domain.h>
#include <sys/types.h>
#include <sys/uio.h>
#include <unistd.h>

int proxiroute_utun_create(char *name, size_t name_size) {
    if (name == NULL || name_size == 0) {
        errno = EINVAL;
        return -1;
    }
    int fd = socket(PF_SYSTEM, SOCK_DGRAM, SYSPROTO_CONTROL);
    if (fd < 0) {
        return -1;
    }
    struct ctl_info info;
    memset(&info, 0, sizeof(info));
    strlcpy(info.ctl_name, UTUN_CONTROL_NAME, sizeof(info.ctl_name));
    if (ioctl(fd, CTLIOCGINFO, &info) < 0) {
        int saved = errno;
        close(fd);
        errno = saved;
        return -1;
    }
    struct sockaddr_ctl addr;
    memset(&addr, 0, sizeof(addr));
    addr.sc_len = sizeof(addr);
    addr.sc_family = AF_SYSTEM;
    addr.ss_sysaddr = AF_SYS_CONTROL;
    addr.sc_id = info.ctl_id;
    addr.sc_unit = 0;
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        int saved = errno;
        close(fd);
        errno = saved;
        return -1;
    }
    if (name_size > IFNAMSIZ) {
        name_size = IFNAMSIZ;
    }
    socklen_t length = (socklen_t)name_size;
    memset(name, 0, name_size);
    if (getsockopt(fd, SYSPROTO_CONTROL, UTUN_OPT_IFNAME, name, &length) < 0) {
        int saved = errno;
        close(fd);
        errno = saved;
        return -1;
    }
    return fd;
}

int proxiroute_utun_write_family(int fd, int family,
                                 const uint8_t *packet, size_t length) {
    if (fd < 0 || packet == NULL || length == 0 ||
        (family != AF_INET && family != AF_INET6)) {
        errno = EINVAL;
        return -1;
    }
    uint8_t header[4] = { 0, 0, 0, (uint8_t)family };
    struct iovec parts[2];
    parts[0].iov_base = header;
    parts[0].iov_len = sizeof(header);
    parts[1].iov_base = (void *)packet;
    parts[1].iov_len = length;
    ssize_t written;
    do {
        written = writev(fd, parts, 2);
    } while (written < 0 && errno == EINTR);
    if (written < 0) {
        return -1;
    }
    if ((size_t)written != sizeof(header) + length) {
        errno = EIO;
        return -1;
    }
    return 0;
}

int proxiroute_utun_write(int fd, const uint8_t *packet, size_t length) {
    return proxiroute_utun_write_family(fd, AF_INET6, packet, length);
}

static struct bpf_insn bpf_instruction(unsigned short code, unsigned char jt,
                                       unsigned char jf, unsigned int k) {
    struct bpf_insn instruction;
    instruction.code = code;
    instruction.jt = jt;
    instruction.jf = jf;
    instruction.k = k;
    return instruction;
}

static uint8_t *readBuffer = NULL;
static uint32_t readBufferLength = 0;
static size_t readFilled = 0;
static size_t readOffset = 0;

static void forgetReadBuffer(void) {
    free(readBuffer);
    readBuffer = NULL;
    readBufferLength = 0;
    readFilled = 0;
    readOffset = 0;
}

int proxiroute_bpf_open(const char *interface,
                        const uint8_t *source_prefix_v4, int prefix_length_v4,
                        const uint8_t *source_prefix_v6, int prefix_length_v6,
                        uint32_t *read_length) {
    if (interface == NULL || read_length == NULL ||
        prefix_length_v4 < 0 || prefix_length_v4 > 4 ||
        prefix_length_v6 < 0 || prefix_length_v6 > 16 ||
        (prefix_length_v4 > 0 && source_prefix_v4 == NULL) ||
        (prefix_length_v6 > 0 && source_prefix_v6 == NULL) ||
        (prefix_length_v4 == 0 && prefix_length_v6 == 0)) {
        errno = EINVAL;
        return -1;
    }
    int fd = -1;
    for (int index = 0; index < 256; index++) {
        char path[32];
        snprintf(path, sizeof(path), "/dev/bpf%d", index);
        fd = open(path, O_RDWR);
        if (fd >= 0) {
            break;
        }
    }
    if (fd < 0) {
        return -1;
    }

    u_int buffer_length = 256 * 1024;
    if (ioctl(fd, BIOCSBLEN, &buffer_length) < 0) {
        /* the closest length the kernel allows is still usable */
    }

    struct ifreq request;
    memset(&request, 0, sizeof(request));
    strlcpy(request.ifr_name, interface, sizeof(request.ifr_name));
    if (ioctl(fd, BIOCSETIF, &request) < 0) {
        int saved = errno;
        close(fd);
        errno = saved;
        return -1;
    }

    u_int one = 1;
    u_int zero = 0;
    if (ioctl(fd, BIOCIMMEDIATE, &one) < 0 ||
        ioctl(fd, BIOCSSEESENT, &zero) < 0) {
        int saved = errno;
        close(fd);
        errno = saved;
        return -1;
    }
    /* EtherType 0x0800 or 0x86dd, then the source address prefix of the
     * family. The source of an IPv4 frame starts at 14 + 12 = 26 and the
     * source of an IPv6 frame at 14 + 8 = 22. */
    int v4_start = 3;
    int v4_instructions = prefix_length_v4 > 0 ? (2 * prefix_length_v4 + 1) : 0;
    int v6_start = v4_start + v4_instructions;
    int v6_instructions = prefix_length_v6 > 0 ? (2 * prefix_length_v6) : 0;
    int accept = v6_start + v6_instructions;
    int drop = accept + 1;
    int count = drop + 1;
    struct bpf_insn *program = calloc((size_t)count, sizeof(struct bpf_insn));
    if (program == NULL) {
        int saved = errno;
        close(fd);
        errno = saved;
        return -1;
    }
    program[0] = bpf_instruction(BPF_LD | BPF_H | BPF_ABS, 0, 0, 12);
    program[1] = bpf_instruction(BPF_JMP | BPF_JEQ | BPF_K,
                                 (unsigned char)(prefix_length_v4 > 0 ? (v4_start - 2) : (drop - 2)),
                                 0, 0x0800);
    program[2] = bpf_instruction(BPF_JMP | BPF_JEQ | BPF_K,
                                 (unsigned char)(prefix_length_v6 > 0 ? (v6_start - 3) : (drop - 3)),
                                 (unsigned char)(drop - 3), 0x86dd);
    if (prefix_length_v4 > 0) {
        int index = v4_start;
        for (int byte = 0; byte < prefix_length_v4; byte++) {
            program[index] =
                bpf_instruction(BPF_LD | BPF_B | BPF_ABS, 0, 0, (unsigned int)(26 + byte));
            program[index + 1] =
                bpf_instruction(BPF_JMP | BPF_JEQ | BPF_K, 0,
                                (unsigned char)(drop - (index + 2)),
                                source_prefix_v4[byte]);
            index += 2;
        }
        program[index] = bpf_instruction(BPF_JMP | BPF_JA, 0, 0,
                                         (unsigned int)(accept - (index + 1)));
    }
    if (prefix_length_v6 > 0) {
        int index = v6_start;
        for (int byte = 0; byte < prefix_length_v6; byte++) {
            program[index] =
                bpf_instruction(BPF_LD | BPF_B | BPF_ABS, 0, 0, (unsigned int)(22 + byte));
            program[index + 1] =
                bpf_instruction(BPF_JMP | BPF_JEQ | BPF_K, 0,
                                (unsigned char)(drop - (index + 2)),
                                source_prefix_v6[byte]);
            index += 2;
        }
    }
    program[accept] = bpf_instruction(BPF_RET | BPF_K, 0, 0, 65535);
    program[drop] = bpf_instruction(BPF_RET | BPF_K, 0, 0, 0);

    struct bpf_program filter;
    filter.bf_len = (u_int)count;
    filter.bf_insns = program;
    int set_result = ioctl(fd, BIOCSETF, &filter);
    int saved = errno;
    free(program);
    if (set_result < 0) {
        close(fd);
        errno = saved;
        return -1;
    }

    u_int actual = 0;
    if (ioctl(fd, BIOCGBLEN, &actual) < 0 || actual == 0) {
        saved = errno;
        close(fd);
        errno = saved;
        return -1;
    }
    *read_length = (uint32_t)actual;
    forgetReadBuffer();
    return fd;
}

int proxiroute_bpf_read_packet(int fd, uint32_t read_length,
                               uint8_t *frame, uint32_t frame_capacity,
                               uint32_t *frame_length) {
    if (fd < 0 || frame == NULL || frame_length == NULL || read_length == 0) {
        errno = EINVAL;
        return -1;
    }
    if (readBuffer == NULL || readBufferLength != read_length) {
        forgetReadBuffer();
        readBuffer = malloc(read_length);
        if (readBuffer == NULL) {
            return -1;
        }
        readBufferLength = read_length;
    }

    for (;;) {
        if (readOffset + sizeof(struct bpf_hdr) <= readFilled) {
            struct bpf_hdr *header =
                (struct bpf_hdr *)(void *)(readBuffer + readOffset);
            size_t total = (size_t)header->bh_hdrlen + header->bh_caplen;
            if (readOffset + total <= readFilled) {
                uint32_t length = header->bh_caplen;
                if (length > frame_capacity) {
                    length = frame_capacity;
                }
                memcpy(frame, readBuffer + readOffset + header->bh_hdrlen, length);
                *frame_length = length;
                size_t step = total;
                step = (step + 3) & ~(size_t)3;
                readOffset += step;
                return 1;
            }
            readOffset = readFilled = 0;
        }

        struct pollfd waiting;
        waiting.fd = fd;
        waiting.events = POLLIN;
        waiting.revents = 0;
        int ready = poll(&waiting, 1, 200);
        if (ready == 0) {
            return 0;
        }
        if (ready < 0) {
            if (errno == EINTR) {
                continue;
            }
            return -1;
        }
        ssize_t count = read(fd, readBuffer, read_length);
        if (count < 0) {
            if (errno == EINTR || errno == EAGAIN) {
                return 0;
            }
            return -1;
        }
        if (count == 0) {
            return 0;
        }
        readOffset = 0;
        readFilled = (size_t)count;
    }
}
