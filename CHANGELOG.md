# Changelog

All notable changes to SysNDD are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html) (loosely, in the `0.x` line — additive changes land as patch bumps while the public API still stabilises).

## [Unreleased]

## [0.40.0] - 2026-12-28

Repair release: fixes from a full audit of the API, the frontend, the database and the deployment. Migrations `058` to `068` run at the first start.

### Upgrade steps

1. Make a backup, and stop `worker` and `worker-maintenance` before the upgrade. Afterwards check that the backup container still writes one: `docker exec sysndd_mysql_backup /backup.sh`.
2. If a reverse proxy terminates TLS in front of Traefik, set `TRAEFIK_TRUSTED_PROXY_CIDRS`.
3. After the first start, expect the public analysis pages to answer 503 until the worker has rebuilt the snapshots. The functional clustering needs the STRING service.
4. Review `curation_uniqueness_repair_log`, which lists duplicate live reviews and statuses that migration 062 repaired.
5. Run `db/updates/repair_synopsis_apostrophes.R` and `api/scripts/repair-entity-disease-versions.R`. Both only report until called with `--apply`. If analysis releases are published, also run `api/scripts/repair-analysis-release-bundles.R`.
6. Run `api/scripts/report-rejected-live-entries.R`. It lists entities that an earlier re-review approval may have taken off the website by mistake. A Curator decides on each one.

See `documentation/09-deployment.qmd` for details.

### Added

#### Curation and re-review

- Re-review batches keep the name a Curator gives them. `GET /api/re_review/assignment_table` returns it as `batch_name` (migration `058_re_review_batch_info.sql`).
- Operators can repair synopses whose apostrophes were doubled (`Patient''s`) with `db/updates/repair_synopsis_apostrophes.R`. It reports before and after for every row and writes only with `--apply`. Run it once after deploying this release; see the deployment guide.
- Review and status saves accept an optional `re_review_entity_id` that names the re-review entry the save belongs to.
- Operator script `api/scripts/report-rejected-live-entries.R` lists active entities whose published status or review was rejected and never replaced. It only reads.

#### Curation and administration pages

- "Approve all" names the entities whose older pending reviews or statuses were dismissed, and the message stays until it is closed.
- The About editor warns when somebody published a newer version while you were editing, keeps your text, and offers to load the published version instead.
- End-to-end specs that save, approve, fail and retry through the real curation, user and password screens and check what became public.
- When the session ends while a review or status is open, the text is kept in the browser and offered again after the same user signs in and opens the same entity. A changed server record is pointed out. The text is removed after seven days.
- The re-review table lists batches that wait for a user and shows the name of each batch.

#### Search, filters and statistics

- Genes can be sorted and filtered by `entities_count`.

#### Tables, links and sessions

- After a deployment, an open tab recovers when a page's code is gone. Public pages reload once by themselves; signed-in pages show a notice with a reload button, so unsaved form input is kept.
- After signing in you return to the page that asked for the sign-in.

#### Gene pages and charts

- The **Gene Structure** plot states how many ClinVar positions are estimated from the variant name and how many variants could not be placed. Untranslated and coding parts of an exon are now drawn separately. `GET /api/external/ensembl/structure/<symbol>` returns `canonical_transcript.cds_start` and `cds_end` for this.
- The gene page shows an error with **Retry** when the gene record, the ClinVar counts or the data of a plot cannot be loaded or the answer is unusable. Before, a provider outage looked like "no data" or "0 variants".

#### Analyses

- `GET /api/analysis/{functional_clustering,phenotype_clustering}/reproducibility?format=raw` returns the stored bundle bytes, whose SHA-256 equals `reproducibility_hash` (also sent as `X-Reproducibility-Hash`).
- Operator script `api/scripts/repair-analysis-release-bundles.R` converts stored release archives to gzip. It is a dry run unless called with `--apply`. Run it once if the site has published analysis releases.

#### Background jobs and LLM summaries

- Administrators can cancel a background job with `POST /api/jobs/<job_id>/cancel`. Queued jobs stop at once; a running job stops within seconds if its type allows it, otherwise the request is refused with 409. Cancelling is only possible through the API; the pages have no button for it, but they show a cancelled job as such and stop following it.
- Superseded LLM summaries and the LLM generation log are pruned daily after `LLM_RETENTION_DAYS` (default 365). Current summaries are never deleted.
- The model selected on the LLM administration page can be reset to the server default (`DELETE /api/llm/config/model`). A selected model that Google has shut down no longer stops summary generation: the server default is used and the page shows a warning.

#### Imports and external sources

- Upstream imports (HGNC, OMIM, HPO, MONDO, disease ontology) check each download and stop with "Nothing was replaced" when a source has far fewer rows than expected. `IMPORT_MIN_ROWS_<DATASET>` overrides the limit for one source.
- `PUBTATOR_ENRICHMENT_MIN_COVERAGE` (default `0.95`): share of genes that need a background count before a new PubtatorNDD enrichment snapshot replaces the current one.
- ClinVar answers for a gene say with `conditions_status` whether the condition names of all variants could be looked up.
- An ontology update lists the entities whose own gene or inheritance differs from the disease version they use, with a suggested version. Earlier updates could cause this by renumbering versions. Nothing is corrected automatically; `api/scripts/repair-entity-disease-versions.R` shows the list and moves the entities an administrator chooses.

#### Accounts, mail, logs and backups

- About page: `GET /api/about/draft` and `/published` name the version in the `X-About-Version` header, and `POST /api/about/publish` accepts it as `base_version`. If somebody published a newer version in the meantime, the API answers HTTP 409 and keeps both.
- The job history records who started a backup, a restore or a forced ontology update.
- API log lines show named details, such as the user id of a refused request, and appear in `docker compose logs api`. The log file is rotated.

#### Database, MCP and deployment

- The database now rejects a second active approved status or a second primary approved review for the same entity (migration 062). Existing duplicates are repaired: the newest row stays live, older rows keep their content but lose the live flag, and each change is recorded in `curation_uniqueness_repair_log`.
- `TRAEFIK_TRUSTED_PROXY_CIDRS` names the reverse proxy in front of Traefik once for Traefik and for the sign-in and clustering limits. The default trusts no proxy. **Operators:** if a proxy terminates TLS in front of Traefik, set it, or all users share one sign-in limit (see "Trusted reverse proxy" in the deployment guide).
- `ASYNC_JOB_STOP_GRACE_PERIOD` sets how long a stopped worker may finish its current job (default 60 seconds).
- CI proves that every migration can be started again after a crash, checks the start commands of the compose services, and verifies the read-only MCP account and the prerendered SEO pages every night. The nightly run also tests sign-up, approval and password reset against a running API; these tests were skipped before.

### Changed

#### Curation and re-review

- "Approve all" approves only the newest pending review or status of each entity. The older ones are dismissed and listed in the response as `skipped`.
- `PUT /api/re_review/approve/<id>` approves the parts that are TRUE and leaves the others undecided; before, an unticked part was rejected. It returns 400 when neither part is TRUE and 409 when the re-review is already approved. It also returns 409, and changes nothing, when a ticked part is linked to a draft that a Curator already dismissed; save that draft again to put it back up for a decision.
- Saving an approved review or status returns the id of the new draft (`entry.review_id` for a review, `entry` for a status). Clients must use that id for further saves.
- Deciding on a review or status that is no longer pending returns 409 and changes nothing. Before, dismissing a live review or status from an outdated page took it off the public site, and approving an old dismissed one replaced the newer one.
- `GET /api/re_review/assignment_table` also returns batches that wait without an assignment, with `assignment_id`, `user_id` and `user_name` set to null. Missing values in this response are null instead of the text "NA".
- Approving a review or status closes the submitted re-reviews of the drafts it dismisses.
- Renaming an entity with a pending review or status returns 409. The draft used to stay behind on the deactivated entity.
- Creating or assigning a re-review batch returns 409 instead of a server error when other batches are created at the same moment; one collision is retried without an error.
- Confirming a variation term takes effect when the review is saved, not when it is approved, for Curators, Administrators and the Reviewer working on an open re-review of that entity.
- `PUT /api/review/approve/<id>` and `PUT /api/status/approve/<id>` set the HTTP status to match the result, and return 404 for an unknown id.

#### Curation and administration pages

- Approving only the review or only the status of a re-review no longer sends a rejection for the other part. The dialog starts with nothing ticked, and says where the draft of the other part is waiting.
- After an edit of an approved review or status, the app keeps working with the new draft that the server created.
- Bulk approve, role change and delete of users act on every selected user, including users on another page or hidden by a filter, and the dialog names them.

#### Search, filters and statistics

- The filter of the list endpoints treats values as plain text, ignores upper and lower case and accents, and answers HTTP 400 with an explanation if it cannot read the filter. Until now it skipped the parts it did not understand and returned too many rows. A quoted value may contain commas, for example `any(disease_ontology_name,'Epilepsy, early onset')`. A search field that contains only spaces does not filter.
- A filter has a maximum size: 32,768 characters, 100 clauses, about 200 values in a search over all columns and 4000 values in a named column. One value can have 5,000 characters. A larger one gives HTTP 400. Long lists of identifiers can be stored with `/api/hash/create`.
- A date in a filter stands for the whole day. `equals(entry_date,2020-01-01)` finds every entity of that day, `lessOrEqual` includes the day and `greaterThan` starts with the next one. Times may end in `Z`.
- An unknown `page_after`, an invalid `page_size` and an unknown filter or sort column give HTTP 400 on all list endpoints instead of a wrong page or HTTP 500.
- Phenotype and variant counts, and the variation filter of the entity table, include annotations recorded as present, variable or rare. Terms recorded as absent or uncertain are no longer counted. Selecting a bar lists the same entities that the bar counts. Bars can be lower than before. The tables `/api/phenotype/entities/browse` and `/api/variant/browse` still show and find terms recorded as absent or uncertain. The modifier is part of the value there (`5-HP:0001250` means absent), while a search for the bare term finds every modifier.
- The pages for search engines name only phenotypes and variation terms that were observed. They listed terms recorded as absent as if the entity had them.
- `lastmod` in the sitemap and the date in the page metadata follow the last approved change of an entity instead of its entry date.

#### Tables, links and sessions

- Table pagination offers the first, previous, next and last page only. These are the moves the API can make; other page numbers led to the wrong rows.
- Exports of the NDDScore genes, the PubTator genes, the users and the variation ontology contain every matching row, not only the page on screen.
- Every table says when an export holds only the first 10,000 of the matching rows.
- An admin job that the page loses sight of is shown as "Job status unknown", and a cancelled job as "Cancelled", not as failed.
- The browser no longer downloads the code of admin, curation and review pages in advance, which saves background traffic for every public visitor.

#### Gene pages and charts

- The **3D Structure** viewer builds the surface only when it is first selected, and keeps the previous view until the new one is ready. Opening the tab no longer spends seconds on a surface nobody asked for.
- Filtering, hovering and selecting clusters in the gene network, and filtering the gene structure plot, respond faster.

#### Analyses

- The phenotype clustering card shows the z value as "Label-shuffle z" and no longer shows its p-value: the value is high even for data without clusters. The API explains the reading in `null_model_note`.
- P-values and FDRs are stored and served unrounded, in the analysis endpoints, full job results, cluster summaries, the PubTator gene list and the MCP tools. Before, values below 0.00005 appeared as 0. Correlations are still rounded to two decimals.
- Functional clustering counts proteins, not listed genes, for its minimum cluster size, so a community at the limit can appear or disappear.
- The public analysis pages answer 503 ("being prepared") after the upgrade until the worker has rebuilt every analysis snapshot. The old snapshots are not used as a fallback, because migration 060 computes the public source version differently. The functional clustering rebuild needs the STRING service to be reachable.
- Stop `worker` and `worker-maintenance` before the upgrade. The analysis snapshot schema is now 1.3 (migration 066), so results that a worker of the previous release finishes late are never served, but they cost another rebuild.
- The Administrator snapshot status counts `schema_version_mismatch` as a mismatch and names it as its own state.
- The deployment guide lists the jobs that run again after a worker was killed: analysis snapshot refresh, disease ontology mapping refresh and publication date backfill. Every other job must be submitted again.

#### Background jobs and LLM summaries

- The Gemini model selected on the LLM administration page is stored in the database, applies to the API and all workers, survives restarts and takes precedence over `GEMINI_MODEL`. `GEMINI_MODEL`, `GEMINI_ALLOWED_MODELS_EXTRA` and `ASYNC_JOB_RUN_LEASE_SECONDS` are now passed to the containers by `docker-compose.yml`.
- The Prompts tab of the LLM administration page shows the prompts that are really sent, filled with example data, and is read-only. Its editor never changed anything.
- `POST /api/llm/regenerate` checks every requested snapshot before it queues work, returns the id and status URL of a real job, and answers 200 with status `skipped` when no job could be queued.
- An LLM batch fails with a clear message when Gemini refuses the key or model or is unreachable, instead of trying every cluster several times and reporting success. Its result counts `pending` summaries separately.
- Clustering jobs store only the request instead of whole lookup tables. Jobs queued by the previous version still run.
- A clustering request that the cache can answer returns the job that already holds the result instead of storing another copy.
- "Clear Cache & Regenerate" on the LLM administration page is now "Regenerate All". It deletes nothing: published summaries stay online until an accepted replacement is ready. Before, the summaries were gone when the regeneration could not start.

#### Imports and external sources

- `PUT /api/admin/update_hgnc_data` starts a background job and returns HTTP 202 with the job id, or HTTP 409 if one is running. Before, the request ran for minutes and could time out.
- A comparison source that delivers an empty table or lacks an expected column counts as failed: its previous rows stay and the status is `partial`.
- MONDO mappings are rebuilt in seconds instead of minutes, and an unchanged release is skipped unless the mapping rules changed.
- The list of entities with deprecated OMIM ids takes replacements from the imported MONDO release instead of querying a web service for each id.
- An ontology update reports `compatibility_rows`, the number of diseases kept only because entities still use them. Diseases accepted with Force Apply are listed as still open and no longer block every later update.

#### Accounts, mail, logs and backups

- `PUT /api/user/approval` needs `status_approval`, and `DELETE /api/logs/` needs `older_than_days` (`0` deletes everything). Without them the API answers HTTP 400; before, it deleted the application or all logs.
- Approving a user keeps a password they already set, on every approval route, and the e-mail then says so without containing one. Before, single approval replaced the password, and bulk approval sent nothing.
- `PUT /api/re_review/batch/assign` answers with `user_name`, `email_sent` and, after a failure, `email_error`.
- `PUT /api/user/approval` refuses to reject (delete) an Administrator account with HTTP 403.
- A backup must end with `-- Dump completed`; a dump that was cut off is refused, also when it is a valid `.sql.gz` file.
- Bulk approval returns `email_failed`, the names of approved users whose e-mail could not be sent. A failed e-mail no longer undoes the approval.
- Sign-up and password-reset e-mails are sent in the background. A mail that runs into its time limit is tried once more. Neither the answer to a reset request nor the next request takes longer for an address that has an account.
- A log filter that cannot be applied gives HTTP 400 instead of unfiltered rows.
- Password-reset links sent before this release stop working. People request a new one.

#### Database, MCP and deployment

- MCP search finds a gene by its synonym more reliably: a synonym match now ranks above a match in the name text. The network context returns the strongest matching edges with `matching_edge_count`, and correlations leave out the comparison of a phenotype or cluster with itself.
- MCP reads one entity without computing the complete entity list, which made batch requests slow (migration 063).
- CI tests against the same MySQL version as production, changes under `db/` start the R tests, and the smoke test fails when a worker or cron container stops or restarts.
- The backup container runs a pinned version, and the smoke test fails when it cannot write a backup. It connects with TLS without verifying the certificate, because MySQL signs its own. Also, `renv` and `diptest` come from the same dated package snapshot as all other R packages.
- The databases of the development stack listen on 127.0.0.1 only.

### Fixed

#### Curation and re-review

- Editing an approved review or status no longer changes the public record or removes it from public pages. The edit is stored as a separate draft with its own phenotypes, variation terms and publications, and nothing public changes until a Curator approves it.
- Apostrophes in a synopsis are stored as typed. They were doubled on every save.
- Saving in a re-review updates only that re-review. It used to mark every re-review of the entity as saved, including finished ones.
- Approving a re-review no longer brings back an older status or review that was replaced after the batch was created.
- Archived, finished and refused re-review batches are no longer handed out as new work, reassigned after archiving or recalculated.
- Recalculating a batch no longer empties it when nothing matches, and refuses a batch somebody has already worked on.
- Creating an entity, or renaming one, to a combination held by a deactivated entity returns 409 and names that entity instead of failing with a server error. The same holds when two requests race.
- Creating an entity with an unknown or malformed phenotype or variation term returns 400 and writes nothing. A term or PMID entered twice is stored once.
- A comment entered in the status form is saved.
- Renaming an entity keeps the origin review and the original date of variation evidence.
- A dismissed draft that is edited again returns to the approval queue, and dismissed drafts no longer show up there as a pending change of the other half.
- Two simultaneous first saves in the same re-review no longer create two drafts. Outside a re-review, every save that starts from the approved review is still its own draft. An approval can no longer leave an entity with two live reviews or statuses.
- Approving re-reviews of different entities at the same time no longer fails with a deadlock.
- The re-review table lists an entity once when its batch is assigned to more than one Reviewer or twice to the same one.
- A Curator who saves in a re-review without naming the entry updates their own entry of that entity, not somebody else's.
- A GeneReviews reference that a newer approved review dropped can be attached again, and the coverage table no longer counts it as linked.
- Opening a review reads only that review's phenotypes, variation terms and publications instead of loading whole tables.
- A draft saved at the moment an entity is renamed stops the rename and is no longer left behind on the old entity.

#### Curation and administration pages

- Review, status and entity dialogs save the row they were opened for. A late response or a second click could save to, or show, another entity.
- A failed save keeps the dialog open with everything you typed, and no success message is shown after a failure. This covers the re-review page, both approval pages, Modify entity, batch reassignment and recalculation, Manage users, the profile page and the password reset form.
- Review and status dialogs cannot be saved before their data has loaded, and a double click sends one request.
- Refused re-review batch changes show the server's reason instead of a generic error.
- Warnings and notices that were never visible on Create entity, Modify entity and Manage re-review now appear.
- Editing a user no longer carries over a password typed for another user, and an emptied ORCID is stored as empty.
- The About page saves a draft only when the text was edited, and saves run one after the other.
- Variation suggestions loaded for one entity can no longer appear in, and be saved with, another entity.
- An approved or dismissed row leaves the queue at once, also when the reload of the queue fails. When somebody else decided first, the reason is shown and the queue is reloaded.
- The profile form, the variation suggestions and the About editor show the server's reason instead of a status code.
- The batch preview no longer warns about a gene that was kept together when that did not happen, and its Gene column is filled.
- A user deleted with the row button leaves the bulk selection.
- The first click on Publish or Save Draft in the About editor is no longer lost.
- Create entity does not save over a stored draft before you restored or discarded it.
- Typing over a selected gene, disease or entity keeps the first letter.

#### Search, filters and statistics

- Statistics on the home page show an approval, rename or deactivation within two seconds. Creating or deactivating an entity no longer empties the cache of the clustering results.
- Filter values with parentheses, percent signs or square brackets work.
- A stored list (`hash`) can be combined with other filters, and lists that shared links still use are no longer deleted by the cleanup.
- `/api/search/ontology`, `/api/search/gene` and `/api/search/inheritance` work without `tree=true`. The entity search no longer fills its result list with one gene, and answers faster.
- An entity without publications returns an empty publication list instead of one empty row.
- The re-review leaderboard counts submitted entities, not assigned ones.
- An invalid sort column of the NDDScore tables gives HTTP 400, and a very large page number an empty page.
- Search texts that contain an apostrophe in front of a comma or parenthesis are found, also in the log table.
- A repeated `filter`, `sort`, `fields`, `fspec` or `page_after` parameter and a null byte in the query string give HTTP 400 instead of HTTP 500.

#### Tables, links and sessions

- Changing a filter, sort or page size always starts at the first page. From a later page, the table could look empty although rows matched.
- Links copied from a table reopen the same filter, sort and page, also for search text with commas, parentheses, "&" or "+".
- The browser's Back button returns to the table state you left, also in the PubTator and curation comparison tables, and analysis filters follow Back and Forward on every visit.
- Error messages show the explanation of the API instead of a generic text.
- A network or server error no longer signs you out, and several failed requests at once no longer do so for a session that was just renewed.
- A tab left open no longer ends a session that you renewed in another tab. When the session ends or somebody else signs in in another tab, a page that needs a sign-in closes at once and keeps unsaved text.
- A link to the open table with another filter updates the table, not only the address.
- The user table goes back to its first page when the row it should continue from is gone.
- After a deployment, the reload button of the notice also installs the waiting new version, so the page no longer stays blank.
- Admin job progress survives short interruptions of the connection.
- The list of novel ontology terms uses a filter the API can read.
- The search page sends each query once and does not redirect you after you left it.
- The log table no longer offers a filter by user or a sort by path, which the API does not support.
- Opening `/api/...` or `/sitemap.xml` in a browser that has SysNDD installed shows the server's answer instead of the app.
- **Copy link** uses the address of the site that is open, also on a test server or another port. The build setting `VITE_URL` is gone.

#### Gene pages and charts

- ClinVar variants in the **Gene Structure** plot are drawn at their reported genomic position. They were placed by counting the protein position from the start of the transcript, which ignored the 5' UTR and dropped variants without a protein change. Exons are numbered in the direction of transcription, also for genes on the reverse strand.
- PNG downloads of charts and gene plots work under the production Content-Security-Policy, and a failed export shows a message.
- 3D structures use the colours of the pLDDT legend in every view. Two variants at the same residue can be selected separately. The viewer gives its WebGL context back, so visiting many gene pages no longer breaks it.
- Selecting a gene in the gene network opens its gene page.
- The phenotype cluster graph no longer draws relationships between clusters that the data do not contain.
- **Entities over time**: links from the plot include the whole month in every time zone.
- Analysis charts no longer show an older selection when its data arrive after a newer one. The overlap plot follows the window width and highlights the source under the pointer.
- **PubTator NDD** statistics count and rank all genes, not only the first 2,000 by enrichment.
- Gene plots keep zoom and filters when you switch tabs, and a tooltip you pin by clicking a variant stays in place.
- A gene page opened by HGNC ID shows its external data as loading until the gene is known, instead of "no data".
- A gene without a canonical transcript shows "No gene structure data available" instead of an Ensembl outage. `GET /api/external/ensembl/structure/<symbol>` answers 404 for it, not 503.
- **Entities over time** and the publication charts show an error with **Retry** when a new selection cannot be loaded, instead of keeping the previous chart.
- Exported charts keep the font of the page, and the variant correlogram no longer cuts its longest category name.

#### Analyses

- Downloaded release archives (`bundle.tar.gz`) open with `tar` and `gunzip`; they were zlib streams.
- Analysis snapshots are rebuilt after every curation change. Changes that kept row counts and latest dates, such as approving an older review or swapping two categories, were missed.
- Phenotype correlations and the gene network no longer show data from before a curation change for up to a day.
- Per-cluster silhouette values of phenotype clusters are assigned to the right cluster.
- Functional cluster pages follow the numeric cluster order, and a page cursor from an older clustering returns 400 (`invalid_page_cursor`) instead of repeating page one.
- An update of the HGNC-to-STRING mapping or of igraph no longer blocks snapshot rebuilds until the cache expires.
- The gene network no longer fails when the STRING enrichment service is unavailable, and it reuses the clustering of the snapshot build.
- Phenotype cluster validation no longer writes identity rows for temporary clusters, and runs several times faster.
- The local E2E and documentation stack shows home statistics, news and SEO routes again. Its test data replaced an entity view without the `last_update` column.

#### Background jobs and LLM summaries

- The administration pages kept polling a cancelled job forever and resumed it after a reload.
- A cancelled job is no longer retried when its work fails before the cancellation takes effect.
- Regenerated LLM summaries that need review are now listed and counted on the LLM administration page as "Proposed". Approving one publishes it and retires the previous summary; an entry that was already replaced answers 409.
- An LLM batch also stops at once when Gemini calls the API key invalid or expired, which it reports as a bad request.
- Job history records who started ontology, HGNC, comparisons, publication, PubTator and phenotype clustering jobs.
- A background job that computed for longer than its lease without reporting progress was started a second time while the first run continued. A separate process now keeps the lease alive, and a job that lost its claim stops writing.
- A short database error while reporting progress no longer ends the job.
- A regenerated LLM summary that is not validated no longer replaces the published one, and saving one cluster's summary no longer retires the summary of another cluster.
- When the judge could not be reached, the summary was stored as if it had been judged with low confidence and was never checked again. The next run now judges it.
- Submitting the same clustering, PubTator or regeneration request while it is running returns that job instead of queueing the work again, and a second backup is refused while one is active.
- The LLM cost estimate includes failed answers and the judge's calls.
- Validating or rejecting an unknown summary returns 404 instead of success.

#### Imports and external sources

- PubtatorNDD finds new publications. The nightly update continued after the last cached page, while new publications appear on the first one, or further down when PubTator indexed them late. The update now checks the whole page window every night.
- A failed PubTator request no longer empties the publication cache, skips pages for good, or replaces the enrichment snapshot with incomplete numbers.
- Entities keep their disease when OMIM adds a gene to it. Before, `OMIM:…_1` could silently change to another gene or inheritance. Entities that changed before this release are not corrected; see the new list under Added.
- An ontology update that would make two entities equal asks for a review instead of failing every time.
- Force Apply no longer fails for a renamed disease, and diseases of entities that are not public yet are no longer dropped.
- The list of entities with deprecated OMIM ids no longer fails when one of them has no replacement.
- A provider that recovers after an outage is used again. Before, one failed test request could block it until the API was restarted.
- An error answer from gnomAD or ClinVar is no longer cached as "no data". While ClinVar is down, a gene page waits for one failed request instead of three, and the incomplete answer is reused for five minutes.
- An HGNC update keeps genes that entities use although HGNC withdrew them, keeps known coordinates when Ensembl does not answer, and updates the symbol lookup of the curation comparison at the same time. Entities can be saved while it runs.
- Curation comparison: MONDO ids from PanelApp are no longer stored as OMIM ids, the syndromic flag from SFARI no longer appears as a disease, and NDD GeneHub keeps its `AR` evidence tier.
- OMIM names that contain `#` are read completely, and notes in NDDScore releases are no longer lost.
- A damaged or incomplete download is no longer kept as the newest source file.
- The clean-up job removes old import files; it looked for names that do not exist.

#### Accounts, mail, logs and backups

- A damaged `.sql.gz` backup is refused before the restore touches the database. Before, the readable part was loaded and the restore reported as successful.
- The approval pages and the re-review page say so when an e-mail could not be sent, and name the user.
- Assigning a re-review batch no longer fails after the batch was saved when the e-mail cannot be sent. Before, a second try assigned a second batch.
- After a restore, jobs that were running or waiting when the backup was made are marked as failed. Before, they blocked new backups for up to 15 minutes, and waiting jobs could start.
- Two people who save or publish the About page at the same moment no longer get an error.
- Signing in to an account without an approval decision gives HTTP 401 instead of 500.
- Only one backup or restore runs at a time; a further request gets HTTP 409.
- A backup no longer needs memory for the whole database dump, and a failed one leaves no partial file.
- Bulk approval works again, and approving a user in the edit dialog sends the welcome e-mail with a password.
- Clearing the ORCID of a second user no longer fails. A name, e-mail address or ORCID that is already taken gives HTTP 400 with an explanation.
- Deleting a user account keeps the About page versions that person published (migration `059_about_author_fk_and_empty_orcid.sql`).
- A database outage during sign-in or token refresh gives HTTP 500 instead of "User or password wrong", so it no longer signs users out.
- The request log stores full paths, and a request without a `User-Agent` header no longer fails after its data has been written.
- The log page reads one page from the database instead of up to 100,000 rows, and its totals stay correct on later pages.
- A mail server that does not answer holds up the API for at most 10 seconds.
- Sending a mail can no longer end the API process. libcurl 8.5, which Ubuntu 24.04 ships, reads invalid memory when a mail starts while curl's shared store holds an idle HTTP/2 connection, for example from a lookup at an external database. Mail now has connections of its own.
- A failed save or publish of the About page is reported as an error.
- `GET /api/user/<id>/contributions` without a login gives HTTP 401 instead of 500.
- The restore in the admin area accepts a dump whose views belong to another database account, and a failed restore names the database error.
- Two backup requests at the same moment no longer start two backups.

#### Database, MCP and deployment

- The 3D structure viewer loads AlphaFold structures in production. The Content-Security-Policy blocked the file and the viewer's worker.
- MCP search, correlation and network requests no longer miss results that exist. Filters were applied after the row limit.
- MCP network responses that are shortened to the size budget no longer contain edges without their nodes.
- Backups can be restored again. The backup container writes values for generated columns, which MySQL rejects, so the restore in the admin area and `make db-restore-latest` stopped partway as soon as the database held background jobs. Both now convert the dump, existing backups included, and refuse an unusable dump before they change anything. **Operators:** a restore by hand needs the same filter (see "Backup and restore safety" in the deployment guide).
- `make mcp-local-up` works with production dumps.
- A stopped worker container waits for its current job, also when the signal arrives while the worker is starting. Before, the container exited at once and the job was cut off.
- A failed first CI job no longer turns the "CI Success" check green while all tests are skipped.
- An API that stops in the middle of a migration can be restarted without manual SQL. Seven older migrations failed on the second start, and one of them would have added a second published "About" version.
- The nightly PubTator and ontology jobs refuse an invalid start time instead of queueing jobs without a pause.
- Links with long table filters no longer fail with an nginx error when they are opened directly.
- Images and scripts are sent with one `Cache-Control` header instead of two that differ.
- `make db-restore-latest` keeps the restored views. Before, it replaced two of them with older versions, so the curation comparisons counted inactive entities again and 206 mismatched variation rows became visible.
- MCP lists approved entities whose disease entry became inactive in an ontology update, as the website does. Before, it reported such genes as having no entity (migration 067).
- Migration `068_create_missing_runtime_views.sql` creates `search_mode_of_inheritance_list_view` and `pubtator_human_gene_entity_view` on fresh schema installs so migrations match the legacy schema bootstrap.
- Database helpers and the migration runner clear result sets and release advisory locks before returning or closing connections (`on.exit(..., after = FALSE)`), `generate_xlsx_bin()` uses isolated temp files, `PUT /api/ontology/variant/update` handles NULL/NA comparisons safely without leaking raw DB errors, `PUT /api/re_review/submit` rejects empty field updates with HTTP 400, `/api/publication/validate/<pmid>` is declared ahead of `<pmid>`, and `api/bootstrap/setup_workers.R` sources all snapshot-builder dependencies.
- Nightly CI runs now succeed outside Docker (`CACHE_DIR` support in `api/bootstrap/init_cache.R` and `scripts/ci-start-test-api.sh`) and seed MCP live-verification snapshots with `ANALYSIS_SNAPSHOT_SCHEMA_VERSION` instead of hardcoded `1.2`.
- MCP batch tools strip duplicate nested `publications` and `schema_version` fields; `docker-compose.yml` mounts `./api/data` and `./api/results` into `log-cleanup` and copies built `/app/dist` into `/out` for `seo-prerender`; `scripts/smoke-lane-isolation.sh`, `scripts/verify-msw-against-openapi.sh`, and `make ci-local` match CI behavior.
- Frontend follow-up fixes: `PasswordResetView` normalizes Base64URL JWTs, isolates request/change form contexts (`confirmed:@password`, `min:8`), and skips auth redirect on expired reset tokens; `GeneView`/`EntityView` redirect immediately on cached 404s; `useAuth().syncFromStorage()` avoids per-request object churn; reactive `v-b-tooltip` tooltips use directive bindings; `LoginView` awaits login before toasting; `UserView` preserves contribution counts on refresh and clamps the countdown; `editorDraftSources` clones restored arrays and clears `variationConfirmed` when the server record changed.

### Security

#### Curation and re-review

- Reviewers can change only their own drafts and entities assigned to them for re-review, and can submit or refuse only their own assignments. Everything else returns 403. Curators and Administrators are not restricted.
- A Reviewer without an open re-review of an entity can no longer change the public state of its variation evidence by saving a draft.
- A review or status body can no longer set approval, live or author fields.
- Reviewers can no longer add reviews or statuses to entities that are not assigned to them through `POST /api/review/create` and `POST /api/status/create`.

#### Curation and administration pages

- Form drafts in the browser belong to the account that wrote them and are removed after submitting. The next person on a shared computer was offered the previous user's draft.
- Generated passwords use the browser's cryptographic random source.

#### Search, filters and statistics

- A short search text or a long filter can no longer block the API process for minutes. Filter values were run as regular expressions, and reading a filter took time in proportion to the square of its length. A search term is limited to 500 characters. A URL path is limited to 8192 bytes.

#### Gene pages and charts

- The tooltips of the gene plots and the analysis charts, and the gene search suggestions, escape names from external sources and the database, so markup in them is shown as text.

#### Background jobs and LLM summaries

- Public clustering jobs no longer start LLM generation, which let anonymous visitors spend the Gemini budget and replace published summaries.

#### Accounts, mail, logs and backups

- Container logs no longer contain request bodies, or user names and addresses that are already taken.
- A password-reset token can no longer be used as a login token, and its fingerprint of the stored password uses HMAC-SHA256 instead of MD5.
- Administrator accounts cannot be deleted through `DELETE /api/user/delete`, as was already the case for bulk deletion.
- Production CORS excludes `localhost`/`127.0.0.1` origins, `GET /api/gene/<gene_input>` validates `input_type` before querying, and dynamic `:href` links in `NddScoreModelCard`, `CurationSourcesPopover`, `ModelOrganismsCard`, and `GeneReviewsCoverage` are sanitized through `safeHttpUrl()`.
- MCP session quarantine queries `INFORMATION_SCHEMA.PROCESSLIST` when `performance_schema=OFF` (and fails closed for reverse-proxy accounts), and `mcp_tool_safe()` / MCP analysis services scrub unexpected DB/R errors instead of leaking raw error text or crashing JSON serialization.
- Docker Compose MySQL healthchecks pass credentials via `MYSQL_PWD` instead of command-line arguments, and `.github/workflows/gh-pages.yml` drops the unused `actions/configure-pages` step from `build` to preserve least-privilege `contents: read`.
- Upgraded Docker Compose images (`traefik:v3.8.0`, `axllent/mailpit:v1.34.1`) and frontend dependencies (including `dompurify`, `axios`, `cross-spawn`, `terser`, `minimatch`, and an `unzipper >= 0.12.5` override) to resolve all open Dependabot security advisories.

### Removed

#### Curation and re-review

- Unused write functions that bypassed the current checks: `services/review-service.R`, `services/status-service.R` and the unused parts of the entity, publication and re-review modules.

#### Curation and administration pages

- Unused curation dialogs and an unused example component.

#### Search, filters and statistics

- The unused `services/search-service.R`.

#### Tables, links and sessions

- Unused frontend code: the old axios service, API clients and types without a caller, the unused SEO module, the old search bar, `AppBanner.vue`, and the dead filters of the panels table; removed unused `html2canvas` and bare `swagger-ui` packages and moved `axios` to runtime `dependencies`.

#### Gene pages and charts

- Unused gene plot components and an unused scrollbar composable.

#### Background jobs and LLM summaries

- `PUT /api/llm/prompts/<type>`, which accepted prompt changes and discarded them.

#### Imports and external sources

- `POST /api/publication/pubtator/update`, which ran the update inside the request. Use `POST /api/publication/pubtator/update/submit`.
- Unused functions for the OLS, OXO, HGNC and Ensembl web services.

#### Accounts, mail, logs and backups

- Unused account functions, the unused log-file reader and `api/scripts/create_about_content_table.sql`.

#### Database, MCP and deployment

- The unused `app/docker/nginx/prod.conf`, `make verify-gate` with its script, and five redundant database indexes (migration 064).
- MCP no longer announces cluster validation metrics, which it never returned.

## [0.39.0] - 2026-11-26

MCP release: the read-only MCP sidecar follows the Genetics Tool Server (GTS) v1 Core rules, checked with [gts-conformance](https://github.com/berntpopp/gts-conformance) v0.3.0. Tool names, parameters and payload fields are unchanged; the payload is now wrapped.

### Changed (breaking for MCP clients)

- **Every MCP tool result is a [GeneFoundry response envelope](https://github.com/berntpopp/genefoundry-envelope) v1.2**: `success`, the unchanged SysNDD payload under `result`, provenance under `_meta` (`source: "sysndd"`, `data_version`, `retrieved_at`, `request_id`, `elapsed_ms`), `unsafe_for_clinical_use: true` and the outer `schema_version`. Clients read the former top-level fields from `result`.
- **MCP errors** set `success: false`, `error_code` from the closed vocabulary `invalid_input`, `not_found`, `ambiguous_query`, `upstream_unavailable`, `rate_limited`, `internal`, `message` and `retryable`; argument errors add `field` and `allowed_values`. The SysNDD `error` object (`error.code`) stays beside them. Legacy codes map as `temporarily_unavailable` and `snapshot_missing` → `upstream_unavailable`, `unsupported_parameter` → `invalid_input`.
- **`serverInfo`** is `name: "sysndd-mcp"` (namespace token `sysndd`) with the SysNDD release as `version` (was "SysNDD read-only MCP" with the framework's `0.0.1`).
- Each tool's `outputSchema` describes the envelope; every required and array parameter carries `examples`.
- Error messages no longer repeat a caller's unknown parameter name, NDDScore gene or section value.

### Added

- `GET /health` on the MCP sidecar returns `status`, `name`, `version` and `transport`; a request with an unsupported `MCP-Protocol-Version` header gets `400`.
- `make mcp-local-up` / `make mcp-local-down` run the MCP sidecar of the current checkout (for example a release tag) on a restored database dump at `127.0.0.1:8787`, with no API, frontend or deployment.

### Fixed

- MCP `structuredContent` now equals its `content[]` text mirror: the transport serializes JSON `null` as `null` instead of `{}`.

## [0.38.8] - 2026-11-22

Copy release: the home page summary matches the curators' wording in the tutorial videos.

### Changed

- The home page summary reads "Curated gene-disease relationships for clinics, diagnostics, and research." (was "clinical diagnostics, counseling, and research"), as worded by the curators for the tutorial videos.

## [0.38.7] - 2026-11-21

Gene network release: the network layout is computed once on the server when the analysis snapshot is built, and the browser draws the stored positions in short frames. The network is still drawn when the visitor clicks "Show interactive network".

### Fixed

- **Gene networks** no longer stays on "Running layout..." after the network has drawn: the loading overlay now clears when the graph mounts in one pass.
- The cluster tooltip counts the genes of its cluster correctly.
- Filtering the network re-shows only hidden elements instead of restyling the whole graph.

### Performance

- The `gene_network_edges` snapshot build computes and stores the fCoSE display layout, so `/api/analysis/network_edges` reports `display_layout_status` "available" and browsers no longer run the layout themselves. If the layout step fails, the snapshot is stored without positions and the browser computes the layout as before.
- Rendering: clusters are flat boxes instead of compound nodes, gene labels appear from zoom 1, the view is framed from the stored positions before the first paint, and edges are added in batches of 500 per frame. Mounting the default view (2,154 genes, 4,110 edges) adds almost no blocking time (was 487 ms), and a hover frame takes 75 ms (was 273 ms).

### Deployment note

- After deploying, refresh the network snapshot once with `POST /api/admin/analysis/snapshots/refresh` and the body `{"force": true, "analysis_type": "gene_network_edges"}`, then check that `/api/analysis/network_edges` reports `display_layout_status` "available". Snapshots built before this release keep working; the browser lays them out itself.

## [0.38.6] - 2026-11-21

UI quality release: every page of the app (65 public, curation and admin views) was audited at 1920×1080, 1366×768 and 390×844 with Lighthouse, axe-core and Playwright (layout shift, long tasks, overflow and cut-off text), and every finding rated P1 or P2 is fixed. axe serious/critical violations went from 163 elements on 26 pages to 0, the worst Lighthouse accessibility score from 90 to 96 (62 pages score 100), the worst load layout shift from 0.501 to 0.049, and the gene networks page from Lighthouse performance 63 / 37 (desktop / mobile) to 100 / 89.

### Fixed

- **Comparisons** no longer read "Genes: undefined", and the comparison panels say what their bars show (the C1 wording "unique to that intersection" contradicted the counts).
- **Panels**, **Publications** and **PubTator** headers read "Showing 1–4 of 4" instead of printing the page size ("Loaded 10/5"); Panels columns read "HGNC ID", "UCSC ID" and "BED (hg19)".
- **Modify Entity** and the review forms no longer show, or save, a literal "NA" for an empty comment.
- **Dates** on the data-release archive, admin pages and logs are shown in a readable form instead of raw timestamps; log times are UTC and log durations use their real unit.
- **Approve all N** on the review and status approval pages, and its confirmation dialog, count every pending row the server approves, not only the filtered rows.
- Table headers count the rows shown ("Showing 41–40 of 30" is gone) and the pager keeps its place.
- At 768–1,100 px fixed-width columns no longer collapse: Manage Users names no longer run over the e-mail column and the approval tables keep their Actions column; wide tables scroll inside their card.
- Approval cards, filters and actions stay inside the card on phones; small badges have a 12 px floor.
- Changing gene while its structure is loading no longer shows the previous gene's structure.
- Missing values read "—" or "Never" instead of "NaN", "0.00" or "NA" (publication counts, correlations, FDR, annotation sources).
- The "needs a role" message after following a protected link names only a real page and role.
- Sign-in shows an inline error after a failed attempt instead of marking the fields valid.

### Changed

- **Gene networks** draws the interactive network when the visitor clicks "Show interactive network"; the layout is computed off the main thread and stopped when leaving the page.
- The navbar collapses behind its menu button below 1,200 px, so the Curation, Review and user menus stay reachable on narrow windows.
- The re-review "New batch" indicator is a button.
- The API sends missing values on the entity review/status, data-release, backup and admin routes as JSON `null` instead of the string `"NA"`. The app handles both; external clients that test for `"NA"` should test for `null`.

### Performance

- Gene networks: blocking time during load fell from 8,023 ms to 203 ms at 1366 px.
- Cluster views, analyses, entity and admin pages reserve their space while loading, so they no longer jump when data arrives.

### Accessibility

- 0 axe serious or critical violations on all 65 pages: colour contrast, named buttons and controls, labelled search boxes and selects, loading announcements, announced copy actions and repeated sign-in errors.
- Escape no longer closes a dialog while it is saving.

## [0.38.5] - 2026-11-21

Dependency release: the Dependabot pull requests opened after 0.38.4 (#715–#719) are rolled into one change. These are tooling and development-image upgrades, mostly major versions of test and build tools. The Traefik v3.7.18 and Mailpit v1.34.0 images include upstream security fixes (five Traefik advisories, one Mailpit advisory); none of the changes fixes a vulnerability in SysNDD's own code. No API, database or behaviour changes. `rocker/r-ver` 4.6.2 (#714) is not included: that image is Ubuntu 26.04 only, where the API image and CI cannot build R packages yet.

### Changed

- **MSW 2 → 3 test-setup migration.** `server.listen()` now passes `onUnhandledFrame: 'error'` (MSW 3 ignores the old `onUnhandledRequest` key and would fall back to `'warn'`, letting an unmocked request through). MSW 3 intercepts Node `fetch` at the socket layer, so mocked responses settle later than before: specs use the new `flushRequests()` test helper, which waits until no mocked fetch is in flight, or `vi.waitFor()` on the asserted state. MSW no longer escapes fake timers, so polling specs fake only `setInterval` / `clearInterval`.
- Specs that had to be loosened during the migration check exactly what they checked before: exact refresh counts in `useManageReReview`, a single in-flight poll in `useAsyncJob.ownership`, and settled mount requests in `ApproveUser`, `ManageLLM` and `ManageOntology`.

### Dependencies

- Bumped `msw` 2.15.0 → 3.0.7 (#719).
- Bumped `jsdom` 30.1.0 → 31.0.1 (#718). No code change; requires Node ≥ 24.15, which CI and the images use.
- Bumped `vite-plugin-pwa` 1.3.0 → 2.0.0 (#717). No code change: 2.0 widens the `@vite-pwa/assets-generator` peer range and requires Node ≥ 20.19. The service worker precache list is unchanged.
- Bumped `@vue/test-utils` 2.5.1 → 2.6.0 (#716). No spec mutates a mounted prop in place, so the shallow-reactive props change does not apply.
- Bumped the Docker Compose images group (#715): `traefik` v3.7.17 → v3.7.18 (its migration notes on Ingress-NGINX TLS options, BasicAuth password length and dot-segments do not apply to this Docker-provider setup) and `axllent/mailpit` v1.33.0 → v1.34.0 in the development and Playwright stacks (the removed deprecated flags are not used).

## [0.38.4] - 2026-11-21

Security and dependency release: every open Dependabot alert on master is fixed and the four open Dependabot pull requests (#690, #705, #706, #707) are rolled into one change. `npm audit` reports 0 vulnerabilities. No API, database or behaviour changes.

### Security

All advisories are in frontend (`app/`) dependencies; most affect only the development and build toolchain, not the shipped bundle.

- **`proxy-addr`** 2.0.8 (critical): IP spoofing via an IPv4-mapped IPv6 trust subnet (GHSA-jqcg-44mw-7w3h).
- **`undici`** 8.13.1: TLS certificate validation bypass via dropped Agent TLS options (GHSA-2m5v-pch6-74hx), cache poisoning and cross-user disclosure via cross-origin redirects (GHSA-4w7w-5xrc-9h26), DoS via TLS 1.2 renegotiation (GHSA-qrxm-fqhp-jwvm), excessive content-encodings (GHSA-xjj6-f33q-929c) and unbounded WebSocket PONG buffering (GHSA-9fm3-97px-rjf6).
- **`follow-redirects`** 1.16.3: credential headers kept across redirects (GHSA-8r9p-f939-6h3c, GHSA-q3jh-wrc6-jgq8, GHSA-mrwp-f3q8-3g9p).
- **`body-parser`** 2.4.0: DoS via trailing bytes after a compressed body (GHSA-27r3-jxmh-p828).
- **`compression`** 1.8.2: memory leak on premature response close (GHSA-vc2v-76pw-4v95).
- **`brace-expansion`** 1.1.22 / 2.1.8 / 5.0.13: stack exhaustion and quadratic-time expansion DoS (GHSA-6j4f-fj2g-mc7p, GHSA-qhr7-859c-m2p7, GHSA-q2hr-2g5m-vwhr).
- **`source-map-js`** 1.2.4: event-loop DoS through indexed section offsets (GHSA-68fv-2mgg-jv7q).
- **`markdown-it`** 15.0.3: quadratic-time link reference definitions and inline HTML parsing (GHSA-gfr2-rv44-r23c, GHSA-vfgh-jcmw-g37q).
- **`dompurify`** 3.4.18: IN_PLACE, SMIL `attributeName` and SAFE_FOR_TEMPLATES bypasses (GHSA-p98j-92pf-mc4p, GHSA-mrv2-3pqr-j5jr, GHSA-6688-9rhm-gjv2, GHSA-c6gr-qvv4-5v3f, GHSA-cg2g-xh64-v4q7).
- **`vite`** 7.3.8: files outside `server.fs.allow` served (GHSA-rq7h-c2jc-7f22), cross-origin script execution through custom middleware (GHSA-9jrq-w75r-8gcw), and the bundled `launch-editor` command-execution and Windows escaping issues (GHSA-r825-w8mm-5pxw, GHSA-587h-7wmj-h5pm, GHSA-698v-4r3x-3vcv).
- **`@vitest/ui` / `@vitest/mocker`** 5.1.1: `server.fs.deny` misapplied (GHSA-p458-7748-mcp3), code injection via manual mock registration (GHSA-qxg6-89mg-rqv8) and backslash traversal of the redirect allowlist (GHSA-xp26-3454-mjgp).
- **`fast-uri`** 3.1.9: scheme injection and spoofing, host confusion and path equivalence (GHSA-333x-w4r6-6crp, GHSA-w74x-v6f9-j3xg, GHSA-wjr9-j795-jxcr, GHSA-xhq7-xmqj-769h).
- **`qs`** 6.17.1: uncaught TypeError in `stringify` with `arrayFormat: 'comma'` (GHSA-6pq8-jhm2-2vcw).
- **`serialize-javascript`** 7.1.4: XSS via an unescaped `</script` (GHSA-m5mm-p8h7-m29v).
- **`minimatch`** 11.0.9: globparts amplification DoS (GHSA-g3hv-75wg-m249).
- **`axllent/mailpit`** v1.33.0 (development compose only): includes the GHSA-379p-g4f4-hq5h fix.

Override floors are raised to the first patched release for `fast-uri`, `qs`, `serialize-javascript` and `brace-expansion` 1.x / 2.x / 5.x. New overrides move `minimatch` 10 → 11 and `glob` 11 / 13 → 14, because the latest `js-beautify`, `workbox-build` and `@swagger-api/apidom-reference` still require the vulnerable majors; the calls they make behave the same.

### Changed

- **`@vueuse/core` 14 → 15** (#690). None of the v15 breaking changes reach SysNDD: the app uses `useClipboard`, `useDebounceFn`, `useIntervalFn`, `useLocalStorage` and `useUrlSearchParams`, none of which lost options (the removed timer options belong to `useNow`, `useTimestamp` and `useCountdown`; `useIntervalFn` keeps `immediate`). `bootstrap-vue-next` keeps its own nested 14.x copy, as before.
- **`vue-tsc` is held at 3.3.11.** 3.3.12–3.3.14 mis-parse `//` inside template attribute values (vuejs/language-tools#6264, #6322, #6360); Dependabot skips exactly those releases.

### Dependencies

- Bumped the app production minor/patch group (#707, 15 updates, including `dompurify` and `markdown-it`) and the dev-dependencies group (#705, 23 updates, including `vite` 7.3.8 and `vitest` / `@vitest/ui` / `@vitest/coverage-v8` 5.1).
- Bumped the Docker Compose images group (#706): `mysql` 8.4.11 → 8.4.13, `traefik` v3.7.13 → v3.7.17, `axllent/mailpit` v1.31.1 → v1.33.0.

## [0.38.3] - 2026-11-21

### Added

- **Administrators can reactivate a deactivated entity.** `POST /api/entity/reactivate` (Administrator only) sets `is_active` back to 1 and clears `replaced_by`; reviews and statuses are untouched, the change is logged with the administrator's user id, and the statistics caches are invalidated. It refuses with 404 for an unknown entity and 409 when the entity is already active or an active entity already covers it — its recorded replacement (followed through inactive hops) or an entity with the same gene, inheritance and disease in any ontology version — and names that entity. Modify Entity shows Administrators a "Reactivate a deactivated entity" panel with a confirmation step and the API's reason shown inline on refusal. (#711)

### Fixed

- **A re-review can no longer be submitted before its review is saved.** "Submit entity review" stays disabled until the review is saved (saving it unchanged records "checked, nothing to change"); the reason is shown in a tooltip that keyboard users can reach. `PUT /api/re_review/submit` rejects an unsaved entity with 400, so stale tabs and direct API calls follow the same rule. (#708)
- **Correlogram cells drill down to the set the coefficient was computed on.** Both the phenotype and the variant correlogram now link to the NDD, Definitive entities that carry both terms (phenotype links select present annotations). The entity list previously treated `all(vario_id,A,B)` like `any()`; it now requires every term. The phenotype filter toolbar labels these filters "present: <term>". (#709)
- **Deactivation errors.** Deactivating without a replacement entity failed with 500 for every entity; it now stores no replacement. A replacement id that does not exist returns 400 instead of 500, and the Submit button stays disabled until the confirmation is ticked.
- **Malformed entity write bodies return 400, not 500.** Create, rename, deactivate and reactivate reject an empty, non-object or invalid-JSON body and invalid ids or fields with a problem+json 400, including invalid JSON sent without a Content-Type.
- **Pagination links can be followed.** Entity and gene list links omitted the resource path, variant, phenotype and panels links doubled the `/api` prefix (404 on the live site), comparisons pointed at a non-existent route, and a followed panels self/next link failed with 500. All list endpoints now build their links in one place and percent-encode filter values, so links with spaces (for example "Autosomal dominant") also work from the panels `.xlsx` links sheet.
- **Panels inheritance filter.** With the gene's top category applied, a gene could pass on the category of one entity and the inheritance of another (FBXO11 was listed under Definitive + autosomal recessive through a Refuted entity). Only entities in the gene's top category are now matched and listed.
- **`GET /api/list/inheritance` no longer returns 500.**
- **Search.** Searching an exact entity id (for example 1848) opens that entity, and Modify Entity lists the exact id match first (a short id such as "61" previously fell off the result page); if that extra lookup fails, the other results stay.
- **Session-expiry warning.** Since the Vue 3 migration the Token countdown in the user menu never mounted and the "Session ending soon" toast never appeared; both work again.
- **Gene page Model Organisms card.** When MGI or RGD is unavailable the card stays and the organism reads "Temporarily unavailable" (it printed "Error", or was replaced by the raw request error when both failed).
- **Reviewers no longer trigger a 403 when opening a review form.** The Curator-only VariO suggestions are requested only for Curators and above.
- **Review workflow.** The review and status edit modals stay open until the save succeeds, so a failed save no longer loses input; the "Submitted" quick filter now excludes approved rows; "New batch" respects every filter; counts are pluralised ("1 entity").
- **Tables and exports.** The panels `.xlsx` export honours the Columns choice; the "Loaded n/total" caption reports rows actually loaded; filter labels no longer show raw API field names.
- **Create Entity.** NDD Phenotype is an unanswered Yes/No choice instead of a switch that read "No" while blocking Next.
- **Password reset** enforces the server's password complexity rules in the form.
- **GeneReviews coverage** serialises missing values as `null`, so unchecked rows read "Not checked" instead of "Available, not linked".
- **External proxy budgets.** Global `EXTERNAL_PROXY_*` settings no longer shorten the explicit per-call budgets of the MONDO SSSOM and gnomAD batch lookups.
- **MCP reader provisioning.** The pinned MySQL 8.4 render hash of the migration 054 LLM-summary view was wrong, so the SELECT-only reader provisioner rejected a correctly migrated database with "MCP projection view attestation failed". It now attests.
- **Wording.** "GeneReviews" label, the re-review batch tooltip, long-form release dates and "License" spelling.

### Changed

- **The MCP smoke test checks GET and DELETE `/mcp`.** The stateless streamable-HTTP server must answer both with 405; `make test-mcp-smoke` now asserts it and fails when they reach the website. Production currently routes only POST `/mcp` to the MCP sidecar; the routing fix is in the deployment configuration (berntpopp/sysndd-administration#22) and must be deployed separately. (Refs #710)
- **CI runs again.** GitHub moved `ubuntu-latest` to 26.04 on 2026-10-26, which broke every R job on master for four weeks (no R 4.6.0 binaries, GCC 15 cannot build older packages, and a cache built there). The R jobs now run on `ubuntu-24.04` and install from the same dated Posit Package Manager snapshot as `api/Dockerfile`, so CI tests the binaries production runs; they restore `mcptools` after its dependencies, as the image does. Node, Docker and smoke jobs run on an explicit `ubuntu-26.04`, and no job uses `ubuntu-latest`, so an image change is a reviewed commit.
- **Development tooling.** `make docker-dev` and the README no longer advertise the unpublished direct API port 7778, and the Zenodo release scripts default to the Traefik base URL.

## [0.38.2] - 2026-10-01

### Added

- **Preprint announcement on the home page.** A slim, dismissible strip above the home hero links to the SysNDD preprint on bioRxiv (doi: 10.64898/2026.09.29.755401) and offers a one-click "Copy citation". It is a labelled complementary landmark (not an alert), is built from existing design tokens, and remembers its dismissal per DOI in `localStorage` — so a later publication with a new DOI is announced again. The publication record lives in one place, `app/src/constants/publication.ts`.
- **`CITATION.cff` and a README "Citation" section.** GitHub's "Cite this repository" now returns the preprint as the preferred citation.

### Changed

- **The citation policy recommends the SysNDD preprint.** The About page's "Citation Policy" names the preprint as the primary citation and keeps the 2016 SysID publication as the reference for the predecessor database; the "manuscript in preparation" note is gone. Migration `057_about_citation_preprint.sql` publishes this as a **new** version of the About content — a copy of the latest published sections with only the citation section replaced, so the earlier version stays in the CMS history and every other section is untouched. It is a no-op if the published citation section already names the preprint DOI. Unpublished administrator drafts are not rewritten and still hold the old citation text: update the citation section in a draft before publishing it. The frontend fallback content, the admin editor's default template, and the documentation preface ("How to cite") carry the same recommendation.

## [0.38.1] - 2026-09-21

### Fixed

- **MCP edge smoke no longer races Traefik's Docker provider.** `scripts/tests/test-mcp-traefik-edge.sh` waited only until the Traefik API answered and then asserted on the router list; on a cold CI runner the API comes up before the provider has discovered the containers, so the `mcp-*@docker` routers were briefly absent and the "Smoke Test (prod stack)" job failed on `master` with exit 1 and no output. The script now waits until the four routers are enabled (up to 60 s), and any failed assertion names its line and prints Traefik's router list and last log lines before cleanup. Reproduced locally by starting the MCP backend 4 s late: silent exit 1 before, PASS after.
- **A failed GitHub Actions cache upload no longer fails the prod-stack smoke job.** The API image build exports its layers with `cache-to: type=gha,mode=max`; the cache backend intermittently rejects large uploads (`error writing layer blob: not_found`), which failed the job on `master` even though the image itself had built. The export now carries `ignore-error=true` — the cache is an optimisation, not a gate.

## [0.38.0] - 2026-09-21

### Security

- **Patched `js-yaml` prototype-pollution advisory (GHSA-2883-xcg3-v3hh, high).** The single runtime copy (pulled in by `swagger-ui` / `swagger-client`) moves 4.3.1 → 4.3.2 as part of the `swagger-ui` 5.33.0 bump; `npm audit` reports 0 vulnerabilities. No override was needed.

### Fixed

- **Phenotype clustering no longer releases the worse of two k-means optima.** The MCA/HCPC consolidation ran k-means once, from the Ward-cut centroids. On the public phenotype snapshot 196 that start converged to the higher-inertia of two local optima (within-cluster inertia 0.3603 vs 0.3530, mean silhouette 0.145 vs 0.183), and removing a single entity could flip the released partition between them — which is why the partition re-split between two snapshots on near-identical input. The consolidation now runs from the Ward-cut centroids **and** from 100 seeded random starts and releases the lowest within-cluster inertia, deterministically (ties: Ward-cut start, then seed order). Deleting 20 random entities (1%) 40 times over, the legacy procedure flipped basin (ARI ≈ 0.35) in most trials; the new one holds k = 3 in 39 of 40 and stays at ARI ≥ 0.93 whenever k holds. What multi-start cannot fix is that the k rule itself is nearly tied on this input (W(3)/W(2) = 0.901 vs W(4)/W(3) = 0.914): in the remaining trial it tipped to k = 4. That margin is now served (`k_selection`). `iter.max` was raised from 10 to 100 and convergence is recorded. **Membership changes**: `CLUSTER_LOGIC_VERSION` is bumped, so deploy with the membership-change runbook (restart workers, force-refresh `phenotype_clusters` then `phenotype_functional_correlations`, force-regenerate phenotype LLM summaries). Existing snapshots are not rewritten. (#679)
- **The k rule is robust on degenerate input.** Numerically-null within-cluster inertia is treated as zero and k is capped at the number of distinct coordinate rows; the legacy rule chose k from ~1e-33 SVD-noise ratios on crisp, duplicated profiles (a two-block input came back as seven clusters). (#679)

### Changed

- **The number of phenotype clusters is computed by SysNDD, not by FactoMineR.** `gen_mca_clust_obj()` no longer calls `FactoMineR::HCPC`; the new pure module `api/functions/analysis-phenotype-consolidation.R` owns the Ward tree, the documented k rule (k in 3..25 minimising W(k)/W(k-1)) and the consolidation, and FactoMineR supplies only `MCA` and `catdes`. HCPC's automatic cut changed between releases (2.13 selects k = 3 and 2.17 selects k = 8 from identical coordinates), so the version pin was the only thing holding the released k in place. With the random starts switched off the new procedure reproduces HCPC 2.13 label-for-label. (#679)
- **FactoMineR 2.13 → 2.17** (adds `irlba`, `showtext`, `sysfonts`, `showtextdb`). 2.17 switches to a truncated, randomly-started SVD (irlba) when `ncp` is small, which on production-shaped input is only approximate (~3e-4 in the coordinates), seed-dependent, and truncates `eig`; `phenotype_mca_fit()` therefore always requests the full spectrum and keeps the leading 8 columns — exact, seed-free, and bit-identical to what 2.13 returned — for the served partition, the validator and the reproducibility bundle alike. The cluster descriptions go through a version-proof `catdes` wrapper (2.17 adds an `n` column and an `html.table` argument), a cluster with no significant description no longer crashes the clustering call, and the FactoMineR version is part of the phenotype cache fingerprint. `test-unit-phenotype-package-drift-guard.R` pins coordinates, k, the partition and the served shapes across package updates. (#679)
- **Folded frontend dependency updates (Dependabot #680 + #681).** Production: `vue` 3.5.42 → 3.5.43, `bootstrap-vue-next` 1.1.0 → 1.2.1 (adds `useToast().hide/hideAll`, fixes an orchestrator destroy deadlock and forwards exposed items from `BFormSelect` / checkbox / radio groups), `swagger-ui` + `swagger-ui-dist` 5.32.15 → 5.33.0, `@unhead/vue` 3.4.0 → 3.4.1, `cytoscape` 3.34.2 → 3.34.3, `dompurify` 3.4.14 → 3.4.15, `markdown-it` 15.0.1 → 15.0.2. Development: `vitest` / `@vitest/ui` / `@vitest/coverage-v8` 5.0.0 → 5.0.1, `@playwright/test` 1.62.1 → 1.63.0, `jsdom` 30.0.1 → 30.1.0, `eslint-plugin-vue` 10.10.0 → 10.11.0, `cssnano` 9.0.2 → 9.0.5, `lint-staged` 17.4.1 → 17.5.1, `prettier` 3.9.6 → 3.9.8, `sass` 1.104.0 → 1.104.1, `@vitejs/plugin-vue` 6.0.8 → 6.0.9, `@vue/compiler-sfc` 3.5.42 → 3.5.43, `@vue/test-utils` 2.5.0 → 2.5.1, `@testing-library/dom` 10.4.1 → 10.4.2, `@types/node` 26.5.0 → 26.6.2.
  The lockfile was resolved with `npm install --package-lock-only` (minimal churn) rather than regenerated, and compared as data against both Dependabot lockfiles: every **production**-tree version is identical to Dependabot's, including `@swagger-api/apidom-*` moving 1.12.0 → 1.11.6 (an exact pin inside `swagger-client` 3.38.2, not a regression introduced here). Disclosed differences, all development-only and patch/minor: `@types/node` 26.6.2 (Dependabot: 26.6.1), `@asamuzakjp/css-color` 7.0.1 (7.0.0), `@asamuzakjp/dom-selector` 9.2.1 (9.2.0), `@colordx/core` 6.6.0 (6.5.0), `postcss-calc` 11.2.1 (11.2.0), `whatwg-url` 17.1.2 (17.1.1), `electron-to-chromium` 1.5.433 (1.5.431), plus `@csstools/css-tokenizer` 4.0.1 and `lru-cache` 11.5.3, which neither PR touched. The `vitest` and `@vitest/ui` manifest ranges were raised to `^5.0.1` alongside `@vitest/coverage-v8` (Dependabot bumped those two in the lockfile only) so the three stay in lockstep. (#680, #681)

### Added

- **Optimisation landscape, selector curve and continuity in the phenotype validation block** (`validation_schema_version` 2.1): `consolidation_landscape` (number of starts, basins vs micro-variants, chosen and runner-up inertia, share of starts reaching each, whether the Ward-cut start reached the chosen basin), `k_ward_ratio_curve` (the quantity k is actually chosen by), `k_selection` (runner-up k and the ratio margin — how contested k itself was), `continuity` (adjusted Rand index and per-cluster Jaccard against the public snapshot being superseded), `procedure_version`, `k_rule` and `factominer_version`. All additive and excluded from `payload_hash`. The snapshot's applied-params block and the reproducibility bundle record the procedure version, k rule, multi-start configuration, k-means algorithm, and the FactoMineR and R versions. New env `ANALYSIS_PHENOTYPE_CONSOLIDATION_STARTS` (default 100; part of the phenotype cache fingerprint). (#679)


## [0.37.0] - 2026-09-08

### Added

- **External Proxy Circuit Breaker and Client Identification.** Implemented an in-memory circuit breaker (`sysndd_circuit_breaker`) with configurable failure thresholds, cooldown intervals, and half-open state testing for all outbound HTTP providers (Ensembl, gnomAD, HGNC, PubTator, UniProt, AlphaFold, MGI, RGD); injected custom `User-Agent` (`SysNDD-External-Proxy/1.0`) and contact headers. (#663)
- **Table Hash LRU and File Retention Policies (Migration 056).** Added `last_used_at` timestamp column to `table_hash` with index `idx_table_hash_last_used` for automatic LRU pruning; added scheduled cleanup routines for dated snapshots, temporary export results, and log files. (#671)
- **Memory Safety Guardrails and Export Limits.** Enforced maximum pagination limit (`MAX_PAGE_SIZE = 10,000`) and export ceiling (`MAX_EXPORT_ROWS = 10,000`) with clear metadata warnings, preventing memory exhaustion from unbounded requests. (#672)

### Changed

- **Native Excel Generation via `writexl`.** Replaced Java-based `xlsx`/`rJava` dependency completely with native C/R `writexl`, eliminating JVM startup overhead, JNI memory leaks, and headless Java runtime dependencies from Docker images. (#666, #667)
- **Zero-Daemon Default for Mirai Pool.** Set `MIRAI_WORKERS=0` by default to avoid ~630 MB idle memory overhead per daemon in production environments without heavy concurrent tasks; adapted `/health/performance` to accurately report zero-worker status. (#674)
- **Database and Docker Compose Sizing for MySQL 8.4.** Calibrated MySQL memory limits (`innodb_buffer_pool_size=512M` in a 1024M container limit), optimized temptable and performance_schema defaults, configured local syslog/json-file log rotation, and strengthened container healthchecks across API, worker, and cron services. (#661, #662, #668)
- **Upgraded Testing Stack to Vitest 5.** Upgraded Vitest, `@vitest/coverage-v8`, and `@vitest/ui` from 4.1.11 to 5.0.0; updated frontend dependencies and resolved deprecations across 316 test suites. (#655, #656, #657, #658)

### Fixed

- **Async Worker Connection Leak and Exponential Retry Backoff.** Resolved database connection pool exhaustion on worker job failures; implemented jittered exponential backoff for retryable jobs and pruned oversized LLM prompts/payloads from durable MySQL history. (#664, #665, #670)
- **API Log Hygiene and Request Context.** Eliminated noisy startup stdout logging (~230 lines) from core helpers, silenced uninitialized column warnings in PubTator nightly runs, and ensured structured request context is attached to API logs. (#673)
- **Patched Front-end Security Advisories.** Resolved open security advisories across nested dependencies (`qs`, `fast-uri`, `@humanfs/node`) via package overrides, achieving 0 vulnerabilities in `npm audit`.

## [0.36.0] - 2026-09-08

### Added

- **Unified design system and visual tokens across public surfaces.** Overhauled typography scale, subtle border tokens, and cohesive card elevation across Home, Gene, Entity, Ontology, and Analysis views. (#660)
- **Comprehensive Disease Ontology view overhaul.** Rebuilt the Disease Ontology page (`/Ontology/:id`) with a dedicated `OntologyHero`, unified metadata badges, and responsive entity table matching the Gene and Entity detail interfaces. (#660)
- **AI transparency and provenance marking.** Restored clear AI provenance badges on machine-assisted summaries across `PhenotypeClusters` and `GeneNetworks`, distinguishing AI synthesis from peer-reviewed curation verdicts. (#660)
- **Standardized Table Actions Toolbar.** Standardized download (.xlsx), link copying, and filter clearing across `TablesPhenotypes`, `TablesEntities`, `TablesGenes`, and `PanelsTable` using `TableDownloadLinkCopyButtons`. (#660)

### Fixed

- **Eliminate Cumulative Layout Shift (CLS) and table loading flicker.** Stabilized pagination button dimensions by anchoring `TablePaginationControls` (`align="end"`), eliminating a 73–81% CLS shift caused by flex-fill resizing; standardized loading skeleton geometries across all data tables. (#660)
- **Navbar search bar flicker and navigation latency.** Converted search visibility to a pure computed property to eliminate unmounted route flashing; parallelized Home statistics resolution, and equipped autocomplete search with abort controllers. (#660)
- **Colorblind-accessible palette and badge alignment.** Upgraded entity, gene, inheritance, and disease badge palettes for high contrast and colorblind distinctiveness, ensuring pixel-perfect chip alignment. (#660)
- **Phenotype correlogram and cluster formatting.** Fixed sliced X-axis text labels in correlogram SVG rendering, formatted multi-word cluster category strings, and added a continuous color scale legend to the curation matrix plot. (#660)
- **Navigation cleanup.** Consolidated redundant curation matrix navigation item into the unified curation comparisons interface. (#660)

## [0.35.1] - 2026-09-08

### Added

- **Covering index for entity review subquery (Migration 055).** Added `idx_entity_review_primary_approved_date` on `ndd_entity_review(is_primary, review_approved, entity_id, review_date)` to resolve `ndd_entity_view` primary review queries entirely in-index, eliminating full table scans and disk-based temp table sorting.

### Fixed

- **Resolve Plumber query parameter coercion on `/statistics/news`.** Defensively validate and coerce `n` to integer before passing to `dbplyr::head()`, fixing a 500 Internal Server Error when fetching recent entities.
- **Enforce strict Content Security Policy (`connect-src 'self'`) on external gene hooks.** Replaced hardcoded origin prepends with standard relative URLs across `useGeneClinVar`, `useGeneClinVarCounts`, `useGeneAlphaFold`, `useGeneMGI`, and `useGeneRGD`.
- **Eliminate duplicate MySQL container and port collision in development stack.** Removed conflicting compose override in `Makefile`, freeing ~1 GB of idle RAM and preventing port `7654` collisions.
- **Bound background worker memory and CPU quotas.** Added explicit Docker resource limits (`3072M` / `2048M`) for `worker` and `worker-maintenance` containers.
- **Streamline Vue reactivity and pre-bundling.** Consolidated redundant deep watchers and duplicate lifecycle effects in `GeneStructurePlot.vue` and `ProteinDomainLollipopPlot.vue`, and added heavy visualization libraries to Vite `optimizeDeps`.

## [0.35.0] - 2026-09-07

### Added

- **ClinVar condition display and filtering across genomic visualizations.** Gene structure and protein domain lollipop plots now enrich ClinVar variants with phenotypic conditions, complete with search, condition chip toggles, and unified summary badges. (#659)
- **NCBI E-utilities trait enrichment proxy.** New backend integration (`external-proxy-clinvar-traits.R`) resolves condition names from ClinVar variation and trait set records with persistent caching and rate-limited chunking. (#659)
- **Dedicated loading skeletons for genomic visualizations.** Introduced `ProteinLollipopSkeleton` for a polished loading experience that eliminates layout shifts while structures and variants are fetched. (#659)

### Fixed

- **Eliminate Cumulative Layout Shift (CLS) on entity and table views.** Kept search and filtering toolbars mounted in `TablesEntities`, `TablesGenes`, `TablesPhenotypes`, and `PanelsTable` during initial fetch to eliminate layout jumping. (#659)
- **Prevent lollipop marker clipping and overflow.** SVG headroom calculations now dynamically scale with maximum variant count, ensuring tall lollipop stems and count badges stay fully within plot bounds. (#659)
- **Normalize ClinVar placeholder conditions.** Consolidated ambiguous variations of empty, missing, or unspecified trait names into a single unified "Not provided / Not specified" category. (#659)
- **Genomic plot visual clarity and z-ordering.** Splice variants now render as distinct diamond glyphs with purple accent, high-severity variants render in front of lower-severity variants, and exons have rounded geometry. (#659)
- **UI/UX polish and design token alignment.** Resolved contrast, border styling, and responsive layout quirks across mobile and desktop breakpoints following impeccable design guidelines. (#659)


## [0.34.4] - 2026-09-02

### Fixed

- **Analysis-snapshot bootstrap no longer races its own dependencies.** The #447
  startup stagger delays HEAVY presets (`functional_clusters`,
  `phenotype_clusters`) 120s -- but `phenotype_functional_correlations` is light,
  became claim-eligible immediately, and DEPENDS on those two. After any data
  change the dependent ran first, found its dependency snapshots
  `source_version_mismatch`, and failed; and because the worker's generic error
  path set no `next_attempt_at`, the failure was terminal despite
  `max_attempts = 3` (observed in production 2026-09-01 22:03 UTC; the
  GeneNetworks and correlation pages sat on "being prepared" until serve-time
  self-heal happened to resubmit). Three coordinated changes: presets declare
  `depends_on` and the staggered bootstrap schedules a dependent after its
  slowest dependency; a missing dependency raises a typed
  `async_job_transient_error`; and the worker fails transient errors WITH a
  retry time (`TRANSIENT_DEPENDENCY`, env-tunable
  `ASYNC_JOB_TRANSIENT_RETRY_SECONDS`, default 90s), finally wiring handler
  errors into the existing attempt machinery. (#652)

## [0.34.3] - 2026-09-01

### Fixed

- **`get_db_connection()` no longer floods production logs.** The function runs on every
  repository call and opened with an unconditional `message("[get_db_connection] ENTRY")`.
  In production that one line WAS the log: 2,000 of the worker's last 2,000 lines and 1,993
  of the api's last 2,000 (sampled 2026-09-01). With bounded `json-file` logging (10m x 3),
  real diagnostics rotated out within minutes. All five `message()` calls in the function
  now go through {logger} (`log_trace` on the per-call hot path, `log_debug` for reconnect
  paths, `log_warn` for validation failure), so the lines remain available behind the logger
  threshold without destroying the logs' diagnostic value. Guarded by a test asserting the
  hot path emits no unconditional message. (#650)

### Changed

- **`AGENTS.md` is now a lean index rather than a subsystem encyclopedia.** It had grown to
  167,804 characters — past the 150,000-character ceiling agent harnesses load it under, so it
  was at risk of being truncated or dropped entirely, taking every invariant in it along.
  It is now 12,267 characters (-92.7%) carrying only what is genuinely repository-wide: the
  skill index, code organization/quality rules, the verify-before-handoff commands, five
  cross-cutting architecture invariants, and one-line rules that each point at their skill.
  No guidance was deleted. The ~155,000 characters of subsystem detail were relocated
  **verbatim** into 21 `references/` files under the skills that already own those areas
  (`.agents/skills/<name>/references/`), and each `SKILL.md` gained a `## Deep reference`
  section listing them. Three new skills were added for content that had no owner:
  `sysndd-variation-provenance` (#608/#612), `sysndd-curation-data-sources` (comparator,
  MONDO mappings, metadata vocabularies, NDDScore), and `sysndd-r-plumber` (R/Plumber runtime
  footguns). The documentation contract now directs new subsystem knowledge to the owning
  skill, which is what keeps the root file from re-accreting.

## [0.34.2] - 2026-09-01

### Changed

- **Frontend dependencies updated; `bootstrap-vue-next` crosses to 1.x** (supersedes #643,
  #644, #645, #646). The four open Dependabot pull requests all rewrote `app/package-lock.json`,
  so merging them serially would have forced three rebases and three separately-unreviewed
  lockfile regenerations. They are landed here as one resolved tree instead, and the four
  pull requests are closed as superseded.

  Direct dependencies, as proposed: `vue` 3.5.42 (3.5.41), `vue-router` 5.3.0 (5.2.0),
  `cytoscape` 3.34.2 (3.34.1), `markdown-it` 15.0.1 (15.0.0), `@types/node` 26.4.0 (26.2.0),
  `@vue/compiler-sfc` 3.5.42 (3.5.41), `@vue/test-utils` 2.5.0 (2.4.11), `axios` 1.20.0
  (1.19.0), `lint-staged` 17.4.1 (17.3.0).

  **Two resolutions deliberately exceed what Dependabot proposed**, because the manifest
  ranges the pull requests themselves request (`^1.0.1`, `^9.0.1`) admit newer releases:
  `bootstrap-vue-next` resolves to **1.1.0**, not 1.0.1, and `cssnano` to **9.0.2**, not 9.0.1.
  Both were taken knowingly rather than pinned back. 1.0.2 carries a `BFormSelect` fix
  ("preserve empty string modelValue by reordering SelectValue union type") that matters
  directly — this app mounts `BFormSelect` in 84 places — and 1.1.0 adds only an additive
  `BCard` `imgAttrs` prop. cssnano 9.0.2 is bug fixes over 9.0.1.

  The `bootstrap-vue-next` bump's real breaking surface is **0.46.0**, not the 1.0.0 tag;
  1.0.0's only documented breaks are to `BFormRating`, which this app does not use. From
  0.46.0, three changes were assessed against the codebase:

  - **`BFormCheckbox`'s `uncheckedValue` default changed from `false` to `null`.** This is
    load-bearing here: ~40 checkboxes and switches feed typed API payloads, and
    `direct_approval` / `clear_old` are declared `boolean | string` while `problematic` is
    `number | string`. An unchecked switch emitting `null` would silently drop the field
    from the query string (axios omits `null` params) or send JSON `null` where the Plumber
    handler expects `FALSE`/`0`. Neither `vue-tsc` nor the unit suite caught it — the
    component's `modelValue` is loosely typed and no test unchecks a box and reads the value.
    The historical default is restored globally in `app/src/plugins/bootstrapVueNext.ts`
    rather than by patching 40 call sites, and `app/src/plugins/__tests__/bootstrapVueNext.spec.ts`
    fails if that pin is ever dropped.
  - **Orchestrator composables no longer accept an object of nested refs.** `useToast` passes
    `toast.create()` a flat plain object, so it was already in the supported shape.
  - **The package is ESM-only (the CJS build was removed).** The app is `"type": "module"`
    throughout; the production build, the SEO prerender pipeline, and the jsdom test
    environment all resolve it unchanged.

  `cssnano` 9's breaking change is its own move to ESM plus config-loading changes. Neither
  reaches this repo: `cssnano` is referenced by no PostCSS or Vite configuration, so it is
  an inert devDependency here.

  Transitively, the `bootstrap-vue-next` bump pulls `@floating-ui/vue` to 2.x, `reka-ui` to
  2.10.4, and `@internationalized/date`, `@tanstack/vue-virtual`, `ohash`, and `@swc/helpers`
  forward with it; `reka-ui` keeps a nested `@floating-ui/vue` 1.1.11 and
  `bootstrap-vue-next` a nested `@vueuse/core` 14.2.1 (it pins `~14.2.1` while the app
  requests `^14.4.0`). Those duplicates cost effectively nothing after tree-shaking: measured
  against the recorded route baselines, gzipped static-path payload moves by +226 B
  (HomeView), +215 B (SearchView), +908 B (OntologyView), and +333 B (AnalysisView) — under
  0.35% each, with 17–21% budget headroom retained. The 33 removed and 26 changed
  dev-only lockfile entries are the `cssnano` 8→9 preset cascade and `lint-staged`'s
  `picomatch` floor.

  Verified locally: `vue-tsc --noEmit` clean, ESLint 0 errors, 313/313 unit test files and
  2543 tests passing, `make verify-app-bundle-budget` and `make verify-seo-app` passing, and
  `make code-quality-audit` clean.

### Fixed

- **The MCP documentation guard follows its contract to the skill that now owns it.**
  `test-mcp-select-principal-compose.R` asserted that `AGENTS.md` contains a
  `### Read-only MCP sidecar` section. #647 turned `AGENTS.md` into a lean index and
  relocated that content to
  `.agents/skills/sysndd-mcp-readonly/references/sidecar-contract.md`, but left the guard
  pointing at the old location, so it errored on `length(start) == 1L is not TRUE` and
  `make test-api-fast` was red on `master` for every branch cut after that merge. The guard
  now reads the relocated file; every assertion it makes about the public edge contract is
  unchanged and still satisfied.

## [0.34.1] - 2026-08-27

### Changed

- **The read-only MCP transport is now explicitly public and credential-free** (#629). Production Traefik routes protocol traffic on `/mcp` while preserving the browser information page, and bounds the shared service with rate, request-body, concurrency, timeout, Origin-validation, network-isolation, and privacy-minimized logging controls. Client and operator documentation no longer instructs users to provide bearer credentials.
- **MCP protocol compatibility is explicit** (#629). Operational probes enforce negotiated `2025-11-25` while production also accepts `2025-06-18`; documentation records the newer breaking `2026-07-28` revision as a separate future runtime/client/routing migration rather than implying that public exposure upgrades the wire protocol.

## [0.34.0] - 2026-08-26

### Changed

- **Syndromicity is now computed, not model-generated** (#630).
  `/api/analysis/phenotype_cluster_summary` returned a per-cluster `syndromicity`
  string produced by Gemini. It was not reproducible on identical input: cache rows for
  `cluster_hash = f4a3dd1a27…` — same membership, same model, 39 seconds apart — hold
  `predominantly_id`, `mixed`, `predominantly_id`, and one cluster was served as both
  `predominantly_syndromic` and `predominantly_id` under `validation_status: "validated"`.
  Every pre-judge row carried `syndromicity: "unknown"`, so the value consumers actually read
  was the *judge's* `corrected_syndromicity` — invented for a field the generator had declined
  to fill. It also disagreed with the underlying data in the sense readers take it: the largest
  cluster was served as "pure neurodevelopmental" while two thirds of its entities have
  documented extra-neurological organ involvement, because the rule the prompt encoded was
  stated over v.test scores *relative to the database average* while the served word reads as
  absolute.

  Syndromicity is now derived from each entity's own curated HPO annotations under a stated,
  versioned rule (`SYNDROMICITY_RULE_VERSION`), with the thresholds emitted inline in every
  payload so a frozen downstream artifact self-identifies. `api/functions/syndromicity-registry.R`
  is the single source of truth: it classifies all 39 `phenotype_list` terms by role and collapses
  nested terms into one organ system, so kidney + genitourinary counts once rather than twice.
  It is fail-closed in both directions — a new vocabulary term with no entry, or an entry whose
  term was removed, raises rather than silently shifting the numerator or denominator.

  The reported quantity is the fraction of entities with at least one *recorded* extra-neurological
  organ system, with a Wilson 95% interval; the categorical `cluster_call` is a convenience label
  over that. No value is called "isolated": SysNDD records explicit phenotype absence on six rows
  database-wide, so the middle value is `no_recorded_extraneurological_involvement` and
  `insufficient_annotation` stays distinct — "not annotated" must never read as an established
  clinical finding.

  Existing cached summaries keep serving. `cluster_hash` is a hash of the cluster's sorted entity
  set and membership is unchanged, and the retired field is stripped on read rather than forcing a
  regeneration.

- **The MCA quantitative supplementary variables are unified onto the same registry** (#630).
  `phenotype_non_id_count` — which counted the HPO root, both clinical-course modifiers and every
  nervous-system term as a "syndromic feature", and double-counted nested terms — is now
  `extraneurological_system_count`, and the ID-severity term list it depended on had three
  hardcoded copies reduced to one. Verified against the live database: the rewired pipeline
  reproduces the published partition exactly, with identical member sets for all three clusters.
  `/PhenotypeCorrelations/PhenotypeClusters` renders readable labels for these variables through
  a single map shared with the Excel export headers.

- `clinical_pattern` is now an enumerated field rather than free text, validated server-side on
  read. It had already drifted in production between `"progressive metabolic disorders"` and
  `"progressive metabolic/degenerative"` for the same cluster; the observed variants are aliased
  into the vocabulary rather than degraded. Because it retains two syndromicity-bearing values and
  can therefore still contradict the computed measure, responses carry
  `pattern_conflicts_with_computed`. `validation_status` now travels with a `validation_scope`
  string naming what the LLM judge does and does not cover.

### Added

- `GET /api/entity/<id>/syndromicity` — the per-entity computation behind every cluster aggregate,
  so the aggregate is auditable rather than an unverifiable claim. DB-only and approved public data
  only (a second visibility probe runs only when an entity has no annotations, to keep "not public"
  distinguishable from "public but unannotated").
- A `SyndromicityCard` on the phenotype-clusters page, rendered from the cluster row rather than
  from inside the LLM summary card, so deterministic curation-derived data does not disappear when
  a model summary is missing or judge-rejected.

### Fixed

- `POST /api/llm/regenerate` returned 409 `SNAPSHOT_NOT_READY` for every cluster type on a fully
  healthy snapshot: it guarded on `snap$snapshot`, a key neither candidate loader returns, so the
  Administrator regenerate flow had never worked. The unit tests injected a shape no production
  function produces and stayed green throughout.
- The interactive phenotype-clustering submission path collected connect rows without
  `is_active == 1` and probed the memoised clustering function on the **unprepared** matrix, so its
  cache key could never match the served path's and a computed result would have used a different
  active variable set — a #514-class divergence. All three matrix paths now filter, assert the
  supplementary column layout, and prepare the matrix identically.
- The per-column filter map on the phenotype-cluster variable table is derived from the field list
  instead of being hand-listed alongside it; the two could desync, and a field rename threw at
  render time.
- `gen_mca_clust_obj()` called `select()` unqualified, which fails wherever `biomaRt`'s S4 method
  masks `dplyr`'s in the loaded search path.


## [0.33.0] - 2026-08-26

### Fixed

- **An entity rename could silently discard a concurrent approved review — and launder provenance**
  (#640). `svc_entity_rename_full()` read the review, status, publications, phenotypes and
  variation-ontology terms it copies forward **before** opening its write transaction, so a review
  write committing in that window was overwritten by the stale snapshot while the source was
  deactivated with `replaced_by` pointing at an entity that did not reflect it. Post-#612 it was
  worse than a lost update: the carry-forward copies each assertion's `state` verbatim, so a
  concurrent removal-and-approval could put a still-served connect row beside a `rejected`
  assertion, which the public read renders as *curator-authored*. The snapshot is now read inside
  the transaction under a `FOR UPDATE` row lock scoped to that one entity, closing the window by
  construction. The lock was verified to actually block a concurrent writer, not assumed.
- **Five tests that skipped on ambient data now assert for real** (#612). Three clustering-category
  tests required a populated `ndd_entity_view` and a metadata-vocabulary test required an active
  inheritance term — neither exists on a freshly migrated database, so they ran only when an
  unrelated file had left data behind. A fifth, `primary_approved_reviews carries both predicates`,
  was a **static guard that skipped itself** (`skip_if_not(exists(...))`) and so guarded nothing.
  The metadata-refresh test also stopped leaving an inactive `HP:0000006` row behind — the ambient
  state the vocabulary test had been keying off.

- **The curation queue's Confirm and Dismiss rejected every batch** (#612). Plumber parses a request
  body with `jsonlite::fromJSON(simplifyVector = TRUE)`, which collapses a uniform JSON array of
  objects into a **data.frame** — so `items[[1]]` was the first *column*, an atomic vector, and every
  well-formed batch failed with `items[1] must be an object.` Both actions were unusable from any
  real client, including the app's own typed client. The unit and endpoint tests were green because
  both hand-built `argsBody` as a list of lists, which is the `simplifyVector = FALSE` shape; the
  regression tests now build their fixture through the parser and assert it really is a data.frame.
  Found by driving the running stack, not by the suite. Same trap as the force-apply payload tables,
  and the sibling review-write path already handled it.

- **The five newly-awake test failures, none of which was a re-skip** (#612). Loading the real
  schema into CI's test database turned dormant files back on, and five of them then failed for
  reasons unrelated to the code they cover. Each was a distinct defect that had been invisible for
  as long as the file skipped: `LAST_INSERT_ID()` comes back as a `bit64::integer64` whose storage
  is an int64 *bit pattern*, so `sprintf("%d", id)` aborted (two files); a template `version`
  fixture was 34 characters against a `varchar(20)`; a stub written to `globalenv()` was silently
  shadowed by the real function, which `source_api_file(local = FALSE)` had put in the per-file
  test environment, so the production STRING clustering path ran instead; and a block wrapped in
  `with_test_db_transaction()` called production code that opens its own transaction, so it
  asserted `"Data too long"` and actually received `"Nested transactions not supported"` — proving
  nothing. The suite now runs **0 failures with no table drift**.
- **A migration test's restore is registered before its destructive step** (#612). The teardown
  that puts `variation_ontology_assertion` / `variation_ontology_evidence` back was registered
  after ~50 lines of assertions, so any expectation failure in between aborted the block and left
  the shared schema destroyed — for every later file in the run *and* every subsequent run. Found
  by adversarial review; covered by a red test that aborts mid-block.
- **Two tests no longer leak into, or depend on, the shared test database** (#612).
  `test-integration-ontology-mapping-refresh.R` seeded an `OMIM:618524` disease and never removed
  it; `test-integration-mondo-index.R` then *skipped unless that leak was present*, so it passed
  for the wrong reason and would have gone silent the moment the leak was fixed. Both now seed
  what they need and remove only what they created. `test-unit-llm-prompt-template-repository.R`
  also leaked its rows: its cleanup was registered with `on.exit(add = TRUE)` after the
  disconnect, and `on.exit` runs handlers in *registration* order, so the `DELETE` aborted with
  `bad_weak_ptr`.
- **The curation queue rejects a page whose offset would overflow** (#612). `page` accepted
  `.Machine$integer.max`; `(page - 1) * page_size` is 32-bit integer arithmetic in R, so it
  overflowed to `NA` and bound `NA` as the SQL `OFFSET`. It is now capped so the largest accepted
  `page_size` cannot overflow, and an over-large page is the same 400 every other out-of-range
  parameter gets.
- **`save_prompt_template()` returns the column's own type.** It returned `LAST_INSERT_ID()`
  verbatim — a `bit64::integer64` — which compares unequal to the `INT` `template_id`
  `get_prompt_template()` reads back and would serialise as a JSON *string*.

### Changed

- **The two `*.provenance.spec.ts` files exercise the production submit path** (#612). Both
  re-declared the payload mapping inside the test and asserted the copy, and the ModifyEntity
  wiring check counted occurrences of a literal string in the source — so the production path
  could have stopped forwarding `provenance_action` entirely and both files would have stayed
  green. They now drive the real `submitReviewUpdate()`, `useEntityMutations.submitReview()` and
  both `useModifyEntityWorkflows` argument builders against a mocked HTTP client and assert the
  body that is actually sent. Verified by removing each forward in turn and watching exactly the
  corresponding test fail — which matters here because `useCombinedStatusReview` bridges the two
  with `args as never`, so the type checker cannot catch a dropped field.

## [0.32.0] - 2026-08-25

### Added

- **Variation-ontology curation queue** (#612). A Curator-gated cross-entity worklist at
  `/curate/variation-suggestions` over the 8,083 machine-derived annotations the February 2026
  backfill wrote, ~1,981 of which rest on 1-star evidence alone. It spans both
  `active_unconfirmed` and `suggested` — the backfill wrote every row in the former, so a
  `suggested`-only queue would have shown an empty page. Confirm is offered only for terms the
  entity actually serves and Dismiss only for terms it does not: writing `rejected` onto a served
  term would drop it out of the public read's provenance filter and make it render as
  curator-authored. Batches take row locks and write conditionally on the state observed under
  them, and every skipped item is reported with its reason.
- **The three-zone provenance picker on ModifyEntity and ApproveReview** (#612). Both surfaces
  prefilled and resubmitted machine-derived terms with no deliberate-act affordance. They were
  already protected server-side, so this is a UX change: a curator now sees "2 terms need
  confirmation" instead of two silently pre-checked boxes.

### Fixed

- **All three `evidence_json` record shapes now render** (#612). The evidence dialog understood
  one of the three shapes the backfill emits: the external-database batch (2,166 assertions)
  showed `consequence` alone, and the literature batch (182) showed nothing at all. ClinVar review
  stars were in the payload and never displayed. The shapes are now pinned by a fixture shared
  with the R suite and with the writing repository.
- **Approving a review retires assertions the entity no longer serves** (#612). `review_update()`
  unconditionally un-approves the review it edits, so on the ordinary edit-then-approve-separately
  workflow a removed term kept its `active_unconfirmed` assertion and the suggestion queue went on
  offering it. Approval and reconciliation now share one transaction.
- **`svc_approval_review_approve()` accepts a vector of review ids.** Its `"all"` check was
  `if (as.character(review_id) == "all")`, which raises "the condition has length > 1" — so the
  documented multi-id support had never worked.

### Changed

- **CI applies the real schema to its test database** (#612). CI provisioned a MySQL service
  container but an empty one, so all 28 `test-integration-*.R` files skipped silently and
  permanently — which is how the entity-rename suite stayed dormant long enough to hide two
  production defects (#638). `api/scripts/ci-load-test-schema.R` now applies the project's own 51
  migrations before the test step, putting ~570 previously-dormant assertions into every run.
  `make test-db-schema` does the same locally. Turning them on surfaced three fixture defects, all
  fixed here — including one that seeded nothing at all and left three assertions running against
  no data.

## [0.31.3] - 2026-08-25

### Fixed

- **Every unresolvable PMID is named, not just the first** (#612 follow-up). Publications
  are fetched one PMID at a time so each row can be bound to its own metadata, and the
  first failure aborted the run — so a curator submitting two bad references was told
  about one, fixed it, resubmitted, and was told about the next. `publication_write_prepare()`
  now collects `publication_fetch_error` conditions across every fetch and raises them once,
  naming all of them. A failure that is not an unresolvable PMID (no `pmids` field) is
  re-raised unchanged rather than folded into a "not retrievable from PubMed" list.

- **`POST /api/entity/create` no longer answers `error: null` on a publication failure.**
  The endpoint builds `{message, error}` when a `publication_fetch_error` reaches its own
  handler, but `new_publication()` catches that condition one level earlier and returned
  only `{status, message}`, so the field was silently dropped. It now carries the raw
  condition message, matching the endpoint's shape either way.

### Tests

- **Two migration-047 constraint assertions** (#612): `evidence_summary NOT NULL` rejects an
  explicit NULL, and `fk_evidence_assertion` really cascades — the delete removes exactly the
  evidence rows belonging to the deleted assertion and nothing else. Both were verified against
  a deliberately weakened copy of the migration, so neither can pass while proving nothing.

- **The rename tests source the modules they actually need** (#612). `svc_entity_rename_full()`
  calls `variation_provenance_carry_forward_entity()` unguarded, and neither
  `test-integration-entity-rename.R` nor `test-unit-entity-service.R` sourced it — so all seven
  DB-backed rename tests would have errored with "could not find function" the moment they ran
  against a schema-loaded database. Two further gaps of the same class surfaced once they did
  run: `publication-write-preparation.R` (missing outright) and `pubmed-xml-parser.R` (guard-sourced
  through a relative path that does not resolve from the testthat working directory).

- **The two entity-create PMID tests stubbed a function that no longer makes the call.**
  They stub `check_pmid` on `new_publication()`, but #346 moved that call into
  `publication_write_prepare()`, so the real existence check ran and the request failed early
  with a different error than the tests assert. The stubs now target the function that makes
  the calls. Nobody noticed because the file needs a schema-loaded test database, which CI
  does not provision.

- **New end-to-end cover for the provenance carry-forward call site**: a rename copies the
  assertion onto the new entity with state and attribution untouched, leaves the old entity's
  row in place (it is a copy, not a move), and re-attaches the evidence row to the new assertion.

### Documentation

- `AGENTS.md` documents migration `049`'s `origin_review_id` (why a column and not an
  `evidence_json` key, why nullable, why no FK — and that nothing reads it yet, parked under
  #612) and adds a section on the `050`–`053` entity/review agreement invariant, including the
  `053` trap: `information_schema.STATISTICS` holds one row per index *column*, so a two-column
  index made `052`'s `= 1` guard false, silently skipping its `ALTER` while still recording the
  migration as applied. The stale `EXPECTED_LATEST_MIGRATION = 047 / 45L` claim is corrected.


## [0.31.2] - 2026-08-25

### Fixed

- **Publications removed in the re-review tab are actually removed** (#635).
  `useReviewForm.submitForm()` did not submit the curator's selection; it submitted the
  union of that selection and the set loaded from the server. Removing a PMID cleared it
  from the reactive form — which is why the chip disappeared — and the union restored it
  one line before serialisation, so the save reported "Review submitted successfully"
  and `publication_replace_for_review()` dutifully re-INSERTed the row that had just
  been deleted. Reopening the tab, or approving the entity, showed the publication still
  attached. GeneReviews had the identical defect.

  The union was added as a "never accidentally delete an existing publication" guard
  against reactivity issues the current bindings cannot produce: `ReviewFormFields.vue`
  binds `v-model` straight onto the composable's own reactive object, `loadReviewData()`
  is atomic so a partial load cannot open the modal, and the modal never reads a draft
  back. It was also the reason removal worked from Modify Entity but not from re-review —
  the two sibling surfaces (`useEntityInfo`, `useReviewApprovalActions`) never had it. It
  is gone; the live selection is submitted, as everywhere else. **No API change: the
  server was always correct.**

- **A failed review-metadata fetch no longer mints a duplicate review** (#635, found by
  adversarial review of the fix). `Review.vue` decided create-vs-update from
  `review_info.review_id`, populated by `useReviewData.loadReviewInfo()` — which catches
  its errors, reports them, and returns, after which the modal opens regardless. On that
  failure the flag fell to `false` and the save POSTed `/api/review/create`, forking the
  curation record for an entity that already had a review, with its publications
  INSERTed onto the new row rather than replacing those on the old one. The decision now
  comes from `useReviewForm`'s own `reviewId`, whose load is atomic.

- **The publication-count-decrease warning now fires on the path that can lose data**
  (#635). It lived in `publication_replace_for_review()`'s `is.null(conn)` branch, and
  the review write path always supplies `txn_conn` — so the one operation that can drop
  a curated publication logged nothing at all. It is now in the shared write path and
  reads the count on the write connection, making it transaction-local.

- **ClinVar "Conflicting classifications of pathogenicity" is no longer counted
  and drawn as Pathogenic on gene pages** (#607). `"conflicting classifications
  of pathogenicity".includes('pathogenic')` is `true` — `pathogenic` is a
  substring of *pathogenic*ity — and the string contains no `likely`, so every
  client-side visualization filed conflicting variants into the Pathogenic
  bucket. On PCDH12 the Protein View legend read `Pathogenic 46` (13 Pathogenic +
  5 Pathogenic/Likely pathogenic + 28 Conflicting) directly below a
  server-computed ClinVar card reading `P 18`: two contradicting numbers for the
  same gene on the same screen. Every gene was affected in proportion to its
  conflicting-variant count.

  The repair is structural rather than a patched branch. Four independent
  normalizers — three of them wrong, the fourth correct only by the accident of
  special-casing `conflicting` ahead of its substring tests — are replaced by one
  vocabulary matched by **exact string equality** against an explicit table, in
  `app/src/types/clinvarSignificance.ts`, mirrored by
  `normalize_clinvar_classification()` in the API and driven in test by a single
  shared fixture that both suites assert against in both directions. ClinVar
  genuinely aggregates across submissions, so its documented delimiter grammar is
  parsed and each token exact-matched, with one unresolvable token poisoning the
  whole value; a term the table does not know becomes an explicit `unknown` and
  is logged, and can never reach an ACMG tier. `Pathogenic/Likely pathogenic` now
  resolves identically everywhere, which also fixes the 3D viewer and the
  lollipop reporting different P/LP splits for identical input.

  Conflicting classifications are clinically meaningful, so they are given
  somewhere to go rather than being quietly dropped: their own purple legend
  category and filter chip on the lollipop, the gene-structure plot and the 3D
  variant panel, and a `CONF` chip on the ClinVar card, which now reconciles with
  the plots by construction. Two latent defects in the same family are fixed
  alongside — `other` ranked as the *most* severe class when picking an
  aggregated position's colour, and unmapped classes bypassed the gene-structure
  plot's filters entirely.

### Changed

- `markdown-it` 14.3.0 → 15.0.0 (#620), with `@types/markdown-it` removed (15 bundles
  its own declarations). markdown-it 15 uses linkify-it v6, which disables fuzzy links by
  default — bare `example.com` text would silently have stopped auto-linking in
  curator-authored About/CMS content while `https://example.com` kept working. The
  previous behaviour is restored explicitly with `md.linkify.set({ fuzzyLink: true })`,
  and `useMarkdownRenderer` gains its first unit test, pinning that plus the
  `html: false` escaping path, the DOMPurify allowlist, and the `javascript:` href sink.
- Dependency bumps folded in: production minor/patch group (#633 — `vue` 3.5.41,
  `pinia` 4.0.3, `dompurify` 3.4.14, `cytoscape` 3.34.1, `swagger-ui` 5.32.14,
  `@unhead/vue` 3.4.0, `@vueuse/core` 14.4.0), dev-dependency group (#634 — `eslint`
  10.9, `typescript-eslint` 8.67, `vue-tsc` 3.3.11, `sass` 1.103.1, `axios` 1.19.0,
  `@playwright/test` 1.62.1 and others), and `axllent/mailpit` v1.30.7 (#628).

  Because the three npm branches conflicted on `app/package-lock.json`, the lockfile was
  regenerated from the merged `package.json` rather than hand-merged. `npm` resolves each
  caret range to the newest in-range release, so a few packages land slightly **above**
  the version their Dependabot PR pinned — `eslint` 10.9.1 (pinned 10.9.0),
  `typescript-eslint` 8.68.0 (8.67.0), `@types/node` 26.3.0 (26.2.0), `cssnano` 8.0.8
  (8.0.7), `@testing-library/user-event` 14.6.6 (14.6.5). All are within the ranges the
  same PRs introduced. It also advances three **transitive, dev-only** packages that
  `svgo ^4.0.2` itself requires — `svgo` 4.1.0, `css-select` 6.0.0, `css-what` 7.0.0
  (the latter two are major bumps). They are build-time CSS/SVG minification reached
  through `cssnano` → `postcss-svgo`, are marked `dev` in the lockfile, and therefore
  cannot enter the shipped bundle; the production build, route bundle-budget gate, unit
  suite, and Playwright suite all pass with them.
- The `literature` → publications parse moved out of `review_endpoints.R` into
  `api/functions/review-literature-parsing.R` so its positional `bind_rows(.id = )`
  contract can be unit-tested. Behaviour is unchanged.
- The Playwright baseline fixture seeds its publication production-shaped
  (`PMID:12345678` / `additional_references` in both tables, previously `'12345678'` /
  `'PMID'`). The old shape matched neither of the form's filters, so the row rendered as
  no chip — which is why #635 had no end-to-end coverage. This also re-activates the
  four #608 provenance E2E tests that were skipping behind the `reviewSaveWorks` probe.

## [0.31.1] — 2026-07-30

### Fixed

- **A consortium byline no longer destroys a curator's entire review save**
  (#614). PubMed records a corporate author — *Deciphering Developmental
  Disorders Study*, *Autism Sequencing Consortium*, *Epi4K* — in a
  `<CollectiveName>` element rather than as a surname, and consortium-authored
  papers are ordinary in NDD genetics. Those names routinely exceed the 50
  characters `publication.Lastname` allowed, and because publication ingestion
  runs inside the review-save transaction, the resulting `Data too long for
  column 'Lastname'` did not fail in isolation: it rolled back the whole save and
  the curator lost their work behind an opaque 500. Both author columns were
  exposed, not just the one in the error — with no surname to fall back on the
  parser assigns the collective name to `Lastname` *and* `Firstname` — so
  migration `048` widens both to `VARCHAR(255)`. Widening rather than truncating,
  because the byline is citation metadata and silently shortening an author name
  to protect a column width is the wrong trade for a curation database. A clamp
  at the same width remains as a backstop for an upstream string longer than even
  that, and it warns when it fires; losing the tail of a byline beats losing the
  save, but it should never happen unnoticed.

  The migration re-states each column's own character set, read back from
  `information_schema`, rather than naming one: `ALTER TABLE … MODIFY COLUMN`
  does not preserve a column's charset when the statement omits it — it falls
  back to the table default — so the obvious one-liner would silently
  downconvert a column that had drifted to `utf8mb4`.

- **Hyphenated ontology identifiers are no longer truncated on entity create and
  modify** (#611). The curation form encodes a selection as
  `"<modifier_id>-<ontology_CURIE>"`, and two of the four surfaces that resubmit
  those tags split them with `item.split('-')[1]`, which returns only the segment
  between the first and second hyphen. `'5-CURIE:part-with-hyphen'` was therefore
  submitted as `'CURIE:part'` — either a different existing term, or a
  non-existent one that fails the connect step. No identifier in either
  vocabulary contains a hyphen today (HPO ids are `HP:` plus seven digits, VariO
  ids `VariO:` plus four), so this was a latent trap rather than observed
  corruption; it becomes real the moment a hyphen-bearing id enters either list,
  and it fails silently rather than loudly when it does. All four surfaces now
  use `splitOntologyTag()`, which splits on the first separator only and exists
  precisely for this — the same helper #600 introduced, applied to the two call
  sites that were missed. The regression tests assert a hyphenated CURIE
  round-trips through the actual submitted request body, since a test using a
  simple `1-VariO:0015` passes against the broken code and proves nothing.

### Added

- **The evidence dialog states when a machine-derived annotation was imported**
  (#612). The variation-ontology provenance route now serves each evidence
  record's `created_at`, so the dialog's "Imported" line reads *date · batch ·
  release* as designed instead of naming the batch alone. Each part is dropped
  independently when the payload lacks it, and the row disappears entirely when
  it has none — consistent with the rest of this surface, which shows only what
  was recorded. A date, never a time: the underlying column is a MySQL `DATETIME`
  carrying no timezone, so the API sends no zone designator and the frontend
  reads the calendar fields literally rather than parsing an instant, which would
  let a viewer's timezone shift the day.

### Removed

- **Four dead review-service helpers** (#612) — `svc_review_add_phenotypes`,
  `svc_review_add_variation_ontology`, `put_post_db_phen_con`,
  `put_post_db_var_ont_con`. All had zero callers. They were worth removing
  rather than leaving inert: each delegates to the sanctioned repository
  functions by name instead of embedding SQL, so they passed the static
  write-guard while bypassing `review_write_mutate()` — the one place provenance
  reconciliation runs. Wiring any of them to an endpoint would have written
  curated ontology terms with no assertion-state transition, making a
  machine-derived annotation read as curator-authored again. A new guard keeps
  them deleted.

## [0.31.0] — 2026-07-30

### Fixed

- **Machine-derived variation-ontology annotations are no longer silently
  promoted to curator-authored.** SysNDD presents itself as an expert-curated
  resource, but the curation forms prefill their term picker from the entity's
  existing terms: a curator opening an entity to change one sentence of synopsis
  got every existing variation term pre-checked, and saving rewrote all of them
  onto a new, curator-attributed review. No user action distinguished "I read the
  papers and agree" from "I did not notice the pre-checked box". The 8,111
  annotations written straight into the curated table by the February 2026 import
  batches were therefore one re-review away from being indistinguishable from
  curated content — and 1,981 of the ClinVar batch rest on 1-star evidence alone.
  Three fabrication paths are closed:
  - **Silent promotion on review save.** Reconciliation now runs inside the
    review-save transaction, on the same connection as the curated ontology
    write, and compares the entity's previous assertion set against what was
    actually submitted. A submitted machine-derived term with no explicit
    confirmation **stays unconfirmed** — the annotation remains live, it is
    simply never upgraded. Confirmation became an act rather than a side effect.
    This is enforced **server-side**, because three independent frontend surfaces
    prefill and resubmit terms and only one of them has the new UI; correctness
    can never depend on a client sending the right field, and omission from the
    submitted set *is* the removal signal.
  - **A case-variant identity mismatch.** The stored and submitted identities are
    now compared case-insensitively, matching the database's own collation.
    Without it, an annotation whose `VariO` id was recorded in a non-canonical
    casing would have looked *omitted* on every save, been rejected, dropped out
    of the served state filter — and the still-served term would have read as
    curator-authored, the exact outcome the feature exists to prevent.
  - **The entity-rename carry-forward.** Renaming an entity creates a brand-new
    `entity_id` and copies the curated variation terms onto it. Provenance is
    keyed on the entity, so the renamed entity's terms used to read as
    curator-authored the instant they landed. A rename relocates rows; it is not
    an act of confirmation, so assertions and their evidence are now copied
    verbatim inside the rename transaction, preserving the original curator's
    attribution.
  - Rejection of an omitted term is deliberately scoped to saves that actually
    determine what the public sees (a direct approval, or an edit of the live
    primary approved review). A Reviewer's draft omission says nothing about the
    served term set, and acting on it would have rejected every assertion for the
    entity while the approved review kept serving those very terms — making them
    read as curator-authored. Known residual: editing and approving in two
    separate steps never rejects, because reconciliation runs on write rather
    than on approval.

- **Saving a re-review no longer fails with an opaque 500** (#613). `PUT
  /api/review/update` rejected *every* payload the frontend actually sends, so a
  curator who edited a re-review and pressed Save lost their work. The endpoint
  passes the request body through verbatim, and that body always carries
  `literature`, `phenotypes` and `variation_ontology`; the review-row update then
  refused them as disallowed fields and rolled the whole transaction back. The
  save path now projects the body down to the two columns a save may change,
  `synopsis` and `comment`. That narrowness is the second half of the fix: the
  underlying allowlist legitimately permits `is_primary`, `review_approved` and
  `approving_user_id` for the approval path, so forwarding a client-supplied body
  into it let a caller smuggle `review_approved` past the Curator gate that
  `/api/review/approve` enforces — latent rather than exploited, since any such
  payload also carried the ontology keys and was refused first.

  Broken since 0.29.3, unrelated to the provenance work, and fixed here because
  provenance reconciliation runs inside the same transaction: without it, every
  Confirm and Accept path above would have been dead in production. Entity
  creation was never affected, since the create path does not share that
  allowlist — which is why this stayed hidden.

### Added

- **A provenance data model for variation-ontology annotations** (migration
  `047`). One `variation_ontology_assertion` row per
  `(entity_id, vario_id, modifier_id)` claim — the modifier is part of the
  identity because *present* and *absent* are two different claims with
  independent state — carrying `suggested` / `active_unconfirmed` / `confirmed` /
  `rejected` plus the confirming curator and timestamp; and one
  `variation_ontology_evidence` row per source batch, with the source's own
  wording stored rather than regenerated, a comparable 0–4 strength, and the
  supporting records in `evidence_json`. Provenance deliberately lives in its own
  tables rather than as a column on the review-linked join table, because that
  table is deleted and re-inserted wholesale on every review save, which would
  destroy a provenance column each time.
- **Provenance on the public read surface.** `GET /api/entity/<id>/variation`
  gains a per-term `provenance` object — state, maximum evidence strength, and a
  deterministically ordered `sources` array so two independent sources
  corroborating a term is representable — or `null` for curator-authored terms.
  A companion route serves the full stored evidence for one assertion on demand,
  so the hot endpoint stays small. Both are public and database-only and add one
  query per request, never one per term. A Curator-gated per-entity suggestions
  route backs the curation form.
- **Provenance on the public entity page.** Machine-derived terms in the
  Variation Ontology card carry a quiet affordance — neutral tokens, a small
  glyph and a dotted underline, never a red alarm, because an unconfirmed
  annotation is un-reviewed, not broken — opening a keyboard-reachable, labelled
  evidence dialog. State is always available as text, never by glyph or colour
  alone. Evidence is fetched on first open and cached per assertion, so the card
  costs nothing on page load. The dialog shows only what the import genuinely
  recorded: an unrecorded strength reads "Not recorded" rather than zero stars, a
  record it cannot resolve is dropped rather than rendered empty, and no HGVS
  label is invented.
- **A three-zone curation picker** (Confirmed / Needs confirmation / Suggested)
  in the Review page's Edit-Review modal, with the modifier shown per term and
  the evidence inline — in the curation flow the evidence *is* the decision. The
  zone count is the honest signal a pre-checked box never was. Terms needing
  confirmation stay selected and stay submitted; only *Confirm* changes state,
  and saving without touching them is explicitly allowed. Confirmations are
  excluded from the localStorage draft snapshot, because restoring a draft is not
  a deliberate act on a term.
- **Nothing visible changes on deploy.** With no assertion rows — the state on
  release, because the backfill of the February 2026 import batches lives in the
  companion administration repository — every term reports `provenance: null` and
  the public card renders byte-identically to before: no legend, no glyph, no
  claim. That inertness is locked by tests rather than left to inspection. It is
  also why a *partial* backfill would be worse than none: absence of an assertion
  means curator-authored, so backfilling one batch would positively present the
  others as curated.

### Security

- The public provenance reads expose only the states the public already sees
  (`active_unconfirmed`, `confirmed`) and resolve the entity through the public
  entity view inside the same statement, so a deactivated entity or an
  in-workflow `suggested` / `rejected` assertion produces no row at all and no
  curation workflow state leaks. Batch ids, source versions and raw evidence
  payloads are only reachable through the Curator-gated suggestions route. Every
  parameter is bound rather than interpolated, the not-found response does not
  echo the requested identifiers, and a malformed identifier is a 400 rather than
  a lookup.
- A static guard fails the build if any file under `api/functions`,
  `api/services` or `api/endpoints` writes the curated variation-ontology join
  table outside the single sanctioned repository path, and separately asserts
  that reconciliation is still wired onto the review-save transaction. Policy
  alone cannot hold that boundary — the original import scripts wrote the curated
  table directly, and under the new contract any script repeating that pattern
  immediately creates falsely curated-looking data.
- **Submitting a review can no longer set its own approval state.** Both review
  write paths forwarded the request body straight into the row write, so a
  Reviewer could include `is_primary`, `review_approved` and `approving_user_id`
  and publish an approved primary review without passing the Curator gate that
  `/api/review/approve` enforces. Each path is now restricted to the columns that
  path may legitimately set — `synopsis` and `comment` on update, plus
  `entity_id` and `review_user_id` on create — and direct approval still goes
  through the approval helper, where the role check lives. Both restrictions are
  asserted against the stored row rather than against the absence of an error.

  This matters more after the provenance work than before it: whether a save
  rejects an entity's omitted assertions is decided by reading exactly those
  approval columns, so a forged approved primary review would also have flipped
  that gate.

## [0.30.14] — 2026-07-30

### Security

- **`brace-expansion` is pinned to the patched release of every major line in
  the frontend dependency tree** (CVE-2026-14257 / GHSA-mh99-v99m-4gvg, high —
  unbounded expansion length crashing the process out of memory). Explicit
  per-major `overrides` move all five transitive copies onto builds that carry
  the upstream `EXPANSION_MAX_LENGTH` guard: `1.1.18` (`glob`), `2.1.4`
  (`editorconfig`, `filelist`, `js-beautify`, `readdir-glob`) and `5.0.9`
  (root). A blanket bump to `5.x` is deliberately **not** used — its CommonJS
  entry point exports a namespace object rather than a callable, which breaks
  every `minimatch` 3/5/9 consumer with `expand is not a function`.

### Changed

- Frontend dev dependencies bumped (`@playwright/test`, `@vue/devtools-api`,
  `eslint`, `globals`, `postcss`, `prettier`, `sass`, `typescript-eslint`,
  `vue-tsc`) and `jsdom` moved to `30.x`.
- Compose images bumped: `mysql` `8.4.10` → `8.4.11` and `axllent/mailpit`
  `v1.30.5` → `v1.30.6`.

## [0.30.13] — 2026-07-26

### Fixed

- **Analysis data releases are now download-first.** The public release page
  leads with the latest published archive and its complete bundle, keeps prior
  releases compact and selectable, and moves exact hashes and lineage into a
  dedicated technical-verification disclosure. Mobile controls meet the 44 px
  touch-target requirement, and malformed DOI metadata no longer renders as
  an object literal.

## [0.30.12] — 2026-07-26

### Fixed

- **Review saves are now atomic.** Creating or updating a review commits its
  review row, publication and ontology associations, re-review marker, and
  optional direct approval together. Validation and PubMed/GeneReviews
  resolution run before the short database transaction, so a later write
  failure leaves no partial curation state. Known historic partial saves are
  intentionally repaired by manually re-saving the review.
- **CURIE ontology tags remain strings in both review submit paths.** The
  shared first-separator parser preserves values such as `HP:0001249` and
  hyphen-bearing ontology suffixes instead of allowing numeric coercion to
  serialize them as JSON `null`.

## [0.30.11] — 2026-07-26

Curators and reviewers can add phenotype/variation tags and PubMed IDs in "Edit Review" again. See #600.

### Fixed

- **"Edit Review" no longer fails with HTTP 500 when phenotypes or variation-ontology terms are present** (Re-Review tab, and the curator Approve Review path). `useReviewForm.submitForm()` coerced *both* halves of the `"<modifier_id>-<ontology_id>"` tag encoding with `Number()`, but the ontology half is a CURIE, not an integer — `/api/review/<id>/phenotypes` returns `phenotype_id: "HP:0001249"` and the `/api/list/phenotype?tree=true` option ids encode `"1-HP:0001249"`. `Number("HP:0001249")` is `NaN`, which `JSON.stringify` serialises as `null`, so the API received `{"phenotype_id":null,"modifier_id":1}` and aborted with "Error connecting phenotypes.; Error connecting variation ontology." Because the API writes the synopsis and publications *before* the phenotype step, the failed save had already persisted part of its payload and flipped `re_review_review_saved`, making the 500 look like a total failure when it was a partial write. Ontology ids are now forwarded verbatim through the shared `splitOntologyTag()` helper (`app/src/utils/ontologyTags.ts`), which splits on the first separator only so an id containing a hyphen is never truncated; the modifier stays numeric. Regression introduced in the v9.0 refactor (`ec727090`) that extracted the composable — the pre-refactor code and the still-working create/modify path in `useEntityMutations` both pass the id through untouched.
- **The same `Number()` defect on the curator Approve Review path** (`submitReviewUpdate()` in `app/src/composables/review/useReviewApprovalActions.ts`) is fixed with the same helper.
- **A blocked review submit now names the offending field.** The synopsis (min. 10 characters) is the only blocking validation rule, but the generic `Form validation failed` toast never said so, so a reviewer editing an entity whose review has no synopsis yet — a common state in re-review batches — read the failure as "adding tags is broken". The toast now reads `Cannot save review: Synopsis is required`.

### Changed

- The `useReviewForm` test fixtures typed `phenotype_id`/`vario_id` as `number`, which is not the shape the API returns and is what masked the bug above. They now use the real CURIE strings, and a regression test asserts that no ontology id serialises to `null` on the wire.

## [0.30.10] — 2026-07-26

Public analysis pages (GeneNetworks, PhenotypeFunctionalCorrelation, phenotype/functional clustering, correlations) no longer get stuck on a permanent "being prepared" 503 after a curation edit. See #599.

### Fixed

- **Public analysis snapshots now self-heal after a mid-runtime data change** (GeneNetworks, PhenotypeFunctionalCorrelation, phenotype/functional clustering, correlations). `source_data_version` is a hash of live curation counts/dates, so any approval/edit after API startup flips it and marks every active snapshot `source_version_mismatch`. Previously the ONLY thing that re-enqueued a non-current snapshot was the startup bootstrap, so the public endpoints returned a *permanent* HTTP 503 ("This analysis is being prepared and will appear here shortly") with nothing actually preparing it — until the next API restart. The serving path (`service_analysis_snapshot_read()`) now enqueues a best-effort, throttled, dedup-safe refresh of all presets (`service_analysis_snapshot_selfheal_on_serve()`, reusing the proven bootstrap submit path) whenever it observes a missing / stale / source-version- or schema-mismatched snapshot, so the "being prepared" promise becomes true and client polls converge to 200 without operator action. Throttled to one enqueue per process per `ANALYSIS_SNAPSHOT_SELFHEAL_THROTTLE_SECONDS` (default 60s); disable with `ANALYSIS_SNAPSHOT_SELFHEAL_ON_SERVE=false`. The self-heal is non-throwing — a submit failure never turns a 503 into a 500.

### Added

- Offline unit tests for the serve-time self-heal (`test-unit-analysis-snapshot-selfheal.R`: enqueue semantics, throttle window, disable gate, best-effort error swallowing) and read-service trigger wiring (`test-endpoint-analysis-snapshot-read.R`: fires on missing/stale/mismatch, not on 200/400, and never escalates a 503 to a 500).

## [0.30.9] — 2026-07-23

Consolidated dependency maintenance: merged the five open Dependabot bumps into one change and resolved the open Dependabot security alerts, with the frontend lockfile fully regenerated (`npm install` + `npm audit fix`) so it installs cleanly under `npm ci --legacy-peer-deps`. See #596.

### Changed

- **Docker images:** `axllent/mailpit` v1.30.4 → v1.30.5 (dev + Playwright compose); `fholzer/nginx-brotli` v1.31.2 → v1.31.3 (`app/Dockerfile`).
- **Frontend production dependencies:** `pinia` ^3.0.4 → ^4.0.2 (major — "technically breaking" only: ESM-only and `@vue/devtools-api` moved to a peer dependency, added as a devDependency per the migration note; the app is `type: module` and only standard pinia APIs are used); `@unhead/vue` ^3.2.1; `swagger-ui`/`swagger-ui-dist` ^5.32.9; `vue` ^3.5.40; `vue-router` ^5.2.0.
- **Frontend dev dependencies:** `@vitejs/plugin-vue` ^6.0.8; `@vue/compiler-sfc` ^3.5.40; `eslint-plugin-vue` ^10.10.0; `lint-staged` ^17.1.0; `postcss` ^8.5.20.

### Security

- Resolved all open Dependabot security alerts; `npm audit` now reports **0 vulnerabilities**. Patched `brace-expansion` (GHSA-3jxr-9vmj-r5cp, HIGH) and `body-parser` (GHSA-v422-hmwv-36x6), plus the pre-existing HIGH advisories in `fast-uri`, `immutable`, and `svgo`. All fixes are semver-compatible (no forced major upgrades).

## [0.30.8] — 2026-07-20

Close the remaining #344 structural gap (slow external endpoints head-of-line-blocking cheap routes) with a dedicated synchronous **enrichment lane** bulkhead. PR #386/#413 shipped the per-request budgets, ceiling, guards, and observability but deferred true cross-request isolation to #154, which has since been closed — so this adds the process partitioning directly.

### Added

- **`api-enrichment` synchronous lane** (`docker-compose.yml`): a near-clone of the `api` service from the same image with the full router mounted, but Traefik routes ONLY `/api/external/*` to it (a new router at priority 200, above the `/api` router's 100). Live upstream provider I/O is therefore isolated to its own process pool, so a slow upstream can never head-of-line-block cheap/core routes (`/api/health/`, auth, statistics). It sets `API_LANE=enrichment`, `depends_on: api healthy`, and is independently scalable (`--scale api-enrichment=N`). Mirrors the `worker`/`worker-maintenance` async-lane split; the frontend is unchanged (it still calls `/api/...`).
- **`API_LANE` process identity** (`api/functions/external-proxy-functions.R`): `api_lane()`/`api_lane_is_enrichment()` gate the three startup bootstraps (snapshot/pubtatornidd/ontology) off the enrichment lane — the core lane owns them — and label the `[request-timing]` log line with `lane=core|enrichment`.
- **Boundary-completeness guard** (`api/tests/testthat/test-unit-external-fetcher-allowlist.R`): fails CI if a new endpoint file calls an external fetcher on a request path outside the known allowlist (`external_endpoints.R` plus the documented Curator-gated `entity_endpoints.R`/`genereviews_endpoints.R` residuals), so a new external-calling public route cannot silently land on the core lane.
- **Two-lane isolation smoke** (`scripts/smoke-lane-isolation.sh`, `make smoke-lane-isolation`): saturates the enrichment lane with a concurrent `/api/external/*` burst and asserts `/api/health/` stays fast — the cross-container bulkhead proof a unit test cannot give.

### Changed

- **Sticky sessions removed** on the `api` Traefik load balancer (`docker-compose.yml`): job state is durable in `async_jobs`, so no request needs the same instance; sticky harmed even load distribution. The core `api` now declares a `deploy.replicas: 2` prod floor; the dev override pins it back to 1 and profile-gates `api-enrichment` out (`prod-enrichment-lane`), so `make dev` stays single-lane.
- **Per-request external ceiling is now a true bound** (`api/functions/external-proxy-mgi.R`): the two-call MGI fetcher re-checks the ceiling (`external_proxy_request_would_exceed()`) before its best-effort zygosity call, so one request can no longer spend ~2× a provider budget (~32s) past the documented 15s. Single-call fetchers are unaffected; step-1 phenotypes are still returned.
- **Docs:** `AGENTS.md` (new "Synchronous API lanes" invariant), `09-deployment.qmd` (two-lane operator guide + routing table; the stale "#154 stopgap" note replaced with the resolved state), `08-development.qmd` (dev single-lane; how to run the two-lane stack locally).

## [0.30.7] — 2026-07-20

Harmonize the curation-comparison evidence-tier mapping and make it versioned and self-explaining (#583, #586), and persist immutable generator provenance in analysis snapshots (#585). One coherent change; #584 (ZNF41 adjudication) is handled separately through the curation workflow.

### Added

- **`GET /api/comparisons/crosswalk`** (`api/endpoints/comparisons_endpoints.R`): a pure, DB-free, unauthenticated endpoint returning the declarative source→normalized-tier crosswalk (`comparison_category_crosswalk()`, `api/functions/category-normalization.R`) plus the `mapping_version`. It is the authoritative, versioned mapping table; a CI guard (`api/tests/testthat/test-unit-comparisons-crosswalk.R`) drives the executable normalizer from every crosswalk row so the published mapping can never drift from the code.
- **Curation Comparisons tier-mapping help** (`app/src/components/analyses/EvidenceTierMappingHelp.vue`): a keyboard-accessible question-mark affordance immediately after the `Overlap` label on `/CurationComparisons`. Its concise popover is rendered entirely from `/api/comparisons/crosswalk` (no hard-coded mapping text), shows the `mapping_version`, and links to the complete crosswalk; Escape closes it and restores focus.
- **Additive analysis-snapshot generator provenance** (migration `046_add_analysis_snapshot_generator_provenance.sql` → `analysis_snapshot_manifest.generator_json`): each newly built snapshot records its application version + git commit, `CLUSTER_LOGIC_VERSION`, snapshot-builder version, generation timestamp (single UTC), applied algorithm parameters, and clustering library versions. Surfaced at `meta.snapshot.generator` with a companion `generator_hash`, and recorded per layer in analysis-snapshot releases. A build-time gate rejects incomplete provenance.

### Changed

- **PanelApp normalized crosswalk is now a full ordinal** (`api/functions/category-normalization.R`): Green/`3`→Definitive, **Amber/`2`→Moderate** (was Limited), **Red/`1`→Limited** (was Refuted). PanelApp Red denotes low evidence, not affirmative refutation, so no PanelApp tier maps to Refuted; explicit source-native disputed/refuted assertions (e.g. Gene2Phenotype) still map to Refuted. The `mapping_version` (`2026-07-19.583-panelapp-ordinal`) is now carried on `GET /api/comparisons/metadata` and on the browse response `meta` and XLSX export, so a frozen downstream comparison can identify the policy that produced it. This is a **read-time** mapping — an **API restart** applies it (no comparisons refresh, no worker restart). Analysis snapshots, clustering, richness/coverage, and the MCP raw-category projection are unaffected.
- Generator provenance is **additive only**: it lives outside `payload_hash`/`input_hash`/`cluster_hash`, so it changes no cluster membership, `cluster_hash`, LLM summary, or release `content_digest`, and **`CLUSTER_LOGIC_VERSION` is unchanged** (no LLM regeneration). Optional provenance backfill: restart `worker` and `worker-maintenance` (the builder is worker-executed), force-refresh both cluster presets, then force-refresh `phenotype_functional_correlations` (dependency gate).

## [0.30.6] — 2026-07-19

Add a missingness-aware positive-only sensitivity metric to phenotype-clustering validation (#582). The phenotype MCA/HCPC input encodes an unrecorded HPO annotation as `absent`, which means **unknown / not recorded**, not confirmed clinical absence — so the served partition is a partition of recorded annotation profiles. The new metric re-derives entity similarity from recorded-present evidence only and reports how well the served partition survives that stricter representation. Additive-only: it lives in `partition_validation` (excluded from `payload_hash`), so it changes **no** cluster membership, `cluster_hash`, or LLM summary, and `CLUSTER_LOGIC_VERSION` is unchanged. API/analysis-only; no frontend product-code change.

### Added

- **`api/functions/analysis-phenotype-missingness.R`**: a self-contained, deterministic (no RNG; permutation-invariant via an explicit entity sort) module computing a modified positive-only Jaccard dissimilarity (`d(A,B) = 1 − |A∩B|/|A∪B|`, with two entities that share no positive evidence held at distance 1 — never an artificial zero-distance pair), average-linkage `hclust` at the served visible cluster count, and the adjusted Rand index, per-cluster maximum Jaccard recovery, and Jaccard-space silhouette versus the served partition (headline `silhouette_served_partition`). Guards report `undefined_no_distance_structure` for a non-informative (all-empty / all-identical / all-disjoint) positive-set universe and fail closed to a `status` diagnostic on alignment violations, so the snapshot refresh always survives. Env-gated by `ANALYSIS_PHENOTYPE_MISSINGNESS_SENSITIVITY` (default on).
- Tests: `api/tests/testthat/test-unit-phenotype-missingness.R`, an additivity + static-wiring guard in `test-unit-analysis-cluster-validation.R`, and the serialization contract in `test-unit-analysis-snapshot-service-missingness.R`.

### Changed

- **`api/functions/analysis-cluster-validation.R`**: `validate_phenotype_clusters()` attaches the metric best-effort at `partition_validation.missingness_sensitivity`; it surfaces at `meta.snapshot.validation.missingness_sensitivity` with no endpoint change. Registered before the validator in `api/bootstrap/{load_modules,setup_workers}.R`.
- Docs: `AGENTS.md` and `documentation/09-deployment.qmd` document the encoding semantics (`absent` = not recorded / unknown) and the deploy caveat — a forced phenotype snapshot refresh mints a new phenotype `snapshot_id`, so `phenotype_functional_correlations` must be force-refreshed afterward (its #571/#572 dependency gate pins the phenotype `snapshot_id` + `payload_hash`).

## [0.30.5] — 2026-07-19

Repair the local Playwright E2E baseline (#573/#574 program follow-up). The isolated stack seeded only users, so five data-dependent specs failed (public table filters ×3, curation-comparisons desktop, gene-detail cards) — dragging two serial groups down with them — while a sixth (slow-provider resilience) was latently flaky. Test/fixture/tooling-only; no product-code change. Local baseline at `--workers=1` goes from 5 failed / 7 skipped / 82 passed to **0 failed / 3 skipped / 125 passed** (the 3 skips are legitimately env-gated: ontology-blocked banner, password-reset, MCP transport proxy).

### Added

- **`db/fixtures/playwright_e2e_baseline.sql`** (renamed from `playwright_docs_screenshots.sql`): the shared E2E baseline fixture is now seeded for the whole suite, not just the documentation screenshot lane. Adds a bare **SCN2A** gene row so `/Genes/SCN2A` renders the gene page instead of redirecting to the SPA 404 — the root cause of the flaky `slow-provider-resilience` spec (it briefly showed the gene shell, then the missing-record fetch redirected before the external-card column mounted).

### Changed

- **`Makefile`**: `make playwright-stack` now seeds the baseline fixture (via the renamed `_playwright-seed-e2e-baseline` target) right after the test users; `docs-screenshots` depends on the same target.
- **`app/tests/e2e/global-setup.ts`**: re-seeds the baseline fixture (alongside users) before every `npx playwright test` run, so data-dependent specs are isolated across runs.
- **`app/tests/e2e/{entity.modify,admin.ontology-blocked-banner}.spec.ts`**: updated the seed-command references to the renamed target; the three `entity.modify` select/contract tests now run by default (they previously skipped on the empty stack).
- Docs: `db/fixtures/README.md`, `AGENTS.md`, and `documentation/08-development.qmd` document the baseline fixture, the true local baseline, and the SCN2A/404-redirect gotcha.

## [0.30.4] — 2026-07-19

E2E regression coverage for the analysis-snapshot release UI (#573, Slice B follow-up). No product-code change — test-only.

### Added

- **`app/tests/e2e/analyses.data-releases.spec.ts`**: Playwright regression spec for the public `/DataReleases` page (empty-state render, no hard console errors) and the Administrator `/ManageAnalysisReleases` page (readiness panel renders, "Build release" correctly disabled + gating hint shown when no worker/snapshots are available in the fixture stack). Locks the browser-verifiable behaviour that the bare-DB build session could not check.

### Changed

- **`app/tests/e2e/views.smoke.spec.ts`**: added `/DataReleases` to `PUBLIC_ROUTES` and `/ManageAnalysisReleases` to `AUTHED_ADMIN_ROUTES` so the route inventory (which predated Slice B) covers both new release surfaces in the clean-render smoke sweep.

## [0.30.3] — 2026-07-19

Zenodo archival operator scripts for analysis-snapshot releases (#573, Slice C). A published analysis-snapshot release (Slice A) can now be archived to Zenodo with two host-run, HTTP-only scripts — no DB, no worker, no docker exec. Note: 0.30.1 (#574 category clustering) and 0.30.2 (#573 Slice B UI) are reserved for those PRs, which this assumes land first.

### Added

- **`api/scripts/package-analysis-release-zenodo.R`**: fetches a published release over the public `/api/analysis/releases/*` API, verifies its bundle checksum, re-stages the files under `analysis_snapshot_release/`, adds Zenodo-facing docs/metadata (`README.md`, `DATA_CARD.md`, `SCHEMA.md`, `CHANGELOG.md`, `CITATION.cff`, `zenodo_metadata.json`, `datapackage.json`), runs a packaging safety validator, and produces a deterministic `<release_id>.tar.gz` + checksum. Writes a `outputs/analysis-release-zenodo/latest.env` pointer file so downstream tooling can find the content-addressed archive without a hardcoded filename.
- **`api/scripts/upload-analysis-release-zenodo.R`**: uploads a packaged archive to a Zenodo deposition (get-or-create, set metadata, stream file to bucket), with an optional, doubly-gated `--publish --confirm-publish` step and an opt-in `--record-doi` record-back to the additive `PATCH /api/admin/analysis/releases/<id>/doi` endpoint. Draft-only by default; publishing is always a deliberate, explicit action.
- Two Make targets, `analysis-release-zenodo-package` and `analysis-release-zenodo-upload-draft`, wrap the scripts for local operator use; the Makefile itself never passes `--publish`.
- Operator runbook documented in `documentation/09-deployment.qmd` under "Zenodo archival (operator scripts, #573 Slice C)".

## [0.30.2] — 2026-07-19

Public + Administrator UI for the immutable analysis-snapshot releases added in
0.30.0 (#573, Slice B). The frozen, content-addressed release artifacts are now
browsable, downloadable, and verifiable from the app, and an operator can build,
publish, and DOI-tag them without SSH or `docker exec`.

> Note: 0.30.1 is reserved for the category-selected clustering universes work
> (#574, Slice D); this Slice-B UI release assumes that lands first.

### Added

- **Public `/DataReleases` page** (`views/analyses/DataReleases.vue`,
  discoverable from the Analyses navbar dropdown): lists published releases in a
  table (with the dotted `zenodo.*` keys flattened to flat field keys so
  BootstrapVueNext's `BTable` can render them), and shows a
  `ReleaseManifestPanel` provenance card (styled like the NDDScore model card)
  with the release identity, the three integrity hashes (`content_digest`,
  `manifest_sha256`, `bundle_sha256`) with copy buttons, per-layer
  `snapshot_id`/`payload_hash`/`input_hash`/`reproducibility_hash`, the
  correlation layer's pinned dependency lineage, and DOI links. Download buttons
  for the whole `bundle.tar.gz`, the exact `manifest.json` bytes, and each
  individual manifest file, plus a "How to verify" disclosure explaining the
  hashing model (including that `payload_hash`/`input_hash`/`snapshot_id` are
  cross-checkable lineage anchors, not a hash of the release's own
  `payload.json`).
- **Administrator `Manage releases` page**
  (`views/admin/ManageAnalysisReleases.vue`): synchronous, DB-only build /
  publish / record-DOI / delete-draft flows over a co-located
  `useAnalysisReleaseAdmin` composable. The Build action is disabled unless all
  three release layers (`functional_clusters`, `phenotype_clusters`,
  `phenotype_functional_correlations`) report `available` from the snapshot
  status endpoint, and the transient `release_lock_unavailable` (HTTP 503,
  sources mid-refresh) response is surfaced distinctly from the 400 gate
  failures.
- **Typed API clients** for the release surface: the public
  `analysis_releases.ts` (re-exported from `analysis.ts`) and the
  Administrator-only `admin_analysis_release.ts`, both mirroring the exact
  backend contracts (the public 14-field head allowlist that never exposes
  `created_by_user_id`/`last_error_message`; the admin raw head with flat DOI
  columns).

### Fixed

- `release_version`/`title` are typed as nullable everywhere in the release
  clients — `release_version` is a reserved `VARCHAR` the builder currently
  always inserts as `NULL`, so the always-empty "Version" column was dropped
  from the public table and made conditional in the manifest panel, and the
  release label falls back to `release_id` when the title is null.

## [0.30.1] — 2026-07-19

Category-selected gene universes for functional clustering (#574). The public
clustering submit endpoint can now resolve its gene universe from a curated
SysNDD confidence category instead of an explicit gene list, with an auditable
provenance record on every job.

### Added

- **`category_filter` on `POST /api/jobs/clustering/submit`**: an optional JSON
  body array (e.g. `["Definitive"]`) selecting the clustering gene universe
  from curated confidence categories. Resolution is **entity-level** against
  `ndd_entity_view` — a gene qualifies if it has ≥1 `ndd_phenotype = 1` entity
  whose status `category` is in the selector — via the new
  `clustering_resolve_category_universe()`
  (`api/functions/clustering-gene-universe.R`). Omitting the selector keeps the
  byte-identical pre-#574 default (all NDD genes via `generate_ndd_hgnc_ids()`,
  cache parity preserved); supplying both `genes` and `category_filter` is a
  400.
- **Provenance on every clustering job**: each submit records a `selector`
  (`kind`: `explicit` / `category` / `all_ndd`), `resolved_gene_count`,
  a sort-order-independent `gene_list_sha256`, an **intended** analysis
  fingerprint (STRING cache fingerprint + score threshold + algorithm + seed),
  and a cached, fail-closed `source_data_version` in the durable payload; the
  result `meta` additionally carries an **effective** `effective_fingerprint`
  (the STRING `weight_channel` the computed result actually used), on both the
  cache-hit response and a worker-run job, so a silent exp+db→combined-score
  fallback is observable either way.

### Changed

- Clustering-job **dedup identity is now selector-aware**: the normalized
  `category_filter` enters the durable payload and preflight dedup key **only**
  for category selectors, so `["Definitive"]` and `["Definitive","Moderate"]`
  that happen to resolve to the same current genes are not collapsed, while
  explicit-`genes` and no-arg submits keep a byte-identical `request_hash` and
  payload shape to pre-#574. Category-filtered results remain ephemeral job
  results and are **never** `public_ready`.

### Validated

- The selector is validated live against
  `ndd_entity_status_categories_list WHERE is_active = 1` (no hardcoded
  category strings, no interpolated SQL): an unknown/inactive category, a
  supplied-but-empty selector, or a resolved universe under 2 genes is a 400
  naming the allowed active categories in the error message.

## [0.30.0] — 2026-07-18

Immutable public analysis-snapshot releases (#573, Slice A). SysNDD's derived
cluster analyses (functional STRING/Leiden clusters, phenotype MCA/HCPC
clusters, and the phenotype-functional cross-cluster correlation) can now be
frozen into content-addressed, independently-verifiable releases — the same
"immutable dataset release" pattern already used for NDDScore/Zenodo, applied
to the analysis layer.

### Added

- **Content-addressed release identity**: `content_digest` is a SHA-256 over
  the invariant scientific content only (each pinned layer's `input_hash` /
  `payload_hash` / `reproducibility_hash` plus the shared source-data
  version) and deliberately **excludes** `created_at`, `title`, and DOI, so
  release identity is a pure function of the underlying data. The public
  handle is `release_id = "asr_" + content_digest[:16]`; the full 64-char
  digest is stored and collision-checked on insert.
- **Public retrieval-only routes** (DB-only, unauthenticated) under
  `/api/analysis`: `GET /releases` (published, newest first), `GET
  /releases/latest`, `GET /releases/<release_id>`, `GET
  /releases/<release_id>/manifest.json` (the exact stored manifest bytes),
  `GET /releases/<release_id>/file?path=<file_path>` (an exact
  `(release_id, file_path)` lookup — no filesystem access, no path
  traversal), and `GET /releases/<release_id>/bundle` (streams the frozen
  `bundle.tar.gz` verbatim). A draft release is indistinguishable from an
  unknown release id on every public route (plain 404).
- **Admin build/publish/DOI routes** (Administrator) under
  `/api/admin/analysis`: `POST /releases` builds (and, by default,
  publishes) a release from the currently active public-ready snapshots —
  201 for a genuinely new release, 200 for an idempotent rebuild of
  identical content, 400 naming the failing layer/reason otherwise; `GET
  /releases` (including drafts), `GET /releases/<id>`, `POST
  /releases/<id>/publish`, `PATCH /releases/<id>/doi` (additive Zenodo/DOI
  provenance, outside the content hash), and `DELETE /releases/<id>`
  (draft-only — a published release can never be deleted).
- **Fail-closed build gate**: a release is only ever minted from sources that
  are available, pass a hard partition-coherence re-check (ignoring any
  local coherence-gate downgrade), carry a stored reproducibility bundle,
  share one source-data version, and — for the correlation layer — pin the
  exact dependency lineage (`snapshot_id` + `payload_hash`) of both cluster
  axes. A TOCTOU advisory lock plus a fresh pre-insert re-read close the race
  between reading sources and persisting the release.
- **Verifiable checksums and lineage**: every file carries its own
  `content_sha256`; `sha256(reproducibility.json) == reproducibility_hash`
  exactly (raw bundle bytes, not a re-serialized parse); and
  `payload_hash`/`input_hash`/`snapshot_id` are recorded as cross-checkable
  lineage anchors against the live `meta.snapshot` on the corresponding
  public analysis endpoint — not equal to a hash of the release's own
  `payload.json` file, since the payload round-trips through DB column
  types before storage.
- **Immutability and retention**: published releases are never auto-pruned;
  a later snapshot refresh mints a new release with a new
  `content_digest`/`release_id` while every prior release stays
  byte-identical (each holds its own frozen, self-contained copy). The
  snapshot prune guard now skips any `snapshot_id` still referenced by a
  release member, so a pinned snapshot's live reproducibility endpoint keeps
  working too.
- Migration `045_add_analysis_snapshot_release.sql` adds the three backing
  tables (`analysis_snapshot_release`, `_member`, `_file`).

## [0.29.12] — 2026-07-18

Routine dependency maintenance — consolidates six Dependabot updates into a
single, fully-tested patch release. No runtime behaviour changes. All frontend
CI gates (ESLint, `type-check`, `type-check:strict`, Vitest, production build +
public-route bundle budget, SEO prerender) were verified green against the
combined dependency tree before release.

### Changed

- Frontend production dependencies (production-minor-patch group, #565):
  `@unhead/vue` 3.1.7 → 3.1.8, `bootstrap-vue-next` 0.45.7 → 0.45.8,
  `dompurify` 3.4.11 → 3.4.12, `vue-chartjs` 5.3.3 → 5.3.4.
- Frontend dev dependencies (dev-dependencies group, #566): `@types/node`
  26.1.0 → 26.1.1, `eslint` 10.6.0 → 10.7.0, `msw` 2.14.6 → 2.15.0, `postcss`
  8.5.16 → 8.5.19, `prettier` 3.9.4 → 3.9.5, `typescript-eslint` 8.62.1 →
  8.63.0, `vue-tsc` 3.3.6 → 3.3.7.
- CI: `actions/setup-node` 6 → 7 (#570).
- Dev/Playwright mail sink: `axllent/mailpit` v1.30.3 → v1.30.4 (#568).
- Frontend runtime image base: `fholzer/nginx-brotli` v1.31.1 → v1.31.2 (#569).

### Not included

- Dependabot #567 (`typescript` 6.0.3 → 7.0.2) is intentionally held back.
  TypeScript 7 is the native-port major line; it removes the `typescript/lib/tsc`
  export subpath that `vue-tsc` requires (breaking `type-check` and `build`), and
  no published `typescript-eslint` yet supports it (peer `typescript <6.1.0`).
  It will be picked up once the Vue/ESLint toolchain ships TS 7 support.

## [0.29.11] — 2026-07-13

Security hardening (#535), final accepted wave. Public authentication now has
bounded per-caller admission control, MCP runs behind a dedicated attested
SELECT-only database principal, remaining frontend request-ownership races are
closed, and performance-sensitive routes no longer pull the composables barrel.
The two topology/scale-contingent proposals were explicitly closed as not
planned for this release.

### Security

- Rate-limit signup, authentication, and password-reset requests per caller with
  a bounded store, trusted-proxy-aware rightmost-untrusted X-Forwarded-For
  handling, fail-closed configuration, and `429`/`Retry-After` responses (#550).
- Isolate the MCP sidecar behind fixed `sysndd_mcp@%` credentials generated by a
  serialized operator provisioner and injected only by owner-only file. Migration
  044 adds 23 filtered `SQL SECURITY DEFINER` public projections; startup attests
  identity, exact grants, roles, and projection definitions before serving. Live
  MySQL 8.4 verification proves approved reads and all 18 MCP tools succeed while
  raw-table reads and DML fail (#552).

### Fixed

- Close remaining whole-workflow and read-composable request-ownership races so
  stale asynchronous results cannot overwrite current frontend state (#553).

### Changed

- Remove the dead `executor_fn` and `timeout_ms` arguments from `create_job()`
  and all call sites while preserving durable handler execution (#551).
- Replace composables-barrel imports on performance-sensitive routes with direct
  imports and enforce the public-route bundle budget (#555).

### Not planned

- Authenticated streamed backup download remains deferred because the installed
  Plumber/httpuv stack requires an explicitly approved protected sidecar topology
  to stream without buffering (#554).
- A cross-type maintenance mutex remains deferred while one maintenance worker
  executes jobs sequentially; revisit only if the lane scales beyond one
  effective consumer (#556).

## [0.29.10] — 2026-07-12

Security hardening (#535), wave 2 — the remaining frontend and API hardening slices from the adversarial repository audit. Each slice received a fresh multi-round adversarial diff review (which surfaced real credential-leak and request-ownership defects beyond the original scope), and the per-caller clustering-submit throttle was verified live against the running stack (independent per-client `X-Forwarded-For` fingerprint, non-spoofable rightmost trusted-proxy hop, `429` + `Retry-After`). Umbrella #535 remains open (design-only slices S1b and S3 are still pending human decisions).

### Security

- Admission-throttle the public clustering submit routes (`/api/jobs/clustering/submit`, `/api/jobs/phenotype_clustering/submit`): each caller — identified by a non-spoofable client fingerprint taken from the rightmost trusted-proxy `X-Forwarded-For` hop — is limited to a configurable number of submits per sliding window, returning `429` with `Retry-After` beyond it. The admission check runs first (a cache hit can no longer bypass the limit), the tracking store is bounded against a fingerprint-rotation memory DoS, the shared guard fails closed, and Traefik strips client-supplied `X-Forwarded-For` underscore aliases so the fingerprint cannot be spoofed (#547, #535 S6).
- Keep credentials out of account emails: stop blind-copying password-reset links and plaintext temporary passwords to no-reply/curator mailboxes, generate temporary passwords with a bias-free CSPRNG, and HTML-escape every user-controlled field rendered into account-email HTML; additionally reject control characters in account fields and tighten email-address validation against header/log injection (#545, #535 S8).

### Fixed

- Request/response ownership for the in-house SWR and polling composables (`useResource`, `useAsyncJob`, `useUserData`, `useMetadataAdmin`): a stale, out-of-order, superseded, or cancelled async response can no longer overwrite a newer result or write into the wrong cache slot, closing per-slot and same-parameter cache-poisoning races during rapid navigation, filtering, and polling (#544, #535 S5b).

### Added

- Retention prune of terminal `async_jobs` rows via a fully-parameterized, batched, lock-safe delete wired into the log-cleanup sidecar (runs before the legacy log prune). It deletes only terminal, non-retryable rows (`active_request_hash IS NULL`) older than both age gates, fails closed on zero/negative/malformed/unset retention windows (default 90 days), and clamps batch size (≤1000) and lock-wait (≤30s) so a misconfiguration cannot widen the blast radius (#548, #535 S7).

## [0.29.9] — 2026-07-12

Security hardening (#535) — remediation of an adversarial repository audit. This release closes credential-exposure, authorization, and token-revocation gaps and hardens the production build and database restore. Verified end-to-end against the running stack (endpoint authorization, live token-refresh revocation, durable-job payload credential-safety, and job-type single-flight) plus an independent adversarial security review.

### Security

- Gate the draft-exposing `/api/review` routes (list, detail, phenotypes, variation, publications) and the `/api/status/<id>` detail route at Reviewer+; anonymous requests now receive `403` with no draft rows or curator identities in the body. The public `/api/status/_list` status-category vocabulary stays open by design (#537, #535 P0-1).
- Revocable, role-current token refresh via a per-user `session_epoch` (migration `043`). Every issued JWT carries the epoch; privilege and state mutations increment it atomically in the same SQL statement; and `auth_refresh` reads current account state under a row lock and mints claims from the database row. Demotion, deactivation, password change, deletion, or a pre-deploy (epoch-less) token therefore lose refresh capability immediately (#538, #535 P0-2).
- Keep database credentials out of durable backup jobs — no credentials in process arguments, shell, or the persisted job payload — and scrub credentials from terminal job payloads (#539, #535 P1-1).
- Resolve database credentials at run time for all durable job families instead of persisting them in job payloads, and add job-type single-flight for destructive maintenance jobs (HGNC, comparisons, OMIM, force-apply) (#542, #535 S2b).
- Never emit production source maps or the bundle-analyzer report, and make the database restore path fail-closed (#540, #535 S4).

### Fixed

- Generation-based request ownership for faceted tables and search suggestions, preventing stale or out-of-order responses from overwriting current results during rapid filter, sort, and pagination changes (#541, #535 S5).

### Added

- Security-hardening specification, implementation plans, and adversarial code-review records under `.planning/` (#536).

## [0.29.8] — 2026-07-11

Bugfix — a pre-existing, app-wide cursor-pagination bug that silently dropped one row on the first→second page transition of every cursor-paginated table. This is an intentional behavior change (it flips the buggy cursor value), verified live against the running dev stack across multiple tables, not only in unit tests.

### Fixed

- **Cursor pagination no longer skips the row at position `page_size + 1` on the page 1 → page 2 transition (app-wide).** `generate_cursor_pag_inf()` in `api/functions/response-fields-helpers.R` — the shared cursor helper behind ~10 list endpoints (`/api/list/{status,phenotype,inheritance,variation_ontology}`, gene, ontology, status, entity-read, logging subsequent-pages, re-review, user-read) — set page 1's `nextItemID` to the id of row `(page_size + 1)`, one row **past** the last row actually shown, while every subsequent page correctly used the last shown row. Because the client's next request filters strictly greater-than the cursor id, the row at position `(page_size + 1)` appeared on **neither** page 1 nor page 2. Confirmed live at `page_size = 25`: `VariO:0026` (Manage Ontology / `variation_ontology`) and `HP:0002270` (`/api/list/phenotype`) existed but were lost in the natural page 1 → page 2 walk. The fix unifies the first- and subsequent-page rule: `nextItemID` is the id of the last row shown on the page (`page_after_row + page_size`), and is a null cursor on the final page (`page_after_row + page_size >= total`). The `>= total` guard also prevents a phantom trailing empty page that a naive "drop the `+ 1`" fix would introduce when the total is an exact multiple of `page_size`. `prev`/`last`/`currentPage`/`totalPages`/`self` and the `page_size = "all"` path are unchanged, so this matches the independent, already-correct SQL reference `get_logs_first_page()`. This is a **pre-existing** production data-loss bug (every cursor-paginated table skipped row `page_size + 1`); it was newly *exposed* for the Manage Ontology admin table by the #531 pagination fix (which first made that table paginate), **not introduced by it**. Verified end-to-end by walking every page of `/api/list/phenotype`, `/api/list/variation_ontology` (495 rows / 20 pages), and the Administrator-gated `/api/ontology/variant/table` (495 rows / 20 pages) — each with no gaps, no duplicates, identical order, and the previously-skipped rows present. Guard: a regression test in `api/tests/testthat/test-unit-helper-functions.R` walks page 1 → last following `nextItemID` and asserts the union equals the full ordered id set exactly (no gaps, no duplicates, expected page count, null final cursor, no empty page) across a non-divisor total, an exact divisor, `page_size == total`, and `page_size > total`, for both string and numeric cursor columns (it fails on the pre-fix code).

## [0.29.7] — 2026-07-11

Bugfix — two pre-existing pagination bugs fixed end-to-end in one change. Both are intentional behavior changes (they flip buggy behavior), so the tests that locked the old behavior were updated. Each was verified live against the running dev stack, not only in unit tests.

### Fixed

- **Admin → Manage Ontology pagination no longer stuck on page 1 (#531).** Clicking next / previous / last always reloaded page 1 and never updated the URL's `page_after`. Two coupled defects: (1) `handlePageChange()` in `app/src/views/admin/composables/useOntologyAdminTable.ts` computed the direction-appropriate cursor and then called `filtered()`, whose unconditional `currentItemID = 0` reset (kept on purpose for real filter/sort/per-page changes) clobbered the cursor back to `0`; (2) the table paginates on **string** VariO cursors (e.g. `VariO:0026`), but the composable coerced every cursor with `Number()` → `NaN` → `0`. Fixes: `handlePageChange()` loads directly with the raw cursor; the cursor refs are widened to `Ref<string | number>`; `applyApiResponse()` preserves string cursors via a `cursorOrZero()` helper; `updateBrowserUrl()` emits `page_after` for string cursors; and URL-init keeps the raw `page_after` so a bookmarked page restores. This mirrors the existing `usePublicationsTable` PMID-cursor handling. Filter/sort/per-page changes still reset to page 1 (unchanged). Verified live: next/previous/last now load distinct rows and the URL reflects the real `VariO:*` cursor. Guard: `app/src/views/admin/ManageOntology.spec.ts` (rewritten from asserting the old always-0 behavior to the corrected string-cursor behavior, plus an `applyApiResponse` cursor-preservation test).
- **`GET /api/llm/cache/summaries` and `/api/llm/logs` no longer 500 on the `limit`/`offset` alias (#532).** When `page`/`per_page` were omitted (Administrator calling `?limit=10&offset=0`), they arrived `NULL`; `as.integer(NULL)` is a length-0 `integer(0)`, which poisoned the `is.na(x) || x < 1L` short-circuit in `.svc_llm_admin_resolve_pagination()` and returned HTTP 500 before the limit/offset fallback ran. Fix: a `.svc_llm_admin_coerce_int()` helper normalizes any non-length-1 coercion to `NA_integer_`, so an omitted `page`/`per_page` falls through to the `limit`/`offset` alias exactly like a present-but-blank `""`. The numeric `page`/`per_page` happy path and the `floor(offset / per_page) + 1` math are unchanged. Verified live (500 → 200 with the `{data, total, page, per_page}` envelope on both routes). Guard: `api/tests/testthat/test-unit-llm-admin-endpoint-service.R` (the test that documented the crash now asserts the corrected limit/offset-only behavior).

## [0.29.6] — 2026-07-11

Maintainability — completed the #346 file-size ratchet program. Every non-exempt handwritten source file is now at or below the 600-line soft ceiling; the only file that remains larger is the documented DB-bootstrap exception (`db/C_Rcommands_set-table-connections.R`), which is intentionally allowlisted. This is a behavior-preserving architecture refactor: no route, response, prop/emit, auth, schema, job, queue, or analysis behavior changed.

### Changed

- **#346 closed — 38 oversized source files brought under 600 lines across four thematic PRs (#526–#529).** Cohesive responsibilities were extracted into focused child components, composables, `svc_`-prefixed services, and function modules, leaving the original files as thin composition/delegation shells.
  - **Wave 1 (#526) — frontend analyses/visualization (7 files):** `NetworkVisualization` (1326→294) split into a single Cytoscape-lifecycle controller + stateless control/legend components + pure presentation helpers; `PublicationsNDDTable`, `PubtatorNDDTable`, `PubtatorNDDGenes` extracted request/state controllers; `AnalyseGeneClusters`, `GeneStructurePlotWithVariants`, `ProteinDomainLollipopPlot` extracted panels/controls.
  - **Wave 2 (#527) — frontend curation/tables/admin (13 files):** `GenericTable` (926→115) decomposed with a byte-identical public slot/prop/emit surface; `ManageReReview` (1514→517), `TablesEntities/Genes/Phenotypes`, `NddScoreGeneTable`, `ApproveUser/ApproveReview`, `ManageOntology/ManageUser`, `EntityView`, `ApprovalTableView`, `BatchCriteriaForm` extracted controllers/config/child components; the three data tables dropped injected Axios for the typed API clients.
  - **Wave 3 (#528) — API Plumber endpoints (9 files, 8093→2725 lines):** handler bodies moved into `svc_`-prefixed endpoint services with byte-identical decorators, formals, `require_role()` gates, and response envelopes.
  - **Wave 4 (#529) — API services/functions/workers (9 files):** `entity-service`, `re-review-service`, `async-job-handlers`, `async-job-repository`, `omim-functions`, `nddscore-import`, `migration-runner`, `endpoint-functions`, `llm-service` split into cohesive modules registered in the runtime source lists; durable async handlers verified via live job smoke (default + maintenance lanes) after the split.
- **Size baseline `scripts/code-quality-file-size-baseline.tsv` now contains only the documented DB-bootstrap exception.**

## [0.29.5] — 2026-07-07

Bugfix — a locked-out curator reported that "Reset Password" returned an error. Root-caused end-to-end against the dev stack.

### Fixed

- **Password reset no longer 500s when the email send fails (#-reset-smtp).** `POST /api/user/password/reset/request` called `send_noreply_email()` without a `tryCatch`, so a production SMTP failure (Strato) propagated as an opaque HTTP 500 — the error the user saw. Signup (#470) and admin approval already wrap their sends best-effort; the reset flow was the one email path never hardened (it works in dev only because dev uses Mailpit). The flow is extracted into a testable helper `process_password_reset_request()`: email delivery is now best-effort (a failure is logged loudly as `[password-reset] … delivery FAILED for user_id=N` and swallowed so the endpoint returns `200`), the response is identical whether or not the address matches an account (anti-enumeration), and two latent bugs are fixed — a case-sensitive lookup and a vector-valued JWT claim on a case-only email collision. Reset-token semantics are byte-identical, so the sibling `reset/change` endpoint still validates tokens. Guard: `api/tests/testthat/test-unit-password-reset-request.R`. Note: this stops the crash and makes SMTP failures observable; it does not itself repair a down mail relay.

## [0.29.4] — 2026-07-07

Frontend dependency maintenance — grouped Dependabot updates (#518, #519).

### Changed

- **Production dependencies (#518).** `@unhead/vue` 3.1.6 → 3.1.7 and `markdown-it` 14.2.0 → 14.3.0.
- **Dev dependencies (#519).** `@types/node` 26.0.1 → 26.1.0, `@vitest/coverage-v8` / `@vitest/ui` / `vitest` 4.1.9 → 4.1.10, `prettier` 3.9.3 → 3.9.4, `typescript-eslint` 8.62.0 → 8.62.1, and `vue-tsc` 3.3.5 → 3.3.6.

## [0.29.3] — 2026-07-07

Security hardening — the MEDIUM + LOW follow-up to the v0.29.2 hotfix (defense-in-depth allowlists, authorization gaps, DoS bounding, and info-leak fixes), plus the adjacent paths a Codex high-effort review surfaced.

### Security

- **Allowlisted the `user_update` and `review_update` SET clauses (#4, LOW-8).** Both built their `UPDATE ... SET` from caller-supplied field names; restrict to writable columns (`setdiff` membership + `validate_query_column`) so injection / mass-assignment of non-updatable columns is rejected with a 400.
- **A Curator can no longer modify Administrator accounts (#5).** All role-mutation paths (`change_role`, bulk role-assign, `user_update_role`) blocked *assigning* the Administrator role but never checked the *target's current* role, so a Curator could demote any Administrator. `assert_not_targeting_admin()` re-checks the target's current role server-side (403), and it also guards the `/user/approval` and `/user/bulk_approve` paths (a Curator could otherwise activate/delete a pending Administrator).
- **Public PubTator calls are budget-bounded (#6).** `/pubtator/search` and `/pubtator/cache-status` made live PubTator calls with raw fetchers (internal retry-with-sleep, no budget), so a slow upstream could occupy a worker. Both now cap retries, derive their timeout from `external_proxy_budget('pubtator')`, enforce the per-request external-time ceiling, and surface a NULL upstream result as a degraded 503; `/pubtator/cache-status` is additionally gated to Curator+.
- **Public LLM cluster summaries are validated-only (#7).** The public serve path served `pending` (un-judge-validated) summaries; it now serves only judge-validated summaries (a pending row reads as "being prepared"), while the terminal `rejected` card is preserved.
- **Public phenotype-clustering jobs use approved input only (#3).** The public `/api/jobs/phenotype_clustering/submit` path built its review set on `is_primary` alone, so a public clustering job — and the per-cluster phenotype stats in its result — could be derived from unapproved curation. It now gates `review_approved = 1`, matching the served-snapshot path.
- **Maintenance job results are Administrator-only (LOW-1).** Full `result_json` for the maintenance/external job types (backups, imports, refreshes — including `publication_date_backfill`, `pubtator_enrichment_refresh`, `pubtatornidd_nightly`) is now Administrator-only, kept in sync with `ASYNC_MAINTENANCE_JOB_TYPES`.
- **Logging sanitizer hardened (LOW-3).** Sensitive field names are matched by substring (`access_token`, `refresh_token`, `password_hash`, `api_key`, …) and the raw request query string is never retained in logs.
- **Constant-time legacy password comparison (LOW-4).** The legacy plaintext-verify path uses a fixed-length digest compare instead of `==`.
- **URL-encode external URL segments (LOW-5).** HGNC / OxO fetchers URL-encode interpolated identifier segments.

### Fixed

- **MONDO SSSOM download timeout (LOW-6).** `download_mondo_sssom()` derives its timeout/retry from `external_proxy_budget('mondo')` (it previously had no request timeout).
- **`metadata-refresh.R` masked-`get` (LOW-7).** Dispatch `log_warn` via `base::get` so the `config::get` mask does not silently degrade the warning.

## [0.29.2] — 2026-07-07

Security hotfix — authenticated RCE, SQL injection, and public exposure of unapproved curation, plus the adjacent higher-severity paths a Codex high-effort review surfaced.

### Security

- **Closed an authenticated RCE in the hash-create endpoint (#1).** `post_db_hash()` sorted the request tibble with `arrange(!!!rlang::parse_exprs(colnames[1]))`, evaluating the first JSON body key as an R expression via dplyr data-masking — arbitrary code execution for any authenticated user. Column tokens are now validated against the allowlist **before** any evaluation, and the sort uses a column **reference** (`across(all_of(...))`) that can never be parsed as code.
- **Closed an unauthenticated RCE/SQLi via filter and hash values.** `generate_filter_expressions()` pasted raw filter values — and attacker-stored hash values — into R source that reaches `parse_exprs()`, which public list endpoints then evaluate **in R** after `collect()`. Values are now escaped for the string-literal context (`escape_r_string_literal()`), stored hash column names are validated as bare identifiers, and the direct-path value strip also removes backslashes so a trailing backslash cannot escape the closing quote.
- **Allowlisted the re-review submit SET clause (#2).** `PUT /api/re_review/submit` interpolated JSON body keys raw as SQL identifiers, allowing identifier injection and mass-assignment of `re_review_approved` / `approving_user_id`. The writable set is now restricted to `re_review_submitted` (explicit membership + bare-identifier backstop); an empty field set is rejected with a 400 instead of malformed SQL.
- **Public reads are approved-only (#3).** The entity list and `/entity/<id>/{phenotypes,variation,review,publications}` (both `current_review` modes) gated reviews on `is_primary`/`is_active`/`is_reviewed` alone, leaking unapproved in-place review edits (`review_approved = 0, is_primary = 1`). All paths now source rows through a shared `primary_approved_reviews()` helper (`is_primary = 1 AND review_approved = 1`); `/status` adds `status_approved = 1`.
- **SEO payloads expose approved-primary reviews only.** The public `/api/seo/*` HPO-term, variation-term, and PMID queries gated on `is_active`/`is_reviewed` alone; each now joins `ndd_entity_review` on the approved-primary review.
- **Phenotype/variant connect views gate `review_approved` (migration 042).** `ndd_review_phenotype_connect_view` and `ndd_review_variant_connect_view` — consumed by the public phenotype/variant browse, count, and correlation endpoints and the entity-list vario filter — filtered `is_active + is_primary` but not `review_approved`. Migration 042 rebuilds both with the approved gate; the `C_Rcommands` mirror is updated in sync.

## [0.29.1] — 2026-07-06

Cluster-snapshot cache coherence & self-healing analysis deploys (#514) — a production follow-up to the v0.29.0 methodology deploy.

### Fixed

- **Cluster caches self-invalidate on a methodology change (#514).** After the v0.29.0 deploy, production served **stale, internally-incoherent** functional-cluster snapshots: the displayed **partition** was the pre-#510 text-mining clustering (a stale disk-cache hit) while the **validation metrics** in the same snapshot were the new text-mining-free (exp+db) computation, so real clusters showed `n/a` stability and prod ≠ a fresh checkout. Root cause: the memoise disk cache (on a named volume, survives redeploys) keyed only on call args, so an algorithm/graph change did not invalidate it. Each clustering function now folds a **call-time fingerprint** into its memoise key — `CLUSTER_LOGIC_VERSION` + STRING channel + exp+db file identity (functional) / MCA prevalence band (phenotype) — so a code, data, or channel change self-invalidates the relevant entries with **no manual `CACHE_VERSION` bump and no restart** (adding the exp+db artifact self-heals immediately).
- **Snapshot integrity gate.** The builder now refuses to publish a clustering snapshot whose served membership and validation describe different partitions (or disagree on channel), keeping the prior public-ready snapshot and marking the new refresh failed (`ANALYSIS_SNAPSHOT_REQUIRE_COHERENCE`, default on).
- **Observable exp+db fallback.** `build_string_subgraph` now emits a `warning()` (not just a `message()`) when functional clustering silently falls back to the text-mining `combined_score` graph; the served snapshot exposes the membership channel next to the validation channel; and `GET /api/health` reports `analysis.expdb_edges_file_present` / `cluster_logic_version` / `functional_weight_channels`. The `mcp` service mounts `./api/data` read-only so its cache-probe fingerprint matches the writer's.
- Synced the `NetworkVisualization.vue` file-size baseline to its merged (v0.29.0) size so `make code-quality-audit` is green.

## [0.29.0] — 2026-07-05

Cluster-analysis statistical soundness & reproducibility (#508–#512), plus a deep multi-reviewer code-review pass and GeneNetworks cluster-display fixes.

### Added

- **Self-reproducing cluster snapshots (#512)**: two read-only endpoints, `GET /api/analysis/functional_clustering/reproducibility` and `.../phenotype_clustering/reproducibility`, publish the exact inputs (functional: full largest-connected-component edge list + complete membership; phenotype: MCA coordinates + assignment + params) plus a SHA-256 `reproducibility_hash`, so anyone can recompute the served modularity/silhouette. Stored as a gzipped canonical-JSON bundle (migration `041`).
- **Unit-free, null-calibrated separation on both axes (#511)**: a common `separation_z` — functional = modularity z-score vs a degree-preserving configuration-model null; phenotype = silhouette z-score vs a label-permutation null — plus a dip test of unimodality as a corroborating continuum-vs-modular signal, and the same modularity-z index on a mutual-kNN graph of the MCA embedding.
- **Text-mining-free functional clustering (#510)**: STRING weights are recombined from the experimental + database channels only (probabilistic-OR), dropping the co-mention channel that would let literature co-study restate "molecular" structure; giant-component (isolate/component) counts are reported.

### Fixed

- **Modularity null re-optimizes per replicate**: `modularity_null_zscore` now re-detects communities on each rewired null (the Guimerà/Sales-Pardo/Amaral configuration-model benchmark) instead of stranding the observed labels on the null, which had inflated `separation_z` by orders of magnitude; the observed graph is restricted to its largest connected component so observed and null share a substrate, and `modularity_lcc` is exposed to reconcile the z.
- **Phenotype MCA hygiene & real consolidation (#508/#509)**: near-constant/root HPO terms are filtered out of the active MCA set and presence is recoded to explicit `{absent, present}`; HCPC runs with `kk = Inf` so k-means consolidation actually executes (FactoMineR ≥2.13 silently disables it for finite `kk`); the k-selection curve re-runs the served procedure per k. The prep is a single shared helper applied to both the served snapshot and the interactive clustering job so they cannot diverge.
- **STRING exp+db edges are de-duplicated** (`simplify()`), so edge counts and the reproducibility export are the true undirected counts (partition unchanged); the functional dip test runs on continuous weighted distances, not integer hop counts.
- **GeneNetworks cluster selector** shows all real clusters (not a fabricated top-10 that broke click-to-filter), explains the non-consecutive cluster IDs in-UI, and makes an active category/cluster filter visibly discernible (funnel badge + a reactive, filter-aware tooltip) so a reduced gene count reads as filtered, not missing.
- Additional review follow-ups: mirai worker-pool sources the new analysis modules; the reproducibility endpoint gates on snapshot staleness; MCP no longer double-labels separation fields; all-NA character columns are no longer misclassified as HPO presence columns.

## [0.28.2] — 2026-07-04

Hardening follow-ups to the v0.28.1 OMIM-NDD descendant expansion, from a deep code review.

### Fixed

- **Durable OMIM-NDD refresh now honors `OMIM_NDD_SEED_TERM`**: the refresh path (`comparisons-functions.R`) called `adapt_genemap2_for_comparisons()` with the hardcoded default seed, while the db-prep script and the `GET /api/comparisons/sources` provenance both read the `OMIM_NDD_SEED_TERM` env var — so an operator who set a non-default seed got provenance that disagreed with the imported set. Both paths now resolve the seed through a single helper, `omim_ndd_seed_term()`.
- **Descendant-resolution failure is now observable**: `hpo_all_children_from_term_api()` (the JAX `/descendants` fetch behind `omim_ndd_resolve_terms()`) previously swallowed network/parse errors and silently returned seed-only — re-introducing the exact under-capture bug v0.28.1 fixed. It now emits a `warning()` on any fetch error or empty/malformed response, so a degraded refresh shows up in worker logs. It also normalizes term ids (trim/`NA`/blank) before filtering.
- **Bounded the JAX request**: the fetch used raw `jsonlite::fromJSON()` (only the global 60 s connection timeout) inside a durable worker job; it now uses a bounded `httr2` request (`req_timeout` + one retry) so a stalled ontology API fails fast instead of tying up a worker.

### Added

- Offline unit tests for the seed/descendant resolution chain (`omim_ndd_seed_term`, `omim_ndd_resolve_terms`, `hpo_all_children_from_term_api`) covering success, empty/malformed, and failure branches with mocked `httr2` (`test-unit-omim-ndd-descendants.R`).

## [0.28.1] — 2026-07-04

Follow-ups to the v0.28.0 comparison work.

### Fixed

- **OMIM-NDD comparator now includes the seed term's HPO descendants, not just the exact seed** (follow-up to #502): `adapt_genemap2_for_comparisons()` filtered `hpo_id == seed_term` on HPO's `phenotype_to_genes.txt`, on the assumption that the file is upward-propagated. It is not — a disease annotated only with a specific descendant term (e.g. `HP:0001249` "Intellectual disability") does **not** also carry the ancestor seed `HP:0012759` "Neurodevelopmental abnormality", so the single-seed filter silently dropped it. Measured against the current HPO release, the seed-only filter matched 2216 OMIM diseases while the seed + its 48 descendants match 2844 — ~628 NDD diseases (including ~25 annotated with intellectual disability) were missing. The adapter now expands the seed to its full descendant set via `omim_ndd_resolve_terms()` (JAX ontology `/descendants` API via `hpo_all_children_from_term_api()`, degrading to seed-only on failure) and filters `hpo_id %in% ndd_terms` — matching the kidney-genetics pipeline and this repo's own db-side data-prep script, which already did `HPO_all_children_from_term()` + `filter(hpo_id %in% ndd_phenotypes)` (only the API side was out of sync). `omim_ndd_seed_sweep()` inherits the fix (each seed expands to its subtree). Regression-guarded by a descendant-only fixture case in `test-unit-comparisons-functions.R`. Worker-executed; restart the worker after deploy.
- **`normalize_comparison_categories()` ndd_genehub docstring** corrected to spell out the actual differentiated Tier→ClinGen mapping (Tier 1/AR→Definitive, Tier 2→Moderate, Tier 3/4/Missense/Unclassified→Limited) instead of the stale "all entries → Definitive" (#504).

## [0.28.0] — 2026-07-04

Curation-comparison source repair + refresh hardening, and the upstream half of #502 (configurable OMIM-NDD seed). The single dead comparison source (`geisinger_DBD`) had been blocking every production comparison refresh; the refresh is now resilient so no single dead upstream can freeze the comparator again.

### Fixed

- **`geisinger_DBD` comparison source repaired** (was a hard production blocker): the Developmental Brain Disorders database moved from the now-404 `dbd.geisingeradmi.org` CSV to NDD GeneHub. Migration `038_update_geisinger_dbd_source.sql` repoints the source to `https://nddgenehub.org/files/Full-Data.csv`, and the parser (`parse_ndd_genehub_csv()`) was rewritten to aggregate that canonical case-level export per gene (phenotype union, distinct PubMed IDs, derived inheritance). Because the historical refresh was all-or-nothing, this one 404 had been aborting the whole refresh. Verified end-to-end against the live 4.9 MB file.
- **Dead HPO term API replaced across the codebase**: the retired `hpo.jax.org/api/hpo/term` endpoint (and its old nested JSON shape) is replaced by the JAX ontology API `https://ontology.jax.org/api/hp/terms/{id}` in `db/config/db_config.R` (`hpo_term_api_base`), the db-prep HPO helpers, and the (unused) `api/functions/hpo-functions.R` variants. Descendant sets now come from a single `/descendants` call instead of a recursive per-term walk. HPO term browse outlinks moved to `https://hpo.jax.org/browse/term/{id}` (the `/app/` prefix was dropped in the HPO site rebuild); updated in `jobs_endpoints.R`, `analysis-snapshot-service.R`, and `EntityView.vue`.
- **`comparisons_update_async` not found on the durable worker**: `create_job()` submits `comparisons_update` as a durable System B job, but the comparisons/OMIM write-path functions were only sourced into the mirai daemon pool (`setup_workers.R`), never into the durable worker's `bootstrap_load_modules()` list. The passthrough handler's `base::get("comparisons_update_async")` therefore always failed with "object … not found", so the refresh never ran. `omim-functions.R`, `comparisons-sources.R`, `comparisons-parsers.R`, and `comparisons-functions.R` are now registered in `api/bootstrap/load_modules.R` (loaded by both the API and the durable worker). Restart the worker after deploy.
- **`ndd_database_comparison` schema drift on restored databases** (migration `039`): a `dbWriteTable`-style restore recreates the table with `comparison_id` as a `DOUBLE` PRIMARY KEY (no AUTO_INCREMENT), narrow auto-sized VARCHARs (`version(34)`, `publication_id(341)`, …), and a dropped `granularity` column — so the refresh fails with "Data too long for column 'version'" or a PK violation (the new per-list re-insert relies on AUTO_INCREMENT). Migration `039` idempotently re-asserts the intended migration-009/012 schema (re-adds `granularity`, converts `comparison_id` to `INT AUTO_INCREMENT`, widens the text columns). Verified end-to-end: a full Administrator-triggered refresh imported 18,668 rows from 7 sources with the rewritten geisinger parser (whose per-gene PubMed-ID lists reach ~1 KB, which is exactly why the `publication_id` TEXT widening was required).
- **`test-external-pubmed.R` sources the PubMed XML parser explicitly** (pre-existing gap surfaced by running the full `make ci-local` gate): the guard-source inside `publication-functions.R` uses base `source(local = TRUE)`, which does not surface `table_articles_from_xml` into the `test_that` scope, so the three parser unit tests errored under the full R lane after the #500 parser split. The test now sources `functions/pubmed-xml-parser.R` via `source_api_file(local = FALSE)`, mirroring how it already sources `genereviews-functions.R`. Test-only; no runtime change.

### Changed

- **Comparison refresh is resilient (per-list replace), not all-or-nothing**: each source downloads/parses independently; a failed source keeps its previously-imported rows and is named in `comparisons_metadata.last_refresh_error`, and the job reports `partial` (some failed) or `success` (all OK), only failing outright when every source fails. `comparisons_refresh_outcome()` is the single decision point. `comparison_id` is left to AUTO_INCREMENT so retained rows never collide with the per-list re-insert. The durable worker sources comparisons code at worker startup, so restart the worker before a refresh reflects code changes.
- **`comparisons-functions.R` split**: the per-source parsers + `standardize_comparison_data` were extracted into `api/functions/comparisons-parsers.R` and the OMIM-NDD adapter/sweep into `api/functions/comparisons-omim.R` (all registered in `api/bootstrap/load_modules.R`, guard-sourced from `comparisons-functions.R`) so every file stays under the 600-line ceiling.

### Added

- **Live source-provenance panel + `geisinger_DBD` → `ndd_genehub` rename**: the curation-comparison table's provenance popover (source list, download URLs, and the "last update" date) is now populated from a new `GET /api/comparisons/sources` endpoint (driven by `comparisons_config` + `comparisons_metadata`) instead of hardcoded, drift-prone text — so it always shows the current URLs and refresh date. The source is surfaced everywhere as **NDD GeneHub**, and the internal source key/`list` value was renamed `geisinger_DBD` → `ndd_genehub` (migration `040`, parser, dispatch, and frontend columns) to remove the stale "geisinger" identifier from the API `list` field, exports, and column keys.
- **Configurable OMIM-NDD seed + sensitivity sweep (#502)**: `adapt_genemap2_for_comparisons(seed_term = "HP:0012759")` makes the NDD definition a documented parameter (default reproduces the published set), and `omim_ndd_seed_sweep()` produces a per-seed report (gene-set size + SysNDD coverage gap) over narrow/default/broad seeds. The db-prep script reads the same seed from `OMIM_NDD_SEED_TERM`. Downstream API exposure of the variant sets remains a separate follow-up per #502.
- **NDD GeneHub evidence tiers surfaced as the comparison `category`**: `parse_ndd_genehub_csv()` now labels each gene with its NDD GeneHub evidence tier (`AR` / `Tier 1`–`Tier 4` / `Missense`, else `Unclassified`) instead of a flat placeholder, via `ndd_genehub_category_lookup()` reading the two sibling exports `Full-LoF-Table-Data.csv` (LoF tier 1–4 / `AR`) and `Full-Missense-Table-Data.csv` — the case-level `Full-Data.csv` has no tier column, and the LoF tier wins over Missense when a gene is in both. Verified live against the current NDD GeneHub tables (e.g. 612 Missense, 286 AR, 262 Tier 1, 192 Tier 4, 128 Tier 3, 96 Tier 2).

## [0.27.3] — 2026-07-03

Post-deploy fix release completing the `publication_date_backfill` work from #494. Closes #499. Closes #500.

### Fixed

- **NCBI API key now reaches the containers** (#499, follow-on to #494/#496): `docker-compose.yml` uses explicit `environment:` maps, so `NCBI_API_KEY`/`NCBI_EUTILS_EMAIL` in `.env` were never visible inside `api`, `worker`, or `worker-maintenance` — the backfill still ran anonymous (3 req/s). The two vars are now mapped into all three egress services (mirroring `GEMINI_API_KEY`). `pubtatornidd-cron` is intentionally excluded (backend-only network, DB-only enqueue, no egress). Set `NCBI_API_KEY` in the deployed `.env` and restart the workers.
- **GeneReviews publication dates can finally be verified** (#500, real cause behind #494): the shared PubMed EFetch parser matched `//PubmedArticle` only, so GeneReviews chapters — returned by EFetch as `<PubmedBookArticle>/<BookDocument>` and a large, permanent share of SysNDD references (~393 of ~553 unverified) — yielded 0 rows and were permanently "not retrievable". Once the non-book targets were verified, every subsequent run targeted only the unresolvable book records and the systemic-outage guard failed the whole job with 0 writes, on every run. The parser (now in `api/functions/pubmed-xml-parser.R`) parses book records with a `ContributionDate` → `PubMedPubDate[@PubStatus='pubmed']` → `Book/PubDate` date ladder (reusing the `pubmed`/`pubmed_partial` vocabulary), and the backfill now distinguishes `unresolved` (parse-empty data condition) from `failed` (transport/infra), firing the systemic-outage guard only on wholesale transport failure. Worker-executed code changed — restart `worker`/`worker-maintenance` after deploy.

## [0.27.2] — 2026-07-03

Post-deploy fix release resolving two production issues found while verifying v0.27.1. Closes #494, #495.

### Fixed

- **`publication_date_backfill` no longer 429s itself into a whole-job "systemic outage"** (#494, follow-on to #489): the PubMed EUtils helpers (`pubmed_fetch_xml`/`pubmed_esearch_count`) now route their query params through `pubmed_eutils_query()`, which attaches an NCBI `api_key` (plus optional `email`/`tool`) from `NCBI_API_KEY`/`NCBI_EUTILS_EMAIL` when set — raising the per-IP EUtils cap from the anonymous 3 req/s to 10 req/s — and the backfill self-throttles at a key-aware `pubmed_min_request_interval()`. Without a key the previous 200-id EFetch batch 429'd, the per-PMID fallback hammered a throttled endpoint (shared with the pubtator cron on the same IP), every PMID errored, and the systemic-outage guard failed the run with nothing written. Set `NCBI_API_KEY` in the worker `.env` and restart `worker-maintenance`.
- **The largest phenotype cluster's AI summary validates again** (#495, follow-on to #490): the phenotype LLM-judge grounded against only the top-15 phenotypes by `|v.test|`; for the ~1000-entity "pure/isolated intellectual disability + seizures" cluster the top-15 are dominated by strong depletions (heart, genitourinary, skeletal — all *absent*), so genuinely enriched, cluster-defining phenotypes (Seizures +8.2, ID-profound +8.2, Behavioral +7.7, Microcephaly +4.1) fell out of the judge's view and it hard-rejected the generator's correctly-grounded mentions of them as "fabricated". `build_phenotype_judge_prompt()` now lists ENRICHED and DEPLETED phenotypes separately (both `|v.test| > 2`, mirroring the generator) so an enriched term is never crowded out. Verified with a live Gemini A/B on the real cluster (old top-15 judge → reject, new judge → accept) and corroborated by independent Claude and Codex judging of the full data. Judge-only change — `LLM_SUMMARY_PROMPT_VERSION` intentionally unchanged; recover a cached terminal-`rejected` cluster with `POST /api/admin/analysis/snapshots/refresh?analysis_type=phenotype_clusters&force=true` after restarting the worker.

## [0.27.1] — 2026-07-03

Post-deploy fix release resolving the batch of issues the deployment agent filed against the v0.27.0 analysis-snapshot / clustering / LLM-summary work. Closes #483, #484, #485, #486, #488, #489, #490.

### Fixed

- **Analysis snapshots now rebuild on a snapshot-schema bump** (#483): `analysis_snapshot_status_code()` classifies a stored `schema_version` other than the code's `ANALYSIS_SNAPSHOT_SCHEMA_VERSION` as `schema_version_mismatch` (checked after `source_version_mismatch`), so the auto-bootstrap / admin refresh re-enqueue the preset and it self-heals on the next deploy instead of silently serving the old schema.
- **`publication_date_backfill` persists dates again** (#489): removed the SAVEPOINT-probe transaction detection that false-positived on a fresh autocommit connection (throwing `SAVEPOINT ... does not exist` and failing the whole job after fetching every PMID). Verified dates are now written in committed batches (`backfill_write_updates`, `write_batch_size`/`manage_transaction`), so partial progress persists across a mid-run outage and re-runs resume idempotently; `max_attempts` raised 1 → 2.
- **Heavy maintenance jobs no longer head-of-line block interactive work** (#486): `async-job-service.R` routes bulk/external maintenance job types to a dedicated `maintenance` queue lane (drained by a new `worker-maintenance` container; dev runs one combined worker) and corrects an inverted priority (batch backfill previously outranked interactive `llm_generation`/`clustering`). Interactive < maintenance < default priority tiers.
- **LLM cluster summaries stay consistent with the published snapshot** (#485, #488): the summary cache is now keyed on `cluster_hash` **plus** `LLM_SUMMARY_PROMPT_VERSION` so a future summary-prompt change invalidates unchanged-membership clusters instead of serving them stale (the version stays `1.0` this release — only the judge changed, so existing validated summaries remain accurate and keep serving), orphaned `is_current` rows whose hash left the snapshot are retired on refresh, and Administrator `POST /api/llm/regenerate` is driven from the published snapshot (reads `service_analysis_snapshot_shape_clusters` instead of recomputing clustering, which had produced non-matching hashes that blanked every cluster) with a real `force` path and a 409 when no public snapshot exists.
- **Judge-rejected cluster summaries are a distinct terminal state, not "being prepared" forever** (#490): `get_cluster_summary()` returns HTTP 200 `{summary_available:false, validation_status:"rejected", reason}`, both the phenotype and functional analysis views render an explicit "AI summary could not be validated for this cluster" card, the judge reason is persisted to `llm_generation_log`, and very large heterogeneous clusters get a relaxed gestalt judge instruction.
- **Corrected `refresh-analysis-snapshots.R` operator usage comment** (#484): documented the working `make refresh-analysis-snapshots` / stdin form instead of a `docker exec … /app/scripts/…` path that cannot exist (`scripts/` is excluded from the image and the container is non-root).

## [0.27.0] — 2026-07-03

Feature release: verifiable literature publication dates, scientifically-corrected + validated gene/phenotype clustering surfaced by a new in-app **Cluster validation** card, plus base-image/dependency bumps. Closes #457, #458, #459, #460.

### Added

- **Cluster validation card** on the functional (`/GeneNetworks`, `/Analysis`) and phenotype (`/PhenotypeCorrelations/PhenotypeClusters`) analysis pages: shows the partition metrics (weighted **modularity** for functional Leiden / **mean silhouette + data-driven k** for phenotype MCA-HCPC) and per-cluster **bootstrap-Jaccard stability** bands (`stable ≥0.75 · doubtful · weak · dissolved <0.5`) with the DB release label. Accessible (band label + numeric value, never colour-only); hides itself for snapshots built before validation existed. Frontend-only — the metrics were already served by the API. (#457, #458, #459)
- **Verified publication dates** end-to-end: the `publication_refresh` async job persists `publication_date_source`; a durable `publication_date_backfill` async job plus Administrator endpoints (`POST`/`GET /api/admin/publications/verify-dates[/status]`) let an operator run + inspect the one-time backfill; MCP publication outputs carry a `pubmed_verified` confidence flag and a year-bearing `recommended_citation`. (#460)
- **Cluster-validation metrics persisted in analysis snapshots** (migration `037_add_analysis_snapshot_validation.sql`): weighted-modularity + per-cluster Jaccard (functional), silhouette + data-driven k + per-cluster Jaccard (phenotype), and a human-facing DB release label, exposed read-only through the API (`meta.snapshot.validation`, a serve-time `validation_hash`, `db_release`) and MCP. (#457, #458, #459)

### Changed

- Functional Leiden now optimises **weighted** modularity on STRING `combined_score` and runs to convergence (`n_iterations = -1`); phenotype HCPC selects **k from the data** (was a hardcoded `k = 5`) and enforces `min_size`. (#457, #458)
- Bumped `rocker/r-ver` **4.6.0 → 4.6.1** (API base image; Ubuntu 24.04 noble unchanged) and `axllent/mailpit` **v1.30.2 → v1.30.3** (dev + Playwright compose mail sink). Supersedes #480, #481.
- Refactored the functional and phenotype cluster views under the 600-line ceiling — extracted `FunctionalClusterTablePanel.vue` / `PhenotypeClusterVariableTable.vue` table panels, `useFunctionalClusterTable` / `usePhenotypeClusterTable` composables, and a shared `useClusterSummary` composable — with no behaviour change.

### Fixed

- Verified-date backfill now **fails observably** on a systemic PubMed/worker outage (classed `publication_backfill_systemic_failure` when every targeted PMID errors) instead of a false "success"; surfaces `skipped_count`/`skipped_pmids`/`skipped_errors`. (#460)
- `cluster_max_jaccard()` returns `NA` (not `-Inf`) when a reference cluster is absent from a subsample, and per-cluster Jaccard counts only effective (non-NA) resamples. (#457, #458, #459)
- A serve-time `validation_hash` binds the served partition-validation metadata (which `payload_hash` intentionally excludes) so clients can detect a validation-only change; the Compose `CACHE_VERSION` default was bumped `2 → 3` so a redeploy invalidates the memoised cluster partitions from the old algorithms. (#457, #458, #459)

## [0.26.7] — 2026-06-30

Patch release: faceted-table column-header tooltips now show the correct "unique filtered/total" counts after an interactive filter (Entities, Genes, Phenotypes, PubtatorNDD genes, curation comparisons).

### Fixed

- **Column-header distinct-count tooltips were stuck at the global total after filtering**: applying a filter (e.g. Category → Definitive on `/Entities`) left the header tooltip showing `4200/4200` (and `3215/3215` for genes) instead of `count_filtered/count` (`1997/4200`, `1802/3215`). The data was correct end-to-end — the API returned the right `count_filtered` and the component's `fields` held it — but the rendered tooltip body never updated. Root cause: bootstrap-vue-next's `v-b-tooltip` directive only re-renders its floating popover body when `binding.value` changes (`hasBindingChanged` compares `[modifiers, value]`); the tables bound the text via the reactive `:title` **attribute**, so `binding.value` stayed `undefined` and the popover body froze at its first render (which is why a fresh page-load with the filter already in the URL looked fine). The five faceted count tables now bind the tooltip through the directive **value** (`v-b-tooltip.hover.bottom="getTooltipText(field)"`), so the counts update reactively. Guarded by `app/src/components/tables/columnHeaderTooltipReactivity.spec.ts`, which exercises the real directive both ways.

## [0.26.6] — 2026-06-30

Patch release: Force Apply on a blocked OMIM dictionary update no longer crashes with `$ operator is invalid for atomic vectors`, and the blocked-ontology banner now explains its two tables and links every version out to OMIM (#476, follow-up to #470/#474).

### Fixed

- **Force Apply crashed with `$ operator is invalid for atomic vectors`**: a blocked `omim_update` result carries `critical_entities`/`auto_fixes` as `purrr::transpose()` arrays, but `get_job_status(result_mode="full")` and the async worker both decode with `jsonlite::fromJSON(simplifyVector=TRUE)`, which collapses each array-of-objects into a **data.frame**. The force-apply payload helpers iterated those with `vapply(table, \(x) x$field, ...)` — over a data.frame that walks **columns** (atomic vectors), so the job died before the database write ever ran. The helpers were extracted to `api/functions/async-job-force-apply-payload.R` and now normalize any shape (data.frame, list-of-records, or empty) into a uniform tibble before column access, with data-shape regression tests covering the gap that let this ship.

### Changed

- **Blocked-ontology banner UX** (`ManageAnnotations` → Updating Ontology Annotations): the banner now explains why it shows two tables (critical entities need manual review; auto-fixable remappings are applied automatically on Force Apply), adds a **Disease** column to the auto-fixable table, and renders every version cell in both tables as an OMIM outlink (via the central `ontologyOutlink()` helper) with the `_N` version suffix stripped from the URL while the full versioned id stays visible as the label. The e2e fixture and admin blocked-banner spec were enriched to cover the new UI.

## [0.26.5] — 2026-06-30

Patch release: security update — four vulnerable transitive npm dependencies in the frontend lockfile are bumped to their patched versions, closing nine Dependabot alerts. Lockfile-only; no source, public-API, or behavioural changes.

### Security

- **Patched four vulnerable transitive npm dependencies** flagged by Dependabot (`app/package-lock.json` only — each parent's existing semver range already permitted the patched release, so no `package.json` change was needed and `npm update` resolves them):
  - **`undici` 7.25.0 → 7.28.0** — closes six alerts, including high-severity cross-origin request routing via SOCKS5 proxy pool reuse (GHSA-hm92-r4w5-c3mj) and TLS certificate-validation bypass in the SOCKS5 ProxyAgent (GHSA-vmh5-mc38-953g), plus Set-Cookie and cache-related issues. Dev/test only (pulled in by jsdom via vitest).
  - **`form-data` 4.0.5 → 4.0.6** — high-severity CRLF injection via unescaped multipart field names and filenames (GHSA-hmw2-7cc7-3qxx). Runtime, via axios.
  - **`@babel/core` 7.29.0 → 7.29.7** — arbitrary file read via `sourceMappingURL` comment (GHSA-4x5r-pxfx-6jf8). Build only, via vite-plugin-pwa → workbox-build.
  - **`esbuild` 0.27.7 → 0.28.1** — arbitrary file read when running the dev server on Windows (GHSA-g7r4-m6w7-qqqr). Build only, via vite.
- `npm audit` now reports **0 vulnerabilities**. Verified against the bumped lockfile with the production build, `type-check`/`type-check:strict`, vitest (1651 pass), eslint (0 errors), and the MSW↔OpenAPI verifier.

## [0.26.4] — 2026-06-30

Patch release: a blocked OMIM dictionary update no longer freezes the disease dictionary — brand-new terms are applied additively each cycle while critical entity-referenced changes await Force Apply — plus correctness fixes for Force Apply and the blocked-dictionary status banner (#470, #474).

### Added

- **Additive auto-apply for blocked OMIM dictionary updates** (#470): when an `omim_update` job is blocked by critical, entity-referenced changes, all brand-new, entity-unreferenced terms are now inserted additively (idempotent live anti-join inside the FK-disabled transaction; best-effort — an insert failure is logged and never turns the blocked job into a job failure) so the dictionary keeps growing each night instead of freezing. A successful additive insert chains the disease cross-ontology mapping refresh. A recurring `blocked` status is a standing-review flag, **not** a freeze; resolve the flagged entity-referenced changes via Force Apply.

### Fixed

- **Force Apply could never resolve a blocked OMIM update**: `PUT /api/admin/force_apply_ontology` looked up the blocked job with `get_job_status()` in summary mode, which omits the parsed `result_json`, so the "was the job blocked?" check always failed with `409 Referenced job was not blocked`. It now reads the job in `full` mode.
- **The blocked-dictionary banner stayed "blocked" after a successful Force Apply**: a resolved block kept re-asserting `blocked`/`stale` on every `/ManageAnnotations` load while its pending CSV lingered on disk (≤ 48 h). `derive_ontology_dictionary_status()` now excludes blocked jobs at or before the most recent successful apply.
- **`max_omim_id` could report a non-OMIM identifier**: a plain lexical `MAX()` over the mixed-prefix `disease_ontology_set` ranked `Orphanet:…` above `OMIM:…`; the lookup is now scoped to OMIM ids.
- **Additive apply no longer leaves a transaction open on the empty-insert branch** (a `return()` inside the `dbWithTransaction` block bypassed the commit on a shared connection), and the additive integration tests now actually run against a real connection instead of skipping/erroring on a nested transaction.
- **The MSW↔OpenAPI verifier (`make lint-app`) failed** on the `/api/admin/ontology/dictionary-status` handler because its mount map lacked the `/api/admin/ontology` and `/api/admin/analysis` sub-routers; both are now mapped before `/api/admin`.

## [0.26.3] — 2026-06-29

Patch release: analysis snapshots self-heal when stale, and the phenotype-cluster p-value / v-test columns render again.

### Fixed

- **Public analysis pages got permanently stuck on "This analysis is being prepared…" / `503` once their snapshot aged past 7 days** (GeneNetworks, Phenotype Clustering, Phenotype–Functional Correlation, and the other analysis presets): the startup self-heal (#420/#440) only re-built snapshots that were *missing*. Its skip probe, `analysis_snapshot_public_exists()`, returned TRUE for *any* public-ready row — including a `snapshot_stale` or `source_version_mismatch` one — so a stale snapshot was treated as "already present" and never re-enqueued, serving a 503 forever until an operator forced a rebuild. The bootstrap (and the non-`force` admin refresh) now use a staleness-aware probe, `analysis_snapshot_public_current()`, which only skips a preset whose active snapshot is genuinely current (`status_code == "available"`). Stale / version-mismatched snapshots now self-heal on the next API restart, exactly like missing ones. Regression-guarded by `test-unit-analysis-snapshot-repository.R` and `test-unit-analysis-snapshot-bootstrap.R`.
- **Phenotype Clustering "p-value" and "v-test" columns rendered blank**: the MCA stats arrive with dotted keys (`p.value`, `v.test`), and BootstrapVueNext's `BTable` renders an empty cell for a dotted field key (and Vue parses a `#cell-p.value` slot name as `cell-p` + a `value` modifier), so neither the column nor a custom cell slot could show the values. The rows are now normalized to flat aliases (`p_value`, `v_test`) via `normalizePhenotypeClusterRows()` before they reach the table, with the original dotted keys preserved for the Excel export. Regression-guarded by `phenotypeClusterTable.spec.ts` and `AnalysesPhenotypeClusters.spec.ts`.
- **The Phenotype–Functional Correlation page showed a raw "Request failed with status code 503" toast** while its snapshot was being prepared, instead of the friendly "being prepared" panel + retry shown by its sibling analysis pages. It now classifies the snapshot-preparing 503 via `isSnapshotPreparingError()` and renders the same graceful state. Covered by a new `AnalysesPhenotypeFunctionalCorrelation.spec.ts`.

### Dependencies

- Bumped the app production-minor-patch group (#472): `@unhead/vue` 3.1.4 → 3.1.6, `swagger-ui` / `swagger-ui-dist` 5.32.7 → 5.32.8, `vue` 3.5.35 → 3.5.39.
- Bumped the app dev-dependencies group (#473, 11 updates): `@axe-core/playwright` 4.11.3 → 4.12.1, `@playwright/test` 1.61.0 → 1.61.1, `@types/node` 26.0.0 → 26.0.1, `@vue/compiler-sfc` 3.5.35 → 3.5.39, `axios` 1.18.0 → 1.18.1, `eslint` 10.5.0 → 10.6.0, `globals` 17.6.0 → 17.7.0, `postcss` 8.5.15 → 8.5.16, `prettier` 3.8.4 → 3.9.3, `typescript-eslint` 8.61.1 → 8.62.0, `vite` 7.3.5 → 7.3.6.

## [0.26.2] — 2026-06-29

Patch release: restore the column-statistics header tooltips across all public tables and make the underlying counts correct everywhere.

### Fixed

- **Phenotypes / Genes column-header hover tooltips were missing** (regression surfaced after the v0.26.1 filter fixes): bootstrap-vue-next renders the `v-b-tooltip` popover as a child *inside* the `<th>`, and fixed-layout tables set `overflow: hidden` on header cells (for label ellipsis), which clipped the popover invisible. Only the Entities table escaped this, via an override scoped to `.entities-table`. The un-clip rule now lives once in `_tables.scss` and covers every public surface (`:is(.entities-table, .public-data-table) th.b-table-sortable-column`), so Phenotypes, Genes and the PubTator gene table show their "unique filtered/total values" hover again. The redundant per-component override was removed.
- **Curation comparisons table showed `0/<total>` for every column**: the `/api/comparisons` endpoint computed each column's total distinct `count` but never `count_filtered`, so the filtered side of the tooltip was always 0. A shared `fspec_merge_filtered_counts()` helper now computes `count_filtered` (distinct values after the active filter, joined by key) and is applied consistently across the entity, gene, phenotype, variant and comparisons endpoints — replacing four duplicated, position-based assignments (which also carried a latent ordering risk).
- **Curation comparisons column labels rendered with wrong casing** ("Sysndd", "Panelapp", "Omim ndd"): the component overwrote its curated labels with the backend's generic `str_to_sentence(key)` labels. The curated source labels (SysNDD, Gene2Phenotype, PanelApp, SFARI, OMIM NDD, …) are now re-applied over the backend field spec while keeping its count facets.
- **Some host-run R unit tests could not load the split helper modules** (`test-unit-endpoint-functions.R`: was `FAIL 9`): the `helper-functions.R` compatibility shim relied on a test helper that is out of scope when the shim is sourced into `globalenv`. It now resolves its sibling modules relative to its own file location, independent of caller environment or working directory (`FAIL 0 | PASS 57`).

### Changed

- Frontend column-header tooltip text is generated by the shared `useColumnTooltip` composable on all faceted tables (standard `getTooltipText`; guarded `getCompactTooltipText` for analysis tables whose columns may lack counts), removing duplicated inline expressions.
- Extracted `generate_comparisons_list()` into `api/functions/comparisons-list.R` (registered in `load_modules.R`), keeping `endpoint-functions.R` well under the file-size ceiling.

## [0.26.1] — 2026-06-29

Patch release: public table filter fixes and dependency maintenance.

### Fixed

- **Phenotypes table froze when filtering by Category** (#466): `filtered()` reassigned `this.filter` to a fresh object (via `applyPhenotypeLogicMode()`), which re-fired the deep `filter` watcher → `filtered()` → reassign → an infinite "Maximum recursive updates" loop that hung the page on any filter change. The AND/OR logic mode is now applied in place (idempotent), so the object reference is stable and the watcher settles. Regression test added.
- **Curation comparisons Table filters reverted to stale results** (#467): the table applied every browse response with no guard, so a slow earlier (unfiltered) request could resolve after a newer filtered one and clobber it ("filter to a gene, then it reverts"). The load now carries a monotonic serial id and drops superseded responses (the same lightweight guard `PanelsTable` uses). Regression test added. The same stale-response race was also swept across the other server-paginated tables: `PublicationsNDDTable` and the admin `ManageOntology` table had hand-rolled per-params dedup but no stale guard — both were migrated to the shared `createTableRequestCoordinator` (dedupe + `isCurrent` stale-drop), which also removed their bespoke dedup. `TablesEntities`/`TablesGenes`/`TablesPhenotypes` already used the coordinator; `PanelsTable` already had a serial guard. (`PubtatorNDDTable` is the remaining gap, deferred to a dedicated refactor so its 900+-line SFC can be modularised first rather than grown.)

### Added

- **Administrator view "Manage Ontology Mappings"** (`/ManageOntologyMappings`): an admin surface to monitor and trigger the disease cross-ontology mapping refresh. Shows the latest build provenance (MONDO release, term/xref/mapping/disease counts, status, duration) from `GET /api/admin/ontology/mappings/status`, a prominent cold-start warning when no build exists yet, and a "Refresh now" button (`POST /api/admin/ontology/mappings/refresh?force=true`) with live job progress. The mappings still populate automatically on startup (bootstrap), weekly (cron), and after an operator ontology refresh — this view adds operator visibility and a manual trigger.

### Dependencies

- Bumped the production-minor-patch app dependency group (4 updates, #461), the dev-dependencies app group (2 updates, #462), `@types/node` 25 → 26 (#463), the Docker Compose images group (mysql 8.4.9 → 8.4.10, mailpit v1.30.1 → v1.30.2, #464), and `actions/checkout` 6 → 7 in CI (#465).

## [0.26.0] — 2026-06-20

Minor release: disease cross-ontology mappings (MONDO / Orphanet / OMIM / DOID / UMLS / MedGen / NCIT / GARD / EFO) across database, API, and frontend, in lockstep across app, API, and DB schema versions.

### Added

- **Disease cross-ontology mappings** (#454): every SysNDD disease now carries provenance-tracked cross-references to external disease ontologies, anchored on MONDO as the hub (a disease's OMIM id resolves to MONDO via SSSOM, and MONDO's xrefs supply Orphanet/DOID/UMLS/etc.).
  - **Database** (migration `036`): a normalized `disease_ontology_mapping` store (source of truth, with `predicate`/`source`/`release_version`), a local `mondo_term`/`mondo_xref` index, a build-provenance table, and refreshed projection columns (`UMLS`/`MedGen`/`NCIT`/`GARD`/`ontology_mapping_release`) on `disease_ontology_set`. The cross-charset join key is utf8mb3-pinned; `ndd_entity_view` is intentionally untouched.
  - **Ingestion & refresh**: a durable `disease_ontology_mapping_refresh` async job (single-flight `GET_LOCK`, transactional rebuild, conditional-GET no-op, provenance meta rows); Administrator endpoints `POST/GET /api/admin/ontology/mappings/*`; a weekly `ontology-mapping-cron` sidecar; a staggered startup bootstrap; and a re-trigger after operator ontology refreshes so the projection columns can't drift. Validated end-to-end on real MONDO data (release 2026-06-02, ~40,645 mappings across ~6,766 diseases).
  - **Read API**: a cheap, public, DB-only `GET /api/disease/mappings?entity_id=|disease_ontology_id=` that resolves entities through `ndd_entity_view` (public surface only). `/api/ontology` also now returns the new columns.
  - **Frontend**: the Entities list row expansion gains an inline ontology outlink strip, and the Entity detail page gains a "Linked disease ontologies" card (`EntityOntologiesCard`), both rendering external outlinks via a central URL-template module (`ontology_links.ts`) and a typed client that normalizes the API's array-wrapped scalars.

### Operational

- New env vars: `DISEASE_ONTOLOGY_MONDO_OBO_URL` / `_SSSOM_URL`, `DISEASE_ONTOLOGY_MAPPING_BOOTSTRAP_ON_STARTUP` (default true), `DISEASE_ONTOLOGY_MAPPING_BOOTSTRAP_STAGGER_SECONDS` (default 360), `ONTOLOGY_MAPPING_REFRESH_AT` / `_DOW`, and `EXTERNAL_PROXY_MONDO_*` budget tuning for the ~50–80 MB MONDO artifacts. The worker must be restarted on deploy to source the new job handler; the cron sidecar is DB-only while the worker (which runs the job) needs egress.
- **Database schema version → 0.26.0** (ships migration `036`): set `DB_VERSION=0.26.0` on deploy (`./db/scripts/update-db-version.sh 0.26.0 >> .env`) so the App and `/api/version` report the deployed schema version.

## [0.25.2] — 2026-06-16

Patch release: LLM cluster-summary judge robustness and startup job scheduling.

### Fixed

- **Phenotype judge permanently rejecting legitimate clusters** (#448): a sparse, depletion-defined cluster (e.g. the "mild, predominantly non-syndromic" phenotype cluster) had no correction path — the judge prompt treated any grounded clinical synthesis beyond the verbatim enriched terms as fabrication, and the verdict could never correct the main summary text, so the row was rejected forever. The verdict type now carries an optional `corrected_summary`, applied via `apply_judge_corrections()`, so isolated molecular phrasing or a single over-reaching label is salvaged via `accept_with_corrections` instead of `reject`. The phenotype judge prompt now explicitly allows grounded clinical synthesis of the listed phenotypes while preserving the hard-reject rules (fundamentally molecular summaries, direction inversion, fabricated specific phenotypes, and < 50% grounding) — no grounding threshold is loosened. The admin LLM cache view now surfaces the judge verdict, reasoning, and applied corrections (badge column + detail panel), reading both the top-level (accepted) and nested `validation` (rejected) persisted shapes. `llm-judge.R` was brought back under the file-size ceiling by extracting the prompt builders to `functions/llm-judge-prompts.R`.

### Performance

- **Staggered startup analysis-snapshot bootstrap** (#447): on a fresh start the bootstrap enqueued all snapshot presets plus the PubtatorNDD nightly as claim-eligible at the same instant, so the heavy `functional_clusters` build (recursive STRING enrichment) contended for the shared DB pool / CPU and could outrun its worker lease. The startup bootstrap now staggers heavy builds using the existing `async_jobs.scheduled_at` claim gate: heavy presets get a `scheduled_at` offset (`ANALYSIS_SNAPSHOT_BOOTSTRAP_STAGGER_SECONDS`, default 120s; `0` disables) while light presets stay immediately eligible, and the PubtatorNDD nightly bootstrap is offset separately (`PUBTATORNIDD_BOOTSTRAP_STAGGER_SECONDS`, default 240s). Only the automatic startup path staggers — the admin `force` refresh and the operator script submit immediately. No schema change and no extra worker.

## [0.25.1] — 2026-06-15

Patch release: reliability and UX fixes for the analysis-snapshot subsystem (GeneNetworks / phenotype clusters) and the LLM cluster summaries.

### Fixed

- **GeneNetworks cluster selection** (#441): selecting a functional cluster showed neither its AI summary nor its enrichment table. The snapshot endpoint serialises `cluster` as a string (`"1"`) while the network graph emits numeric ids (`[1]`), so the strict-equality lookups never matched and the summary fetch never fired. Cluster-id comparisons now coerce both sides; the same hardening is applied to the phenotype clusters view.
- **Analysis snapshots could fail permanently after a deploy** (#440): heavy snapshot builds (e.g. `functional_clusters`' recursive STRING enrichment) could outrun the worker lease under startup contention and were reaped to `LEASE_EXPIRED` with no retry, so the page 503'd indefinitely. Snapshot refresh jobs are now retryable (`max_attempts = 3`) and the stale-lease reaper requeues them — the startup bootstrap self-heals.
- **"Analysis being prepared" state for GeneNetworks** (#440): a `snapshot_missing` 503 now renders a friendly "being prepared / Check again" panel instead of a raw error toast, matching the network graph and phenotype views. Also fixed `isSnapshotPreparingError`, which only matched a bare-string problem `code` and never the real `["snapshot_missing"]` array shape — so the preparing state previously never triggered against the live API.
- **Rejected LLM cluster summaries are now debuggable** (#443): the LLM-as-judge's verdict and reasoning are persisted on the rejected cache row (internal QA metadata embedded in `summary_json`) instead of being discarded, so a persistently-rejected cluster can be diagnosed.

## [0.25.0] — 2026-06-14

Minor release: surface the read-only SysNDD MCP service in the UI — a footer icon beside the API/Swagger link and an expanded `/mcp` information page with client setup instructions.

### Added

- **MCP footer icon** beside the API/Swagger icon in the footer, linking to the `/mcp` information page. Uses the official Model Context Protocol logomark (MIT / public-domain geometric mark, recolored to the SysNDD brand) served from `/img/mcp.svg`.
- **Expanded `/mcp` information page**: per-client setup for coding clients (Claude Code `claude mcp add --transport http`, Claude Desktop, Cursor) and browser chatbots (Claude.ai custom connectors, ChatGPT developer-mode connectors), a read-only tool catalog, recommended workflow, and clearer transport/safety notes.

### Fixed

- **MCP footer asset path collision**: the footer logo is served from `/img/mcp.svg` instead of `/mcp.svg`. The dev Vite `/mcp` proxy (and production `/mcp` routing) forwards the `/mcp` prefix to the MCP transport, which returns `405` on a `GET`, so the icon silently fell back to the app icon.

## [0.24.0] — 2026-06-14

Minor release: public analysis snapshots now auto-bootstrap on startup so a fresh deploy heals on its own, plus Administrator refresh/status endpoints and a friendlier "being prepared" frontend state (#420).

### Added

- **Startup auto-bootstrap for analysis snapshots** (#420): after migrations, `analysis_snapshot_bootstrap_on_startup()` idempotently enqueues `analysis_snapshot_refresh` jobs for any supported preset lacking an active public-ready snapshot, so `/GeneNetworks` and `/PhenotypeClusters` heal automatically after a fresh deploy instead of serving 503 `snapshot_missing`. Gated by `ANALYSIS_SNAPSHOT_BOOTSTRAP_ON_STARTUP` (default on), existence-checked (a restart with snapshots already present enqueues nothing), dedup-safe, and never crashes boot. Mirrors the #421 PubtatorNDD bootstrap pattern.
- **Administrator snapshot endpoints** (#420): `POST /api/admin/analysis/snapshots/refresh` (optional `analysis_type`, optional `force`) submits the refresh jobs and returns their ids; `GET /api/admin/analysis/snapshots/status` reports per-preset state (missing / available / stale / source_version_mismatch) with timestamps and row counts — letting an operator rebuild/inspect snapshots without SSH or `docker exec`. Non-admin callers get 403.
- **Frontend "analysis is being prepared" state** (#420): GeneNetworks and PhenotypeClusters now render a friendly retry panel when the API returns a snapshot 503, instead of a raw `AxiosError` and an empty page.

### Changed

- All three snapshot submit paths — the startup hook, the new admin endpoint, and the operator script `scripts/refresh-analysis-snapshots.R` (now `force=TRUE`) — share one `service_analysis_snapshot_submit_refresh()` function. The shared submit/status/bootstrap functions live in a focused new `services/analysis-snapshot-refresh-service.R` to keep the service files under the 600-line ceiling.

## [0.23.0] — 2026-06-14

Minor release: Administrator-views UX hardening and maintainability (audit follow-through to >9/10).

### Added

- **Per-view document titles** on the Administrator views (ManageUser/Ontology/Annotations/About/Backups/Pubtator/LLM/NDDScore/Metadata/AdminStatistics), via `useHead` — they previously rendered the generic "SysNDD |". Renders e.g. "Manage Users | SysNDD …".
- **Confirmation modals** replace native browser dialogs in the app's modal language: a `SavePresetModal` for naming a filter preset (was `window.prompt()` in ManageUser), a reusable `ConfirmActionModal` for the large-log-export gate (was `window.confirm()` in the logs table), and a confirmation gate (`useConfirmGate`) before the four heavy/irreversible ManageAnnotations operations (ontology update, force-apply, comparisons refresh, refresh-all).
- **Server-side "refresh all" for publications** — `POST /api/admin/publications/refresh` accepts `all=true` to enumerate the whole corpus server-side; the client no longer pulls every PMID. An empty request still 400s (safety guard).

### Changed

- **Gemini cost estimate is no longer hardcoded.** The LLM-admin cache cost estimate is centralized in the model catalog (`llm_model_pricing()` with per-model `price_input/output_per_million`) and keyed off the active model (`get_default_gemini_model()`), removing the stale "Gemini 2.0 Flash" rate.

### Fixed

- **Developer-reference version display** (`/API`) rendered the API and Database versions as raw Plumber 1-element arrays (`v[ "0.22.0" ]`) with a stray `[ "unknown" ]` commit badge (the badge guard `!== 'unknown'` never matched the array). The `/api/version` client now unwraps the array-wrapped scalars, so the versions render as plain `v0.22.0` / `v1.0.0` with the commit badge correctly hidden when unknown.

### Internal

- **`TablesLogs.vue` split** (1160 → 378 lines) into a `useLogTable` composable + `LogFilterToolbar` child + `logTableConfig`; file-size baseline ratcheted down.
- Job-status watchers in ManageAnnotations extracted to `useAnnotationJobReactions`; preset state moved into `useUserData` — both to keep oversized SFCs under the file-size baseline while adding behaviour.
- Documented that a durable HTTP job-cancel route is absent (the service layer supports cancellation but no endpoint exposes it) — recorded as a future change.

## [0.22.0] — 2026-06-14

Minor release: PubTatorNDD performance, stability, and automatic nightly updates.

- **Performance** — precomputed `pubtator_gene_summary` table (migration 035) replaces per-request `collect()`+`tidyr::nest()`; `/pubtator/genes` drops from ~800ms to ~100ms (Stats path 83ms) and the payload shrinks ~3×. Missing annotation/search-cache indexes added (migration 034).
- **Stability / bug fixes** — repaired the enrichment refresh (the NDD-corpus probe `@DISEASE_neurodevelopmental` silently returned 0; now `@DISEASE_Neurodevelopmental_Disorders`); fixed the worker external-time budget never resetting per job (which broke every external-calling job after the first); corrected the `publication_count`/`entities_count` double-count from the view's gene×publication×entity fan-out (now distinct counts, consistent with `pmids`).
- **Automatic updates** — new `pubtatornidd-cron` Compose sidecar enqueues a durable `pubtatornidd_nightly` job that incrementally fetches new publications, refreshes enrichment, and refreshes the summary table; single-flighted via a MySQL advisory lock.
- **Gene listing** — graceful degradation with a deterministic `-publication_count` fallback and an `enrichmentStatus` meta flag when no enrichment snapshot exists.
- **Frontend** — PubTatorNDD annotation-parse + gene-symbol caches are now bounded LRU; Stats chart re-render debounced; stale per-gene publication cache cleared on filter/sort; component split under the size baseline.

## [0.21.9] — 2026-06-14

Patch release: home-page performance — keep heavy libraries off the landing-page critical path.

### Changed

- **Home page no longer downloads ~600 KB of unused code.** `HomeView.vue` imported from the `@/composables` barrel, which statically re-exports heavy composables (`use3DStructure` → `ngl` 1.3 MB, `useMarkdownRenderer` 0.7 MB, `useCytoscape`/`useNetworkData` → d3, exceljs). Rollup cannot tree-shake the barrel, so the home route chunk eagerly pulled all of that in. Importing the two light composables (`useToast`, `useText`) directly bypasses the barrel; home JS payload dropped 740 → 211 KiB (−71%) and main-thread blocking from those modules executing went to ~0. This directly targets the mobile-Lighthouse LCP and TBT losses.
- **`gsap` is loaded lazily** (and split out of the `viz` chunk) — it is only needed for the home count-up animation that runs after statistics load, so it no longer sits on the first-load critical path; it degrades gracefully to instant numbers if not yet ready.
- **Leaner PWA precache.** The service worker no longer precaches the largest route-only chunks (`ngl`, `exceljs`, Swagger/`ApiView`, markdown) on first visit; they are runtime-cached on demand instead. First-visit background precache dropped 8.59 → 4.76 MB (−45%).

### Internal

- `app/.gitignore` now robustly ignores build output (`dist`, `dist-*`, `stats.html`, `*.tsbuildinfo`, `.lighthouseci`).

## [0.21.8] — 2026-06-13

Patch release: a public-page design + accessibility pass, plus review fixes.

### Changed

- **Accessibility lifted across all public pages (Lighthouse a11y mean 96.6 → 99.8; 23/25 pages now score 100; best-practices and SEO 100 on all 25).** Root-caused and fixed app-wide issues via shared components: the `heading-order` failure (the first-visit `DisclaimerDialog` used `h5`/`h6` → now `h2`/`h3`); `td-has-header` on every data table (filter-row cells marked `role="presentation"`); `select-name` and `button-name` on filter/page-size selects and icon controls; and `aria-prohibited-attr` (636 instances) on the gene-detail protein-domain lollipop SVG. The shared `TableShell`/`AnalysisShell` were moved onto the design tokens (neutral/`--border-subtle`/radius/shadow/brand blue) and each public page now has exactly one route-level `<h1>` (`TableShell` gained a `heading-level` prop, default `2`).
- **Low-contrast chips replaced with an AA token system.** Ad-hoc pastel chips that failed WCAG AA (e.g. Bootstrap blue `#0d6efd` on `#e7f1ff` ≈ 3:1, ~29 instances on PubTator) were replaced with shared `.sysndd-chip--*` classes in `app/src/assets/scss/partials/_chips.scss`; the app-wide `.text-muted` was aligned to `--neutral-700`.
- **Analyses menu:** the "Correlation matrix" entry was renamed to **"Phenotype–function correlation"** and moved to the end of the Analyses dropdown, and the page is now standalone (its misleading cross-link tabs, which navigated away to the phenotype correlogram, were removed).

### Fixed

- **Detail-page section cards size to their content again.** A layout-stability change had reserved a large fixed `min-height` on resolved cards, which made sparse cards (e.g. a Phenotypes card with one term) render as tall empty boxes with uneven heights; the reservation now applies only to the loading skeleton, so cards adapt to content (e.g. a Phenotypes card on `/Entities/1317` dropped from 288px to 107px).
- **The analysis correlation/matrix charts render again.** An attempted responsive-width change computed the SVG size before its container was laid out, so the D3 matrices (Curation similarity, phenotype/variant correlograms, time plot, phenotype–function correlation) rendered no SVG or at the wrong size; the chart sizing was reverted to its working approach.

### Internal

- Recorded the justified file-size growth from the accessibility/token additions in `scripts/code-quality-file-size-baseline.tsv` (added lines are necessary ARIA labels, roles, token styles, and chip classes rather than new behavior). Full audit, spec, plan, and before/after evidence live under `.planning/audits/2026-06-13-frontend-audit/`.

## [0.21.7] — 2026-06-13

Patch release removing the floating help/feedback widget and its backing "Cite" endpoint.

### Removed

- **The floating smiley help/feedback widget (`HelperBadge`) is gone from every page.** A fixed bottom-right green circle with a `bi-emoji-smile` icon opened a dropdown of Cite / Like / Improve / Docs / Help actions. It was lightly used and clashed with SysNDD's quiet, table-first visual direction, so it has been removed from the global app shell (`App.vue`) and deleted. Documentation and Help destinations remain reachable from the footer.
- **The `internet_archive` "Cite" endpoint and all of its supporting code are removed.** The widget's *Cite* action called `GET /api/external/internet_archive`, which forwarded the current page URL to archive.org's SPN2 (Save Page Now) API. With the widget gone the endpoint had no remaining caller, so the route (`api/endpoints/external_endpoints.R`), its backing functions (`api/functions/external-functions.R` — `post_url_archive` / `is_valid_archive_url`), the typed frontend client (`createInternetArchiveSnapshot` in `app/src/api/external.ts`) and its tests, the `test-unit-archive-url.R` unit test, the endpoint-checklist row, the docs section, and the now-unused `archive_access_key` / `archive_secret_key` / `archive_base_url` config keys have all been removed. The gnomAD / UniProt / Ensembl / AlphaFold / MGI / RGD external-proxy endpoints are unaffected. Verified in a restarted stack: `GET /api/external/internet_archive` returns `404` while the kept proxy endpoints still return `200`.

## [0.21.6] — 2026-06-13

Patch release unifying the Genes/Entities detail-page card borders with the rest of the app.

### Fixed

- **Detail-page cards no longer use a heavy black border.** The Genes (`/Genes/:symbol`) and Entities (`/Entities/:entity_id`) detail pages — plus the Ontology view (`/Ontology/:disease_term`) and the admin Job History card — wrapped their cards in `border-variant="dark"`, which rendered a heavy near-black Bootstrap border (`#212529`) that clashed with the home page and the public `/Entities`/`/Genes` tables. They now use the app-wide subtle surface border (pale blue-gray, `#d9e0ea`), so the detail/admin cards match the home hero/panels and the reference tables. This aligns with the visual design guide ("borders: pale neutral/blue-gray lines with low visual weight"; "avoid heavy black/dark borders"). The change is presentation-only — verified with Playwright at `1440px` and `390px`, every visible detail-page card border now computes to `rgb(217, 224, 234)` (`#d9e0ea`) with no remaining visible dark card borders.

### Changed

- **Introduced a canonical `--border-subtle` design token (`#d9e0ea`) and a `.border-subtle` utility class.** The ~30 component stylesheets that previously hard-coded the `1px solid #d9e0ea` panel border (home, user, analyses, curation, and form/wizard surfaces) now reference the token, giving the subtle surface border a single source of truth. The migration is value-identical; no surface changes appearance except the detail/admin cards described above.

## [0.21.5] — 2026-06-13

Patch release making the global search input look consistent between the home hero and the navbar.

### Fixed

- **The global search input now looks the same on every page.** The shared `SearchCombobox` rendered with two divergent looks: the home (`/`) hero variant used a heavy black input border (`border-dark`) and a dark/neutral action button (`btn-outline-dark`), while the navbar variant (shown on `/Entities`, `/Genes`, and all non-home routes) used the medical-blue action button but was passed a literal `placeholder-string="..."`, so it displayed a broken `...` placeholder instead of helpful text. Both variants now converge on one design-token-aligned treatment — the global low-weight `.form-control` neutral border with a medical-blue focus ring, the medical-blue `btn-outline-primary` action button, and the `Search genes, diseases, IDs` placeholder — differing only by size (default in the hero, `sm` in the navbar). This aligns with the visual design guide ("use blue for action and navigation"; "borders: pale neutral/blue-gray lines with low visual weight"). Suggestions, submit, and keyboard navigation are unchanged.

## [0.21.4] — 2026-06-13

Patch release fixing the NDDScore gene-predictions table on mobile.

### Fixed

- **NDDScore predictions are readable on mobile again.** The `/NDDScore` gene table rendered its 10-column fixed-layout `b-table` directly on small screens, crushing every column to ~28px so values truncated to `0..`, `Ve`, `Kn` with overlapping headers — the "stacked Bootstrap table" anti-pattern the visual design guide warns against. It now follows the same responsive pattern as the reference `/Entities` and `/Genes` tables: the desktop table is hidden below the `md` breakpoint (`d-none d-md-block`) and a purpose-built `NddScoreGeneMobileRows` record-card list renders instead (`d-md-none`). Each card shows gene + rank + an ML-prediction score / risk-tier / confidence / Known-vs-New chip row, with an expandable details panel for HGNC, percentile, top inheritance, model split, and predicted HPO. No horizontal overflow at 390px; the desktop table is unchanged. The "model-derived prediction, separate from curated SysNDD evidence" framing is preserved.

## [0.21.3] — 2026-06-13

Patch release hardening the API against slow external/analysis endpoints blocking cheap routes (#344), fixing the gene-page request-ordering regression that made our own "Associated" data load last, and repairing two latent defects that made it impossible for any public analysis snapshot (GeneNetworks, clustering, correlations) to be built.

### Fixed

- **Slow external/analysis endpoints can no longer block cheap routes (#344).** Three external HTTP calls that bypassed the central per-provider budget are now bounded: the UniProt step-2 features fetch (previously `req_timeout(30)` + `max_seconds=120`, a ~120s worker-occupying window) now goes through `make_external_request()`; the GeneReviews E-utilities call (a budget bypass reintroduced in #389) and the worker-only gnomAD-batch chunk request now derive their timeout/retry from `external_proxy_budget()`.
- **"Associated" entities (our own data) no longer load after the external enrichment cards on gene pages (#344).** `GeneView` fired its five external-provider fetches synchronously in `setup()` (via `useResource`'s immediate watcher) before the child entities table dispatched its request, so on the single-threaded API the cheap entity request queued behind up to six slow upstream calls and finished last (measured 4041ms on a symbol URL). External activation is now deferred to a post-mount macrotask so own-data is requested first (entity completion 4041ms → 391ms).
- **Public analysis snapshots can now be built — GeneNetworks/analysis pages are no longer permanently `snapshot_missing` (#344).** Two latent defects made `analysis_snapshot_refresh` impossible to complete: (1) the MySQL `GET_LOCK` advisory-lock name was 109–124 chars while MySQL caps it at 64 (errno 4163), and (2) the builder wrote each cluster's `equals(hash,…)` filter expression into `cluster_hash CHAR(64)`, overflowing it (errno 1406) and rolling back the refresh. Both fixed; after deploy, run `make refresh-analysis-snapshots` once to populate the public-ready snapshots.

### Added

- **Per-request external-time ceiling + observability (#344).** A request-scoped accumulator (`EXTERNAL_PROXY_REQUEST_MAX_SECONDS`, default 15s), wired into both universal proxy wrappers, short-circuits further external work once a single request's accumulated external time crosses the ceiling — covering single-endpoint paths the 12s aggregate budget never governed. The `postroute` hook now logs `[request-timing] … duration_ms=… external_ms=… slow=…` (slow over `API_SLOW_REQUEST_MS`, default 2000), attributing slow requests to external time. New tunable env knobs: `EXTERNAL_PROXY_GENEREVIEWS_*`, `EXTERNAL_PROXY_GNOMAD_BATCH_*` (20/30/3 defaults).
- **Regression guards + tests (#344).** `test-unit-external-budget-guard.R` fails CI on any hardcoded external timeout literal; `test-unit-cheap-route-isolation.R` keeps `/health`, `/auth`, `/statistics` free of external-fetcher coupling; `test-integration-slow-provider-isolation.R` proves a slow provider fast-fails while a cheap read stays bounded; and the local-only `app/tests/e2e/slow-provider-resilience.spec.ts` + `gene-page-own-data-priority.spec.ts` lock in gene-page resilience and own-data request ordering. Worker-pool isolation remains tracked in #154.
- **Operator tooling to build analysis snapshots (#344).** `api/scripts/refresh-analysis-snapshots.R` and `make refresh-analysis-snapshots` submit `analysis_snapshot_refresh` jobs for every supported preset; previously no trigger existed (it is intentionally admin/operator-only and heavy).

## [0.21.2] — 2026-06-13

Patch release for Sprint 2 of the continuous oversized-file refactor (#346) — all nine workpackages (#394–#402, WP1–WP9), each landed as a behavior-preserving PR (#404–#412) and merged after integration validation (type-check, strict type-check, full Vitest suite, ESLint/MSW, SEO, R API unit tests, and a Playwright E2E parity check against `master`). Every reduction moves the file-size ratchet baseline downward only.

### Changed

- **WP1 — D3/visualization (#406).** `GeneStructurePlotWithVariants.vue` 1306→680 via a new `components/gene/gene-structure-plot/` module directory (context/render/tooltip/export); `GenomicVisualizationTabs`, `ProteinDomainLollipopPlot`, `VariantPanel`, and `useCytoscape` also reduced (four under the 600-line ceiling), with new unit tests for the extracted pure transforms.
- **WP2 — tables (#409).** `TablesPhenotypes.vue` 1153→873 via a new `PhenotypeFilterToolbar.vue`; the duplicated `normalizeSelectOptions` copies migrate onto the shared `utils/selectOptions.ts`; `TablesLogs` cancel-path hardening.
- **WP3 — analyses (#410).** Six pure-logic modules extracted (`usePubtatorParser`, publications/gene-cluster/curation-comparison/upset/phenotype-cluster helpers), each with specs; `NetworkVisualization` left untouched to preserve the GeneNetworks preset-layout invariant.
- **WP4 — NDDScore + LLM (#412).** `ManageLLM`, `ManageNDDScore`, `LlmSummaryCard`, and `NddScoreGeneDetail` drop under 600 via composables (`useLlm*`, `useNddScore*`) and a new `LlmOverviewPanel.vue`; the "ML prediction, separate from curated evidence" copy invariants are preserved.
- **WP5 — curation views (#411).** `CreateEntity.vue` 637→540 via `useEntityCreateOptions`; `ManageReReview.vue` 1579→1514 via static `reReviewTableConfig` extraction (no workflow/soft-LIMIT/batch logic touched). Deeper Options→composition decomposition of the curation views is deferred to a dedicated follow-up.
- **WP6 — admin views (#408).** `ManageBackups.vue` 1115→579 and `ManagePubtator.vue` under the ceiling via job-polling/upload/confirm-modal composables reusing `useAsyncJob` and the `LogDeleteModal` confirm pattern.
- **WP7 — API endpoints (#405).** `publication_endpoints.R` 1234→1141 (shared `collect_with_filter_pushdown`/`build_cursor_meta`/`build_cursor_links` helpers) and `user_endpoints.R` 1128→1117 (DRY'd password-complexity rule), with paired `test-unit-*-endpoint-helpers.R`.
- **WP8 — API services/functions (#407).** `response-helpers.R` 860→535 and `logging-repository.R` 744→237, splitting cohesive query-builder/field-selection layers into sibling files registered in `load_modules.R`.

### Documented

- **WP9 — DB prep scripts (#404).** `db/11_Rcommands_..._comparisons.R` 636→474 via a sourced helper file; `db/C_Rcommands_set-table-connections.R` recorded in `AGENTS.md` as an intentional size exception (its `ndd_entity_view` body must stay mirrored with migration 026).

## [0.21.1] — 2026-06-11

Patch release for Sprint 1 of the continuous oversized-file refactor (#346, PR #403).

### Changed

- **Oversized-file refactor program structured.** Issue #346 is broken into nine workpackage sub-issues (#394–#402) with a sprint plan; the file-size ratchet baseline is tightened to current actuals (three entries removed, ~14 lowered) and only moves downward.
- **`useD3Lollipop` split into a module directory.** The 1125-line composable now lives in `app/src/composables/d3-lollipop/` (context/helpers/tooltip/render/export modules, largest 388 lines) with unchanged public API and new unit tests for the pure helpers.
- **`TablesLogs` slimmed.** The delete-confirmation modal is extracted to `LogDeleteModal.vue` (with component tests) and the duplicated select-option normalizer is centralized in `app/src/utils/selectOptions.ts`.
- **Strict type-check D3 cohort retired.** `@types/d3` is installed; the d3-lollipop modules, `useD3GeneStructure.ts`, `ProteinDomainLollipopPlot.vue`, and `PubtatorNDDStats.vue` are now strict-clean and removed from the strict-scope exclusion lists.

### Fixed

- **Log delete-modal state reset.** The modal stays mounted so the hidden lifecycle reliably resets the confirmation text and delete mode on every close path (previously the reset handler never fired under `v-if`, leaving the mode stale).
- **`log-cleanup` container no longer reports unhealthy.** The service inherited the API image's Plumber-port healthcheck it could never satisfy; the healthcheck is disabled for the scheduler-only container.

## [0.21.0] — 2026-06-11

Feature release integrating 16 pull requests across the API, app, and database (issues #14, #22, #25, #32, #33, #36, #37, #46, #54, #89, #98, #105, #175, #344, #347, #348, #353, #360).

### Added

- **Curation and correlation matrix navigation links.** The curation matrix and phenotype correlation matrix are now discoverable from the Analyses navigation and cross-linked between related analysis pages (#89).
- **Scheduled database log cleanup.** A `log-cleanup` Compose service prunes old rows from the operational `logging` table on a daily, configurable schedule (`LOG_RETENTION_DAYS`, `LOG_CLEANUP_AT`, dry-run), reusing the API image (#105).
- **Research-popularity-normalized PubtatorNDD ranking.** Gene NDD co-occurrence counts are normalized with enrichment ratio, NPMI, and Fisher's exact test + Benjamini-Hochberg FDR, with the table defaulting to the enrichment ranking (migration 027, #175).
- **Semantic database version.** A single-row `db_version` table tracks the semantic DB version and last `db/`-folder commit, surfaced in `GET /api/version` and on the About page (migration 028, #22).
- **Re-review refusal action.** Re-reviewers can decline a complex / out-of-scope entry, flagging it for specialist attention as a distinct state surfaced to curators (migration 029, #54).
- **Analysis snapshot provenance lineage.** The `meta.snapshot` block returned by public REST and MCP analysis reads now includes `input_hash`, `payload_hash`, and `record_counts`, completing the provenance/FAIR output contract from issue #347.
- **External-provider isolation coverage.** Added a slow-provider regression test asserting cheap routes stay responsive, and structured per-provider timing logs (upstream duration, timeout, cache hit/miss, status); deep worker-pool isolation remains tracked in #154 (#344).
- **Combined status & review modal with role-gated direct approval.** Modify Entity gains a single status+review workflow and a Curator+ direct-approval toggle enforced on both the client and the API (#36, #37).
- **Admin metadata vocabulary management.** A new Administrator `/ManageMetadata` view administers SysNDD-managed curation vocabularies with tiered editability and in-use-protected soft deletes (migration 033, #32).
- **GeneReviews coverage.** A curator view looks up GeneReviews availability per gene via NCBI E-utilities, attaches chapters to entities, and exports coverage; flags genes lacking a chapter (#14, #46).
- **Centralized Gemini model configuration.** Model selection resolves through a single validated source of truth, dropping the shut-down `gemini-3-pro-preview` default in favor of a current Gemini 3.x model (#348).
- **CSR / certificate renewal automation design.** An ADR plus a dry-run-safe CSR-generation skeleton and operator runbook (ACME vs scripted-CSR), pending the institutional CA decision (#25).
- **Reproducible database-creation scripts.** The `db/` data-prep scripts are config-ized (no hardcoded URLs/secrets), working-directory independent, orchestrated by a master runner, documented, and support a reproducible SQLite SysID source (#33).

### Fixed

- **VariO ontology links repaired.** Broken VariO term links now resolve via EBI OLS4 and the base URL is configurable; the larger ontology data migration is documented for curator sign-off (#98).
- **MCP search and analysis defects.** Fixed `publication_type` aggregation, `null` serialization in `structuredContent`, zero-result query echo, and snapshot-unavailable status mapping in the read-only MCP layer, with a spec/plan for the remaining benchmark items (#353).

### Changed

- **Quieter local CI.** `make ci-local` no longer prints an alarming expected MySQL access error on the success path and emits a classified skip summary, with verification strength unchanged (#360).

## [0.19.1] — 2026-05-15

Patch bump for the GeneNetworks cluster-selection UX.

### Added

- **Functional cluster parent nodes are selectable.** Clicking a Cytoscape compound cluster parent filters the graph and table to that cluster while gene-node clicks continue to open the gene page.
- **All-clusters summary cue.** The GeneNetworks table shows a compact AI-summary cue in all-clusters mode with a direct action to focus the first available cluster.

### Fixed

- **Cluster selection can be cleared from the graph.** Clicking the empty network background returns the graph and table to the all-clusters view.
- **Stale AI summary requests no longer replace the active cluster summary.** Rapid cluster changes now ignore older summary responses once a newer cluster selection is active.

## [0.19.0] — 2026-05-14

Minor bump for PR #338's admin visual-design pass, log-table performance work, LLM regeneration feedback fixes, and worker egress correction.

### Added

- **Canonical SysNDD visual guide.** Added `documentation/10-visual-design-guide.md`, admin visual ratings, and cross-agent/editor pointers for future UI work.
- **Shared admin operation surface.** Added `AdminOperationPanel` and migrated multiple admin/annotation views away from dark Bootstrap card chrome.

### Changed

- **Admin operation pages are more consistent.** Refined ManageLLM, ManagePubtator, ManageBackups, AdminStatistics, ViewLogs, and Entities table layouts toward the compact table-first visual guide.
- **Worker egress is explicit.** The async worker remains on the internal backend network and is also attached to the egress-capable proxy network for Gemini, PubMed, PubTator, and similar provider calls.

### Fixed

- **Logs first page loads faster without breaking cursor semantics.** The first-page SQL fast path preserves `page_size=all`, returns a last-page cursor, and uses stable `id` tie-breaking for non-unique sort columns.
- **LLM regeneration tracking is visible and durable across page navigation.** ManageLLM now tracks child jobs per cluster type and restores active browser-session job cards after returning to the page.
- **Character phenotype cluster IDs no longer break LLM progress messages.** Cluster progress formatting now accepts descriptive cluster labels.

## [0.16.5] — 2026-05-09

Fix bump for entity detail clipboard resiliency after PR #328 feedback.

### Fixed

- **Clinical synopsis copy is now reliable.** The copy button in the Clinical Synopsis card only shows “Copied” when clipboard access succeeds, and resets correctly on failure or when permission/secure-context constraints prevent copying.
- **Clipboard side effects are scoped cleanly.** The copy timeout is now canceled on navigation/unmount, preventing stale timers and copy-label flicker.

## [0.16.4] — 2026-05-09

Patch bump for the gene detail UI/UX density and ClinVar summary improvements in PR #327.

### Changed

- **Gene detail external evidence cards are denser and more readable.** Tightens gnomAD constraint, ClinVar, Model Organisms, and protein/gene visualization presentation while preserving the Vue 3 + TypeScript + Bootstrap Vue Next architecture.
- **Associated entities embed no longer shows the global table search row.** Adds a `showSearchInput` option to `TablesEntities` and disables it only for the gene-detail Associated table.
- **ClinVar summary is richer without loading the full variant list into the card.** The `summary=true` gnomAD ClinVar response now includes compact consequence and per-class breakdowns, and the card renders keyboard-accessible dense chips with popover breakdowns.

### Fixed

- **Gene detail contrast and spacing regressions.** Improves compact label contrast, no-data states, card density, and protein panel overflow behavior.
- **Gene page accessibility issues.** Addresses page heading semantics, decorative SVG ARIA, model-organism badge accessible names, and navbar list semantics touched by the gene detail audit.

## [0.16.2] — 2026-05-08

Patch bump for the consolidated dependency refresh in PR #321, combining Dependabot PRs #316, #317, and #312.

### Changed

- **Frontend production dependencies refreshed.** Updates `@unhead/vue`, `@vueuse/core`, `bootstrap-vue-next`, `cytoscape`, `dompurify`, `swagger-ui`, and `swagger-ui-dist`.
- **Frontend development dependencies refreshed.** Updates test/build tooling including `@vue/test-utils`, `axios`, `eslint`, `jsdom`, `msw`, `postcss`, `typescript-eslint`, `vue-tsc`, and related tooling packages.
- **API Docker base image refreshed.** Updates `rocker/r-ver` from `4.5.3` to `4.6.0` with a matching R 4.6 / Bioconductor 3.23 API lockfile refresh.
- **API CI runners aligned with R 4.6.0.** Updates R-based GitHub Actions jobs so `setup-renv` restores against the same R minor recorded in `api/renv.lock`.
- **R 4.6 restore compatibility fixed.** Updates stale API package pins that failed from source under R 4.6/GCC 13 (`lazyeval`, `rex`, `RMariaDB`, `base64enc`, and `S7`), drops the obsolete `plogr` lockfile entry, adds the host CI system libraries required by `textshaping`, and serializes the `tseries` restore before `forecast` on cold API dependency installs.

### Fixed

- **Production CSP allows bundled fonts.** Adds `font-src 'self'` so self-hosted SPA font assets are not blocked by `default-src 'none'`.
- **PubMed parser keeps articles with one-part first-author names.** `table_articles_from_xml()` now treats a missing first-author `ForeName` as an empty string instead of collapsing the parsed PMID row.

## [0.16.1] — 2026-05-08

Patch bump for the atomic entity rename and PubMed validation fix in PR #319.

### Fixed

- **Entity rename is atomic.** `POST /api/entity/rename` now delegates to `svc_entity_rename_full`, carrying source approval/status state to the replacement entity and rolling back all rename writes on failure.
- **Unresolvable PMIDs fail before partial writes.** PubMed misses now raise `publication_fetch_error`, list the offending `PMID:` values, and return HTTP 400 at entity/review endpoints instead of creating partial publication/entity state.
- **Curator error toasts show API messages.** Entity mutation failures now surface structured API error text instead of object-shaped toast content.
- **Rename edge cases are guarded.** Malformed rename payloads, missing active source status, and stale source deactivation are rejected before or inside the transaction.

## [0.11.14] — 2026-04-24

Patch bump for the durable async job hard cut in PR #305. This replaces process-local async job ownership with a MySQL-backed durable queue/state model, a dedicated worker service, and CI smoke/bootstrap fixes required to verify the new architecture on pristine environments.

### Fixed

- **Pristine DB smoke startup no longer fails before foundational schema exists.** Added a bootstrap migration so a fresh MySQL instance creates the base tables needed by later migrations before content and durable async schema migrations run.
- **Production-style smoke verification now matches real stack readiness.** The smoke script retries SPA readiness before asserting security headers, and local prod-stack compose starts rebuild fresh images so stale dev-built images do not produce false failures.
- **Durable async job status reporting preserves terminal semantics.** Cancelled jobs now report as `cancelled` instead of generic execution failures, and worker progress/lease updates are persisted so long-running jobs do not look stale while still executing.

### Changed

- **Async jobs are now durable and worker-owned.** Canonical async state lives in MySQL, the worker service claims and executes jobs independently of the API process, and frontend polling no longer depends on sticky-session correctness.
- **Worker deployment model is explicit.** Operator docs now describe the separate worker service, durable queue semantics, and worker-health expectations rather than the old API-process `mirai` ownership model.

## [0.11.13] — 2026-04-23

Patch bump for the auth query-string hard cut in PR #304, plus a follow-up CI fast-path refactor so normal review cycles no longer wait on the full API suite and environment bootstrap checks.

### Fixed

- **Auth-sensitive inputs are hard-cut to body-only transport.** `POST /api/auth/signup`, `POST /api/auth/authenticate`, and password-update flows no longer accept query-string payloads. Runtime request logging keeps auth-sensitive query strings redacted, and the DB cleanup migration scrubs persisted historical values.
- **Auth endpoint validation now fails closed on malformed JSON bodies.** Signup and password-update handlers reject nested or non-scalar required fields with `400` before downstream coercion or tibble/pivot work.
- **Auth review regressions are locked in.** E2E auth lifecycle tests now target the mounted `/api/auth/*` routes, and endpoint-auth tests assert unique source decorators before slicing source windows.

### Changed

- **PR CI now has a fast API gate.** Pull requests run `Test R API (fast PR gate)` against a repo-owned file selection, while non-PR CI keeps the full API suite. This preserves full confidence coverage off the PR critical path.
- **Tooling-heavy PR checks are conditional.** `make doctor` and `Smoke Test (prod stack)` only stay in the PR path when workflow, tooling, or boot-path files change; they still run outside PRs.
- **Local fast-loop mirrors PR CI.** `make test-api-fast` now exists as the local equivalent of the PR-fast API gate, and `make pre-commit` uses it. `make ci-local` remains the full local parity gate.

## [0.11.12] — 2026-04-22

Patch bump for the consolidated dependency + security sweep in #298 (subsumes #288, #289, #291, #292, #293, #295, #297). Also lands two CI stability guardrails introduced during review.

### Fixed

- **Master CI break — `@testing-library/dom` peer-dep drift.** Vitest suites were failing with `Cannot find package '@testing-library/dom'` because `npm ci --legacy-peer-deps --prefer-offline` stopped hoisting it under `@testing-library/user-event`. Pinned as an explicit `devDependency` so the package is guaranteed at the root of `node_modules`. Seventeen previously failing test files now pass.
- **nginx: security headers silently dropped.** Headers declared at `http{}` level were being discarded by every `location{}` block because those blocks define their own `add_header Cache-Control` (nginx inheritance rule: a child `add_header` erases the parent's). Moved the full OWASP / UniBE header set into `app/docker/nginx/security-headers.conf` and `include` it inside every location — closes #296.
- **nginx: server version leak.** Added `server_tokens off` so the `Server:` header no longer advertises the exact nginx build.
- **API crashloop — `mirai 2.5.3` / `nanonext 1.8.2` mismatch.** PPM pruned `nanonext 1.7.2`, `mirai`'s `Imports: nanonext (>= 1.7.2)` floor was satisfied by the 1.8.2 release which no longer exports `.read_header`, and `renv::restore` silently upgraded on rebuild. Date-pinned the PPM snapshot URL (`/cran/2026-04-22`) in both `api/Dockerfile` and `api/renv.lock`, and bumped to `mirai 2.6.1` + `nanonext 1.8.2`. Closes #294.

### Changed

- **Dependency bumps (prod):** `@unhead/vue 3.0.3→3.0.4`, `bootstrap-vue-next 0.44.2→0.44.6`, `dompurify 3.3.2→3.4.0` (mXSS + prototype-pollution fixes), `swagger-ui` / `swagger-ui-dist 5.32.0→5.32.4`.
- **Dependency bumps (dev):** `axios 1.13.6→1.15.1` (header-injection + CRLF hardening), `eslint 10.0.2→10.2.1`, `msw 2.12.10→2.13.4`, `postcss 8.5.8→8.5.10`, `prettier 3.8.2→3.8.3`, `typescript 6.0.2→6.0.3`, `typescript-eslint 8.58.2→8.59.0`, `vue-tsc 3.2.5→3.2.7`.
- **Docker image bumps:** `mysql 8.4.8→8.4.9` (prod + both dev DBs), `axllent/mailpit v1.29.6→v1.29.7`, `fholzer/nginx-brotli v1.29.8→v1.30.0`.
- **HSTS policy.** Rewrote the header set. `Strict-Transport-Security` now ships `max-age=63072000; includeSubDomains; preload` (2 years). **Preload submission is deliberately deferred** — see #300 before adding the domain to the browser preload list. Dropped legacy `X-XSS-Protection`, `X-Download-Options`, `X-Permitted-Cross-Domain-Policies`, and the duplicate `X-Content-Security-Policy` header (all obsolete per modern browser guidance).

### Added

- **CI smoke-test asserts SPA security headers.** `scripts/ci-smoke.sh` step 4 curls the running prod stack and grep-asserts presence of `Strict-Transport-Security`, `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`, `Permissions-Policy`, `Content-Security-Policy`, plus absence of a `Server: nginx/<version>` leak. Guards against a future `location{}` block forgetting the `include` or a `server_tokens` regression.
- **Dependabot: group container-image bumps.** Weekly runs now open at most one Dockerfile PR and one compose PR (matching the existing `actions` group pattern) instead of one PR per image.
- **Dependabot: ignore Vite semver-major.** Vite 8 has real breaking changes (`manualChunks` type moved from object to function, `vitest.config.ts` factory API changed). Dropped here; reopen when we schedule a migration. Closes #290 (the standing dependabot PR).

### Follow-ups (opened, not in this release)

- #299 — CSP tightening (drop `'unsafe-inline'` / `'unsafe-eval'`); needs Report-Only probe + swagger-ui audit.
- #300 — HSTS preload-submission decision (one-way door, needs UniBE ICT sign-off).

## [0.11.8] — 2026-04-12

Closes Phase D of the v11.0 test foundation initiative by landing D6 (`extract-bootstrap`), plus a reinforcing Phase B worktree that closes six MSW handler-table gaps Phase C batch review identified. **No new runtime behavior**; D6 is a pure structural refactor of the startup path and reinforcing-B adds test-only MSW stubs.

### Changed

- **D6 — Extract `api/start_sysndd_api.R` into `api/bootstrap/` module set.** Rewrote the 992-LoC startup script with 21 `<<-` super-assignments into a 137-LoC thin composer over 8 bootstrap modules. Every `<<-` is eliminated — `bootstrap_*()` functions return their results and the composer binds them at the top level of `start_sysndd_api.R` (which IS `.GlobalEnv`), so endpoint handlers, filters, and middleware that still look up `pool` / `serializers` / `migration_status` / `root` / etc. as globals keep working unchanged.
  - `api/bootstrap/init_libraries.R` (76 LoC) — `library()` attachment order (STRINGdb/biomaRt first so `dplyr`'s masks win).
  - `api/bootstrap/load_modules.R` (144 LoC) — sources repositories → services → core → filters in the order the Phase C source-order test expects.
  - `api/bootstrap/create_pool.R` (50 LoC) — builds the DBI pool, returns it.
  - `api/bootstrap/run_migrations.R` (159 LoC) — runs pending migrations, returns status list.
  - `api/bootstrap/init_globals.R` (63 LoC) — serializers, inheritance/output/user allow-lists, `version_json` / `sysndd_api_version`.
  - `api/bootstrap/init_cache.R` (103 LoC) — disk-backed `memoise` cache + 9 memoised helpers.
  - `api/bootstrap/setup_workers.R` (132 LoC) — mirai daemon pool + `everywhere({...})` worker-side source block (unchanged function set and order, verified against the pre-D6 block).
  - `api/bootstrap/mount_endpoints.R` (191 LoC) — all `pr_mount()` calls + filter wiring, returns the root router.
  - `api/core/filters.R` (294 LoC, new) — extracted Plumber filter definitions (cors, auth, logging, error handler) from `start_sysndd_api.R`.
  - `api/Dockerfile` — added `COPY services/` (pre-existing gap — container was relying on bind-mount alone, which would break production builds) and `COPY bootstrap/` lines so the built image includes the new module directory.
  - `docker-compose.yml` — added `./api/bootstrap:/app/bootstrap` bind-mount and a matching `docker compose watch` sync target.

### Added

- **Reinforcing Phase B — 13 new MSW handlers covering six B1 gaps Phase C specs worked around via per-test `installAuxHandlers` stubs.** These are test-infrastructure-only changes; Phase E rewriting agents can now rely on shared mocks instead of duplicating per-spec stubs.
  - Gap 1: `GET /api/entity?filter=...` (Review.vue step 1).
  - Gap 2-4: `GET /api/list/entity`, `/list/gene`, `/list/disease` (dropdown stubs — these routes are Phase E contracts that `list_endpoints.R` doesn't implement yet; handler shapes follow the `{id, label}` tree-mode convention).
  - Gap 5: `GET /api/re_review/table` (cursor envelope mirroring `re_review_endpoints.R @get table`).
  - Gap 6: `ManageAnnotations.vue` aux endpoints — `GET /api/admin/annotation_dates`, `/admin/deprecated_entities` (with Viewer 403 branch); `PUT /api/admin/update_ontology_async` (Viewer 403 branch), `/admin/force_apply_ontology` (400 when `blocked_job_id` missing); `POST /api/admin/publications/refresh` (400 when body missing); `GET /api/publication/stats`, `/publication`, `/publication/pubtator/genes`, `/publication/pubtator/table`, `/comparisons/metadata`.
  - New fixture files under `app/src/test-utils/mocks/data/`: `lists.ts`, `re_review.ts`, `annotations.ts`.
  - No existing B1 handlers modified; 33 test files still pass (439 passed + 6 todo).

### Verified

- `wc -l api/start_sysndd_api.R` → **137** (plan target ≤200).
- `grep -c "<<-" api/start_sysndd_api.R` → **0**.
- `grep -rn "<<-" api/start_sysndd_api.R api/bootstrap/` → **0 hits**.
- `Rscript --no-init-file api/scripts/lint-check.R` → 90 files, 0 issues.
- Full backend test suite inside the api container: **70 files, 0 failures, 2338 passed, 247 skipped** (the skips are the documented DB-gated / slow tests).
- `docker compose restart api` → boots in 3 attempts, zero "could not find function" or fatal-error entries in startup logs.
- Critical endpoints all return 200: `/api/health/ready`, `/api/version/`, `/api/llm/prompts` (D1-regression guard), `/api/backup/list?page=1` (D5-shape guard), `/api/search/CUL1?helper=true`.
- CI on PR #256 (D6): `Detect Changes`, `make doctor`, `Smoke Test (prod stack)`, `Lint R API`, `Test R API` all SUCCESS; frontend jobs correctly skipped (no frontend changes).

### Phase D gate (§8) — all green

- Local and remote `v11.0/phase-d/*` branches: **0**.
- Legacy wrapper file (`api/functions/legacy-wrappers.R`): **deleted**.
- All D1/D2/D3 split-file size targets met; the two documented overruns (`response-helpers.R` 762 LoC, `llm-service.R` orchestrator 724 LoC) remain because splitting further would fragment cohesive logic.

## [0.11.7] — 2026-04-12

Phase D of the v11.0 test foundation initiative — backend structural refactors protected by the Phase C test net. Five parallel worktree units (D1–D5) consolidated here; D6 (`extract-bootstrap`) follows in a subsequent PR. **No new runtime behavior**; this is exclusively source-structure refactoring protected by pre-existing Phase C tests.

### Changed

- **D1 — Split `api/functions/llm-service.R` (1,748 LoC) into focused modules.**
  - `llm-client.R` (318 LoC) — Gemini HTTP/SDK calls: `get_default_gemini_model()`, `generate_cluster_summary()`, `is_gemini_configured()`, `list_gemini_models()`.
  - `llm-types.R` (572 LoC) — ellmer `type_object` specs + prompt builders.
  - `llm-rate-limiter.R` (184 LoC) — `GEMINI_RATE_LIMIT` config + `calculate_derived_confidence()`.
  - `llm-service.R` (726 LoC orchestrator) — `get_or_generate_summary()`, cluster data fetchers, prompt template CRUD.
  - Conditional source guards let the orchestrator load its dependencies when sourced standalone (e.g., from `test-llm-batch.R`). `get_api_dir()` fallback handles testthat's working-directory switches.
- **D2 — Split `api/functions/helper-functions.R` (1,440 LoC) into 4 focused modules.**
  - `account-helpers.R` (194 LoC) — `random_password`, `is_valid_email`, `generate_initials`, `send_noreply_email`.
  - `entity-helpers.R` (222 LoC) — `nest_gene_tibble`, `nest_pubtator_gene_tibble`, `extract_vario_filter`, `get_entity_ids_by_vario`.
  - `response-helpers.R` (766 LoC) — `generate_sort_expressions`, `generate_filter_expressions`, `select_tibble_fields`, `generate_cursor_pag_inf`, `generate_tibble_fspec`. Exceeds the 500 LoC target because `generate_filter_expressions()` alone is ~340 LoC; splitting it would fragment cohesive dispatch-table logic.
  - `data-helpers.R` (291 LoC) — `generate_panel_hash`, `generate_json_hash`, `generate_function_hash`, `generate_xlsx_bin`, `post_db_hash`.
  - `helper-functions.R` retained as a 14-line compatibility shim — pre-existing tests source it directly; shim conditionally loads the 4 split modules.
- **D3 — Split `api/functions/pubtator-functions.R` (1,269 LoC) into 3 focused modules.**
  - `pubtator-client.R` (351 LoC) — BioCJSON API calls + rate limiting (`pubtator_rate_limited_call`, `pubtator_v3_*`).
  - `pubtator-parser.R` (380 LoC) — JSON parsing + 3-approach gene-symbol computation (`pubtator_parse_biocjson`, `compute_pubtator_gene_symbols`, flatteners, `generate_query_hash`).
  - `pubtator-functions.R` (548 LoC orchestrator) — `pubtator_db_update()` (sync) + `pubtator_db_update_async()` (mirai workers).
- **D4 — Deleted `api/functions/legacy-wrappers.R` (630 LoC).** All 10 wrapper functions migrated to their natural service layer homes with their original names preserved (endpoint handlers and Phase C test sandboxes reference them by name):
  - `put_post_db_review`, `put_post_db_pub_con`, `put_post_db_phen_con`, `put_post_db_var_ont_con` → `api/services/review-service.R`.
  - `put_post_db_status` → `api/services/status-service.R`.
  - `post_db_entity`, `put_db_entity_deactivation` → `api/services/entity-service.R`.
  - `put_db_review_approve`, `put_db_status_approve` → `api/services/approval-service.R`.
  - `new_publication` → already existed in `publication-functions.R`; legacy version removed.
  - All migrated wrapper functions use `logger::log_*` namespacing for consistency with the rest of the service files.
- **D5 — Pagination sweep on 14 GET endpoints across 7 endpoint files.** New `paginate_offset()` helper in `api/functions/pagination-helpers.R` returns a standardized `{data, links, meta}` envelope with input validation (`limit` clamped to `[1, 500]`, `offset >= 0`) and safe URL-separator handling for `links.next`.
  - Paginated: `backup/list`, `llm_admin/cache/summaries`, `llm_admin/logs`, `re_review/assignment_table`, all 4 `search/*` routes, `variant/correlation`, `variant/count`, `panels/options`, `comparisons/options`, `comparisons/upset`, `comparisons/similarity`.
  - `backup/list` preserves legacy top-level `total`/`page`/`page_size` fields for backward compatibility with pre-existing callers while adding `links`/`limit`/`offset` for the new contract.
  - `about/{draft,published}` and `hash/create` intentionally untouched (single-item/non-list endpoints).
  - New `api/tests/testthat/test-pagination-contract.R` (332 LoC, 26 tests) — net-new contract surface allowed by the test gate; validates `paginate_offset()` correctness plus static signature extraction confirming all 14 target handlers accept `limit`/`offset`.

### Source list
- `api/start_sysndd_api.R` — Source block wrapped in `# --- function source list (v11.0) ---` / `# --- end source list ---` markers. `legacy-wrappers.R` and `helper-functions.R` source lines removed/adjusted; new split module source lines added in alphabetical order. `everywhere({...})` mirai worker block updated to match.

### Verified
- Docker container restart smoke — mirai workers load the refactored function set without `could not find function` errors.
- All 5 unit PRs (D1–D5) green on CI: `Lint R API`, `Test R API`, `Smoke Test (prod stack)`, `make doctor`, `Detect Changes`.
- `test-endpoint-backup.R` (76/76), `test-endpoint-search.R`, `test-endpoint-variant.R`, `test-pagination-contract.R` all green in a live Docker container run.
- File size gates: all new files under plan targets except the documented `response-helpers.R` and `llm-service.R` orchestrator exceptions.

### Outstanding (for v0.11.x follow-ups or v11.1)
- D6 (extract-bootstrap) — splits `api/start_sysndd_api.R` into `api/bootstrap/` modules. Follows in a sequenced PR after this one lands.
- Missing `base_url` on several `paginate_offset()` call sites means `links.next` drops active query params; flagged by Copilot, deferred to avoid expanding Phase D scope.
- Weak `post_db_entity()` missing-field detection (NULL/NA values) — pre-existing behavior, preserved intentionally by D4 migration.

## [0.11.6] — 2026-04-12

Phase C of the v11.0 test foundation initiative — the Tier B safety net that Phase D/E rewrites depend on. 11 new test files landed across 6 view functional specs, 2 composable spec pairs, and 3 R endpoint test batches, plus the default-on transaction rollback audit across every pre-existing `test-integration-*.R` file. **No runtime code changed**; this is exclusively test authoring plus narrowly-scoped B1 MSW drift fixes uncovered by Checkpoint #2's batch review.

### Added

- **C1–C6 — View functional specs.** Six new `*.spec.ts` files against unchanged Vue view source, each with a happy path, an error path, and a concrete `it.todo(...)` handshake that Phase E rewriting agents will turn into passing assertions.
  - `app/src/views/curate/ApproveReview.spec.ts` (C1, 487 LoC, 3 tests + 1 todo). Routed-axios wrapper passes C1-scoped endpoints through to real MSW while short-circuiting 4 unrelated onMounted GETs that aren't in the B1 table. Bonus "handlers probe" `it()` block asserts all 5 locked B1 review handlers return their 2xx shapes — durable proof that B1 remains wired even as Phase E5's rewrite changes which code paths invoke them. Locked `it.todo`: *"verify the correct approver role appears in the audit trail"* (E5 handshake).
  - `app/src/views/review/Review.spec.ts` (C2, 563 LoC, 2 tests + 1 todo). Module-level `vi.mock('axios')` for the classification wizard flow since `Review.vue` calls `/api/re_review/table`, `/api/list/*`, and `/api/entity?filter=…` — none of which are in the B1 table. Error path asserts `isFormValid.value === false` + no PUT fires when synopsis is empty (semantic substitution for the plan's literal "Save button disabled", since the view's `:disabled` binding is not wired on unchanged source). Locked `it.todo`: *"verify the step-indicator state after a back-navigation"*.
  - `app/src/views/curate/ApproveStatus.spec.ts` (C3, 466 LoC, 2 tests + 1 todo). Uses the real `@/plugins/axios` instance so the 401 response interceptor fires live; error path asserts `router.push({ path: '/Login', query: { redirect: '/curate/approve-status' } })`, auth header cleared, and `localStorage.token` wiped on stale token. Locked `it.todo`: *"verify the combined status/review handling — hook for E6 convergence"* (E6 handshake).
  - `app/src/views/curate/ModifyEntity.spec.ts` (C4, 320 LoC, 2 tests + 1 todo). Component-level `mocks: { axios }` mirrors the existing `ModifyEntity.a11y.spec.ts` pattern. Happy path asserts the real `rename_json.entity` wire shape (which is what surfaced the B1 `POST /api/entity/rename` handler drift — see _Fixed_ below). Error path asserts 409 on duplicate entity creation. Locked `it.todo`: *"verify unsaved-changes warning on navigation"*.
  - `app/src/views/admin/ManageAnnotations.spec.ts` (C5, 564 LoC, 2 tests + 1 todo). Closure-counter polling via a single `server.use(http.get('/api/jobs/:job_id/status', …))` that returns different payloads on successive polls, driven by `vi.useFakeTimers({ toFake: ['setInterval', 'clearInterval'] })` + `advanceTimersByTimeAsync(3000)` — precise fake-timer scope keeps axios/MSW/Vue microtasks real. Error path uses the Phase 76 `status="blocked"` safeguard pattern (not a job-cancel endpoint, which does not exist in the API). Locked `it.todo`: *"verify the force-apply flow fires PUT /api/admin/force_apply_ontology with the correct blocked_job_id"* (E4 handshake).
  - `app/src/views/admin/ManageUser.spec.ts` (C6, 317 LoC, 2 tests + 1 todo). **Canonical MSW pattern** for future Phase D/E view specs: real `@/plugins/axios` wired via `mocks: { axios, $http: axios }` + `vi.stubEnv('VITE_API_URL', '')` + seeded `localStorage.token` + minimal `GenericTable` stub exposing `data-test="cell-user-role"`. Line 1558 of `ManageUser.vue` confirmed as `PUT /api/user/update` with body envelope `{ user_details: … }`. Error path asserts the local `users` array still shows `Administrator` after a 403 demote-last-admin rejection — prevents optimistic-drop regression. Locked `it.todo`: *"verify the search-and-filter state persists across role edits and user_role bulk assignments via POST /api/user/bulk_assign_role"*.
- **C10 — useAsyncJob + useEntityForm composable specs.** Two new spec files (`app/src/composables/useAsyncJob.spec.ts`, `useEntityForm.spec.ts`) totalling 48 tests. Pins the composables' behavior before Phase E4/E5 consume them. `useAsyncJob` tests drive the submit→poll→complete, submit→poll→blocked, and submit→poll→error state transitions via `server.use()` + fake timers; the `blocked` test pins the current "composable keeps polling because only `completed`/`failed` are terminal" behavior with an inline comment flagging that Phase E4 will tighten it — loud test-diff signal instead of silent drift. `useEntityForm` has no HTTP calls (it's pure form state); the contract test forwards `getFormSnapshot()` through a `server.use` wrapper around `POST /api/entity/create` to document the camelCase→snake_case field-name mapping (`geneId → hgnc_id`) that the host view is expected to perform.
- **C11 — useTableData + useTableMethods composable specs.** Two new spec files (`app/src/composables/useTableData.spec.ts`, `useTableMethods.spec.ts`) totalling 57 tests. `useTableData` is a pure reactive state factory (zero HTTP), so no MSW handlers are consumed — the spec asserts refs and computeds directly. `useTableMethods` delegates re-fetches to an injected `loadData` callback; the spec over-covers the plan minimum with coverage for `copyLinkToClipboard`, `requestExcel` (happy + error + missing-dep no-op), `filtered`/`removeFilters`/`removeSearch` including the ref-wrapped filter branch and the missing-`any` silent-no-op branch, the URL `history.replaceState` side effect, and the `truncate`/`normalizer` helpers. Source-type oddity noted: `sortDesc` is declared `ComputedRef<boolean>` in `TableDataState` but implemented as a writable computed — the spec casts to `WritableComputedRef<boolean>` to exercise the documented setter; this is flagged as a future cleanup, not fixed in Phase C.
- **C7 — Read endpoint testthat batch.** Four new `test-endpoint-*.R` files covering every HTTP method per route in the read-only endpoint files (exit criterion #5 locked). Each test uses a file-local static handler-shape extraction pattern: parse the endpoint file, extract the anonymous `function(req, res, …)` literal via a decorator regex, `eval()` into a sandbox env with stubs for `require_role`, `pool`, repo functions — then assert formals + body text against expected helper references. Mirrors the Phase A `test-endpoint-auth.R` approach and works without a running plumber server.
  - `api/tests/testthat/test-endpoint-search.R` — 4 `@get` routes in `search_endpoints.R` × 2 blocks (happy + 404/empty) = 8 test_that blocks.
  - `api/tests/testthat/test-endpoint-list.R` — 4 `@get` routes in `list_endpoints.R` × 2 = 8 blocks.
  - `api/tests/testthat/test-endpoint-statistics.R` — 10 `@get` routes in `statistics_endpoints.R` × 2 = 20 blocks (the biggest read-batch file).
  - `api/tests/testthat/test-endpoint-ontology.R` — 2 `@get` + 1 `@put` route in `ontology_endpoints.R` = 6 blocks. The `@put` is included per the file-scope rule of exit criterion #5 even though it's a write route living in a read-only-batch file.
- **C8 — Write endpoint testthat batch.** Four new test files with 60 test_that blocks across 20 route × method combos, each wrapped in `with_test_db_transaction()`. Per exit criterion #5, each combo has happy + validation + permission blocks. For write routes the tests extract handler literals into a sandbox (same pattern as C7); for read-only routes living in these files the "permission" block asserts the **absence** of a `require_role()` call in the handler body blob — a public-read guarantee by construction.
  - `api/tests/testthat/test-endpoint-review.R` — 8 routes × 3 = 24 blocks covering `review_endpoints.R` (largest write file).
  - `api/tests/testthat/test-endpoint-status.R` — 6 routes × 3 = 18 blocks.
  - `api/tests/testthat/test-endpoint-phenotype.R` — 3 routes × 3 = 9 blocks.
  - `api/tests/testthat/test-endpoint-variant.R` — 3 routes × 3 = 9 blocks.
- **C9 — Admin endpoint testthat batch.** Two new test files with 27 test_that blocks. `test-endpoint-backup.R` (22 blocks across 5 routes: `@get /list`, `@post /create`, `@post /restore`, `@get /download/<filename>`, `@delete /delete/<filename>`) — the download happy-path uses `withr::local_tempdir()` with real bytes and stubs `file`/`file.info`/`readBin`/`file.exists` to route reads through the fixture without touching the handler's hard-coded `/backup/` path. `test-endpoint-hash.R` (5 blocks across 1 `@post create` route) tests the hash endpoint with default and custom endpoint forwarding. The `create_job` stub in `make_backup_sandbox` never invokes `executor_fn`, cleanly bypassing the mirai-daemon-sourced `execute_mysqldump`/`execute_restore` path.

### Fixed

- **R1 — B1 handler wire-shape drifts (3 items) found by Checkpoint #2 batch review.** The reviewer ran `curl` against the live dev API for 3 B1 handlers and confirmed drifts that would crash any view going through the real endpoint:
  - `GET /api/review/:id` — R/Plumber returns a 1-row array for single-row queries, not a bare object. `ApproveReview.vue`'s `loadReviewInfo` indexes `response.data[0].synopsis`. Handler now returns `[reviewByIdOk]`. Smoke test at `handlers.spec.ts:257` and C1's handlers-probe `it()` block updated to assert the array shape and index `[0].review_id`.
  - `GET /api/status/:id` — same R/Plumber 1-row-array convention. `ApproveStatus.vue`'s `loadStatusInfo` indexes `response.data[0].category_id`. Handler now returns `[statusByIdOk]`. C3's per-test `server.use` override (which already worked around this via `HttpResponse.json([statusByIdOk])`) becomes redundant but remains correct.
  - `POST /api/entity/rename` — the real endpoint reads `req$argsBody$rename_json$entity$entity_id` (`entity_endpoints.R:408-419`). The old handler checked `body.sysndd_id`/`body.new_symbol` (flat shape) which don't exist on the real wire — every legitimate request would 400 against the B1 default. New validation accepts the real envelope `{ rename_json: { entity: { entity_id, … } } }` and retains the legacy flat shape for backwards compatibility. C4's component-level axios mock is unaffected.
- **R2 — Default-on rollback audit Q5 gap.** C8's rollback audit headers on `test-integration-async.R` and `test-integration-llm-endpoints.R` used prose documentation of the HTTP-only exemption but the Layer B grep in `scripts/verify-test-gate.sh` only accepted the literal `skip_if_no_test_db()` call paired with an exempt keyword. Fix: widened the grep to also accept `skip_if_api_not_running|skip_if_no_api` (the skip helpers these HTTP-only tests actually use — they legitimately skip based on server reachability, not DB availability, and have no client-side transaction to roll back), and widened the exempt-keyword set to include `http-only` and `read-only`. Also widened the Layer A exemption branch prefix from `v11.0/phase-c/test-endpoint-*` to `v11.0/phase-c/*` so the `v11.0/phase-c/combined` integration branch gets the same audit exemption as the per-unit branches. The self-test harness at `scripts/tests/test-verify-test-gate.sh` stays green at 8/8.
- **R3 — C8/C9 test-code bugs caught by CI.** The first push of the C8 (#247) and C9 (#244) PRs failed `Test R API` in CI:
  - `test-endpoint-backup.R:493/505/519` — the `GET /download/<filename>` handler error branches call `res$serializer <- serializer_json()` to switch from `@serializer octet` to JSON for 4xx responses. `serializer_json()` is a Plumber function only available when Plumber is loaded as a package, not when handlers are extracted as literal function objects into a sandbox env. Fix: stub `serializer_json <- function(...) identity` in `make_backup_sandbox()`.
  - `test-endpoint-review.R:226/294` — the `@post /create` and `@put /update` handlers aggregate service-function statuses through a tibble pipeline (`review_endpoints.R:319-328`, `372-381`) that calls `unique()` **before** `mutate(status = max(status))`. When services return distinct messages (e.g. "OK. Review stored." and "OK. Skipped."), the result list's `status` field is a length-N vector, not a scalar. Fix: `expect_true(all(result$status == 200L))` instead of `expect_equal(result$status, 200)`, plus `expect_equal(res$status, 200L)` for the HTTP-level status.

### Changed

- **Coverage ratchet bumped from 6/4/4/6 to 13/9/12/13** (statements/branches/functions/lines). 11 new spec files pushed the measured coverage from Phase B's floor to `13.22%` statements / `12.49%` branches / `9.68%` functions / `13.66%` lines. The new threshold is pinned at the rounded-DOWN measured floor so the ratchet never flaps if a small future refactor shifts the denominator by a fraction. Per Phase C dispatch brief: the plan's stale 45→55 bump is discarded — the real floor is what `test:coverage` actually produces, with `test-utils/` excluded from the denominator. Inline rationale in `app/vitest.config.ts`.
- **`scripts/verify-test-gate.sh`** — Phase C `test-integration-*.R` rollback audit exemption (see _Fixed_ R2 above) plus a narrow carve-out for `app/src/test-utils/mocks/**/*.spec.ts` on `v11.0/phase-c/*` branches. The `test-utils/mocks` exemption lets B1 smoke-test assertions be updated in lockstep with B1 handler shape fixes (e.g. `handlers.spec.ts:257` reflecting the `reviewByIdOk` array wrap) without the gate rejecting the edit as a pre-existing-spec-file modification. Scope is intentionally narrow so it can't cover up view-spec tautology regressions.

### Internal / dev tooling

- Bumped `app/package.json` and `api/version_spec.json` to `0.11.6`.
- Phase C work was developed across 11 parallel git worktrees (`v11.0/phase-c/*`) off Phase-B-merged master (`3efce3ae`) and combined into a single PR via the `v11.0/phase-c/combined` branch (matches Phase A's `v11.0/phase-a/combined` and Phase B's combined-branch pattern). 15 commits cherry-picked across the 11 units — 8 single-commit view/composable branches, C7's 2-commit read-batch, C8's 3 non-gate commits (with C8's `scripts/verify-test-gate.sh` edit dropped in favor of C7's strict superset), and C9's 2 non-gate commits (same drop rule). The 3-way `scripts/verify-test-gate.sh` conflict flagged by the batch reviewer was resolved by keeping C7's most-permissive exemption as the single source of truth on the combined branch.
- **Checkpoint #2 of 3** — the most important checkpoint in the v11.0 milestone — was executed as a single focused batch review across all 11 PRs via `superpowers:code-reviewer`. The reviewer answered the 5 locked questions from `.planning/_archive/legacy-plans/v11.0/phase-c.md` §7:
  - **Q1 Tautology check:** PASS — all 6 view specs assert on real view behavior (reactive data, composable spies, route pushes, toast spies, computed signals), not on mock return shapes.
  - **Q2 Handshake check:** PASS — all 6 locked `it.todo` strings present verbatim; each is concrete enough for an E-phase rewriting agent to turn into a passing assertion.
  - **Q3 MSW shape sanity:** **FAIL** — 3/3 random-sampled handlers drifted from the real API wire shape. All 3 drifts fixed in R1 above.
  - **Q4 Exit criterion #5 scope lock:** PASS — every route × method in C7 and C8's target files has the required blocks. C9's admin files are covered per the plan's per-file scope rule.
  - **Q5 Default-on rollback:** **FAIL** — C8's rollback audit headers on async and llm-endpoints used prose documentation but the Layer B grep required literal `skip_if_no_test_db()`. Fixed in R2 above.
- The B1 shape drifts that were NOT closed by R1 (they aren't Phase-D-blocking because every affected Phase C spec already has working local workarounds) are scheduled for a reinforcing Phase B worktree before Phase D opens:
  - Add `GET /api/entity` list handler supporting `?filter=equals(entity_id,<id>)` for ModifyEntity + Review view use cases.
  - Add `GET /api/list/status` (`?tree=true`), `/api/list/phenotype`, `/api/list/variation_ontology` handlers.
  - Add `GET /api/re_review/table` handler.
  - Decide per ManageAnnotations aux endpoint (6+ paths) whether to promote C5's per-test `installAuxHandlers()` into B1 or keep them test-local.
- The `scripts/verify-test-gate.sh` REPO_ROOT false-green flagged by C6 (hard-codes `DEFAULT_REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)` which can check `master` instead of the worktree branch when invoked by absolute path) is a known follow-up to be fixed by the reinforcing worktree along with the B1 drifts. Empirically verified: when the script is invoked from the worktree by relative path (which is what every Phase C agent did), SCRIPT_DIR resolves to the worktree's own `scripts/` and the check runs against the correct branch. The false-green is a latent risk only for future scripts that call the gate by absolute path.

### Known limitations

- Same host-env constraint as 0.11.4 and 0.11.5: `make ci-local` still fails at the R lint/test steps on Ubuntu 25.10 "questing" hosts running Conda/miniforge R. Phase C's R endpoint tests were verified via CI on `ubuntu-latest`, which is the authoritative baseline. See the "Host-Env Workaround" section of `CLAUDE.md`.
- The `useTableData.sortDesc` writable-computed vs `ComputedRef<boolean>` type declaration mismatch noted in C11's spec is a future cleanup, not fixed in Phase C (Phase C rule: no source modifications).

### References

- PR: [#237](https://github.com/berntpopp/sysndd/pull/237) — C4 test-view-modify-entity (individual, superseded by combined)
- PR: [#238](https://github.com/berntpopp/sysndd/pull/238) — C2 test-view-review (individual, superseded by combined)
- PR: [#239](https://github.com/berntpopp/sysndd/pull/239) — C5 test-view-manage-annotations (individual, superseded by combined)
- PR: [#240](https://github.com/berntpopp/sysndd/pull/240) — C1 test-view-approve-review (individual, superseded by combined)
- PR: [#241](https://github.com/berntpopp/sysndd/pull/241) — C11 test-composables-table (individual, superseded by combined)
- PR: [#242](https://github.com/berntpopp/sysndd/pull/242) — C6 test-view-manage-user (individual, superseded by combined)
- PR: [#243](https://github.com/berntpopp/sysndd/pull/243) — C10 test-composables-async-form (individual, superseded by combined)
- PR: [#244](https://github.com/berntpopp/sysndd/pull/244) — C9 test-endpoint-admin-batch (individual, superseded by combined)
- PR: [#245](https://github.com/berntpopp/sysndd/pull/245) — C3 test-view-approve-status (individual, superseded by combined)
- PR: [#246](https://github.com/berntpopp/sysndd/pull/246) — C7 test-endpoint-read-batch (individual, superseded by combined)
- PR: [#247](https://github.com/berntpopp/sysndd/pull/247) — C8 test-endpoint-write-batch (individual, superseded by combined)
- Plan: `.planning/_archive/legacy-plans/v11.0/phase-c.md`
- Spec: `.planning/superpowers/specs/2026-04-11-v11.0-test-foundation-design.md` §3 Phase C

## [0.11.5] — 2026-04-11

Phase B of the v11.0 test foundation initiative — Tier A test infrastructure that unblocks every Phase C / D / E unit. All 5 units (B1–B5) landed as one combined release. **No runtime code changed**; this is exclusively dev/test infrastructure (MSW handlers, httptest2 fixtures, CI jobs, test helpers, verify-test-gate logic). Patch bump per SemVer.

### Added

- **B1 — MSW handler expansion (app/src/test-utils/mocks/).** The vitest MSW layer now covers every handler in the locked Phase B.B1 table: 38 handlers across 6 view families (Auth, User admin, Review workflow, Status workflow, Entity curation, Annotation jobs). Every handler has a 2xx happy path and at least one 4xx branch distinguishable by request shape, and every handler carries an OpenAPI-path comment above it.
  - New fixture modules under `app/src/test-utils/mocks/data/`: `auth.ts`, `users.ts`, `reviews.ts`, `statuses.ts`, `entities.ts`, `jobs.ts` (split by response family, each under 300 LoC).
  - New smoke spec `app/src/test-utils/mocks/handlers.spec.ts` — 77 assertions, one 2xx and one 4xx case per handler, catches handler drift on first run.
  - New shell script `scripts/verify-msw-against-openapi.sh` — greps every handler path against the real `@get`/`@post`/`@put`/`@delete` annotations in `api/endpoints/*.R` and reports drift. Wired into `make lint-app`.
  - New `scripts/msw-openapi-exceptions.txt` — whitelists 4 entries where the locked spec table points at endpoints that don't exist (yet) on master. Each entry is a spec-bug flag for Phase C to resolve, not a handler bug: `PUT /api/user/delete` (real annotation is `@delete delete`), `PUT /api/review/approve/all` (no bulk route), `PUT /api/status/approve/all` (no bulk route), `GET /api/entity/:sysndd_id` (no bare getter — only sub-path routes). The verify script exits non-zero on any unlisted drift.
- **B2 — real PubMed/PubTator httptest2 fixtures.** Replaced the previously empty `api/tests/testthat/fixtures/{pubmed,pubtator}/` directories with 6 real captures (3 pubmed + 3 pubtator, 32.7 KB total), recorded via a new `make refresh-fixtures` target against the live NCBI eUtils and PubTator3 BioCJSON APIs on 2026-04-11. Captured via `httptest2::save_response(..., simplify = FALSE)` to preserve the full `httr2_response` object; not handcrafted JSON.
  - New helper `api/tests/testthat/helper-fixtures.R` — `skip_if_no_fixtures(subdir)` fails **loudly** on missing/empty fixture directories (both `testthat::fail()` and `stop()`, with an actionable message pointing at `make refresh-fixtures`). `.gitkeep`-only directories are treated as missing. Per spec §4.4 rule 1: the point is to make the silent-skip failure mode impossible to miss.
  - New `api/tests/testthat/fixtures/README.md` — documents every committed fixture with filename, recording date, API version, and exact capture command.
  - New `make refresh-fixtures` target (disjoint section from A7/A4/A6 Makefile edits) — invokes the capture commands against live APIs when explicitly run; **not** invoked from `make ci-local`.
  - `test-external-pubmed.R` and `test-external-pubtator.R` now call `skip_if_no_fixtures()` at the first `test_that()` of each file.
- **B3 — skip-slow-wiring.** Wired `skip_if_not_slow_tests()` (previously defined in `helper-skip.R` but never called) into 22 `test_that()` blocks across 4 audited files that actually hit Mailpit or live external APIs: `test-integration-email.R` (5 blocks), `test-external-pubtator.R` (3), `test-e2e-user-lifecycle.R` (11), `test-external-pubmed.R` (3). The other 4 files flagged by the audit grep (`test-unit-publication-functions.R`, `test-unit-pubtator-parse.R`, `test-unit-genereviews-functions.R`, `test-unit-pubtator-functions.R`) were classified MOCK — they contain the search terms only in comments, string assertions, or mocked bindings — and left untouched.
  - New `slow-tests-nightly` CI job in `.github/workflows/ci.yml` — cron `0 3 * * *` plus `workflow_dispatch`, runs `RUN_SLOW_TESTS=true make test-api-full` with MySQL + Mailpit service containers. Correctly skipped on normal PR runs (verified: the pull_request run's `Slow Tests (nightly)` resolves to `skipping` while `Test R API` runs green in ~23 min without Mailpit). Bannered as `# ===== Phase B B3: slow-tests-nightly =====` to make the combined-merge with B4's `smoke-test` job trivial.
- **B4 — CI smoke test + real verify-test-gate.sh.** New `smoke-test` CI job in `.github/workflows/ci.yml` (triggered on `push` and `pull_request`) runs `scripts/ci-smoke.sh` which wraps `make preflight` plus a `curl -f` retry loop against `/api/health/ready`. Bannered as `# ===== Phase B B4: smoke-test =====` (disjoint from B3's nightly block). `ci-success` gates on `smoke-test` (but not `slow-tests-nightly`, which is schedule-only).
  - New `scripts/ci-smoke.sh` — boots the full prod stack via `make preflight` and verifies readiness.
  - Replaced the A6 `scripts/verify-test-gate.sh` stub (2-line echo) with 121 lines of real logic. Protects Phase D / Phase E PRs from silently mutating pre-existing test files to "pin" them to whatever the refactor produced. Rule summary: new `*.spec.ts` / `test-*.R` files are allowed; modifications to pre-existing spec/test files are rejected **unless** one of two branch-gated exemptions applies — (a) adding `skip_if_not_slow_tests()` on `v11.0/phase-b/*` only (for B3), or (b) replacing `Sys.sleep(N)` with `wait_for(..., timeout = N)` on `v11.0/phase-b/*` only (for B5). `--extended` mode also greps every `api/tests/testthat/test-integration-*.R` file and asserts it opens with `with_test_db_transaction` or a documented `skip_if_no_test_db()` exemption.
  - New bash unit-test harness `scripts/tests/test-verify-test-gate.sh` — 7 cases (new-spec-allowed, pre-existing-spec-rejected, phase-b skip exemption allowed, phase-b wait_for exemption allowed, phase-b exemption does NOT leak into phase-d, extended-mode rejects integration test missing rollback, extended-mode accepts well-formed repo). All 7 cases pass.
  - New `make verify-gate` target wires the harness into CI without an R dependency.
- **B5 — Sys.sleep eviction.** Evicted every real `Sys.sleep(N)` from the R test suite (4 call sites in `test-e2e-user-lifecycle.R` at lines 181/215/323/539, 1 in `helper-mailpit.R` at line 116 — the other `Sys.sleep` occurrences in `test-unit-*.R` are `mockery::stub` bindings or `test-publication-refresh.R` comments and were correctly left untouched).
  - New helper `api/tests/testthat/helper-wait.R` (297 lines) — defines `wait_for(condition, timeout, label)` (event-based polling, fails loudly on timeout with a diagnostic including last observed state) and a sibling `wait_stable(probe, duration, label)` for the negative-assertion case ("no change should occur for N seconds"; fails immediately on any change, strictly faster than a fixed sleep + single check on failure).
  - `helper-mailpit.R::mailpit_wait_for_message` refactored to delegate to `wait_for()` — no more internal `Sys.sleep` polling.
  - The 4 e2e call sites were all "no email should arrive" negative assertions, now using `wait_stable(mailpit_message_count, N)` with a baseline captured just before the action. The `wait_stable` approach fails immediately on any unexpected email rather than waiting the full sleep window.
  - 10-iteration flake check passed 10/10 in the prod sysndd-api Docker container (helper-wait self-tests: 10/10, 190/190 assertions; test-e2e-user-lifecycle.R load + dispatch: 10/10, all 11 `test_that` blocks reach `skip_if_no_mailpit()`/`skip_if_no_api()` cleanly).

### Changed

- `app/vitest.setup.ts` — MSW `onUnhandledRequest` flipped from `'warn'` to `'error'`. Every unmocked request now hard-fails the test, making any handler gap impossible to miss. Acceptance criterion: no pre-existing vitest was left failing because of this switch (full suite of 321 tests still green on the combined branch).
- `app/vitest.config.ts` — coverage thresholds pinned at the current measured floor (`lines: 6`, `functions: 4`, `branches: 4`, `statements: 6`). B1 originally "bumped 40 → 45" but the actual coverage is only 4–7% because `test-utils/` is excluded from the coverage denominator — the original 40 threshold was decorative since no CI job runs `npm run test:coverage`. Thresholds now form a ratchet that future phases must raise as specs land; see the inline comment in `app/vitest.config.ts` for the rule and rationale.

### Internal / dev tooling

- Bumped `app/package.json` and `api/version_spec.json` to `0.11.5`.
- Phase B work was developed across 5 parallel git worktrees (`v11.0/phase-b/*`) off Phase-A-merged master (`db18cb51`) and combined into a single PR for review, following the Phase A pattern. B5 merged first on the test-file conflicts (per the tiebreaker rule); B3 and B4's disjoint `ci.yml` job blocks merged cleanly with both banners intact; `ci-success.needs` correctly unions to include `smoke-test` (PR-gating) but not `slow-tests-nightly` (schedule-only).
- End-to-end verification on the combined branch was done via a Playwright monkey-walk against the full dev stack (traefik + api + app + mysql + mailpit) bound to the combined worktree. Walked 13 routes including unauth public views (Genes, Entities, Phenotypes, Panels, PublicationsNDD, Gene detail, About), the post-A1 `POST /api/auth/authenticate` login flow end-to-end against the live API (not a mock), and 4 authed views covering B1's mocked handler families (`/`, `/ManageUser`, `/ManageAnnotations`, `/ApproveReview`, `/ApproveStatus`). Zero Phase-B-introduced regressions; the only console errors encountered were (a) the expected 401 on `/api/auth/signin` for unauthenticated visitors and (b) two pre-existing 404s on `/api/external/{mgi,rgd}/phenotypes/A2ML1` that reflect a data gap in the upstream MGI/RGD records, unrelated to Phase B.
- Per-endpoint sanity-check (§7 of `.planning/_archive/legacy-plans/v11.0/phase-b.md`): curled 4 handler-table endpoints against the live API on the combined worktree and confirmed B1's mock shapes are faithful — `GET /api/status/1` returns a full status record matching the mock shape; `POST /api/auth/authenticate` with bad creds returns HTTP 400 with the documented "Please provide valid username and password." body (matches B1's 4xx branch); `GET /api/user/role_list` and `GET /api/jobs/history` return 403 without a JWT (consistent with the `require_auth` middleware behaviour B1 assumes).

### Post-review fixes on PR #236

The first push of this PR surfaced six actionable items from the automated Copilot review plus one CI failure (smoke-test could not build) plus one misconfigured gate (vitest coverage thresholds). All are fixed in the final combined branch before merge — commit `chore(phase-b/combined): fix Copilot review + codecov + CI smoke-test`:

- **Copilot #1 — Makefile `.PHONY` gap.** `verify-gate` added to the `.PHONY` declaration so a stray file of that name cannot shadow the target.
- **Copilot #2 — `%||%` in `api/scripts/capture-external-fixtures.R`.** Replaced the rlang-only operator with a base-R fallback that resolves the script path via `sys.frame(1)$ofile`, then `commandArgs(trailingOnly = FALSE)` `--file=`, then `"."`. The script no longer has an implicit rlang dependency.
- **Copilot #3 — `helper-wait.R::is_truthy` was too permissive.** The old `is.atomic(v) -> TRUE` branch would return early on `0`, `NA`, `""`, `FALSE`, defeating the "wait until ready" semantics for any probe that uses a count-or-zero sentinel. Tightened to treat only `isTRUE()` logicals, non-empty lists, and non-empty data frames as truthy. A new 14-assertion test case (`wait_for does NOT treat atomic 0/NA/empty-string as truthy`) plus a 4-assertion test for non-empty list/data.frame pin the new semantics — verified 9/9 blocks / 35/35 assertions green in the sysndd-api prod container.
- **Copilot #4 — Bash 4+ in `verify-msw-against-openapi.sh`.** The associative array (`declare -A`) is replaced with a portable indexed array + `is_exception()` lookup so the script runs on Bash 3.2 — the version still shipped as `/bin/bash` on macOS. A defensive `BASH_VERSINFO` check surfaces a friendly error on anything older.
- **Copilot #5 — CI smoke-test failure.** The first PR-236 push made the smoke-test CI job fail at the Docker build step (`"/config.yml": not found`) because `api/config.yml` is gitignored on dev machines but the prod Dockerfile does `COPY config.yml config.yml`. Fix: committed `api/config.yml.example` with CI-safe dummy values (structurally identical to the real config, credentials aligned with `.env.example`'s placeholders so the dummy API container can actually reach the dummy MySQL user) and extended `scripts/ci-smoke.sh` with a `seed_from_template` step that copies `api/config.yml.example → api/config.yml` and `.env.example → .env` when either is missing. Idempotent — it does not overwrite real dev secrets.
- **Copilot #6 — `verify-test-gate.sh` Sys.sleep exemption was too permissive.** The old exemption accepted any diff on a `v11.0/phase-b/*` branch as long as it contained at least one removed `Sys.sleep(` line and one added `wait_for(...)` line — unrelated line changes could slip through. Tightened to a whitelist: every added/removed non-blank, non-comment line must match a narrow set of tokens (`wait_for(`, `wait_stable(`, named kwargs, closing paren, mailpit probe helpers, baseline assignments). A new harness case (`phase-b exemption rejects unrelated edits paired with Sys.sleep->wait_for`) pins the tightened behaviour; all 8 harness cases now pass.
- **Codecov / vitest coverage thresholds — pinned at realistic floor.** See `Changed` above.
- **Self-review S1 — `ERROR_SENTINELS` constants block.** Added a typed const export at the top of `app/src/test-utils/mocks/handlers.ts` documenting the path-param / query / header sentinels that trigger 4xx branches. Existing handlers and specs keep their literals for now; future handlers/specs should import from `ERROR_SENTINELS` so the contract is discoverable.

### Known limitations

- Same host-env constraint as 0.11.4: `make ci-local` still fails at the R lint/test steps on Ubuntu 25.10 "questing" hosts running Conda/miniforge R. Phase B's entire R test verification was done via the `sysndd-api` Docker container or deferred to CI on `ubuntu-latest`, which is the authoritative baseline. See the "Host-Env Workaround" section of `CLAUDE.md` for the details.
- `B1` flagged 4 drifts where the locked handler table points at endpoints that do not exist on master (whitelisted in `scripts/msw-openapi-exceptions.txt`). These are spec bugs for Phase C to resolve, not handler bugs — either the handler table needs updating or the missing endpoints need to be added in Phase C / D when the views actually consume them. See `scripts/msw-openapi-exceptions.txt` for the full list with rationale.

### References

- PR: [#230](https://github.com/berntpopp/sysndd/pull/230) — B3 skip-slow-wiring (individual, superseded by combined)
- PR: [#231](https://github.com/berntpopp/sysndd/pull/231) — B4 ci-smoke-test (individual, superseded by combined)
- PR: [#232](https://github.com/berntpopp/sysndd/pull/232) — B2 pubmed-pubtator-fixtures (individual, superseded by combined)
- PR: [#233](https://github.com/berntpopp/sysndd/pull/233) — B5 sys-sleep-eviction (individual, superseded by combined)
- PR: [#234](https://github.com/berntpopp/sysndd/pull/234) — B1 msw-handler-expansion (individual, superseded by combined)
- Plan: `.planning/_archive/legacy-plans/v11.0/phase-b.md`
- Spec: `.planning/superpowers/specs/2026-04-11-v11.0-test-foundation-design.md` §3 Phase B

## [0.11.4] — 2026-04-11

Phase A of the v11.0 test foundation initiative. A1–A7 plus a focused follow-up, landed as one release.

### ⚠️ Upgrade notes — long-lived deployments must read this

On the **first API boot** after deploying this version against a database that was previously running `0.11.3` or earlier, the migration runner emits exactly one INFO log line:

```
[INFO] reconcile_schema_version_renames: rewriting schema_version.filename '008_hgnc_symbol_lookup.sql' -> '018_hgnc_symbol_lookup.sql'
```

This is the new `reconcile_schema_version_renames()` step in `api/functions/migration-runner.R` reconciling the filename rename introduced by **A4** (see _Changed_ below). It runs **before** the pending-migration diff, so the renamed migration is not re-executed.

- **No manual DML is required.** The reconciliation is idempotent: it is a no-op on every subsequent boot and on any fresh database where `008_hgnc_symbol_lookup.sql` was never recorded.
- **What would have happened without it:** `migration-runner.R`'s `setdiff(migration_files, applied)` would have seen `018_hgnc_symbol_lookup.sql` as pending and re-executed it. `CREATE TABLE IF NOT EXISTS` is safe, but the three `INSERT INTO hgnc_symbol_lookup` statements are **not** idempotent and would have duplicated rows.
- **Sanity check (optional but recommended):** `SELECT COUNT(*) FROM hgnc_symbol_lookup;` before and after the deploy — the counts should match exactly. A mismatch means the reconciliation failed and the migration was re-executed. Roll back and investigate.
- **Fail-fast behavior:** if the reconciliation hits a genuine DB error (broken connection, locked `schema_version`, etc.), API startup **aborts loudly** rather than silently proceeding into the main migration loop with an unreconciled state. This is the Risk 5 mitigation agreed during Copilot review — see the module-level doc comment on `MIGRATION_RENAMES` in `api/functions/migration-runner.R`.

_Context: Phase A.A4 resolves a duplicate `008_` migration prefix by renaming `008_hgnc_symbol_lookup.sql` → `018_hgnc_symbol_lookup.sql`. On any deployment that had the old file recorded in `schema_version`, the filename tracker is now stale. The reconciliation is what makes this deployment-safe. See `.planning/_archive/legacy-plans/v11.0/phase-a.md` §3 A4 for the full rationale._

### Security

- **A1 (P0 hotfix):** Moved login and password-change credentials out of URL query strings. The previous `GET /api/auth/authenticate?user_name=…&password=…` and `PUT /api/user/password/update?…` shapes leaked secrets into access logs, Traefik logs, and browser history.
  - **New:** `POST /api/auth/authenticate` with `Content-Type: application/json` and body `{"user_name":"…","password":"…"}`.
  - **New:** `PUT /api/user/password/update` accepts a JSON body for the password fields. Handler is dual-mode: the legacy query-string form still works as a transitional fallback and will be removed in a later release (tracked as Phase E.E7 in the v11.0 plan).
  - **Deprecated (still functional in 0.11.4):** `GET /api/auth/authenticate`. Will be removed alongside the dual-mode password handler in Phase E.E7.
  - `app/src/views/LoginView.vue` and `app/src/views/UserView.vue` switched to the new POST/PUT shapes.
  - Middleware `AUTH_ALLOWLIST` updated to include `/api/auth/authenticate` so the new `@post` handler is reachable through the `require_auth` filter (the legacy `@get` only worked because unauthenticated `GET` requests are forwarded by default). This was caught by end-to-end Playwright testing after the subagent's host-side curl tests missed the interaction with the full Traefik + filter stack.

### Fixed

- **A2:** `/api/gene/:symbol` no longer corrupts the `gnomad_constraints` JSON blob by pipe-splitting it. The repository's `across(...)` call now excludes `gnomad_constraints` from `str_split_fn` using `-any_of("gnomad_constraints")` (schema-tolerant form). The frontend no longer carries the `[0]` dereference workaround in `GeneView.vue`; `app/src/types/gene.ts` now types the field as `string | null` with a JSDoc explanation of why this one field is the scalar exception.

### Added

- **A7 (already on master, merged in #220, released as part of 0.11.4):** One-command developer bootstrap.
  - `make install-dev` — idempotent aggregate bootstrap for R (via `renv::restore()`) and frontend (via `npm install`).
  - `make doctor` — environment verifier: Docker reachability (soft check), git ≥ 2.5, Node major matches `app/.nvmrc`, R callable, dev packages importable (`lintr`, `styler`, `testthat`, `covr`, `httptest2`, `callr`, `mockery`). Exit 0 on healthy; exit 1 with a specific diagnostic on any failure.
  - `make worktree-setup NAME=<scope>/<unit>` — parameterized worktree creation. Creates `worktrees/<scope>/<unit>` on branch `v11.0/<scope>/<unit>` from master, with `mkdir -p` for the parent directory so nested paths work on a clean clone.
  - `app/.nvmrc` pins the Node major to match `.github/workflows/ci.yml` (currently Node 24).
  - Human-facing `docs/DEVELOPMENT.md` (counterpart to the agent-facing `CLAUDE.md`): six sections covering requirements, quickstart, daily workflow, parallel worktree workflow, common gotchas, and getting help.
  - Root `CONTRIBUTING.md` with a minimal TL;DR and a link to `docs/DEVELOPMENT.md`.
  - `api/renv.lock` additions for the 7 declared dev packages (verified via a `rocker/r-ver:4.5` Docker sidecar because the development host runs Conda R on Ubuntu 25.10 "questing", which Posit PPM does not support yet).
  - New CI job `make doctor (ubuntu-latest)` on every PR that touches relevant paths. macOS was tried via colima + homebrew R but hit pre-existing Bioconductor lockfile rot and toolchain issues unrelated to A7 and was removed from the matrix; see the comment header on the `make-doctor` job in `.github/workflows/ci.yml` for the full rationale.
- **A3:** `db/migrations/README.md` rewritten to document the actual runner behavior — advisory lock with 30s timeout, fast-path skip, numbered-prefix convention, forward-only rollback policy, and a cross-reference to the Phase B.B4 CI smoke test.
- **A4:** `scripts/check-migration-prefixes.sh` — POSIX shell script that asserts unique `NNN_` migration prefixes across `db/migrations/*.sql`. Wired into `make lint-api`; fails CI on any future collision with a clear diagnostic listing the conflicting files.
- **A6:** `make worktree-prune` target — `git worktree prune -v` + `git worktree list`, safe as a no-op on clean master. `scripts/verify-test-gate.sh` stub (Phase B.B4 will fill in the real test-gate logic).
- **Follow-up:** `reconcile_schema_version_renames()` in `api/functions/migration-runner.R` with an internal `MIGRATION_RENAMES` map documenting historical renames (currently the A4 008→018 entry). Runs before the pending-migration diff in `run_migrations()`. Fail-fast on DB errors (no silent skip) per Copilot review. 7 `mockery::stub`-based unit tests in `api/tests/testthat/test-unit-migration-runner.R` lock in each state branch: rewrite, idempotent (new-already-present), dedup (both-present), fresh DB, premature-rename (new file not yet on disk), SELECT-error propagation, UPDATE-error propagation.
- **A1 (tests):** New `api/tests/testthat/test-endpoint-auth.R` — structural regex assertions and behavior tests for the new POST/PUT handlers. Uses `parse()` + source-ref extraction instead of `plumber::pr()` because plumber 1.3.2's internal route layout did not match the initial walker; the parse-based form is more portable and runs without plumber installed at test time.

### Changed

- **A4:** `db/migrations/008_hgnc_symbol_lookup.sql` renamed to `db/migrations/018_hgnc_symbol_lookup.sql`. File content unchanged; the rename resolves the duplicate-prefix issue flagged in the 2026-04-11 codebase review §2. **See Upgrade notes above** for deploy-time behavior on long-lived databases.

### Removed

- **A5:** Empty `api/repository/` directory (archaeological debris from an incomplete refactor; `api/functions/legacy-wrappers.R` already covers the repository-layer semantics). No live R code under `api/endpoints`, `api/functions`, `api/core`, `api/services`, or `api/start_sysndd_api.R` references this directory.
- **Follow-up:** Two `api/repository` references in `docker-compose.yml` — the volume bind-mount (line 144) and the `develop.watch` sync rule (line ~196). Without this removal, `docker compose up` and `docker compose watch` would have recreated the empty host-side directory on every invocation, reintroducing the exact state A5 was meant to eliminate.

### Internal / dev tooling

- Bumped `app/package.json` and `api/version_spec.json` to `0.11.4`.
- Tests for the new reconciliation function run entirely offline (`mockery::stub` covers all `DBI::dbGetQuery` / `DBI::dbExecute` call sites).
- The Phase A work was developed across 7 parallel git worktrees (`v11.0/phase-a/*`) and combined into a single PR (#228) for review. All historical branches have been deleted. The v11.0 plan files under `.planning/_archive/legacy-plans/v11.0/` describe the parallel-worktree workflow and the intra-phase ownership rules.

### Known limitations

- `make ci-local` still fails at the lint step on Ubuntu 25.10 "questing" hosts running Conda/miniforge R because Posit Package Manager does not yet publish a `__linux__/questing/` binary repo and Conda R's `ld` cannot link zlib from source tarballs. Workarounds are documented in the agent-facing `CLAUDE.md` (gitignored, local memory). CI on `ubuntu-latest` is the authoritative baseline.
- The A1 POST handler returns HTTP 500 on a malformed JSON body (e.g. non-JSON text with `Content-Type: application/json`) instead of a clean 400. This is plumber's upstream JSON parser dying before the handler's own validation runs. Not a Phase A regression — the prior `@get` form simply never had this code path. Will be addressed in Phase E.E7 when the auth consolidation lands and the dual-mode handler is removed.
- The A4 prefix check script is wired into `make lint-api`, but GitHub Actions' `changes` filter skips the `lint-api` job on PRs that don't touch `api/**`. This means a PR that only touches `db/migrations/` might not exercise the prefix check in CI. Phase B.B4's verify-test-gate will close this gap; until then, the script runs locally on every `make lint-api` invocation.

### References

- PR: [#228](https://github.com/berntpopp/sysndd/pull/228) — combined Phase A (A1–A6 + follow-up + version bump, 22 commits)
- PR: [#220](https://github.com/berntpopp/sysndd/pull/220) — Phase A.A7 dev-environment bootstrap (merged first, 10 commits)
- Plan: `.planning/_archive/legacy-plans/v11.0/phase-a.md`
- Spec: `.planning/superpowers/specs/2026-04-11-v11.0-test-foundation-design.md` §3 Phase A, §4.8 local developer environment
- Review: `.planning/reviews/2026-04-11-codebase-review.md` §2 (duplicate prefix), §3 (empty repository)
- Follow-up todo: `.planning/todos/pending/refresh-stale-bioconductor-pins-in-renv-lock.md` (pre-existing lockfile rot surfaced by A7's CI matrix; deferred)

## [0.11.3] — 2026-04-09

- Dependency security updates (bulk bump of production-minor-patch group).
- Dev server fix: allow Docker proxy hosts in Vite 7 + Traefik routing.

## Earlier versions

Earlier history is available via `git log --grep="bump version"` on `master`. This CHANGELOG starts documenting the project at 0.11.3.

[Unreleased]: https://github.com/berntpopp/sysndd/compare/v0.29.12...HEAD
[0.29.12]: https://github.com/berntpopp/sysndd/compare/v0.29.11...v0.29.12
[0.16.2]: https://github.com/berntpopp/sysndd/compare/v0.16.1...v0.16.2
[0.16.1]: https://github.com/berntpopp/sysndd/compare/v0.16.0...v0.16.1
[0.11.14]: https://github.com/berntpopp/sysndd/compare/v0.11.13...v0.11.14
[0.11.13]: https://github.com/berntpopp/sysndd/compare/v0.11.12...v0.11.13
[0.11.6]: https://github.com/berntpopp/sysndd/compare/v0.11.5...v0.11.6
[0.11.5]: https://github.com/berntpopp/sysndd/compare/v0.11.4...v0.11.5
[0.11.4]: https://github.com/berntpopp/sysndd/compare/v0.11.3...v0.11.4
[0.11.3]: https://github.com/berntpopp/sysndd/releases/tag/v0.11.3
