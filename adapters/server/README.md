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
