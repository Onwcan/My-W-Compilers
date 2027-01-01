// What a C program needs while it runs, whatever its standard.
#include "check.h"
#include <locale.h>
#include <pthread.h>
#include <setjmp.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

static atomic_int total;
static _Thread_local int own;
static jmp_buf back;
static volatile sig_atomic_t signals;

static void on_signal(int number) { signals += number == SIGINT; }
static void deeper(int depth) { if (depth > 0) deeper(depth - 1); if (depth == 0) longjmp(back, 7); }

static void *work(void *start) {
    for (int i = 0; i < 1000; i++) { own++; total++; }
    return (void *)((intptr_t)start + own);
}

static void at_the_end(void) { puts("ok: atexit"); }

int main(void) {
    atexit(at_the_end);
    pthread_t threads[8];
    int right = 1;
    for (intptr_t i = 0; i < 8; i++) right &= pthread_create(&threads[i], NULL, work, (void *)i) == 0;
    for (intptr_t i = 0; i < 8; i++) {
        void *result = NULL;
        right &= pthread_join(threads[i], &result) == 0 && (intptr_t)result == i + 1000;
    }
    check("8 threads, each with its own data", right && total == 8000 && own == 0);
    // The processor does this only with a lock, which is in a library of its own.
    struct two { long long first, second; };
    _Atomic struct two both = {1, 2};
    struct two old = atomic_exchange(&both, ((struct two){3, 4}));
    struct two now = atomic_load(&both);
    check("atomic variables of 16 bytes", old.first == 1 && old.second == 2 && now.first == 3 && now.second == 4);
    volatile int before = 3;
    int jumped = setjmp(back);
    if (!jumped) { before = 4; deeper(10); }
    check("setjmp and longjmp", jumped == 7 && before == 4);
    signal(SIGINT, on_signal);
    raise(SIGINT);
    check("signal and raise", signals == 1);
    char *large = malloc((size_t)300 << 20);
    if (large) large[((size_t)300 << 20) - 1] = 1;
    check("300 MB at once", large != NULL);
    free(large);
    check("setlocale", setlocale(LC_ALL, "C") && strcmp(localeconv()->decimal_point, ".") == 0);
    double sum = 0;
    for (int i = 1; i <= 1000; i++) sum += 1.0 / i;
    // Exact numbers: they must not depend on the optimization.
    printf("sum %.15g, hash %u\n", sum, (unsigned)(sum * 1e6) * 2654435761u);
    return failed;
}
