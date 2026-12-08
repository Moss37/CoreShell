#ifndef TSRootSpawnBridge_h
#define TSRootSpawnBridge_h

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// 使用与 TrollStore `TSUtil.m` 完全一致的 root persona (uid=0, gid=0, persona=99) 启动 trollstorehelper
/// 返回子进程退出码（或 posix_spawn 错误码）；调用方需对 *stdoutOut / *stderrOut 调用 free()
int ts_spawn_root_helper(
    const char *helperPath,
    const char *const *argv,
    char **stdoutOut,
    char **stderrOut
);

#ifdef __cplusplus
}
#endif

#endif /* TSRootSpawnBridge_h */
