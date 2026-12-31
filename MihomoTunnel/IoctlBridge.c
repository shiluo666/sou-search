// ioctl 是 C 可变参数函数，Swift 无法直接调用（variadic unavailable），
// 且 arm64 Darwin 可变参数走栈、不能用非可变函数指针冒充。
// 这里暴露非可变参数包装，Swift 侧 @_silgen_name 声明后调用。
#include <sys/ioctl.h>

int fy_ioctl_ptr(int fd, unsigned long request, void *arg) {
    return ioctl(fd, request, arg);
}
