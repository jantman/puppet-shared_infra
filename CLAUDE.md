# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

This is `shared_infra`, a Puppet module providing shared infrastructure configuration for both [privatepuppet](https://github.com/jantman/privatepuppet) and [dm-puppet](https://github.com/DecaturMakers/dm-puppet). It targets Puppet 8+ on Debian and Archlinux, managing Docker-based monitoring/logging services (Prometheus, Grafana, Alertmanager, Loki, Promtail) and supporting infrastructure (Nginx reverse proxy, Docker networking).

## Common Commands

```bash
# Install test dependencies (r10k resolves fixtures to spec/fixtures/r10k/)
r10k puppetfile install --moduledir spec/fixtures/r10k

# Run all tests
rake spec

# Run a single spec file
bundle exec rspec spec/classes/promtail_spec.rb

# Lint
puppet-lint --fail-on-warnings manifests/
puppet parser validate manifests/*.pp

# Validate Puppetfile
r10k puppetfile check
```

## Architecture

**Classes** (in `manifests/`):
- `shared_infra` — Empty anchor/namespace class
- `shared_infra::base` — Shared base resources (/root/bin, systemd-reload exec)
- `shared_infra::docker_net` — Docker bridge network (172.19.0.0/24)
- `shared_infra::promtail` — Grafana Promtail with dual-mode deployment (Docker container or binary+systemd). End of life; replaced by `alloy_agent`
- `shared_infra::alloy_agent` — Grafana Alloy host log shipping (Docker or binary+systemd), the same labels as `promtail`. Declares `promtail_absent` and hands Promtail's read positions over once (`files/alloy_agent/promtail-handover.sh`)
- `shared_infra::promtail_absent` — Removes `promtail`'s Promtail; temporary, with the hand-over
- `shared_infra::linux_monitoring` — Prometheus exporters (node-exporter, cAdvisor, systemd-exporter), each with Docker or binary mode
- `shared_infra::nginx_revproxy` — Nginx reverse proxy in Docker
- `shared_infra::monitoring` — Full monitoring stack: Prometheus, Grafana (with MySQL), Alertmanager, Ping Exporter, Loki

**Functions** (in `functions/`): `goarch()` and `promtail_arch()` map OS architecture to Go/download architecture names.

**Key patterns**:
- Most services are Docker containers on a shared `custom` bridge network
- Several classes support both Docker and binary (systemd) deployment via parameters
- Config reloads use `docker kill -s HUP` signals rather than container restarts
- Firewall rules are optional — classes check for the firewall module
- Classes are heavily parameterized; resource ordering uses `->` chaining

## Testing

Tests use **rspec-puppet** via `puppetlabs_spec_helper`. Spec files are in `spec/classes/` and `spec/functions/`. Default test facts (in `spec/spec_helper.rb`) simulate Debian 12 (Bookworm) on x86_64.

Dependencies are managed via `.fixtures.yml` which symlinks r10k-installed modules from `spec/fixtures/r10k/`. The `puppetlabs-docker` dependency uses a git reference to a specific commit (pending PR #1041).

Ruby 3.4 requires explicit `require` for syslog, ostruct, and benchmark gems (handled in spec_helper.rb).

## Alloy Agent

- **Labels are a contract** with the callers' alerts and dashboards: they must stay what `shared_infra::promtail` sent. A change breaks queries with no error anywhere.
- **The journal hand-over is `promtail-handover.sh`**, not Alloy's `legacy_position` block, which in v1.23.0 stores the cursor under labels `"{}"` while the tailer reads `""`, so Alloy re-reads 12 h of journal. File sources use `legacy_positions_file`, which works. `files/alloy_agent/test_promtail_handover.py` pins the file Alloy needs.
- **Order on the first run:** the new binary (or start script) is in place, then Promtail stops, then the hand-over, then Alloy starts, then `/opt/promtail` goes. In binary mode a failed download, or a config `alloy validate` rejects, must leave Promtail running; in Docker mode Promtail goes once the start script is written, before the image is pulled.
- **Version bumps change three things together:** `$alloy_version`, the per-arch checksums, and the versioned `/opt/alloy/v<version>/` that `creates` names. Downloads go to `/opt/alloy` (`temp_dir`), never tmpfs `/tmp`.
- **Runs as root**: a user outside `adm`/`systemd-journal` starts fine and ships nothing.
- **A firewalled `:12345` needs the binary**: Docker-published ports bypass INPUT.
- No 32-bit ARM build exists; such hosts need another shipper.

## CI

GitHub Actions (`.github/workflows/ci.yml`) runs three jobs: **lint** (puppet-lint + parser validate + puppetfile check) and **test** (r10k puppetfile install + rake spec) on Ruby 3.4, and **python-tests** (pytest on `files/alloy_agent/test_promtail_handover.py`).

## Releasing

Update the version in `metadata.json`, commit, and push to `main`. The release workflow (`.github/workflows/release.yml`) automatically compares the version against the latest git tag, and if it's new, creates and pushes a `vX.Y.Z` tag and a GitHub Release with a changelog.

## Linting

`.puppet-lint.rc` enables `--fail-on-warnings` and disables `autoloader_layout` and `parameter_order` checks.
