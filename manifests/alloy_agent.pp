# Ship this host's journal and /var/log to Loki with Grafana Alloy. Replaces
# shared_infra::promtail (Promtail is end of life) with the same labels.
#
# Two ways to run it, one config (templates/alloy_agent/config.alloy.epp):
#
# - binary (default): a checksum-verified release binary under systemd, running as root
#   (a user outside adm/systemd-journal starts fine and ships nothing). Each release goes
#   into /opt/alloy/v<version>/ and /usr/local/bin/alloy points at it, so a version bump
#   installs; the archive downloads to /opt/alloy, not /tmp, which is a small tmpfs on
#   Raspberry Pi OS. manage_firewall opens :12345 (metrics and UI) to firewall_source.
# - Docker (use_docker => true): an 'alloy-agent' container on docker_net, with
#   Promtail's mounts so paths, and so filename labels, are unchanged. It publishes only
#   additional_ports. Docker-published ports bypass the INPUT chain, so manage_firewall
#   does nothing here: a host that must firewall :12345 should run the binary.
#
# Both serve metrics on :12345 and run with --disable-reporting. Scraping that port is
# the cheapest way to know a host has stopped shipping.
#
# On a host that ran shared_infra::promtail, the first run installs Alloy, then stops and
# removes Promtail (shared_infra::promtail_absent), hands its read positions to Alloy
# (promtail-handover.sh, once), starts Alloy, and removes /opt/promtail. Once every host
# has run it, the hand-over and promtail_absent can go -- and with them
# legacy_positions_file in the config, or a file source added or renamed later would
# convert months-old Promtail offsets on its first start.
#
# @param loki_url Loki push URL, e.g. http://loki:3100/loki/api/v1/push.
# @param use_docker Run as a container rather than the release binary.
# @param docker_net Docker network for the container.
# @param scrape_journald Ship the journal as {job="systemd-journal"}.
# @param scrape_varlog Ship /var/log/**/*.log as {job="varlog"}.
# @param additional_config Alloy config appended to the generated one. Its components send
#   to loki.write.default.receiver. A loki.source.file in it should set
#   legacy_positions_file = "/var/lib/alloy/data/promtail-positions.yaml" to resume from
#   Promtail's offsets. Don't reuse the generated component names (loki.write "default",
#   "journal", "varlog"). In binary mode the whole config is checked with `alloy validate`
#   before Promtail is removed; in Docker mode it is not checked until the container starts.
# @param additional_mounts Extra container volumes (Docker only).
# @param additional_ports Extra published container ports (Docker only). :12345 is not
#   published by default; add '12345:12345' if Prometheus is not on docker_net.
# @param manage_firewall Open :12345 to firewall_source (binary only).
# @param firewall_source Source for that rule.
# @param promtail_docker How Promtail ran here, for its removal.
# @param promtail_firewall Whether Promtail's "800 promtail" firewall rule exists, for its
#   removal.
class shared_infra::alloy_agent(
  String           $loki_url,
  Boolean          $use_docker        = false,
  String           $docker_net        = 'custom',
  Boolean          $scrape_journald   = true,
  Boolean          $scrape_varlog     = true,
  Optional[String] $additional_config = undef,
  Array[String]    $additional_mounts = [],
  Array[String]    $additional_ports  = [],
  Boolean          $manage_firewall   = false,
  Optional[String] $firewall_source   = undef,
  Boolean          $promtail_docker   = $use_docker,
  Boolean          $promtail_firewall = false,
) {

  class {'shared_infra::promtail_absent':
    docker          => $promtail_docker,
    manage_firewall => $promtail_firewall,
  }

  # A version bump changes all three together: version, checksums (from the release's
  # SHA256SUMS), and so the versioned install path that `creates` names.
  $alloy_version = '1.23.0'
  $checksums     = {
    'arm64' => '82e611a85d32abc4976975c536e86ed9b0130d37474c760bb403f3122f039aeb',
    'amd64' => '4f29754be839b01d336fc5cc1432a78f8e8c1dc6b827cc92d9f5adfcea5a7863',
  }

  $config = epp('shared_infra/alloy_agent/config.alloy.epp', {
    'host'              => $facts['networking']['hostname'],
    'loki_url'          => $loki_url,
    'scrape_journald'   => $scrape_journald,
    'scrape_varlog'     => $scrape_varlog,
    'additional_config' => $additional_config,
  })

  if $use_docker {
    $base_dir    = '/opt/alloy-agent'
    $storage_dir = "${base_dir}/data"
    $service     = Service['docker-alloy-agent']

    file {[$base_dir, $storage_dir]:
      ensure => directory,
      owner  => 'root',
      group  => 'root',
      mode   => '0755',
    }
    -> file {"${base_dir}/config.alloy":
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => $config,
      # Alloy reads its config at startup.
      notify  => Service['docker-alloy-agent'],
    }
    -> docker::run {'alloy-agent':
      image            => "grafana/alloy:v${alloy_version}",
      restart_service  => true,
      extra_parameters => ['--restart=always'],
      net              => $docker_net,
      ports            => $additional_ports,
      volumes          => [
        "${base_dir}/config.alloy:/etc/alloy/config.alloy:ro",
        "${storage_dir}:/var/lib/alloy/data",
        '/var/log:/var/log:ro',
        '/run/log:/run/log:ro',
        '/etc/machine-id:/etc/machine-id:ro',
      ] + $additional_mounts,
      command          => 'run /etc/alloy/config.alloy --storage.path=/var/lib/alloy/data --server.http.listen-addr=0.0.0.0:12345 --disable-reporting', # lint:ignore:140chars
    }
    # Promtail goes only once the container's start script is in place. Not the whole
    # Docker::Run: its service is what the hand-over must precede.
    File['/usr/local/bin/docker-run-alloy-agent-start.sh'] -> Class['shared_infra::promtail_absent']
  } else {
    # os.hardware, not os.architecture: Debian reports amd64 there, which goarch() rejects.
    $arch        = $facts['os']['hardware'] ? {
      'x86_64'  => 'amd64',
      'aarch64' => 'arm64',
      default   => fail("shared_infra::alloy_agent: no Alloy build for ${facts['os']['hardware']}"),
    }
    $install_dir = "/opt/alloy/v${alloy_version}"
    $storage_dir = '/var/lib/alloy/data'
    $service     = Service['alloy']

    # puppet/archive extracts a .zip by shelling out to unzip and does not install it;
    # without it the Archive fails at apply time, not compile time.
    stdlib::ensure_packages(['unzip'])

    file {['/opt/alloy', $install_dir, '/etc/alloy', '/var/lib/alloy', $storage_dir]:
      ensure  => directory,
      owner   => 'root',
      group   => 'root',
      mode    => '0755',
      require => Package['unzip'],
    }
    -> archive {"/opt/alloy/alloy-${alloy_version}-linux-${arch}.zip":
      ensure        => present,
      source        => "https://github.com/grafana/alloy/releases/download/v${alloy_version}/alloy-linux-${arch}.zip",
      checksum      => $checksums[$arch],
      checksum_type => 'sha256',
      extract       => true,
      extract_path  => $install_dir,
      creates       => "${install_dir}/alloy-linux-${arch}",
      cleanup       => true,
      # puppet/archive downloads to temp_dir and then moves the file to `path`; unset,
      # that is /tmp.
      temp_dir      => '/opt/alloy',
    }
    -> file {"${install_dir}/alloy-linux-${arch}":
      owner => 'root',
      group => 'root',
      mode  => '0755',
    }
    -> file {'/usr/local/bin/alloy':
      ensure => link,
      target => "${install_dir}/alloy-linux-${arch}",
      notify => Service['alloy'],
      # Promtail goes only once Alloy is installed, so a failed download or extraction
      # leaves the host shipping with Promtail rather than with nothing.
      before => Class['shared_infra::promtail_absent'],
    }
    -> file {'/etc/alloy/config.alloy':
      ensure       => file,
      owner        => 'root',
      group        => 'root',
      mode         => '0644',
      content      => $config,
      # A config Alloy rejects is never written, and Promtail stays: the unit is
      # Type=simple, so a bad config would otherwise "start" and then crash-loop.
      validate_cmd => '/usr/local/bin/alloy validate %',
      notify       => Service['alloy'],
      before       => Class['shared_infra::promtail_absent'],
    }
    -> file {'/etc/systemd/system/alloy.service':
      ensure => file,
      owner  => 'root',
      group  => 'root',
      mode   => '0644',
      source => 'puppet:///modules/shared_infra/alloy_agent/alloy.service',
      notify => [Exec['systemd-reload'], Service['alloy']],
    }
    -> service {'alloy':
      ensure => running,
      enable => true,
    }

    if $manage_firewall {
      # A chaining arrow, not require: an explicit require would replace a caller's
      # Firewall { require => ... } default.
      Service['alloy']
      -> firewall {'446 alloy-agent tcp 12345':
        proto  => 'tcp',
        dport  => '12345',
        jump   => 'accept',
        source => $firewall_source,
      }
    }
  }

  # One-time hand-over of Promtail's positions: after Promtail has stopped, before Alloy's
  # first start. "creates" makes it run once; on a host that never ran Promtail the onlyif
  # keeps it from running at all.
  file {'/usr/local/bin/alloy-promtail-handover':
    ensure => file,
    owner  => 'root',
    group  => 'root',
    mode   => '0755',
    source => 'puppet:///modules/shared_infra/alloy_agent/promtail-handover.sh',
  }
  -> exec {'alloy-promtail-handover':
    command => "/usr/local/bin/alloy-promtail-handover /opt/promtail/positions.yaml ${storage_dir}",
    onlyif  => '/usr/bin/test -s /opt/promtail/positions.yaml',
    creates => "${storage_dir}/promtail-positions.yaml",
    require => [Class['shared_infra::promtail_absent'], File[$storage_dir]],
    before  => $service,
  }

  # Promtail's state, once Alloy is running on what it handed over.
  file {'/opt/promtail':
    ensure  => absent,
    force   => true,
    require => $service,
  }
}
