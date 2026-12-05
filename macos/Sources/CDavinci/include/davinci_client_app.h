#ifndef DAVINCI_CLIENT_APP_H
#define DAVINCI_CLIENT_APP_H

/*
 * App-local additions to the shared client ABI. The repository contract in
 * include/davinci_client.h stays the single source of truth for the streaming
 * API. These calls expose the control response and connection state that the
 * Swift host needs to create the first pane and choose a real failure overlay.
 */
#include <stddef.h>
#include <stdint.h>

#include "davinci_client.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Copies the raw RESPONSE payload stored by the last davinci_client_request.
 * Pass a NULL buffer to query the byte length in *out_len. */
davinci_status davinci_client_response(davinci_client *client,
                                       uint8_t *buffer,
                                       size_t capacity,
                                       size_t *out_len);

/* 0 connecting, 1 ready with a matching engine, 2 ready with a different
 * engine, 3 failed or closed. */
uint8_t davinci_client_connection_state(davinci_client *client);

/* Connects to a remote daemon through the system SSH client and the
 * `davincid bridge` command. `destination` is one `user@host` argument, never
 * a shell command; `port` is 0 to use the user's SSH config. Control requests
 * and the terminal stream both use this destination. Host-key and auth
 * handling stay inside the SSH transport. */
davinci_status davinci_client_connect_remote(davinci_client *client,
                                             const char *destination,
                                             uint16_t port);

#ifdef __cplusplus
}
#endif

#endif /* DAVINCI_CLIENT_APP_H */
