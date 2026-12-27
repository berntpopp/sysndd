# api/endpoints/about_endpoints.R
#
# This file contains all about/CMS-related endpoints for managing
# About page content with draft/publish workflow.
#
# Follows the Google R Style Guide conventions.

## -------------------------------------------------------------------##
## About CMS endpoints
## -------------------------------------------------------------------##

#* Get current user's draft or latest published content
#*
#* This endpoint retrieves the current user's draft content if it exists,
#* otherwise falls back to the latest published version. Used by the
#* CMS editor to load content for editing.
#*
#* # `Details`
#* - Requires Administrator role
#* - Returns user's active draft if available
#* - Falls back to latest published content if no draft
#* - Returns empty array if no content exists
#*
#* # `Return`
#* Returns JSON array of section objects. The `X-About-Version` response header
#* holds the published version they are, or are based on (0 = none yet).
#*
#* @tag about
#* @serializer json list(na="string")
#*
#* @response 200 OK. Returns sections array.
#* @response 401 Unauthorized. User not authenticated.
#* @response 403 Forbidden. User lacks Administrator role.
#*
#* @get /draft
function(req, res) {
  require_role(req, res, "Administrator")
  svc_about_draft(req, res)
}


#* Save draft content for current user
#*
#* This endpoint saves the provided sections as a draft for the current user.
#* Uses upsert pattern: deletes any existing draft for the user, then inserts new draft.
#*
#* # `Details`
#* - Requires Administrator role
#* - Validates sections array is not empty
#* - Replaces any existing draft for the user
#* - Uses transaction for atomicity
#*
#* # `Input`
#* - `sections`: JSON array of section objects
#* - `base_version` (optional): published version the edit started from, as
#*   given by the `X-About-Version` header of `GET /draft`. Without it, an
#*   existing draft keeps its base.
#*
#* # `Return`
#* Returns success message
#*
#* @tag about
#* @serializer json list(na="string")
#* @accept json
#*
#* @response 200 OK. Draft saved successfully.
#* @response 400 Bad Request. Invalid input (empty sections, invalid base_version).
#* @response 401 Unauthorized. User not authenticated.
#* @response 403 Forbidden. User lacks Administrator role.
#* @response 500 Internal Server Error. Database operation failed.
#*
#* @put /draft
function(req, res) {
  require_role(req, res, "Administrator")
  svc_about_save_draft(req, res)
}


#* Publish content (creates new version)
#*
#* This endpoint publishes the provided sections as a new version.
#* Calculates next version number, inserts published content,
#* and deletes user's draft.
#*
#* # `Details`
#* - Requires Administrator role
#* - Validates sections array is not empty
#* - Increments version number automatically
#* - Deletes user's draft after successful publish
#* - Uses transaction for atomicity
#*
#* # `Input`
#* - `sections`: JSON array of section objects
#* - `base_version` (optional): published version the edit started from, as
#*   given by the `X-About-Version` header of `GET /draft`. When a newer version
#*   exists the request is refused with 409 and nothing is changed.
#*
#* # `Return`
#* Returns success message with version number
#*
#* @tag about
#* @serializer json list(na="string")
#* @accept json
#*
#* @response 200 OK. Content published successfully.
#* @response 400 Bad Request. Invalid input (empty sections, invalid base_version).
#* @response 401 Unauthorized. User not authenticated.
#* @response 403 Forbidden. User lacks Administrator role.
#* @response 409 Conflict. A version newer than `base_version` is published.
#* @response 500 Internal Server Error. Database operation failed.
#*
#* @post /publish
function(req, res) {
  require_role(req, res, "Administrator")
  svc_about_publish(req, res)
}


#* Get latest published content (public)
#*
#* This endpoint retrieves the latest published About page content.
#* No authentication required - used by public About page.
#*
#* # `Details`
#* - No authentication required
#* - Returns latest published version
#* - Returns empty array if no published content
#*
#* # `Return`
#* Returns JSON array of section objects. The `X-About-Version` response header
#* holds the published version they are, or are based on (0 = none yet).
#*
#* @tag about
#* @serializer json list(na="string")
#*
#* @response 200 OK. Returns sections array.
#*
#* @get /published
function(res) {
  svc_about_published(res)
}
