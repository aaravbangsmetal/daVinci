#ifndef DAVINCI_CLIENT_H
#define DAVINCI_CLIENT_H

#ifdef __cplusplus
extern "C" {
#endif

/* The client library's version as a NUL-terminated string owned by the
   library. P0.3 uses it to prove the Swift app reached a Zig symbol. */
const char *davinci_client_version(void);

#ifdef __cplusplus
}
#endif

#endif
