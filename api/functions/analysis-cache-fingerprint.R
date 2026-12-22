# functions/analysis-cache-fingerprint.R
#
# Self-invalidating memoise-key fingerprints for the analysis-logic-dependent
# clustering functions (#514).
#
# Background: the heavy clustering functions (gen_string_clust_obj,
# gen_network_edges, gen_mca_clust_obj) are memoised onto a disk-backed cache that
# lives on a named volume and survives container restarts/redeploys
# (api/bootstrap/init_cache.R). Historically the memoise key was just the call
# arguments (gene_ids, algorithm), so a change to the clustering *inputs* or
# *algorithm* — the STRING channel (#510 text-mining-free exp+db), the MCA feature
# hygiene (#508/#509), the Leiden parameters — did NOT change the key. A methodology
# deploy therefore served a STALE partition out of the disk cache while the (un-memoised)
# validator recomputed fresh, producing internally-incoherent snapshots (#514).
#
# Fix: fold a fingerprint into the memoise key. Each clustering function gains a
# trailing `.cache_fingerprint` formal whose default is one of these helpers; memoise
# hashes call-time default arguments, so the fingerprint enters the key with no
# call-site changes. The default is evaluated at CALL time (not at boot), so adding or
# rebuilding the exp+db artifact self-invalidates the relevant entries even without a
# restart — the exact production scenario in #514.
#
# Two mechanisms compose:
#   1. CLUSTER_LOGIC_VERSION — a code constant bumped on ANY clustering input/algorithm
#      change (graph construction, channel selection, Leiden/MCA/HCPC params). Bumping it
#      invalidates every clustering cache entry on the next call.
#   2. Data/config identity — the STRING channel, the exp+db file (size:mtime), the
#      HGNC-to-STRING mapping and the igraph version for the functional axis; the MCA
#      prevalence band and the FactoMineR version for the phenotype axis — so a data,
#      configuration or package change self-invalidates the relevant entries with no
#      code change.
#
# Functions that read curated data themselves (gen_network_edges,
# generate_phenotype_correlations) additionally carry `analysis_data_cache_version()`,
# because their arguments do not say which data the cached answer was computed from.

# Bump on ANY change to clustering inputs/algorithm. The token is opaque; only its
# equality across calls matters. Current value: `min_size` counts STRING nodes, not
# joined HGNC rows, so a community at the boundary can enter or leave the served set.
CLUSTER_LOGIC_VERSION <- "2026-12-22.min-size-string-nodes"

#' Identity of the HGNC-to-STRING mapping the functional axis clusters on.
#'
#' An HGNC update changes which proteins the same gene list resolves to. Without this
#' in the key, a cached membership would disagree with the freshly computed validator
#' and the coherence gate would refuse every refresh until the entry expired. The
#' symbol is included because the cached cluster tables carry it.
#'
#' XOR of row hashes: independent of row order and not subject to GROUP_CONCAT
#' truncation. Without a database (minimal test environments) it is a constant.
#' @return character(1).
#' @export
analysis_string_mapping_identity <- function() {
  if (!base::exists("db_execute_query", mode = "function") ||
    !base::exists("pool", envir = globalenv(), inherits = FALSE)) {
    return("no_database")
  }
  tryCatch(
    {
      row <- db_execute_query(
        "SELECT COUNT(*) AS n,
                HEX(BIT_XOR(UNHEX(SHA2(CONCAT_WS('|',
                  hgnc_id, STRING_id, COALESCE(symbol, '')), 256)))) AS digest
           FROM non_alt_loci_set
          WHERE STRING_id IS NOT NULL"
      )
      paste0(row$n[[1]], ":", substr(row$digest[[1]], 1L, 16L))
    },
    error = function(e) "mapping_NA"
  )
}

#' Identity of the public curated data, for the key of functions that read it.
#'
#' Folded into the memoise key as a call-time default, like `.cache_fingerprint`, so an
#' approval invalidates the entry instead of the old answer being served for a day.
#'
#' @param max_age_seconds how old the version may be. 0 (default) reads it from the
#'   database, which the snapshot builder needs: it stamps the result with the version
#'   it reads at the same moment. Public request paths pass a short age instead.
#' @return character(1), or NULL when the version reader is not loaded. A failed read
#'   returns a value that never repeats: recomputing is safe, a stale hit is not.
#' @export
analysis_data_cache_version <- function(max_age_seconds = 0) {
  if (!base::exists("analysis_snapshot_source_data_version", mode = "function")) {
    return(NULL)
  }
  tryCatch(
    if (max_age_seconds > 0 &&
          base::exists("clustering_cached_source_data_version", mode = "function")) {
      clustering_cached_source_data_version(ttl_seconds = max_age_seconds)
    } else {
      analysis_snapshot_source_data_version()
    },
    error = function(e) sprintf("unavailable:%.6f", as.numeric(Sys.time()))
  )
}

#' Fingerprint for the functional (STRING) clustering cache.
#'
#' Composite of CLUSTER_LOGIC_VERSION, the selected STRING channel, the exp+db edge
#' file identity (present:size:mtime | absent), the HGNC-to-STRING mapping identity and
#' the igraph version (its Leiden defines the partition, and the disk cache survives a
#' redeploy that updates it). Returned as a readable, pipe-delimited string; memoise
#' hashes it into the cache key. Every component is wrapped so a transient error
#' degrades to a sentinel token rather than breaking the clustering call.
#'
#' @return character(1) fingerprint token.
#' @export
analysis_string_cache_fingerprint <- function() {
  channels <- tryCatch(
    paste(string_weight_channels(), collapse = ","),
    error = function(e) "channels_NA"
  )
  expdb <- tryCatch(
    {
      f <- string_expdb_edges_file()
      if (isTRUE(file.exists(f))) {
        info <- file.info(f)
        paste0("present:", info$size, ":", as.integer(info$mtime))
      } else {
        "absent"
      }
    },
    error = function(e) "expdb_NA"
  )
  igraph_version <- paste0("igraph=", tryCatch(
    as.character(utils::packageVersion("igraph")), error = function(e) "NA"
  ))
  mapping <- paste0("mapping=", analysis_string_mapping_identity())
  paste("string", CLUSTER_LOGIC_VERSION, channels, expdb, igraph_version, mapping, sep = "|")
}

#' Fingerprint for the phenotype (MCA/HCPC) clustering cache.
#'
#' Composite of CLUSTER_LOGIC_VERSION, the MCA prevalence band envs
#' (PHENOTYPE_MCA_PREVALENCE_MIN/MAX) and the consolidation start count
#' (ANALYSIS_PHENOTYPE_CONSOLIDATION_STARTS), so a change to either self-invalidates
#' the phenotype cache without a code change. The STRING file identity is deliberately
#' excluded so a STRING-only change does not needlessly invalidate phenotype entries.
#'
#' @return character(1) fingerprint token.
#' @export
analysis_phenotype_cache_fingerprint <- function() {
  band <- paste(
    Sys.getenv("PHENOTYPE_MCA_PREVALENCE_MIN", "0.05"),
    Sys.getenv("PHENOTYPE_MCA_PREVALENCE_MAX", "0.95"),
    sep = ","
  )
  # #679: the number of random consolidation starts changes membership. Read the env
  # here (same default as phenotype_consolidation_config) so this file stays
  # self-contained for minimal environments.
  starts <- paste0("starts=", Sys.getenv("ANALYSIS_PHENOTYPE_CONSOLIDATION_STARTS", "100"))
  # The MCA coordinates come from FactoMineR. The disk cache survives redeploys and the
  # coherence gate compares cached membership with a fresh validator run, so a package
  # update must start from a clean cache entry rather than fail every refresh closed.
  factominer <- paste0("FactoMineR=", tryCatch(
    as.character(utils::packageVersion("FactoMineR")), error = function(e) "NA"
  ))
  paste("phenotype", CLUSTER_LOGIC_VERSION, band, starts, factominer, sep = "|")
}

#' Resolve a fingerprint helper defensively (call-time default helper).
#'
#' Used as the `.cache_fingerprint` default in the clustering functions so that
#' test/minimal environments that source a clustering function without this module
#' degrade to a constant NULL key component instead of erroring on the default.
#'
#' @param kind "string" or "phenotype".
#' @return character(1) fingerprint, or NULL when the helper is unavailable.
#' @export
analysis_cache_fingerprint <- function(kind = c("string", "phenotype")) {
  kind <- match.arg(kind)
  # NB: do NOT use get()/exists() with a bare name here — the `config` package
  # (loaded for DB config) masks base::get with a signature that has no `mode`
  # argument, so `get(fn, mode = "function")` raises "unused argument". Dispatch
  # to the concrete helpers directly; base::exists is not masked.
  if (identical(kind, "string")) {
    if (exists("analysis_string_cache_fingerprint", mode = "function")) {
      analysis_string_cache_fingerprint()
    } else {
      NULL
    }
  } else {
    if (exists("analysis_phenotype_cache_fingerprint", mode = "function")) {
      analysis_phenotype_cache_fingerprint()
    } else {
      NULL
    }
  }
}
