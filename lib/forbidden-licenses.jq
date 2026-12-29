# The one definition of what a forbidden license entry matches. The pass/fail
# decision and the tables in the report use it, so they cannot disagree.

# The licenses a CycloneDX SBOM states for a component: an SPDX identifier, a
# free name, or an SPDX expression such as "(MIT OR GPL-3.0-or-later)".
def license_values:
  (.licenses // .evidence.licenses // [])[]?
  | .license.id // .license.name // .expression // "Unknown";

# The entries of the semicolon-separated forbidden list.
def entries($list):
  $list | split(";") | map(gsub("^\\s+|\\s+$"; "")) | map(select(. != ""));

# The entries that match one identifier. An entry names a family: "GPL" must
# catch "GPL-3.0-only" while leaving "LGPL-3.0" and "AGPL-3.0" alone, since
# those are different licenses that merely contain the same letters. Hence
# equality or the entry followed by an SPDX separator, never a bare substring.
# The license detector behind cyclonedx-gomod spells some identifiers
# "deprecated_GPL-3.0+", so that prefix is dropped.
def matching($entries):
  (ltrimstr("deprecated_") | ascii_downcase) as $l
  | $entries
  | map(select(
      ascii_downcase as $f
      | $l == $f
        or ($l | startswith($f + "-"))
        or ($l | startswith($f + "."))
        or ($l | startswith($f + "+"))
    ));

def operator: ascii_downcase | IN("and", "or", "with");

# The entries that forbid an SPDX expression, empty if it is allowed. AND needs
# every license, so one forbidden part is enough. OR is a free choice, so it is
# forbidden only if every choice is. WITH adds an exception to a license and
# changes nothing here. The state is the remaining tokens and the entries found.
def expression($entries):
  def next: (.tokens[0] // "") | ascii_downcase;
  def drop($n): .tokens |= .[$n:];
  def choice:
    def single:
      if next == "(" then
        drop(1) | choice | if next == ")" then drop(1) else error("no closing parenthesis") end
      elif next == "" or next == ")" or (next | operator) then error("no license")
      else
        .found = (.tokens[0] | matching($entries)) | drop(1)
        | if next == "with" then drop(2) else . end
      end;
    def all:
      single
      | until(next != "and"; .found as $before | drop(1) | single | .found += $before);
    all
    | until(next != "or";
        .found as $before | drop(1) | all
        | .found = if ($before | length) > 0 and (.found | length) > 0 then $before + .found else [] end);
  { tokens: [scan("[()]|[^\\s()]+")], found: [] }
  | choice
  | if .tokens == [] then .found else error("text after the expression") end;

# The entries that forbid a license value. A free name like "GPL-3.0 (see
# COPYING)" is no expression, so there every word counts.
def blocking($entries):
  . as $value
  | try expression($entries)
    catch ($value | [scan("[^\\s()]+") | select(operator | not) | matching($entries)[]]);

# The entries of the list that forbid at least one of the found licenses.
def forbidden_entries($list):
  entries($list) as $entries
  | [.[] | blocking($entries)[]] as $found
  | $entries | map(select(IN($found[])));

# Markdown table rows for the components of a CycloneDX SBOM that use a license
# on the list, each with the licenses that were matched.
def forbidden_rows($list):
  entries($list) as $entries
  | .components[]?
  | .name as $name
  | [license_values | select(blocking($entries) != [])]
  | unique
  | select(length > 0)
  | "| \($name) | \(join(", ")) |";
