#include <lauxlib.h>
#include <lua.h>
#include <lualib.h>
#include <stdio.h>

int luaopen_verified(lua_State *L);

int main(void) {
    for (int i = 0; i < 2; ++i) {
        lua_State *L = luaL_newstate();
        if (!L) return 1;
        luaL_openlibs(L);
        luaL_getsubtable(L, LUA_REGISTRYINDEX, LUA_PRELOAD_TABLE);
        lua_pushcfunction(L, luaopen_verified);
        lua_setfield(L, -2, "verified");
        lua_pop(L, 1);
        int rc = luaL_dofile(L, "consumer.lua");
        if (rc != LUA_OK) fprintf(stderr, "%s\n", lua_tostring(L, -1));
        lua_close(L);
        if (rc != LUA_OK) return 1;
    }
    return 0;
}
