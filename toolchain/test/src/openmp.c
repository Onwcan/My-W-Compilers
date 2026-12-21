/* OpenMP: a parallel reduction. */
#include <omp.h>
#include <stdio.h>

int main(void) {
    long sum = 0;
#pragma omp parallel for reduction(+ : sum)
    for (int i = 1; i <= 1000; ++i)
        sum += i;
    printf("openmp: %ld\n", sum);
    printf("threads available: %s\n", omp_get_max_threads() > 0 ? "yes" : "no");
    return 0;
}
