# api/services/about-endpoint-service.R
#
# Draft/publish logic behind endpoints/about_endpoints.R.
#
# Every published version has a number. A draft remembers, in its own `version`
# column, the published version it was based on. Publishing with that number as
# `base_version` is refused when somebody else has published in the meantime, so
# two editors cannot silently overwrite each other.

# Response header with the published version the returned sections are based on.
ABOUT_VERSION_HEADER <- "X-About-Version"

#' Validate an optional `base_version` from a request body.
#'
#' @param value Parsed JSON value or NULL.
#' @return Integer version (0 = nothing was published yet), or NULL when absent.
svc_about_base_version <- function(value) {
  if (is.null(value)) {
    return(NULL)
  }
  version <- suppressWarnings(as.integer(value))
  if (length(version) != 1L || is.na(version) || version < 0L) {
    stop_for_bad_request("base_version must be a whole number.")
  }
  version
}

#' Highest published version number, 0 when nothing is published.
#'
#' @param conn Connection, or NULL for the pool.
#' @param lock Hold a lock until the end of the transaction, so that two
#'   concurrent publishes are handled one after the other.
svc_about_published_version <- function(conn = NULL, lock = FALSE) {
  sql <- "SELECT COALESCE(MAX(version), 0) AS version FROM about_content WHERE status = 'published'"
  as.integer(db_execute_query(
    if (lock) paste(sql, "FOR UPDATE") else sql,
    conn = conn
  )$version[1])
}

#' Latest published sections; sets the version header.
svc_about_published <- function(res) {
  published <- db_execute_query(
    paste(
      "SELECT sections_json, version FROM about_content",
      "WHERE status = 'published' ORDER BY version DESC LIMIT 1"
    )
  )
  if (nrow(published) == 0) {
    res$setHeader(ABOUT_VERSION_HEADER, "0")
    return(list())
  }
  res$setHeader(ABOUT_VERSION_HEADER, as.character(published$version[1]))
  jsonlite::fromJSON(published$sections_json[1])
}

#' The caller's draft, or the latest published sections; sets the version header.
svc_about_draft <- function(req, res) {
  draft <- db_execute_query(
    "SELECT sections_json, version FROM about_content WHERE user_id = ? AND status = 'draft' LIMIT 1",
    list(req$user_id)
  )
  if (nrow(draft) == 0) {
    return(svc_about_published(res))
  }

  base_version <- draft$version[1]
  if (is.na(base_version)) {
    # Saved before drafts recorded their base.
    base_version <- svc_about_published_version()
  }
  res$setHeader(ABOUT_VERSION_HEADER, as.character(base_version))
  jsonlite::fromJSON(draft$sections_json[1])
}

#' Replace the caller's draft.
#'
#' Without `base_version` an existing draft keeps the base it already had.
#'
#' @param req Plumber request (`argsBody$sections`, optional `argsBody$base_version`).
#' @param res Plumber response (mutated on failure).
#' @return List response body.
svc_about_save_draft <- function(req, res) {
  sections <- req$argsBody$sections
  if (length(sections) == 0) {
    res$status <- 400
    return(list(error = "Sections array cannot be empty"))
  }
  base_version <- svc_about_base_version(req$argsBody$base_version)
  sections_json <- jsonlite::toJSON(sections, auto_unbox = TRUE)

  tryCatch(
    {
      db_with_transaction(function(txn_conn) {
        if (is.null(base_version)) {
          previous <- db_execute_query(
            "SELECT version FROM about_content WHERE user_id = ? AND status = 'draft' LIMIT 1",
            list(req$user_id),
            conn = txn_conn
          )
          base_version <- if (nrow(previous) > 0 && !is.na(previous$version[1])) {
            previous$version[1]
          } else {
            svc_about_published_version(conn = txn_conn)
          }
        }

        db_execute_statement(
          "DELETE FROM about_content WHERE user_id = ? AND status = 'draft'",
          list(req$user_id),
          conn = txn_conn
        )
        db_execute_statement(
          "INSERT INTO about_content (user_id, sections_json, status, version) VALUES (?, ?, 'draft', ?)",
          list(req$user_id, sections_json, base_version),
          conn = txn_conn
        )
      })
      list(message = "Draft saved successfully")
    },
    error = function(e) {
      res$status <- 500
      list(error = paste("Failed to save draft:", conditionMessage(e)))
    }
  )
}

#' Publish the given sections as a new version and drop the caller's draft.
#'
#' @param req Plumber request (`argsBody$sections`, optional `argsBody$base_version`).
#' @param res Plumber response (409 when a newer version than `base_version`
#'   is already published, 500 on a database error).
#' @return List response body.
svc_about_publish <- function(req, res) {
  sections <- req$argsBody$sections
  if (length(sections) == 0) {
    res$status <- 400
    return(list(error = "Sections array cannot be empty"))
  }
  base_version <- svc_about_base_version(req$argsBody$base_version)
  sections_json <- jsonlite::toJSON(sections, auto_unbox = TRUE)

  tryCatch(
    {
      result <- db_with_transaction(function(txn_conn) {
        current_version <- svc_about_published_version(conn = txn_conn, lock = TRUE)
        if (!is.null(base_version) && current_version > base_version) {
          return(list(conflict = TRUE, version = current_version))
        }

        next_version <- current_version + 1L
        db_execute_statement(
          paste(
            "INSERT INTO about_content",
            "(user_id, sections_json, status, version, published_at)",
            "VALUES (?, ?, 'published', ?, NOW())"
          ),
          list(req$user_id, sections_json, next_version),
          conn = txn_conn
        )
        db_execute_statement(
          "DELETE FROM about_content WHERE user_id = ? AND status = 'draft'",
          list(req$user_id),
          conn = txn_conn
        )
        list(conflict = FALSE, version = next_version)
      })

      if (result$conflict) {
        res$status <- 409
        return(list(
          error = paste0(
            "Version ", result$version, " of the About page was published after you ",
            "started editing. Load it and apply your changes again."
          ),
          current_version = result$version
        ))
      }
      list(message = "Content published successfully", version = result$version)
    },
    error = function(e) {
      res$status <- 500
      list(error = paste("Failed to publish content:", conditionMessage(e)))
    }
  )
}
