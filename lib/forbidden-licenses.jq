# The one definition of what a forbidden license entry matches. The pass/fail
# decision and the component table in the report both use it, so they cannot
# disagree.

# A found value is an SPDX *expression*, not a bare identifier: it may combine
# identifiers with AND / OR / WITH and parens, so it is split into identifiers
# before matching. The license detector behind cyclonedx-gomod spells some
# identifiers "deprecated_GPL-3.0+", so that prefix is dropped.
def identifiers:
  [ splits("[[:space:]()]+") ]
  | map(select(. != ""))
  | map(select(ascii_downcase as $t | ["and", "or", "with"] | index($t) | not))
  | map(ltrimstr("deprecated_"));

# An entry names a family: "GPL" must catch "GPL-3.0-only" while leaving
# "LGPL-3.0" and "AGPL-3.0" alone, since those are different licenses that
# merely contain the same letters. Hence equality or the entry followed by an
# SPDX separator, never a bare substring. (Add "LGPL" explicitly if you want it
# blocked.)
def blocked($entry):
  (ascii_downcase) as $l
  | ($entry | ascii_downcase) as $f
  | $l == $f
    or ($l | startswith($f + "-"))
    or ($l | startswith($f + "."))
    or ($l | startswith($f + "+"));

def forbidden_by($entry): identifiers | any(blocked($entry));

# Markdown table rows for the components of a CycloneDX SBOM that use a license
# on the semicolon-separated list, each with the licenses that were matched.
def forbidden_rows($list):
  ($list | split(";") | map(gsub("^\\s+|\\s+$"; "")) | map(select(. != ""))) as $entries
  | .components[]?
  | .name as $name
  | [ (.licenses // .evidence.licenses // [])[]?
      | .license.id // .license.name // empty
      | select(. as $license | any($entries[]; . as $entry | $license | forbidden_by($entry)))
    ]
  | unique
  | select(length > 0)
  | "| \($name) | \(join(", ")) |";
