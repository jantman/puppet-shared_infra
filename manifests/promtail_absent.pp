# Remove Promtail as deployed by shared_infra::promtail. Declared by
# shared_infra::alloy_agent; a caller replacing Promtail with another shipper can declare it
# too.
#
# shared_infra::promtail has no ensure => absent, so nothing else would remove it.
# shared_infra::alloy_agent orders this class after its own binary or start script is in
# place (so a failed download leaves Promtail running) and before its service, so Promtail
# has stopped and written its final positions before the hand-over reads them.
#
# /opt/promtail (config and positions) is NOT removed here: the caller removes it once its
# own shipper is running, because the hand-over reads the positions first.
#
# Temporary: once every host has run it, delete this class and the hand-over.
#
# @param docker Promtail ran as a container (shared_infra::promtail use_docker => true).
# @param manage_firewall Promtail had its "800 promtail" firewall rule
#   (shared_infra::promtail manage_firewall => true), which is removed.
class shared_infra::promtail_absent(
  Boolean $docker          = false,
  Boolean $manage_firewall = false,
) {

  if $docker {
    docker::run {'promtail':
      ensure => absent,
      image  => 'grafana/promtail:3.6.11',
    }
  } else {
    service {'promtail':
      ensure => stopped,
      enable => false,
    }
    -> file {['/etc/systemd/system/promtail.service',
              '/usr/local/bin/promtail',
              "/usr/local/bin/promtail-linux-${shared_infra::promtail_arch()}"]:
      ensure => absent,
      notify => Exec['systemd-reload'],
    }
  }

  if $manage_firewall {
    firewall {'800 promtail http metrics tcp 9080':
      ensure => absent,
      proto  => 'tcp',
      dport  => '9080',
      jump   => 'accept',
    }
  }
}
