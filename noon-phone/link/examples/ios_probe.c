// PH6: a phone stand-in. Dials the Mac by ID and times 1-byte echoes.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "noon_link.h"
static double now_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }
static int cmp(const void *a, const void *b) { double x = *(const double *)a, y = *(const double *)b; return x < y ? -1 : x > y; }
int main(int argc, char **argv) {
  if (argc < 3) { fprintf(stderr, "usage: probe MAC_ID RELAY_URL [ROOT_DER_FILE]\n"); return 2; }
  uint8_t key[32]; FILE *r = fopen("/dev/urandom", "rb"); fread(key, 1, 32, r); fclose(r);
  uint8_t der[8192]; size_t der_len = 0;
  if (argc > 3) { FILE *f = fopen(argv[3], "rb"); if (!f) { perror("root"); return 2; } der_len = fread(der, 1, sizeof der, f); fclose(f); }
  char id[128]; noon_link_public_id(key, id, sizeof id);
  double t0 = now_ms();
  NoonLink *link = noon_link_bind(key, argv[2], der_len ? der : NULL, der_len, 0);
  if (!link) { fprintf(stderr, "bind: %s\n", noon_link_last_error()); return 1; }
  const NoonLinkConn *c = noon_link_connect(link, argv[1], argv[2], "", 20000);
  if (!c) { fprintf(stderr, "connect: %s\n", noon_link_last_error()); return 1; }
  uint8_t b = 'x';
  if (noon_link_write(c, &b, 1) != 1 || noon_link_read(c, &b, 1) != 1) { fprintf(stderr, "echo: %s\n", noon_link_last_error()); return 1; }
  double cold = now_ms() - t0;
  enum { N = 300 }; double t[N];
  for (int i = 0; i < N; i++) { uint8_t s = (uint8_t)i, g = 0; double a = now_ms();
    if (noon_link_write(c, &s, 1) != 1 || noon_link_read(c, &g, 1) != 1 || g != s) { fprintf(stderr, "echo %d: %s\n", i, noon_link_last_error()); return 1; }
    t[i] = now_ms() - a; }
  qsort(t, N, sizeof t[0], cmp);
  printf("phone %s: cold connect+echo %.0f ms, route %d, echo p50 %.2f ms p95 %.2f ms max %.2f ms over %d\n", id, cold, noon_link_route(c), t[N/2], t[N*95/100], t[N-1], N);
  noon_link_conn_shutdown(c); noon_link_conn_free(c); noon_link_free(link);
  return 0;
}
