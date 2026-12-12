# LeanReact server adapter

Import `LeanReactServer` from a native application to serve its LeanReact
`App` through LeanAPI. The adapter registers HTML pages and browser assets
alongside the typed API routes. LeanAPI still owns authentication, storage,
migrations, and the HTTP server.

```lean
app% shop where            -- accounts come from the domain's `credential`, if any
  app := app

app% site where            -- users who sign in at a gateway (an `ExternalPrincipal`)
  authentication := gateway Viewer
  app := app
```

`app%` declares `Name : AccountsApp …`, `PublicPagesApp …` or `GatewayPagesApp …`.
`Name.main args` serves on SQLite, or on PostgreSQL when `LEANAPP_POSTGRES_URL`
is set. Pass `(postgres := { tables := Name.api.Database.partitionSchemas, … })`
to place each `partition%` in its own PostgreSQL schema; the gateway form also
takes `(gateway := { claimHeaders := … })`, with its secret from
`LEANAPP_GATEWAY_SECRET`.

## SSR collect mode

`Shell.collect` defaults to `true`. For an `App` with published reads, the server
starts by rendering the page with `AppProps.collect` set. `useView` records each
`(operation, input)` it reads, and under `page path body (prefetch := .allTabs)`
`tabs` records every option's input too. The server answers each read through
the api's own published GET route, in process, with the page request's
credentials (session cookie, bearer token or gateway headers). It builds the
same request target the generated browser client sends, and keeps each
`{"ok": v}` reply as the browser cache entry for that input. Reads that depend
on loaded data are found by the next render, up to `Shell.collectPasses` (3).
The browser starts with those entries and skips the initial fetch for each
successful preload. Failed or undiscovered reads can still trigger requests.

Because each read is the HTTP read, an `.ownerOnly` view shows its owner's row
and reads as `none` for anyone else, on SQLite and on PostgreSQL. A failed read
is left to the browser: an anonymous visitor to an owner-only page sees "Sign
in to see this." after hydration.

Two views claiming one URL key is a page bug. The page answers `500` with a
diagnostic naming the keys (and logs `leanreact.ssr.collect_overlap`); give one
view a `search` prefix.

## Caching

Pages and assets start with private caching. `Shell.pageCache` applies only to
a page every caller may share: a request with no actor whose collected reads
were all answered `public` (a page is never more cacheable than the reads it
embeds). Account pages, signed-in gateway requests and pages that ran an
`.ownerOnly` or `.authenticated` read are always `private, no-store`. Gateway
pages vary on the gateway's user header. HTML validators hash the rendered
response, so a conditional request still runs collect mode. On SQLite the hosts
supply entity revisions (`sqliteRevisions`) when the app does not, so a
`.public` view answers with the same validators on SQLite as on PostgreSQL.

`Shell.renderHtml` defaults to `false`. The browser mounts the page with the
collected data. Set it to `true` to include reference-rendered HTML and hydrate
it in the browser. Enable this only when both renders produce matching markup.

## Browser bundle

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

## Internal: hand-written preloads

`PagePreloads`, `PageRequest`, `runPreloads`, `preloadQuery`, `PublicData` and
the `preloads` fields (`LeanReactServer.Preloads`), and `DbPagesApp`
(`LeanReactServer.DbApiAdapter`, pages beside a proved SQLite
`DbContractApp`), are internal: a dependency of the canonical path, not an
authoring surface. They keep existing `preloads := [...]` tables compiling; a
hand-written entry wins over a collected one for the same cache key, and on
PostgreSQL an accounts app's hand-written preloads do not run.

## Tests

Run `node tests/server/check.mjs` from the LeanReact checkout:

* `Server.lean` and `browser.test.mjs`: proved routes, hand-written preloads,
  reference HTML, conditional GETs and live invalidation.
* `CollectServer.lean` and `collect.test.mjs`: a declarative app with no
  preloads served over loopback HTTP (all tabs, a dependent read, an
  `.ownerOnly` view through a gateway, an `ExternalCap` command, overlap
  diagnostics), hydrated in jsdom with no mismatch and no request on load, and
  an accounts app whose pages resolve the session's profile.

The SQLite checks always run. For PostgreSQL, set `LEANDB_PG_URL` (the checks
create and drop only their own `lr3_*` schemas) or `LEANREACT_TEST_PG_URL` (a
disposable database, also used by `Server.lean`). With neither, when Docker is
running, the script starts a temporary `postgres:16-alpine` container and
removes it afterwards; `LEANREACT_TEST_DOCKER=0` skips it.
