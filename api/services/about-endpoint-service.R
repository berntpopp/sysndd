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
svc_about_published_version <- function(conn = NULL) {
  as.integer(db_execute_query(
    "SELECT COALESCE(MAX(version), 0) AS version FROM about_content WHERE status = 'published'",
    conn = conn
  )$version[1])
}

#' Run one change of the About page in a transaction, one at a time.
#'
#' Row locks cannot do this. "The highest version" and "the user's draft" may not
#' exist yet, and then both writers lock the same gap, which InnoDB allows, and
#' each waits for the other's INSERT: a deadlock. The named lock is taken before
#' the transaction starts, so that it sees the previous writer's commit, and
#' released after its own commit. The name is unique per database, not only per
#' server.
#'
#' @param change Function taking the connection.
#' @param wait_seconds How long to wait for another writer.
#' @return Whatever `change` returns.
svc_about_change <- function(change, wait_seconds = 10L) {
  conn <- pool::poolCheckout(pool)
  on.exit(pool::poolReturn(conn))
  lock <- "CONCAT('about_page:', MD5(DATABASE()))"
  locked <- db_execute_query(
    sprintf("SELECT GET_LOCK(%s, ?) AS acquired", lock), list(wait_seconds),
    conn = conn
  )$acquired
  if (!isTRUE(as.integer(locked) == 1L)) {
    stop("somebody else is saving the About page, please try again")
  }
  on.exit(db_execute_query(sprintf("SELECT RELEASE_LOCK(%s)", lock), conn = conn), add = TRUE, after = FALSE)
  db_with_transaction(function(txn_conn) change(txn_conn), pool_obj = conn)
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
      svc_about_change(function(txn_conn) {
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
      result <- svc_about_change(function(txn_conn) {
        current_version <- svc_about_published_version(conn = txn_conn)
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
