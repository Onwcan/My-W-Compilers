// A small library in C: static, as a DLL, or loaded while the program runs.
#if defined(BUILDS_COUNT)
#define COUNT __declspec(dllexport)
#elif defined(USES_COUNT_DLL)
#define COUNT __declspec(dllimport)
#else
#define COUNT
#endif

COUNT int count_up(void);
COUNT extern int count_step;
