# npm License Validator Action

Validate npm package licenses using CycloneDX SBOM generation and check against forbidden licenses.

## Description

This action provides comprehensive license validation for npm projects with:
- Automatic SBOM generation using CycloneDX
- Modular validation pipeline with clear separation of concerns
- Configurable forbidden license detection
- Detailed license reporting in GitHub Step Summary
- Flexible failure handling
- Rich outputs for integration with other tools

### Validation Pipeline

The action runs through multiple focused steps:

1. **SBOM Generation**: Creates CycloneDX SBOM using `@cyclonedx/cyclonedx-npm`
2. **SBOM Validation**: Verifies file existence and JSON structure
3. **License Extraction**: Parses license information from components
4. **Forbidden Check**: Compares found licenses against forbidden list
5. **Report Generation**: Creates detailed GitHub Step Summary
6. **Status Handling**: Outputs results and handles failure conditions

## Inputs

| Input | Description | Required | Default |
|-------|-------------|----------|---------|
| `forbidden_licenses` | Semicolon-separated list of forbidden license identifiers | Yes | - |
| `working_directory` | Working directory where package.json is located | No | `.` |
| `output_file` | Output file for the generated SBOM | No | `sbom-npm.json` |
| `cyclonedx_npm_version` | Version of @cyclonedx/cyclonedx-npm to use (e.g. `"^1"`, `"1.19.3"`) | No | `latest` |
| `fail_on_forbidden` | Whether to fail the action when forbidden licenses are found | No | `true` |
| `include_dev_dependencies` | Include development dependencies in the scan | No | `false` |


### How `forbidden_licenses` is matched

Each entry names a **license family**, matched case-insensitively against every
identifier in a dependency's SPDX expression:

- `GPL` matches `GPL-3.0-only`, `GPL-2.0-or-later`, `GPL-3.0` — an entry matches
  an identifier that equals it, or that continues it after `-`, `.` or `+`.
- `GPL` does **not** match `LGPL-3.0` or `AGPL-3.0`. Those are different
  licenses that merely contain the same letters; list them separately if you
  want them blocked (`GPL;LGPL;AGPL`).
- In a combined license, `AND` needs every part to be allowed, so
  `Apache-2.0 AND GPL-2.0` is caught by `GPL`. `OR` is a free choice, so
  `MIT OR GPL-2.0` passes. It is caught only if every choice is forbidden, as
  `GPL-2.0 OR AGPL-3.0` is by `GPL;AGPL`.
- An exception does not change the license: `GPL` catches
  `GPL-2.0-or-later WITH GCC-exception-3.1`.
- Only an SPDX expression with `AND` / `OR` in upper case offers a choice. In any
  other text every word counts, so `GPL` catches `GPL-3.0 or later` and
  `GPL-3.0 (see COPYING)`.

An entry naming a full identifier (`GPL-3.0`) still works, and also matches the
modern `-only` / `-or-later` spellings that identifier predates.

If the found licenses cannot be read or compared, the step fails. This does not
depend on `fail_on_forbidden`: a check that could not run is not a passed check.

## Outputs

| Output | Description |
|--------|-------------|
| `forbidden_found` | Whether forbidden licenses were found (true/false) |
| `licenses_found` | JSON array of all unique licenses found |
| `sbom_file` | Path to the generated SBOM file |
| `total_components` | Total number of components scanned |
| `components_with_licenses` | Number of components with license information |

## Usage

### Basic License Validation

```yaml
- uses: enthus-appdev/oss-actions/npm-license-validator@v1
  with:
    forbidden_licenses: "GPL-3.0;AGPL-3.0;SSPL-1.0"
```

### Custom Working Directory (monorepo)

```yaml
- uses: enthus-appdev/oss-actions/npm-license-validator@v1
  with:
    forbidden_licenses: "GPL-3.0;AGPL-3.0;LGPL-3.0"
    working_directory: "./frontend"
    output_file: "frontend-sbom.json"
```

### Warning Mode (Don't Fail)

```yaml
- uses: enthus-appdev/oss-actions/npm-license-validator@v1
  with:
    forbidden_licenses: "GPL-3.0;AGPL-3.0"
    fail_on_forbidden: false
```

### Including Dev Dependencies

```yaml
- uses: enthus-appdev/oss-actions/npm-license-validator@v1
  with:
    forbidden_licenses: "GPL-3.0;AGPL-3.0;SSPL-1.0"
    include_dev_dependencies: true
```

## Complete Example: PR License Check

```yaml
name: License Node
on:
  push:
    branches:
      - main
      - master
  pull_request:
    types: [opened, synchronize, reopened, ready_for_review]

jobs:
  license-check:
    runs-on: ubuntu-latest
    name: License Check
    if: github.event_name != 'pull_request' || (!github.event.pull_request.draft && !contains(github.event.pull_request.title, 'WIP'))
    steps:
      - name: Checkout
        uses: actions/checkout@v4

      - name: Cache license check
        id: license-cache
        uses: actions/cache@v5
        with:
          path: .license-check-passed
          key: license-${{ hashFiles('package-lock.json') }}

      - name: Run license check
        if: steps.license-cache.outputs.cache-hit != 'true'
        uses: enthus-appdev/oss-actions/npm-license-validator@v1
        with:
          forbidden_licenses: ${{ vars.FORBIDDEN_LICENSES }}

      - name: Mark license check as passed
        if: steps.license-cache.outputs.cache-hit != 'true'
        run: echo "passed" > .license-check-passed
```

## Forbidden License Examples

```yaml
# Copyleft licenses
forbidden_licenses: "GPL-3.0;GPL-2.0;LGPL-3.0;LGPL-2.1;AGPL-3.0"

# Commercial/proprietary licenses
forbidden_licenses: "SSPL-1.0;BUSL-1.1;Commons-Clause;Elastic-2.0"

# Comprehensive enterprise list
forbidden_licenses: "GPL-3.0;GPL-2.0;LGPL-3.0;LGPL-2.1;AGPL-3.0;SSPL-1.0;BUSL-1.1;Commons-Clause;Elastic-2.0;EUPL-1.2"
```

## Dependencies

Requires:
- Node.js runtime (pre-installed on GitHub-hosted runners)
- `jq` for JSON processing (pre-installed on GitHub-hosted runners)
`@cyclonedx/cyclonedx-npm` is installed automatically via `npx`. No `npm install` or `node_modules` is required — the action reads license data directly from `package-lock.json` via `--package-lock-only`.

## License

See the repository's [LICENSE](../LICENSE) file.
