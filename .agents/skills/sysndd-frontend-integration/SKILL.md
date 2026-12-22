---
name: sysndd-frontend-integration
description: Use when wiring a SysNDD Vue 3 view or component to the backend API, adding a typed API client, handling API errors, or binding backend data into BootstrapVueNext tables and tooltips — especially around Plumber response shapes and BVN table/tooltip quirks
---

# SysNDD Frontend Integration Boundaries

Use this skill when connecting the frontend to the API or binding backend data into the UI. These are the boundary rules and BootstrapVueNext (BVN) quirks that repeatedly bite. For visual/layout work, use `sysndd-visual-design` instead.

## API Access Goes Through Typed Clients

All backend access goes through the typed clients in `app/src/api/*` (`client.ts` is the shared base). **Do not** add raw `axios` calls in views/components, and **do not** read `localStorage.token` / `localStorage.user` directly. Add or extend a typed client method (with its `.spec.ts`) instead.

## Plumber Response Shapes

- **JSON scalars come back as arrays.** Plumber serializes a scalar as `["abc"]`. Unwrap with `unwrapScalar` (`app/src/api/client.ts`) before feeding a value back into `axios` params — otherwise axios encodes `param[]=value`, which Plumber won't match (e.g. an async `job_id`).
- **Errors are RFC 9457 problem+json.** Read them via `extractApiErrorMessage(err, fallback)` (`app/src/utils/api-errors.ts`, which prefers `detail` → `title`). Don't hand-parse error response shapes.

## Cursor-Paginated Tables

Build every table on a cursor-paginated endpoint with `useCursorTable` (`app/src/composables/useCursorTable.ts`; `useCursorTableState` if the table loads its rows itself). It owns the URL state, cursor reset, page moves, stale-response protection, copy link and Excel export; a table supplies its filter fields and typed API calls. The rules it keeps:

- **A changed filter, sort or page size starts at the first page.** A cursor only points into the list it came from.
- **The API can only move to the first, previous, next and last page.** Pass `cursor-paging` to `TablePaginationControls`, so it offers nothing else.
- **Never write a query or filter string by hand.** `useUrlParsing` quotes values the API's filter syntax needs quoted, and `utils/tableUrl.ts` encodes the link. The API answers 400 to an unreadable filter, an unknown column or operator, an unknown cursor and an invalid page size.
- **Never call `history.replaceState` directly;** use `replaceBrowserUrl`. An empty or stale router state sends Back to the wrong page.

`app/src/components/tables/cursorReset.spec.ts` runs these rules against every table: add new tables there.

## Jobs, Sign-in and Deployments

- `useAsyncJob` ends in `completed`, `failed`, `cancelled` or `unknown`. **`unknown` is not a failure**: the page lost sight of the job, which may still be running. Use `unsuccessfulJobNotice()` for the message.
- Only a 401 for the current token ends a session. A network or server error must not sign anybody out. Components take sign-in helpers from `app/src/router/signInRedirect.ts`; importing `guards.ts` closes an import cycle.
- Tabs share the session through `localStorage`. Read it again (`syncFromStorage()`) before you end a session because its time is up; another tab may have renewed it. `handle401()` returns false when the page stays open; only then does the error reach the user, so the interceptor leaves it untagged.
- To keep typed input when a session ends, register a callback with `beforeSignInRedirect()` in `signInRedirect.ts`. It runs before the session is cleared and before the redirect. When another tab signed out, the user is already gone at that point, so remember whose input it is when the editor opens.
- A deployment removes old page code. `app/src/pwa/chunkRecovery.ts` reloads once on public pages, and asks first on signed-in pages, where a form may hold unsaved input. Do not add another reload on import errors.

## BootstrapVueNext Table & Tooltip Traps

- **Dotted field keys render blank.** BVN `BTable` (and the `GenericTable` wrapper) cannot display a field whose `key` contains a dot: the cell resolver renders blank, and a `#cell-a.b` slot parses as `cell-a` + `.b` modifier. Alias dotted source columns (e.g. MCA stats `p.value`, `v.test`) to flat keys (`p_value`, `v_test`) before binding them as field keys — see `normalizePhenotypeClusterRows()` in `app/src/components/analyses/phenotypeClusterTable.ts`. Keep the original dotted keys on the row if the Excel export header map still reads them.
- **`v-b-tooltip` is reactive to its binding *value*, not a bound `:title`.** For a tooltip whose text changes (e.g. faceted "filtered/total" counts), bind through the directive value — `v-b-tooltip.hover.bottom="getTooltipText(field)"` — never `:title="getTooltipText(field)"` (that patches `data-original-title` but never re-renders the popover). Static `:title` tooltips whose text never changes are fine. Guard: `app/src/components/tables/columnHeaderTooltipReactivity.spec.ts`.

## Forms That Save

Every editor that writes keeps the same promises: it saves the row that was opened, saves nothing until that row has loaded, starts one request per click, and after a failure keeps the dialog and the input and shows no success message. The curation editors get this from `useEditSession()` and `useApprovalConfirm()` in `app/src/views/curate/composables/`; use them instead of a new set of flags. The modal, alert, draft and returned-id rules behind it are in `references/frontend-gotchas.md`.

## Performance

Importing composables from the `@/composables` barrel drags `ngl`/`markdown`/`d3` (~600 KB) onto a route's critical path. On perf-sensitive routes, import composables by their **direct path**, not the barrel.

## Verify

```bash
cd app && npm run type-check          # (+ npm run type-check:strict for touched scope)
cd app && npm run test:unit           # or: npx vitest run <spec> / -t "<name>"
make lint-app                         # ESLint + MSW↔OpenAPI drift check
```

## Deep reference

Authoritative detail, extracted from `AGENTS.md`:

- `references/frontend-gotchas.md` — table state, deployment recovery, BVN dotted keys and tooltip reactivity, ontology tag parsing, review-form submit rules, ClinVar significance vocabulary, Playwright tag matching, gene-page provider data (missing vs failed), variant positions, and chart/3D rules (escaping, PNG export, WebGL, Cytoscape batches).
