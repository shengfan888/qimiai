#include "CWorkbench.h"
#include <util.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <fcntl.h>
#include <errno.h>
#include <signal.h>
#include <sys/wait.h>

pid_t fde_spawn_pty(const char *executable, char *const argv[], char *const environment[], const char *cwd,
                  int *master_fd, unsigned short columns, unsigned short rows) {
    // The child calls only async-signal-safe functions before exec. No Swift code
    // runs after fork. A close-on-exec pipe reports chdir/exec failure to the parent.
    int status_pipe[2];
    if (pipe(status_pipe) != 0) return -1;
    fcntl(status_pipe[0], F_SETFD, FD_CLOEXEC);
    fcntl(status_pipe[1], F_SETFD, FD_CLOEXEC);
    long max_fd = sysconf(_SC_OPEN_MAX);
    struct winsize size = {.ws_row = rows, .ws_col = columns};
    pid_t pid = forkpty(master_fd, NULL, NULL, &size);
    if (pid == 0) {
        close(status_pipe[0]);
        for (int fd = 3; fd < max_fd; fd++) if (fd != status_pipe[1]) close(fd);
        if (cwd != NULL && chdir(cwd) != 0) {
            int e = errno; (void)write(status_pipe[1], &e, sizeof(e)); _exit(126);
        }
        // Do not inherit credentials or V42_* overrides from the parent process.
        execve(executable, argv, environment);
        int e = errno; (void)write(status_pipe[1], &e, sizeof(e)); _exit(127);
    }
    int fork_error = errno;
    close(status_pipe[1]);
    if (pid < 0) { close(status_pipe[0]); errno = fork_error; return -1; }
    int child_error = 0; ssize_t n;
    do { n = read(status_pipe[0], &child_error, sizeof(child_error)); } while (n < 0 && errno == EINTR);
    close(status_pipe[0]);
    if (n > 0) {
        close(*master_fd); (void)waitpid(pid, NULL, 0); errno = child_error; return -1;
    }
    fcntl(*master_fd, F_SETFD, FD_CLOEXEC);
    return pid;
}
int fde_resize_pty(int fd, unsigned short columns, unsigned short rows) {
    struct winsize size = {.ws_row = rows, .ws_col = columns};
    return ioctl(fd, TIOCSWINSZ, &size);
}

static int fde_cloexec_pipe(int descriptors[2]) {
    if (pipe(descriptors) != 0) return -1;
    for (int i = 0; i < 2; i++) {
        // Keep pipe endpoints away from standard descriptors even when the host
        // started with a closed stdin/stdout/stderr.
        if (descriptors[i] < 3) {
            int replacement = fcntl(descriptors[i], F_DUPFD_CLOEXEC, 3);
            if (replacement < 0) goto failure;
            close(descriptors[i]);
            descriptors[i] = replacement;
        } else if (fcntl(descriptors[i], F_SETFD, FD_CLOEXEC) < 0) {
            goto failure;
        }
    }
    return 0;
failure:;
    int saved = errno;
    close(descriptors[0]); close(descriptors[1]);
    descriptors[0] = descriptors[1] = -1;
    errno = saved;
    return -1;
}

static void fde_pipe_child_failure(int descriptor, int error) {
    const char *bytes = (const char *)&error;
    size_t remaining = sizeof(error);
    while (remaining > 0) {
        ssize_t count = write(descriptor, bytes, remaining);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) break;
        bytes += count;
        remaining -= (size_t)count;
    }
    _exit(127);
}

pid_t fde_spawn_pipes(const char *executable, char *const argv[], char *const environment[], const char *cwd,
                      int *input_fd, int *output_fd, int *error_fd) {
    int pipes[4][2] = {{-1, -1}, {-1, -1}, {-1, -1}, {-1, -1}};
    *input_fd = *output_fd = *error_fd = -1;
    for (int i = 0; i < 4; i++) {
        if (fde_cloexec_pipe(pipes[i]) != 0) {
            int saved = errno;
            for (int j = 0; j < i; j++) { close(pipes[j][0]); close(pipes[j][1]); }
            errno = saved;
            return -1;
        }
    }
    long max_fd = sysconf(_SC_OPEN_MAX);
    if (max_fd < 0) {
        int saved = errno ? errno : EINVAL;
        for (int i = 0; i < 4; i++) { close(pipes[i][0]); close(pipes[i][1]); }
        errno = saved;
        return -1;
    }
    pid_t pid = fork();
    if (pid == 0) {
        // Only async-signal-safe C operations run in the forked child. Never
        // execute Swift/Foundation, a shell wrapper, or inherited host handles.
        if (setpgid(0, 0) != 0) fde_pipe_child_failure(pipes[3][1], errno);
        struct sigaction action = {.sa_handler = SIG_DFL};
        sigemptyset(&action.sa_mask);
        const int signals[] = {SIGTERM, SIGINT, SIGHUP, SIGQUIT, SIGPIPE, SIGCHLD};
        for (unsigned int i = 0; i < sizeof(signals) / sizeof(signals[0]); i++) {
            if (sigaction(signals[i], &action, NULL) != 0) fde_pipe_child_failure(pipes[3][1], errno);
        }
        sigset_t mask;
        sigemptyset(&mask);
        if (sigprocmask(SIG_SETMASK, &mask, NULL) != 0) fde_pipe_child_failure(pipes[3][1], errno);
        if (chdir(cwd) != 0) fde_pipe_child_failure(pipes[3][1], errno);
        if (dup2(pipes[0][0], STDIN_FILENO) < 0 || dup2(pipes[1][1], STDOUT_FILENO) < 0 ||
            dup2(pipes[2][1], STDERR_FILENO) < 0) fde_pipe_child_failure(pipes[3][1], errno);
        for (int fd = 3; fd < max_fd; fd++) if (fd != pipes[3][1]) close(fd);
        execve(executable, argv, environment);
        fde_pipe_child_failure(pipes[3][1], errno);
    }
    int saved = errno;
    if (pid < 0) {
        for (int i = 0; i < 4; i++) { close(pipes[i][0]); close(pipes[i][1]); }
        errno = saved;
        return -1;
    }
    close(pipes[0][0]); close(pipes[1][1]); close(pipes[2][1]); close(pipes[3][1]);
    int child_error = 0;
    size_t received = 0;
    while (received < sizeof(child_error)) {
        ssize_t count = read(pipes[3][0], (char *)&child_error + received, sizeof(child_error) - received);
        if (count < 0 && errno == EINTR) continue;
        if (count < 0) { child_error = errno; received = sizeof(child_error); break; }
        if (count == 0) break; // CLOEXEC closes this pipe only after successful exec.
        received += (size_t)count;
    }
    close(pipes[3][0]);
    if (received != 0) {
        saved = received == sizeof(child_error) && child_error > 0 ? child_error : EIO;
        // No descendant can be launched before exec; startup failure owns only pid.
        (void)kill(pid, SIGKILL);
        while (waitpid(pid, NULL, 0) < 0 && errno == EINTR) {}
        close(pipes[0][1]); close(pipes[1][0]); close(pipes[2][0]);
        errno = saved;
        return -1;
    }
    *input_fd = pipes[0][1]; *output_fd = pipes[1][0]; *error_fd = pipes[2][0];
    return pid;
}
