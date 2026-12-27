# functions/llm-prompt-examples.R
#
# The prompts that are sent to Gemini, for display on the LLM administration
# page. Prompts are built in code around the data of each cluster, so they are
# shown filled with example data. They come from the same builders that generation
# and judging use, so the page cannot show anything else than what is sent.
#
# Dependencies (sourced before this file): llm-types.R, llm-judge-prompts.R,
# llm-summary-config.R

.llm_example_functional_cluster <- function() {
  list(
    identifiers = tibble::tibble(hgnc_id = c("HGNC:1", "HGNC:2"), symbol = c("GENE1", "GENE2")),
    term_enrichment = tibble::tibble(
      category = c("KEGG", "HPO", "Process"),
      term = c("example:1", "example:2", "example:3"),
      description = c("Example pathway", "Example phenotype", "Example process"),
      number_of_genes = 2L,
      p_value = 1e-6,
      fdr = 1e-5
    )
  )
}

.llm_example_phenotype_cluster <- function() {
  list(
    identifiers = tibble::tibble(entity_id = 1:2, symbol = c("GENE1", "GENE2")),
    quali_inp_var = tibble::tibble(
      variable = c("Example enriched phenotype", "Example depleted phenotype"),
      p.value = 1e-6,
      v.test = c(5, -5)
    ),
    quali_sup_var = tibble::tibble(
      variable = "Example inheritance", p.value = 1e-6, v.test = 5
    ),
    quanti_sup_var = tibble::tibble(
      variable = "phenotype_id_count", p.value = 1e-6, v.test = 5
    )
  )
}

#' The four LLM prompts, filled with example data
#'
#' @return Named list keyed by prompt type, each with `template_id` (always NA,
#'   prompts are not stored), `prompt_type`, `version`, `template_text` and
#'   `description`.
#' @export
llm_prompt_examples <- function() {
  functional <- .llm_example_functional_cluster()
  phenotype <- .llm_example_phenotype_cluster()
  functional_summary <- list(
    summary = "Example summary text.",
    key_themes = "Example process",
    pathways = "Example pathway",
    confidence = "medium"
  )
  phenotype_summary <- list(
    summary = "Example summary text.",
    key_phenotype_themes = "Example enriched phenotype",
    notably_absent = "Example depleted phenotype",
    confidence = "medium"
  )

  prompt <- function(prompt_type, text, purpose) {
    list(
      template_id = NA_integer_,
      prompt_type = prompt_type,
      version = LLM_SUMMARY_PROMPT_VERSION,
      template_text = as.character(text),
      description = paste(
        purpose,
        "Shown with example data; each request contains the data of one cluster.",
        "Prompts are part of the application code and cannot be edited here."
      )
    )
  }

  list(
    functional_generation = prompt(
      "functional_generation", build_cluster_prompt(functional),
      "Asks for the summary of a functional gene cluster."
    ),
    functional_judge = prompt(
      "functional_judge", build_functional_judge_prompt(functional_summary, functional),
      "Asks a second call to check a functional summary against the cluster data."
    ),
    phenotype_generation = prompt(
      "phenotype_generation", build_phenotype_cluster_prompt(phenotype),
      "Asks for the summary of a phenotype cluster."
    ),
    phenotype_judge = prompt(
      "phenotype_judge", build_phenotype_judge_prompt(phenotype_summary, phenotype),
      "Asks a second call to check a phenotype summary against the cluster data."
    )
  )
}
