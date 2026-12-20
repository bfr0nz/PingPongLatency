#pragma once
typedef struct Probe Probe;
Probe *probe_create(void);
void probe_destroy(Probe *p);
// Returns milliseconds, or a negative value and a static diagnostic.
double probe_run(Probe *p, const char *host, const char **error);
