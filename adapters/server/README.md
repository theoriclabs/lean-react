# LeanReact server adapter

Import `LeanReactServer` from a native application to serve its LeanReact
`App` through LeanAPI. The adapter registers HTML pages and browser assets
alongside the typed API routes. LeanAPI still owns authentication, storage,
migrations, and the HTTP server.

The browser entry is `browser/App.mjs`. Stage the browser modules together
beside `domain.mjs`, `operations.mjs`, `pages.json`, and the runtime. Run the
application with `LEANAPP_EMIT_CLIENT` set to the staging directory to
generate the route client and page metadata. Bundle `App.mjs` with esbuild
and write the resulting `app.mjs` outside the staging directory so the source
and output paths work on case-insensitive filesystems. The adapter serves
`app.mjs` from the application’s bundle directory or the directory set by
`LEANREACT_BROWSER_DIR`.

The adapter is a separate Lake library. The LeanReact UI and LeanJS libraries
can build and run without importing it.

Set `PublicPagesApp.preloads` per page template. A preload can use
`PublicData.runQuery` to read from the API's SQLite or PostgreSQL pool, then
use `preloadQuery` to seed the browser cache for the same typed input.
`LeanReactServer.DbApiAdapter` provides `DbPagesApp` for a proved
`DbContractApp` and its SQLite reader pool.

`Shell.renderHtml` enables reference rendering for pages whose initial
browser markup matches their native render. Pages and assets start with
private caching. Public applications can opt in through `Shell.pageCache`
and `Shell.assetCache`. HTML validators hash the rendered response, so a
conditional request still runs its configured preload.

Run `node tests/server/check.mjs` from the LeanReact checkout to verify
native page responses and the generated browser bundle. Set
`LEANREACT_TEST_PG_URL` to a disposable PostgreSQL database to include the
public PostgreSQL runner and its live invalidation feed.
