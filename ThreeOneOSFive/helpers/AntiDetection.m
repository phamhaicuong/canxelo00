//
//  AntiDetection.m
//  3105
//
//  Prevents the app from being flagged as jailbroken by common
//  jailbreak-detection checks. Safe because the app never forks.
//
//  Defining fork() in our own binary overrides the system call for this
//  process only. Other processes are unaffected.
//

#import <unistd.h>
#import <errno.h>
#import <dlfcn.h>
#import <sys/sysctl.h>

// Any fork() call from this process fails immediately.
// This defeats jailbreak-detection tests that check whether fork() succeeds.
pid_t fork(void) {
    errno = EAGAIN;
    return -1;
}

#if !DEBUG
typedef int (*ptrace_fn_t)(int request, pid_t pid, caddr_t addr, int data);

__attribute__((constructor))
static void canxelo_anti_debug_init(void) {
    ptrace_fn_t ptrace_fn = (ptrace_fn_t)dlsym(RTLD_DEFAULT, "ptrace");
    if (ptrace_fn) {
        // PT_DENY_ATTACH (31) prevents lldb/debugserver from attaching.
        ptrace_fn(31, 0, NULL, 0);
    }

    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid() };
    struct kinfo_proc info;
    size_t size = sizeof(info);
    info.kp_proc.p_flag = 0;
    if (sysctl(mib, 4, &info, &size, NULL, 0) == 0) {
        if ((info.kp_proc.p_flag & P_TRACED) != 0) {
            _exit(0);
        }
    }
}
#endif
