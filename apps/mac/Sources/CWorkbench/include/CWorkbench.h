#ifndef FDE_WORKBENCH_H
#define FDE_WORKBENCH_H
#include <sys/types.h>
pid_t fde_spawn_pty(const char *executable, char *const argv[], char *const environment[], const char *cwd,
                  int *master_fd, unsigned short columns, unsigned short rows);
int fde_resize_pty(int fd, unsigned short columns, unsigned short rows);
// Starts a new process group with separate stdin/stdout/stderr pipes. Parent
// descriptors are CLOEXEC. Returns -1 and errno for pipe, cwd, or exec failure.
pid_t fde_spawn_pipes(const char *executable, char *const argv[], char *const environment[], const char *cwd,
                      int *input_fd, int *output_fd, int *error_fd);
#endif
