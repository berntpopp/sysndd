# operator-database.R
#
# Database connection of the operator scripts in this directory. Uses the API's
# config.yml, or MYSQL_HOST, MYSQL_PORT, MYSQL_DATABASE, MYSQL_USER and
# MYSQL_PASSWORD when MYSQL_HOST is set.

connect_database <- function() {
  settings <- if (nzchar(Sys.getenv("MYSQL_HOST"))) {
    list(
      host = Sys.getenv("MYSQL_HOST"), port = Sys.getenv("MYSQL_PORT", "3306"),
      dbname = Sys.getenv("MYSQL_DATABASE", "sysndd_db"),
      user = Sys.getenv("MYSQL_USER"), password = Sys.getenv("MYSQL_PASSWORD")
    )
  } else {
    # Same choice as start_sysndd_api.R, which sets it for its own process only.
    config::get(
      switch(tolower(Sys.getenv("ENVIRONMENT", "local")),
        production = "sysndd_db", development = "sysndd_db_dev", "sysndd_db_local"
      ),
      file = if (file.exists("/app/config.yml")) "/app/config.yml" else "config.yml"
    )
  }
  DBI::dbConnect(
    RMariaDB::MariaDB(),
    host = settings$host, port = as.integer(settings$port), dbname = settings$dbname,
    user = settings$user, password = settings$password
  )
}
