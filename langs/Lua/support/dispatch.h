typedef union {
    int64_t integer;
    bool boolean;
    lf_str bytes;
} lf_lua_value;

typedef struct {
    void *context;
    bool (*call)(void *, const char *, const char *, lf_lua_value *, char, lf_lua_value *);
} lf_lua_dispatch;
