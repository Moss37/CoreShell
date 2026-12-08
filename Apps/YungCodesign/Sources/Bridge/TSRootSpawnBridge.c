#include "TSRootSpawnBridge.h"

#include <TargetConditionals.h>
#include <errno.h>
#include <fcntl.h>
#include <spawn.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

#if !TARGET_OS_SIMULATOR
#define POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE 1
extern int posix_spawnattr_set_persona_np(const posix_spawnattr_t *__restrict, uid_t, uint32_t);
extern int posix_spawnattr_set_persona_uid_np(const posix_spawnattr_t *__restrict, uid_t);
extern int posix_spawnattr_set_persona_gid_np(const posix_spawnattr_t *__restrict, uid_t);
#endif

static char *ts_read_all_fd(int fd) {
    size_t capacity = 4096;
    size_t length = 0;
    char *buffer = (char *)malloc(capacity);
    if (!buffer) return NULL;

    for (;;) {
        if (length + 1024 >= capacity) {
            capacity *= 2;
            char *resized = (char *)realloc(buffer, capacity);
            if (!resized) {
                free(buffer);
                return NULL;
            }
            buffer = resized;
        }
        ssize_t n = read(fd, buffer + length, capacity - length - 1);
        if (n <= 0) break;
        length += (size_t)n;
    }
    buffer[length] = '\0';
    return buffer;
}

int ts_spawn_root_helper(
    const char *helperPath,
    const char *const *argv,
    char **stdoutOut,
    char **stderrOut
) {
    if (!helperPath || !argv) return -200;

    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);

#if !TARGET_OS_SIMULATOR
    // 严格对齐 opa334/TrollStore Shared/TSUtil.m spawnRoot
    posix_spawnattr_set_persona_np(&attr, 99, POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE);
    posix_spawnattr_set_persona_uid_np(&attr, 0);
    posix_spawnattr_set_persona_gid_np(&attr, 0);
#endif

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);

    int outPipe[2] = {-1, -1};
    int errPipe[2] = {-1, -1};
    if (pipe(outPipe) == 0) {
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], STDOUT_FILENO);
        posix_spawn_file_actions_addclose(&actions, outPipe[0]);
    }
    if (pipe(errPipe) == 0) {
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], STDERR_FILENO);
        posix_spawn_file_actions_addclose(&actions, errPipe[0]);
    }

    pid_t pid = 0;
    int spawnStatus = posix_spawn(&pid, helperPath, &actions, &attr, (char *const *)argv, NULL);

    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&actions);

    if (outPipe[1] >= 0) close(outPipe[1]);
    if (errPipe[1] >= 0) close(errPipe[1]);

    if (spawnStatus != 0) {
        if (outPipe[0] >= 0) close(outPipe[0]);
        if (errPipe[0] >= 0) close(errPipe[0]);
        return spawnStatus;
    }

    if (stdoutOut && outPipe[0] >= 0) {
        *stdoutOut = ts_read_all_fd(outPipe[0]);
    }
    if (stderrOut && errPipe[0] >= 0) {
        *stderrOut = ts_read_all_fd(errPipe[0]);
    }
    if (outPipe[0] >= 0) close(outPipe[0]);
    if (errPipe[0] >= 0) close(errPipe[0]);

    int status = 0;
    do {
        if (waitpid(pid, &status, 0) == -1) {
            return -222;
        }
    } while (!WIFEXITED(status) && !WIFSIGNALED(status));

    return WEXITSTATUS(status);
}
