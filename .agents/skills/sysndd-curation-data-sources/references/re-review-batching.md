# Re-review batching soft LIMIT

> Extracted verbatim from `AGENTS.md` (2026-09-01) to keep the root instruction file lean.
> This is the authoritative detail for these rules.

- `batch_preview()` and `batch_create()` in `api/services/re-review-service.R` use a **soft LIMIT** (gene-atomic): the returned entity count may exceed `batch_size` to keep all entities for a partially-included gene in the same batch. Callers that assumed strict LIMIT for sizing UI elements must read the response length, not the requested cap. The `boundary_gene` field on the preview response is non-null when the soft-LIMIT engaged.
- **A batch is a number**, shared by `re_review_entity_connect` (entities) and `re_review_assignment` (assignee). `re_review_batch_info` (migration `058`) adds the name and the archive marker; a batch without a row there has no name and is not archived. All batch-level SQL lives in `api/functions/re-review-batch-repository.R`.
- **"No assignment" does not mean "free".** Archived and finished batches have none either. Use `re_review_next_open_batch()` to find work and `re_review_batch_state()` before changing a batch. Batches archived before migration `058` cannot be told apart from unassigned ones; archive them again.
- `batch_recalculate()` deletes and re-creates the batch's rows, so it refuses (409) an assigned, archived or started batch, and keeps the batch when nothing matches (400).
