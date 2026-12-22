# List endpoints: filter, sort, cursor

Shared by entity, gene, phenotype, variant, panels, comparisons, publication, PubTator, user, re-review and variation-ontology lists. The user-facing description of the syntax is in `documentation/03-api.qmd`. The log table and NDDScore have parsers of their own.

## The sequence every list follows

```r
allowed <- allowed_columns_for_view("ndd_entity_view")
sort_exprs <- generate_sort_expressions(sort, unique_id = "entity_id", allowed_columns = allowed)
filter_exprs <- generate_filter_expressions(filter, allowed_columns = allowed)

sort_rows <- function(rows) apply_sort_expressions(rows, sort_exprs)
rows <- collect_with_filter_pushdown(lazy_table, filter_exprs, "my-list") %>% sort_rows()
# or, on a collected table: apply_filter_expressions(all_rows, filter_exprs) %>% sort_rows()

page_after <- resolve_page_after(rows, page_after, "entity_id", lazy_table, sort_rows, page_size)
page <- generate_cursor_pag_inf(rows, page_size, page_after, "entity_id")
```

## Filter (`functions/filter-parser.R`, `functions/response-helpers.R`, `functions/filter-apply.R`)

- `parse_filter_string()` returns a tree of clauses. Anything it does not understand is a 400. Never drop a clause: the client would get a broader result and not notice.
- Values are literal text, matched without regard to case and accents. Never put a user value into a regular expression.
- The API process is single-threaded, so one slow filter blocks every user. Reading a filter is linear in its length: use possessive regular expressions or work on the character vector, and never call `substr()` or `findInterval()` on the whole text inside a loop. The length limit is checked before anything else reads the text.
- `utils::URLdecode()` is quadratic. Paths are limited to 8192 bytes for all routes (`pathLengthFilter` in `core/filters.R`); check the length of any other text before you decode it.
- `.check_filter_cost()` limits clauses times values; a search over `any` column costs 20 times as much as one over a named column. If you add a predicate or a resolver, measure its worst accepted filter on 4200 entities (about 2 s at most) and give it a cost.
- Columns are folded once per request (`.filter_column()`), and a long value list becomes one pattern of escaped literals (`.literal_pattern()`).
- A blank value that is not quoted (`contains(any, )`) does not filter. A doubled quote inside a quoted value is one apostrophe (`filter_unquote()`, also used by the log filter).
- A date means its whole day in every comparison.
- In `any()` and `all()` a comma separates values; quotes keep it inside one value. The frontend writes `any(column,a,b)` without quotes (`useUrlParsing.filterObjToStr`).
- Never run the generated expressions with a bare `dplyr::filter()`. `apply_filter_expressions()` and `collect_with_filter_pushdown()` give every list the same matching rules and turn a missing column or a wrong value type into a 400.
- MySQL only reduces the rows that are fetched. The R predicates run on the result and decide. SQL may match more rows than R, never fewer, so an expression with a negation or a range over words is not pushed down. Rows with text outside ASCII are always fetched, because the collations disagree with R about letters such as й or ı. The exception is `equals` with an identifier such as 57 or GRIN2B, which stays a plain comparison so that it can use an index. Many values, or a search over all columns of the entity view, are left to R, which is faster at it. `test-integration-filter-paths.R` compares both paths; add a case there when you change a predicate.
- `str_detect(x, fixed("v"))` is translated to `REGEXP 'v'` by dbplyr. Use `%like%` with `%`, `_` and `\` escaped.
- A column that needs its own lookup, such as `vario_id`, gets a `column_resolvers` entry that returns a condition on a real column. It then works inside `or()` and `not()` too.
- `equals(hash,...)` reads `table_hash` through `hash_find_by_value()`, which stamps `last_used_at`. Every read has to go through it or `hash_touch()`, or the cleanup job deletes lists that shared links still use.

## Cursor

- Pass `resolve_page_after()` one row per listed item. `/gene` lists genes but filters entities, so it reduces the rows first.
- `page_after` is the identifier of the last row the client has seen; `0` is the first page. An unknown cursor or an invalid `page_size` is a 400.
- `resolve_page_after()` handles a cursor whose row the filter removed. It returns the start of the page on which the row would be, so a client that narrows the filter sees a full page, and one that follows `next` always moves forward.

## Counts and statistics

- An annotation counts as observed if its modifier is present, variable or rare (`functions/observed-annotations.R`, looked up by name). The phenotype correlation keeps present only. SEO pages list observed terms only, because crawlers get them without the modifier. `modifier_phenotype_id` and `modifier_variant_id` of `/phenotype/entities/browse` and `/variant/browse` carry the modifier in the value (`5-HP:0001250` is absent) and are not reduced.
- `generate_stat_tibble_mem()` and `generate_gene_news_tibble_mem()` use their own cache, keyed by `public_entity_data_version()`. Code that changes curation data has nothing to clear. If a cached statistic starts to read another table, add that table to the version.
- Never call `memoise::forget()` on a wrapper from `bootstrap/init_cache.R`: it empties the shared directory, including all clustering results.
