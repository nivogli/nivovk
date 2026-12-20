#define WINE_DEFAULT_DEBUG_CHANNEL(x) extern int wine_dbg_unused
#define TRACE(...) do {} while (0)
#define FIXME(...) do {} while (0)
#define WARN(...) do {} while (0)
#define ERR(...) do {} while (0)
#ifndef ARRAY_SIZE
#define ARRAY_SIZE(x) (sizeof(x)/sizeof((x)[0]))
#endif
