/*
 * ipv6forwarder_sys.h - the sockets of the user-space IPv6 forwarder.
 *
 * macOS pf rewrites the destination address of an IPv6 packet without
 * fixing the checksum of the transport, so the kernel throws the packet
 * away before it reaches the port of the gateway. The helper catches the
 * packet before the filter and puts a corrected copy into the gateway with
 * a utun interface. These are the two pieces that need the system headers
 * of a tunnel and of the packet filter; the packet itself is handled in
 * Swift, where it can be tried without root.
 */

#ifndef PROXIROUTE_IPV6FORWARDER_SYS_H
#define PROXIROUTE_IPV6FORWARDER_SYS_H

#include <stddef.h>
#include <stdint.h>

/*
 * Makes a utun interface and returns its descriptor, or -1 on an error.
 * The name of the interface is written into name as a C string.
 */
int proxiroute_utun_create(char *name, size_t name_size);

/*
 * Writes one packet of the given address family (AF_INET or AF_INET6) into
 * the kernel as a packet that arrived on the tunnel. The four-byte address
 * family header the tunnel wants is put in front here. Returns 0 when the
 * whole packet was written, -1 on an error.
 */
int proxiroute_utun_write_family(int fd, int family,
                                 const uint8_t *packet, size_t length);

/*
 * Writes one IPv6 packet into the kernel as a packet that arrived on the
 * tunnel. Kept for the IPv6 path; uses proxiroute_utun_write_family.
 */
int proxiroute_utun_write(int fd, const uint8_t *packet, size_t length);

/*
 * Opens the packet filter device on one interface and keeps the IPv4 and
 * IPv6 packets whose source address begins with the given prefix bytes.
 * A prefix length of zero turns that family off. The read length is the
 * exact size a read() of the device needs.
 *
 * Returns the descriptor, or -1 on an error.
 */
int proxiroute_bpf_open(const char *interface,
                        const uint8_t *source_prefix_v4, int prefix_length_v4,
                        const uint8_t *source_prefix_v6, int prefix_length_v6,
                        uint32_t *read_length);

/*
 * Returns the next captured Ethernet frame in frame, with its length in
 * frame_length. Returns 1 for a frame, 0 when there is none in the moment
 * (about two tenths of a second of waiting), and -1 on an error.
 */
int proxiroute_bpf_read_packet(int fd, uint32_t read_length,
                               uint8_t *frame, uint32_t frame_capacity,
                               uint32_t *frame_length);

#endif /* PROXIROUTE_IPV6FORWARDER_SYS_H */
