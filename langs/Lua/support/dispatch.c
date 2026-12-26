/* Only the Lua adapter enters this scope. A plain C call or an oracle has
   no replacements. Keep Lua errors inside a protected call, off Lean frames. */
typedef struct {
    lua_State *L;
    int top;
} lf_lua_scope;

typedef struct {
    const char *id;
    const char *types;
    lf_lua_value *args;
} lf_lua_call;

static int invoke_lua(lua_State *L) {
    lf_lua_call *call = lua_touserdata(L, 1);
    lua_getfield(L, 2, call->id);
    if (!lua_isfunction(L, -1)) return 0;
    int n = (int)strlen(call->types);
    if (!lua_checkstack(L, n)) return 0;
    for (int i = 0; i < n; ++i) {
        lf_lua_value v = call->args[i];
        switch (call->types[i]) {
        case 'i': lua_pushinteger(L, v.integer); break;
        case 'b': lua_pushboolean(L, v.boolean); break;
        case 's': lua_pushlstring(L, v.bytes.ptr, v.bytes.len); break;
        }
    }
    lua_call(L, n, 1);
    return 1;
}

static bool dispatch_lua(void *context, const char *id, const char *types,
                         lf_lua_value *args, char result, lf_lua_value *out) {
    lf_lua_scope *scope = context;
    lua_State *L = scope->L;
    lf_lua_call call = {id, types, args};
    /* Keep a returned string rooted until Lean has copied its bytes. */
    lua_settop(L, scope->top);
    if (!lua_istable(L, lua_upvalueindex(1)) || !lua_checkstack(L, 3)) return false;
    lua_pushcfunction(L, invoke_lua);
    lua_pushlightuserdata(L, &call);
    lua_pushvalue(L, lua_upvalueindex(1));
    if (lua_pcall(L, 2, 1, 0) != LUA_OK) return false;
    if (result == 'i' && lua_isinteger(L, -1)) out->integer = lua_tointeger(L, -1);
    else if (result == 'b' && lua_isboolean(L, -1)) out->boolean = lua_toboolean(L, -1);
    else if (result == 's' && lua_type(L, -1) == LUA_TSTRING)
        out->bytes.ptr = (char *)lua_tolstring(L, -1, &out->bytes.len);
    else return false;
    return true;
}
