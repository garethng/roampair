#include "UTunShim.h"

#include <errno.h>
#include <arpa/inet.h>
#include <net/if.h>
#include <net/if_utun.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/kern_control.h>
#include <sys/socket.h>
#include <sys/sys_domain.h>
#include <sys/uio.h>
#include <unistd.h>

int db_utun_open(char *name, size_t name_length) {
    int fd = socket(PF_SYSTEM, SOCK_DGRAM, SYSPROTO_CONTROL);
    if (fd < 0) return -1;

    struct ctl_info info;
    memset(&info, 0, sizeof(info));
    strlcpy(info.ctl_name, UTUN_CONTROL_NAME, sizeof(info.ctl_name));
    if (ioctl(fd, CTLIOCGINFO, &info) < 0) {
        close(fd);
        return -1;
    }

    struct sockaddr_ctl address;
    memset(&address, 0, sizeof(address));
    address.sc_len = sizeof(address);
    address.sc_family = AF_SYSTEM;
    address.ss_sysaddr = AF_SYS_CONTROL;
    address.sc_id = info.ctl_id;
    address.sc_unit = 0;
    if (connect(fd, (struct sockaddr *)&address, sizeof(address)) < 0) {
        close(fd);
        return -1;
    }

    socklen_t length = (socklen_t)name_length;
    if (getsockopt(fd, SYSPROTO_CONTROL, UTUN_OPT_IFNAME, name, &length) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

ssize_t db_utun_read(int fd, void *buffer, size_t length) {
    unsigned char framed[65540];
    if (length > 65536) length = 65536;
    ssize_t count = read(fd, framed, length + 4);
    if (count <= 4) return count < 0 ? count : 0;
    memcpy(buffer, framed + 4, (size_t)count - 4);
    return count - 4;
}

ssize_t db_utun_write(int fd, const void *packet, size_t length) {
    if (length == 0 || length > 65536) {
        errno = EINVAL;
        return -1;
    }
    const unsigned char *bytes = packet;
    uint32_t family = bytes[0] >> 4 == 4 ? htonl(AF_INET) : htonl(AF_INET6);
    struct iovec vectors[2] = {
        {.iov_base = &family, .iov_len = sizeof(family)},
        {.iov_base = (void *)packet, .iov_len = length},
    };
    ssize_t count = writev(fd, vectors, 2);
    return count < 0 ? count : count - 4;
}
