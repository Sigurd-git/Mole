// A private controlling terminal scopes sudo's ticket to this single job.
// The review protocol and command output still use their original pipes.
#include <errno.h>
#include <signal.h>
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
    if (!child) {
        close(master);
        if (setsid() < 0 || ioctl(slave, TIOCSCTTY, 0) < 0) _exit(1);
        close(slave);
        execv(argv[1], argv + 1);
        _exit(1);
    }
    close(slave);
    // On cancellation the master closes with this supervisor, sending SIGHUP
    // to the foreground session. The CLI retains its normal cleanup handlers.
    int status;
    while (waitpid(child, &status, 0) < 0) if (errno != EINTR) return 1;
    close(master);
    return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}
