#include "Echo.h"
#include <arpa/inet.h>
#include <netdb.h>
#include <netinet/ip.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

// Owned by one monitor loop. Refresh DNS periodically and on network errors.
struct Probe {
  int fd, family;
  uint64_t expires;
  uint16_t seq;
};

static uint64_t now(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC); }

Probe *probe_create(void) {
  Probe *p = calloc(1, sizeof(Probe));
  if (p)
    p->fd = -1;
  return p;
}

static void reset(Probe *p) {
  if (p->fd >= 0)
    close(p->fd);
  p->fd = -1;
}

void probe_destroy(Probe *p) {
  reset(p);
  free(p);
}

static int resolve(Probe *p, const char *host, const char **error) {
  reset(p);
  struct addrinfo hints = {.ai_socktype = SOCK_DGRAM}, *list;
  if (getaddrinfo(host, NULL, &hints, &list)) {
    *error = "Could not resolve address";
    return -1;
  }
  for (struct addrinfo *a = list; a; a = a->ai_next) {
    p->family = a->ai_family;
    int proto = p->family == AF_INET ? IPPROTO_ICMP : IPPROTO_ICMPV6;
    p->fd = socket(p->family, SOCK_DGRAM, proto);
    if (p->fd < 0)
      continue;
    if (!connect(p->fd, a->ai_addr, a->ai_addrlen))
      break;
    reset(p);
  }
  freeaddrinfo(list);
  p->expires = now() + 60000000000ULL;
  if (p->fd < 0)
    *error = "Cannot open route to target";
  return p->fd;
}

static uint16_t checksum(const unsigned char *bytes, size_t len) {
  unsigned sum = 0;
  for (size_t i = 0; i < len; i += 2)
    sum += (bytes[i] << 8) | bytes[i + 1];
  while (sum >> 16)
    sum = (sum & 65535) + (sum >> 16);
  return ~sum;
}

double probe_run(Probe *p, const char *host, const char **error) {
  if ((p->fd < 0 || now() >= p->expires) && resolve(p, host, error) < 0)
    return -1;
  int v4 = p->family == AF_INET;
  unsigned char request[64] = {v4 ? 8 : 128};
  arc4random_buf(request + 4, 2);
  ++p->seq;
  request[6] = p->seq >> 8;
  request[7] = p->seq;
  // Darwin can rewrite the identifier. Match the random payload and sequence.
  arc4random_buf(request + 8, 56);
  if (v4) {
    uint16_t sum = checksum(request, sizeof request);
    request[2] = sum >> 8;
    request[3] = sum;
  }
  uint64_t start = now();
  if (send(p->fd, request, sizeof request, 0) < 0) {
    reset(p);
    *error = "Could not send echo request";
    return -1;
  }
  struct pollfd f = {.fd = p->fd, .events = POLLIN};
  for (;;) {
    int64_t remaining = (int64_t)(start + 1000000000ULL) - (int64_t)now();
    if (remaining <= 0)
      break;
    int ready = poll(&f, 1, (int)((remaining + 999999) / 1000000));
    if (!ready)
      break;
    unsigned char reply[256];
    ssize_t n = ready < 0 ? -1 : recv(p->fd, reply, sizeof reply, MSG_DONTWAIT);
    uint64_t elapsed = now() - start;
    if (n < 0) {
      reset(p);
      *error = "Could not receive echo reply";
      return -1;
    }
    // IPv4 includes the variable-length IP header. IPv6 starts at ICMP.
    if (n < 64)
      continue;
    size_t offset = v4 ? (reply[0] & 15) * 4 : 0;
    if (n == offset + sizeof request && reply[offset] == (v4 ? 0 : 129) &&
        reply[offset + 1] == 0 && !memcmp(reply + offset + 6, request + 6, 58))
      return elapsed / 1e6;
  }
  *error = "No reply within 1 second";
  return -1;
}
