// Give sudo one private terminal ticket per operation while leaving the
// application's review and result pipes untouched.
#include <errno.h>
#include <poll.h>
#include <stdlib.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <unistd.h>
#include <util.h>

int main(int argc, char **argv) {
    int master, slave;
    if (argc < 2 || openpty(&master, &slave, NULL, NULL, NULL) < 0) return 1;
    pid_t child = fork();
    if (child < 0) return 1;
    if (child == 0) {
        close(master);
        if (setsid() < 0 || ioctl(slave, TIOCSCTTY, 0) < 0) _exit(1);
        close(slave);
        execv(argv[1], argv + 1);
        _exit(1);
    }
    // Keep a reference to the slave until waitpid reaps the operation. On
    // Darwin, the last close drops its controlling tty even while the master
    // is open. sudo then scopes credentials to the parent PID and a nested
    // file operation cannot use the password just entered for this session.
    // Some tools write progress directly to /dev/tty. Drain it so it cannot
    // block the child. On cancellation closing the master hangs up the session.
    struct pollfd terminal = { .fd = master, .events = POLLIN };
    int status;
    for (;;) {
        pid_t finished = waitpid(child, &status, WNOHANG);
        if (finished == child) break;
        if (finished < 0 && errno != EINTR) return 1;
        if (poll(&terminal, 1, 100) > 0) {
            if (terminal.revents & POLLIN) {
                char buffer[4096];
                (void)read(master, buffer, sizeof(buffer));
            }
            if (terminal.revents & (POLLHUP | POLLERR)) terminal.fd = -1;
        }
    }
    close(slave);
    close(master);
    return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}
