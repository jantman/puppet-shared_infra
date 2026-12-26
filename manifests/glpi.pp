# Manage GLPI IT asset management in Docker
#
# The image is jantman/docker-glpi: the official glpi/glpi image plus a patch
# that records Docker container images from FusionInventory inventories. It
# runs as www-data (uid 33), so everything under /opt/glpi must be owned by 33.
#
# The container never installs or migrates the database on start
# (GLPI_SKIP_AUTOINSTALL / GLPI_SKIP_AUTOUPDATE): a GLPI version change is a
# one-way schema migration, run by hand with `bin/console db:update` after a
# backup. Until it is run, GLPI serves only an "update required" page and
# rejects inventories. From 12.0.1, GLPI also rejects every inventory until an
# inventory authentication method is chosen (Basic, for FusionInventory; see
# shared_infra::inventory_agent's user and password).
#
# @param mysql_host_in_docker MySQL/MariaDB hostname as seen from the container
# @param docker_net Docker network for the container
# @param glpi_image GLPI image
# @param glpi_port Host port for the web UI, API and inventory agents
# @param manage_firewall Whether to add a firewall rule for glpi_port
class shared_infra::glpi (
  String $mysql_host_in_docker,
  Optional[String] $docker_net = undef,
  String $glpi_image = 'ghcr.io/jantman/docker-glpi:v1.0.0',
  String $glpi_port = '8088',
  Boolean $manage_firewall = false,
) {

  mysql_database { 'glpi':
    ensure  => 'present',
    charset => 'utf8mb4',
    collate => 'utf8mb4_unicode_ci',
  }
  -> mysql_user { 'glpi@%':
    ensure        => 'present',
    password_hash => mysql::password('glpi'),
  }
  -> mysql_grant { 'glpi@%/glpi.*':
    ensure     => 'present',
    options    => ['GRANT'],
    privileges => ['ALL'],
    table      => 'glpi.*',
    user       => 'glpi@%',
  }
  -> mysql_grant { 'glpi@%/mysql.time_zone_name':
    ensure     => 'present',
    options    => ['GRANT'],
    privileges => ['SELECT'],
    table      => 'mysql.time_zone_name',
    user       => 'glpi@%',
  }
  -> file { [
      '/opt/glpi',
      '/opt/glpi/data',
      '/opt/glpi/data/files',
      '/opt/glpi/log',
      '/opt/glpi/config',
      '/opt/glpi/marketplace',
    ]:
    ensure => directory,
    owner  => 33,
    group  => 33,
    mode   => '0755',
  }
  # Written by the pre-12 image; it points GLPI_VAR_DIR and GLPI_LOG_DIR at
  # /app/... paths that do not exist in the official image.
  -> file { '/opt/glpi/config/local_define.php':
    ensure => absent,
  }
  -> docker::run { 'glpi':
    ensure           => 'present',
    image            => $glpi_image,
    ports            => ["${glpi_port}:80"],
    restart_service  => true,
    extra_parameters => ['--restart=always'],
    volumes          => [
      '/opt/glpi/config:/var/glpi/config',
      '/opt/glpi/data/files:/var/glpi/files',
      '/opt/glpi/log:/var/glpi/logs',
      '/opt/glpi/marketplace:/var/glpi/marketplace',
    ],
    net              => $docker_net,
    env              => [
      "GLPI_DB_HOST=${mysql_host_in_docker}",
      'GLPI_DB_PORT=3306',
      'GLPI_DB_NAME=glpi',
      'GLPI_DB_USER=glpi',
      'GLPI_DB_PASSWORD=glpi',
      'GLPI_SKIP_AUTOINSTALL=true',
      'GLPI_SKIP_AUTOUPDATE=true',
      'TZ=America/New_York',
    ],
  }

  if $manage_firewall {
    Docker::Run['glpi']
    -> firewall { "441 glpi tcp ${glpi_port}":
      proto => 'tcp',
      dport => $glpi_port,
      jump  => 'accept',
    }
  }

}
