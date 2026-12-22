# Rewrites a SysNDD database dump so that the mysql client can restore it.
#
#   gzip -dc dump.sql.gz | LC_ALL=C awk -f backup-restore-filter.awk | mysql ...
#
# WHY: mariadb-dump (the backup container) writes the values of generated columns.
# MySQL rejects such rows with ERROR 3105, and a restore stops halfway. mysqldump
# leaves these columns out. The filter makes both kinds of dump work: a STORED
# generated column is created as an ordinary column, the rows are loaded, and an
# ALTER TABLE then restores the original definition. MySQL computes the values
# again at that point, so the dumped ones are never trusted.
#
# It also removes the "sandbox mode" line of newer mariadb-dump versions, which the
# MySQL client reads as an unknown command.
#
# -v definer=strip           remove DEFINER clauses; SQL SECURITY stays
# -v definer='`user`@`host`' replace them (default: keep them)
#
# Exit code 3: the dump has a generated column that cannot be handled this way
# (VIRTUAL, or not readable), or its closing line "-- Dump completed" is missing. A
# dump tool that dies between two statements leaves valid SQL, and in a pipe gzip
# still closes the file correctly, so only this line shows that the dump is whole. Run the filter with the output discarded first, and
# touch the database only if it succeeds. Plain POSIX awk: it runs in the API image
# (mawk), in the mysql image (gawk) and on a developer's host.

function refuse(reason) {
  print "restore filter: " reason > "/dev/stderr"
  refused = 1
  exit 3
}

# Position of `needle` outside quoted text, starting at `from`. 0 if absent.
function find_unquoted(text, needle, from,    i, c, quote) {
  quote = ""
  for (i = from; i <= length(text); i++) {
    c = substr(text, i, 1)
    if (quote != "") {
      if (c == "\\" && quote != "`") i++
      else if (c == quote) quote = ""
    } else if (c == "'" || c == "`" || c == "\"") {
      quote = c
    } else if (substr(text, i, length(needle)) == needle) {
      return i
    }
  }
  return 0
}

# Position of the bracket that closes the one at `from`, ignoring quoted text.
function closing_bracket(text, from,    i, c, quote, depth) {
  quote = ""
  depth = 0
  for (i = from; i <= length(text); i++) {
    c = substr(text, i, 1)
    if (quote != "") {
      if (c == "\\" && quote != "`") i++
      else if (c == quote) quote = ""
    } else if (c == "'" || c == "`" || c == "\"") {
      quote = c
    } else if (c == "(") {
      depth++
    } else if (c == ")") {
      if (--depth == 0) return i
    }
  }
  return 0
}

# Print the ordinary column and remember the original definition.
function defer_generated_column(line, start,    open, close_at, rest, comma, definition) {
  open = start + length(" GENERATED ALWAYS AS ")
  close_at = closing_bracket(line, open)
  rest = close_at ? substr(line, close_at + 1) : ""
  if (rest ~ /^ VIRTUAL/) refuse("VIRTUAL generated column in table " table ": " line)
  if (rest !~ /^ STORED/) refuse("cannot read the generated column in table " table ": " line)

  definition = line
  sub(/^ +/, "", definition)
  comma = ""
  if (definition ~ /,$/) {
    comma = ","
    sub(/,$/, "", definition)
    sub(/,$/, "", rest)
  }
  modify = modify (modify == "" ? "" : ", ") "MODIFY COLUMN " definition

  # Nullable and visible until the rows are loaded: mysqldump gives no value, and
  # mariadb-dump gives one without naming the column.
  sub(/^ STORED/, "", rest)
  sub(/^ NOT NULL/, "", rest)
  sub(/ \/\*!80023 INVISIBLE \*\//, "", rest)
  print substr(line, 1, start - 1) rest comma
}

function restore_generated_columns() {
  if (modify != "") print "ALTER TABLE " modify_table " " modify ";"
  modify = ""
}

/^-- Dump completed/ { complete = 1 }

NR <= 2 && /^\/\*M?!999999\\- / { next }

in_create {
  if (/^\)/) {
    in_create = 0
  } else if (index($0, " GENERATED ALWAYS AS ")) {
    position = find_unquoted($0, " GENERATED ALWAYS AS (", 1)
    if (position) {
      modify_table = table
      defer_generated_column($0, position)
      next
    }
  }
  print
  next
}

# The rows of a table end where the next object or the end of the dump begins. The
# dump's own session settings (no foreign key checks) still apply there.
modify != "" && /^(DROP |CREATE |DELIMITER |\/\*!5000[13] |\/\*!40103 SET TIME_ZONE=@OLD)/ {
  restore_generated_columns()
}

/^CREATE TABLE / {
  in_create = 1
  table = $0
  sub(/^CREATE TABLE (IF NOT EXISTS )?/, "", table)
  sub(/ \($/, "", table)
}

definer != "" && /^(\/\*![0-9]+ |CREATE )/ && match($0, /DEFINER=`[^`]*`@`[^`]*`/) {
  if (definer == "strip") {
    $0 = substr($0, 1, RSTART - 1) substr($0, RSTART + RLENGTH)
  } else {
    $0 = substr($0, 1, RSTART - 1) "DEFINER=" definer substr($0, RSTART + RLENGTH)
  }
}

{ print }

END {
  if (refused) exit 3
  if (in_create) refuse("the dump ends inside CREATE TABLE " table)
  if (!complete) refuse("the closing line \"-- Dump completed\" is missing, so the dump is probably cut off")
  restore_generated_columns()
}
