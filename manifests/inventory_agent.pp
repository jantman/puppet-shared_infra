# Manage computer inventory agent (currently FusionInventory)
# @param server GLPI server URL, e.g. 'http://glpi.example.com:8088/'
# @param is_rpi Send Raspberry Pi hardware details as additional content
# @param config_comment Comment written at the top of managed files
# @param user Login for GLPI's inventory Basic authentication. GLPI 12.0.1 and
#   later reject every inventory until an inventory authentication method is
#   chosen; FusionInventory supports only Basic. The agent sends the
#   credentials only when the server asks for them, so setting them before the
#   server requires them is harmless. Set both user and password, or neither.
# @param password Password for GLPI's inventory Basic authentication. It is
#   on the agent's command line, so the unit file is then mode 0600.
class shared_infra::inventory_agent (
  String $server,
  Boolean $is_rpi = false,
  String $config_comment = '# managed by shared_infra::inventory_agent',
  Optional[Pattern[/\A[A-Za-z0-9._-]+\z/]] $user = undef,
  Optional[Pattern[/\A[A-Za-z0-9._-]+\z/]] $password = undef,
) {

  if ($user =~ Undef) != ($password =~ Undef) {
    fail('shared_infra::inventory_agent: set both user and password, or neither')
  }
  $auth_args = $user ? {
    undef   => '',
    default => " -u ${user} -p ${password}",
  }
  $unit_mode = $user ? {
    undef   => '0644',
    default => '0600',
  }

  case $facts['os']['family'] {
    /Archlinux/: {
      $package  = 'fusioninventory-agent'
      $bin_path = '/usr/bin/fusioninventory-agent'
    }
    /Debian/: {
      $package  = 'fusioninventory-agent'
      $bin_path = '/usr/bin/fusioninventory-agent'
    }
    default: {
      fail("shared_infra::inventory_agent ERROR: osfamily ${facts['os']['family']} is not supported")
    }
  }

  package { $package:
    ensure => present,
  }
  -> service { 'fusioninventory-agent.service':
    ensure   => stopped,
    enable   => false,
    provider => systemd,
  }

  if $is_rpi {
    file { '/etc/fusioninventory-rpi.xml':
      ensure  => present,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => template('shared_infra/inventory_agent/fusioninventory-rpi.xml.erb'),
      require => Service['fusioninventory-agent.service'],
    }
  }

  file { '/etc/systemd/system/inventory-agent.service':
    ensure  => present,
    owner   => 'root',
    group   => 'root',
    mode    => $unit_mode,
    content => template('shared_infra/inventory_agent/inventory-agent.service.erb'),
    notify  => Exec['systemd-reload'],
    require => Service['fusioninventory-agent.service'],
  }
  -> file { '/etc/systemd/system/inventory-agent.timer':
    ensure => present,
    owner  => 'root',
    group  => 'root',
    mode   => '0644',
    source => 'puppet:///modules/shared_infra/inventory_agent/inventory-agent.timer',
    notify => Exec['systemd-reload'],
  }
  -> service { 'inventory-agent.timer':
    ensure   => running,
    enable   => true,
    provider => systemd,
  }
  -> exec { 'initial-inventory':
    command     => "${bin_path} -s ${server}${auth_args}",
    user        => 'root',
    refreshonly => true,
  }

}
