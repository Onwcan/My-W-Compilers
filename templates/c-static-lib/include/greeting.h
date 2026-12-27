#ifndef GREETING_H
#define GREETING_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" { /* for C++ programs that use this library */
#endif

/* Writes a greeting for `name` into `text`, which has room for `size` bytes. */
void greeting(char *text, size_t size, const char *name);

#ifdef __cplusplus
}
#endif

#endif
