#!/bin/sh
# managed by shared_infra::alloy_agent
#
# One-time hand-over of Promtail's read positions to Alloy. Run by Puppet after Promtail has stopped
# and before Alloy's first start.
#
#   promtail-handover.sh <promtail positions.yaml> <alloy storage dir>
#
# 1. Copies Promtail's positions file to <storage>/promtail-positions.yaml, which every
#    loki.source.file reads once through legacy_positions_file. A copy, so Puppet can
#    remove /opt/promtail afterwards (and a container needs no mount of it).
# 2. Writes Alloy's journal positions file from Promtail's "cursor-journal" key, unless
#    Alloy already has one. Alloy v1.23.0's own legacy_position conversion stores the
#    cursor under labels "{}" while the journal tailer looks it up under "", so it never
#    takes effect and Alloy re-reads 12 hours of journal; this writes it under "".
#
# Puppet guards it with "creates => <storage>/promtail-positions.yaml", so it runs once.
set -eu

legacy="$1"
storage="$2"
journal_dir="${storage}/loki.source.journal.journal"
journal_pos="${journal_dir}/positions.yml"

mkdir -p "${storage}"

if [ ! -s "${journal_pos}" ]; then
  # go-yaml writes the cursor plain or double-quoted; accept either.
  cursor=$(sed -n 's/^[[:space:]]*cursor-journal:[[:space:]]*"\{0,1\}\([^"]*\)"\{0,1\}[[:space:]]*$/\1/p' "${legacy}" | head -n 1)
  if [ -n "${cursor}" ]; then
    mkdir -p "${journal_dir}"
    printf 'positions:\n  ? path: cursor-loki.source.journal.journal\n    labels: ""\n  : %s\n' "${cursor}" > "${journal_pos}.tmp"
    mv "${journal_pos}.tmp" "${journal_pos}"
  fi
fi

# Last, because it is the "creates" guard: a failure above leaves it absent and retries.
cp "${legacy}" "${storage}/promtail-positions.yaml.tmp"
mv "${storage}/promtail-positions.yaml.tmp" "${storage}/promtail-positions.yaml"
