# The one definition of what a forbidden license entry matches. The pass/fail
# decision and the tables in the report use it, so they cannot disagree.

# The license entries a CycloneDX SBOM has for a component, from both places it
# can state them in.
def licenses: ((.licenses // []) + (.evidence.licenses // []))[];

# The text of a license entry: an SPDX identifier, a free name, or an SPDX
# expression such as "(MIT OR GPL-3.0-or-later)".
def stated: .license.id // .license.name // .expression // "Unknown";

def stated_licenses: [licenses | stated] | unique;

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

# The entries that forbid an SPDX expression, empty if it is allowed. AND needs
# every license, so one forbidden part is enough. OR is a free choice, so it is
# forbidden only if every choice is. WITH adds an exception to a license and
# changes nothing here. The state is the remaining tokens and the entries found.
def expression($entries):
  def next: .tokens[0] // "";
  def drop: .tokens |= .[1:];
  def word: if next | IN("", "(", ")", "AND", "OR", "WITH") then error("no SPDX expression") else . end;
  def choice:
    def single:
      if next == "(" then drop | choice | if next == ")" then drop else error("no closing parenthesis") end
      else
        word | .found = (next | matching($entries)) | drop
        | if next == "WITH" then drop | word | drop else . end
      end;
    def all:
      single
      | until(next != "AND"; .found as $before | drop | single | .found += $before);
    all
    | until(next != "OR";
        .found as $before | drop | all
        | .found = if $before == [] or .found == [] then [] else $before + .found end);
  { tokens: [scan("[()]|[^\\s()]+")], found: [] }
  | choice
  | if .tokens == [] then .found else error("text after the expression") end;

def words($entries): [scan("[^\\s()]+") | matching($entries)[]];

# The entries that forbid a license entry. Only an SPDX expression offers a
# choice. In a name every word counts: "GPL-3.0 or later" offers none, although
# it reads like one. The same goes for an expression that cannot be parsed.
def blocking($entries):
  stated as $stated
  | if .license == null and .expression != null
    then try (.expression | expression($entries)) catch ($stated | words($entries))
    else $stated | words($entries) end;

# The entries of the list that forbid at least one license in the SBOM.
def forbidden_entries($list):
  entries($list) as $entries
  | [.components[]? | licenses | blocking($entries)[]] as $found
  | $entries | map(select(IN($found[])));

def row($name; $labels):
  def cell: gsub("[\\s|]+"; " ");
  "| \($name | cell) | \($labels | join(", ") | cell) |";

# Markdown table rows for the components that use a license on the list, each
# with the licenses that were matched.
def forbidden_rows($list):
  entries($list) as $entries
  | .components[]?
  | .name as $name
  | [licenses | select(blocking($entries) != []) | stated] | unique
  | select(length > 0)
  | row($name; .);

# The same for all components with their licenses.
def license_rows:
  .components[]? | .name as $name | stated_licenses | select(length > 0) | row($name; .);
