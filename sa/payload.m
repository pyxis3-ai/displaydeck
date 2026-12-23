#include <Foundation/Foundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <pthread.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdbool.h>
#include <errno.h>

#include "protocol.h"

extern int     SLSMainConnectionID(void);
extern CGError SLSSetWindowAlpha(int cid, uint32_t wid, float alpha);
extern CGError SLSSetWindowBackgroundBlurRadius(int cid, uint32_t wid, int radius);
extern CGError SLSSetWindowLevel(int cid, uint32_t wid, int level);

static int daemon_sockfd;

static void handle_message(const DDSAMessage *m) {
    if (m->length != DD_SA_MESSAGE_LENGTH || !m->window) return;
    int cid = SLSMainConnectionID();
    switch ((DDSAOpcode)m->opcode) {
        case DDSAWindowAlpha: SLSSetWindowAlpha(cid, m->window, m->alpha); break;
        case DDSAWindowBlur:  SLSSetWindowBackgroundBlurRadius(cid, m->window, m->blurRadius); break;
        case DDSAWindowLevel: SLSSetWindowLevel(cid, m->window, m->level); break;
    }
}

static void *serve(void *unused) {
    (void)unused;
    for (;;) {
        int sockfd = accept(daemon_sockfd, NULL, 0);
        if (sockfd == -1) {
            if (errno == EINTR || errno == ECONNABORTED) continue;
            NSLog(@"[displaydeck-sa] stopped listening: %s", strerror(errno));
            close(daemon_sockfd);
            return NULL;
        }
        struct timeval limit = { .tv_sec = 1 };
        setsockopt(sockfd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof limit);
        DDSAMessage message;
        if (recv(sockfd, &message, sizeof message, MSG_WAITALL) == sizeof message) handle_message(&message);
        close(sockfd);
    }
}

static bool start_daemon(const char *socket_path) {
    struct sockaddr_un addr;
    addr.sun_family = AF_UNIX;
    snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", socket_path);
    unlink(socket_path);

    if ((daemon_sockfd = socket(AF_UNIX, SOCK_STREAM, 0)) == -1) return false;
    if (bind(daemon_sockfd, (struct sockaddr *)&addr, sizeof(addr)) == -1) return false;
    if (chmod(socket_path, 0600) != 0) return false;
    if (listen(daemon_sockfd, SOMAXCONN) == -1) return false;

    pthread_t thread;
    return pthread_create(&thread, NULL, &serve, NULL) == 0;
}

__attribute__((constructor))
static void load_payload(void) {
    NSLog(@"[displaydeck-sa] payload loaded into pid %d", getpid());
    const char *user = getenv("USER");
    if (!user) {
        NSLog(@"[displaydeck-sa] no USER in env; abort");
        return;
    }
    char socket_file[255];
    snprintf(socket_file, sizeof(socket_file), DD_SA_SOCKET_PATH_FORMAT, user);
    if (start_daemon(socket_file)) {
        NSLog(@"[displaydeck-sa] listening on %s", socket_file);
    } else {
        NSLog(@"[displaydeck-sa] failed to start daemon");
    }
}
