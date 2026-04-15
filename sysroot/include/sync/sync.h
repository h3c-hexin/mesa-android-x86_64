#ifndef __SYNC_H
#define __SYNC_H
#include <errno.h>
#include <sys/ioctl.h>
#include <poll.h>
#ifdef __cplusplus
extern "C" {
#endif
static inline int sync_wait(int fd, int timeout) {
    struct pollfd fds = {fd, POLLIN, 0};
    int ret;
    if (fd < 0) return 0;
    do {
        ret = poll(&fds, 1, timeout);
    } while (ret == -1 && (errno == EINTR || errno == EAGAIN));
    if (ret > 0 && (fds.revents & (POLLERR | POLLNVAL)))
        return -1;
    return ret == 1 ? 0 : -1;
}
#ifdef __cplusplus
}
#endif
#endif
